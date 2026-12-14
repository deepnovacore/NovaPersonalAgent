import {withUsageContext,type UsageContext} from '../usage/context.js'
import {beginModelUsage,mergeModelUsage} from '../usage/model-call.js'
import type {UsageReporter} from '../realtime/usage.js'
/**
 * Provider-neutral model gateway plus the OpenAI-compatible implementation.
 *
 * Ported from `src/nova_personal_agent/model_gateway.py`. The request body is
 * model-visible, so its exact shape is pinned by a Python-exported golden.
 *
 * Python builds this through the `openai` SDK; Node uses `fetch` and parses the SSE
 * stream directly, which keeps the runtime free of a provider SDK. The wire payload is
 * what must match, not the client library.
 */

import { z } from 'zod'
import type { Clock } from '../core/clock.js'
import type { JsonValue } from '../core/events.js'

import {rotatedCredential} from '../config/credential-rotation.js'
import {GatewayError} from './model-gateway-error.js'
import {providerCircuit,isBackgroundCall,type ProviderCircuit} from './provider-circuit.js'
import {currentUsageContext} from '../usage/context.js'
export interface GatewayTextDelta {
  readonly kind: 'text'
  readonly text: string
}

export interface GatewayToolCallDelta {
  readonly kind: 'tool_call'
  readonly index: number
  readonly name: string
  readonly arguments: string
}

export type GatewayDelta = GatewayTextDelta | GatewayToolCallDelta

export interface GatewayCompletion {
  readonly text: string
  /** The provider's stop reason when the transport reports one, so a caller can tell a cut-off reply from a malformed one. */
  readonly finish_reason?: string | null
}

export interface GatewayImage {
  readonly ref: string
  readonly media_type: string
  readonly payload: Uint8Array
}

export interface ModelMetrics {
  readonly model: string
  readonly image_count: number
  readonly request_id: string | null
  readonly latency: number
  readonly input_tokens: number | null
  readonly output_tokens: number | null
  readonly finish_reason: string | null
  readonly error_type: string | null
}

export interface MetricsSink {
  record(metrics: ModelMetrics): void
}

export interface StreamRequest {
  readonly usage?: UsageContext
  readonly model: string
  readonly system: string
  readonly prompt: string
  readonly tools?: readonly Readonly<Record<string, JsonValue>>[]
  readonly images?: readonly GatewayImage[]
  readonly signal?: AbortSignal
}

export interface CompleteRequest {
  readonly usage?: UsageContext
  readonly model: string
  readonly system: string
  readonly prompt: string
  readonly jsonSchema?: Readonly<Record<string, JsonValue>> | null
  readonly images?: readonly GatewayImage[]
  readonly reasoning?: 'disabled' | 'enabled'
  readonly reasoningBudget?: number
  /** A ceiling on the reply, sent as max_tokens; callers size it well above a normal answer so it only stops runaway output. */
  readonly maxTokens?: number
  /** Bounded per-completion deadline in seconds; caller cancellation still wins. */
  readonly timeoutSeconds?: number
  readonly signal?: AbortSignal
}

export interface ModelGateway {
  stream(request: StreamRequest): AsyncIterable<GatewayDelta>
  complete(request: CompleteRequest): Promise<GatewayCompletion>
}

/**
 * Calls [primary] and, when it fails at call time, the same request on [secondary] with its own model:
 * the voice lane keeps working on the support model while Gemini is out. A stream switches only before
 * its first delta; a cancelled request is never retried.
 */
export function fallbackModelGateway(primary: ModelGateway, primaryModel: string, secondary: ModelGateway, secondaryModel: string): ModelGateway {
  const next = <T extends {model: string}>(request: T): T => ({...request, model: request.model === primaryModel ? secondaryModel : request.model})
  return {
    async complete(request) {
      try { return await primary.complete(request) } catch (error) {
        if (request.signal?.aborted) throw error
        return secondary.complete(next(request))
      }
    },
    async *stream(request) {
      let started = false
      try {
        for await (const delta of primary.stream(request)) { started = true; yield delta }
        return
      } catch (error) {
        if (started || request.signal?.aborted) throw error
      }
      yield* secondary.stream(next(request))
    },
  }
}

/**
 * The least thinking a Gemini model takes, as the mobile client sends it: 2.5 Flash turns it off,
 * 2.5 Pro and 3.x go to minimal, and Gemini 4 refuses minimal and none (checked 2026-12-13), so low.
 */
export function geminiLeastEffort(model: string): 'none' | 'minimal' | 'low' {
  if (model.startsWith('gemini-2.5-flash')) return 'none'
  return /^gemini-(2\.5|3)/.test(model) ? 'minimal' : 'low'
}

/** Pure voice can run without a support LLM; auxiliary work fails locally until explicitly configured. */
export const unconfiguredModelGateway: ModelGateway = {
  async *stream() { yield await Promise.reject(new GatewayError('support_model_unconfigured')) },
  complete() { return Promise.reject(new GatewayError('support_model_unconfigured')) },
}

export {GatewayError} from './model-gateway-error.js'

class LoggingMetrics implements MetricsSink {
  record(metrics: ModelMetrics): void {
    // Prompts and outputs are deliberately absent: only shape and identity.
    process.stderr.write(
      `[model-diagnostic] model_call model=${metrics.model} images=${metrics.image_count} `
      + `request_id=${metrics.request_id ?? 'None'} latency=${metrics.latency.toFixed(3)} `
      + `input_tokens=${metrics.input_tokens ?? 'None'} `
      + `output_tokens=${metrics.output_tokens ?? 'None'} `
      + `finish_reason=${metrics.finish_reason ?? 'None'} `
      + `error_type=${metrics.error_type ?? 'None'}\n`,
    )
  }
}

/**
 * Bind each image to its ref with a label part immediately before it.
 *
 * Position alone cannot carry the binding. Images are emitted in candidate order
 * (camera first, then attachments newest-first, because that is the order the byte
 * budget demotes in) while the prompt lists refs in view order, and with several
 * attachments the two are reversed relative to each other. A model handed N unlabeled
 * images then cannot say which ref it is describing, which breaks the "compare these
 * three photos" case the design exists to support.
 */
export function imageParts(
  images: readonly GatewayImage[],
): Readonly<Record<string, JsonValue>>[] {
  const parts: Readonly<Record<string, JsonValue>>[] = []
  for (const image of images) {
    const encoded = Buffer.from(image.payload).toString('base64')
    parts.push({type: 'text', text: `[${image.ref}]`})
    parts.push({
      type: 'image_url',
      image_url: {url: `data:${image.media_type};base64,${encoded}`},
    })
  }
  return parts
}

function userContent(
  prompt: string,
  images: readonly GatewayImage[],
): JsonValue {
  if (images.length === 0) return prompt
  return [{type: 'text', text: prompt}, ...imageParts(images)]
}

/** The request body for a streaming call, exactly as the provider receives it. */
export function streamRequestBody(request: StreamRequest): Readonly<Record<string, JsonValue>> {
  const images = request.images ?? []
  const tools = request.tools ?? []
  const body: Record<string, JsonValue> = {
    model: request.model,
    messages: [
      {role: 'system', content: request.system},
      {role: 'user', content: userContent(request.prompt, images)},
    ],
    stream: true,
    stream_options: {include_usage: true},
  }
  if (tools.length > 0) {
    body.tools = tools as JsonValue
    body.parallel_tool_calls = false
  }
  return body
}

/** The request body for a non-streaming call, exactly as the provider receives it. */
export function completeRequestBody(
  request: CompleteRequest,
): Readonly<Record<string, JsonValue>> {
  const images = request.images ?? []
  const body: Record<string, JsonValue> = {
    model: request.model,
    messages: [
      {role: 'system', content: request.system},
      {role: 'user', content: userContent(request.prompt, images)},
    ],
  }
  // Python passes only `{"type": "json_object"}`; the schema itself gates the call
  // rather than travelling to the provider.
  if (request.jsonSchema !== undefined && request.jsonSchema !== null) {
    body.response_format = {type: 'json_object'}
  }
  if (request.maxTokens !== undefined) body.max_tokens = request.maxTokens
  return body
}

const usageSchema = z.object({
  prompt_tokens: z.number().int().nullish(),
  completion_tokens: z.number().int().nullish(),
}).loose()

const toolCallSchema = z.object({
  index: z.number().int().nonnegative(),
  function: z.object({
    name: z.string().nullish(),
    arguments: z.string().nullish(),
  }).loose().nullish(),
}).loose()

const chunkSchema = z.object({
  id: z.string().nullish(),
  usage: usageSchema.nullish(),
  choices: z.array(z.object({
    finish_reason: z.string().nullish(),
    delta: z.object({
      content: z.string().nullish(),
      tool_calls: z.array(toolCallSchema).nullish(),
    }).loose().nullish(),
  }).loose()).nullish(),
}).loose()

const completionSchema = z.object({
  id: z.string().nullish(),
  usage: usageSchema.nullish(),
  choices: z.array(z.object({
    finish_reason: z.string().nullish(),
    message: z.object({content: z.string().nullish()}).loose(),
  }).loose()).min(1),
}).loose()

export interface OpenAIGatewayOptions {
  readonly onUsage?: UsageReporter
  readonly allowAnonymous?: boolean
  readonly redirect?: 'error' | 'follow'
  readonly baseUrl: string
  readonly apiKey: string
  readonly clock: Clock
  readonly metrics?: MetricsSink
  readonly fetch?: typeof globalThis.fetch
  readonly thinkingControl?: 'deepseek' | 'openai' | 'qwen' | 'gemini'
  readonly requestTimeout?: number
  /** Maximum silence between SSE body chunks, in seconds. */
  readonly streamIdleTimeout?: number
  /** Availability shared by every gateway on this endpoint and key; injected by tests. */
  readonly circuit?: ProviderCircuit
}

/** OpenAI-compatible transport. Prompts and outputs never enter metrics or logs. */
export class OpenAIModelGateway implements ModelGateway {
  readonly #onUsage: UsageReporter | undefined
  readonly #redirect: 'error' | 'follow'
  readonly #endpoint: string
  readonly #apiKey: string
  readonly #clock: Clock
  readonly #metrics: MetricsSink
  readonly #fetch: typeof globalThis.fetch
  readonly #thinkingControl: 'deepseek' | 'openai' | 'qwen' | 'gemini' | undefined
  readonly #requestTimeout: number
  readonly #streamIdleTimeout: number
  readonly #circuit: ProviderCircuit | undefined
  /** The credential's shared availability, resolved per call: a rotated key has its own. */
  #circuitNow(): ProviderCircuit { return this.#circuit ?? providerCircuit(this.#endpoint, rotatedCredential(this.#apiKey)) }

  constructor(options: OpenAIGatewayOptions) {
    this.#onUsage = options.onUsage
    if (!options.baseUrl || (!options.apiKey && !options.allowAnonymous)) {
      throw new TypeError('baseUrl and apiKey are required')
    }
    this.#endpoint = `${options.baseUrl.replace(/\/+$/u, '')}/chat/completions`
    this.#redirect = options.redirect ?? 'follow'
    this.#apiKey = options.apiKey
    this.#clock = options.clock
    this.#metrics = options.metrics ?? new LoggingMetrics()
    this.#fetch = options.fetch ?? globalThis.fetch
    // The official DashScope endpoint has a known protocol, even when selected through DASHSCOPE_MODEL_BASE_URL.
    this.#thinkingControl = options.thinkingControl ?? (new URL(this.#endpoint).hostname==='dashscope.aliyuncs.com'?'qwen':new URL(this.#endpoint).hostname==='api.deepseek.com'?'deepseek':new URL(this.#endpoint).hostname==='generativelanguage.googleapis.com'?'gemini':undefined)
    this.#requestTimeout = options.requestTimeout ?? 120
    this.#streamIdleTimeout = options.streamIdleTimeout ?? 600
    this.#circuit = options.circuit
    if (!Number.isFinite(this.#streamIdleTimeout) || this.#streamIdleTimeout <= 0) {
      throw new TypeError('streamIdleTimeout must be a positive finite number')
    }
  }

  async *stream(request: StreamRequest): AsyncIterable<GatewayDelta> {
    // Refused before anything is metered: no request leaves while the account cannot pay for it.
    const circuit = this.#circuitNow(), {probe} = circuit.admit(isBackgroundCall({...currentUsageContext(), ...request.usage}))
    let settled = false
    const finishUsage=withUsageContext(request.usage??{},()=>beginModelUsage(this.#onUsage,this.#endpoint,request.model))
    let rawUsage:unknown
    const started = this.#clock.now()
    const images = request.images ?? []
    let requestId: string | null = null
    let inputTokens: number | null = null
    let outputTokens: number | null = null
    let finishReason: string | null = null
    let errorType: string | null = null
    try {
      const pending = await this.#post(this.#thinkingControl === 'openai' ? {...streamRequestBody(request),reasoning_effort:'none'} : streamRequestBody(request), request.signal)
      pending.clearRequestTimeout()
      const response = pending.response
      for await (const event of readServerSentEvents(response, {
        idleTimeoutMs: this.#streamIdleTimeout * 1000,
      })) {
        const parsed = chunkSchema.safeParse(event)
        if (!parsed.success) continue
        const chunk = parsed.data
        requestId = chunk.id ?? requestId
        if (chunk.usage != null) {
          rawUsage=mergeModelUsage(rawUsage,chunk.usage)
          inputTokens = chunk.usage.prompt_tokens ?? inputTokens
          outputTokens = chunk.usage.completion_tokens ?? outputTokens
        }
        for (const choice of chunk.choices ?? []) {
          finishReason = choice.finish_reason ?? finishReason
          const delta = choice.delta
          if (delta == null) continue
          if (delta.content != null && delta.content !== '') {
            yield {kind: 'text', text: delta.content}
          }
          for (const tool of delta.tool_calls ?? []) {
            yield {
              kind: 'tool_call',
              index: tool.index,
              name: tool.function?.name ?? '',
              arguments: tool.function?.arguments ?? '',
            }
          }
        }
      }
      settled = true
      // Only a stream that reached a finish reason proves the account works; a body without a completion proves nothing.
      if (finishReason !== null) circuit.succeeded(probe)
      else circuit.released(probe)
    } catch (error) {
      errorType = classify(error)
      settled = true
      if (request.signal?.aborted) circuit.released(probe)
      else circuit.failed(new GatewayError(errorType), probe)
      throw new GatewayError(errorType)
    } finally {
      // A consumer that stops reading early ends the stream without a verdict.
      if (!settled) circuit.released(probe)
      finishUsage(rawUsage,request.signal?.aborted?'cancelled':errorType!==null?'error':finishReason===null?'cancelled':'success',requestId)
      this.#record(request.model, images.length, started, {
        requestId, inputTokens, outputTokens, finishReason, errorType,
      })
    }
  }

  async complete(request: CompleteRequest): Promise<GatewayCompletion> {
    const circuit = this.#circuitNow(), {probe} = circuit.admit(isBackgroundCall({...currentUsageContext(), ...request.usage}))
    const finishUsage=withUsageContext(request.usage??{},()=>beginModelUsage(this.#onUsage,this.#endpoint,request.model,'llm',undefined,request.reasoning))
    let rawUsage:unknown
    const started = this.#clock.now()
    const images = request.images ?? []
    let requestId: string | null = null
    let inputTokens: number | null = null
    let outputTokens: number | null = null
    let finishReason: string | null = null
    let errorType: string | null = null
    try {
      const body = completeRequestBody(request)
      const pending = await this.#post(this.#thinkingControl === 'deepseek' && request.reasoning === 'disabled'
        ? {...body, thinking: {type: 'disabled'}}
        // Gemini 4 models think by default and spend max_tokens on it; the lowest effort leaves the budget to the answer.
        : this.#thinkingControl === 'gemini' && request.reasoning === 'disabled' ? {...body, reasoning_effort: geminiLeastEffort(request.model)} : this.#thinkingControl === 'openai' ? openAIBody(body) : this.#thinkingControl === 'qwen' ? qwenBody(body,request) : body, request.signal, request.timeoutSeconds)
      let raw: unknown
      try {
        raw = await pending.response.json()
      } finally {
        pending.clearRequestTimeout()
      }
      if(raw&&typeof raw==='object')rawUsage=(raw as {usage?:unknown}).usage
      const payload = completionSchema.parse(raw)
      requestId = payload.id ?? null
      if (payload.usage != null) {
        inputTokens = payload.usage.prompt_tokens ?? null
        outputTokens = payload.usage.completion_tokens ?? null
      }
      const choice = payload.choices[0]!
      finishReason = choice.finish_reason ?? null
      circuit.succeeded(probe)
      return {text: choice.message.content ?? '', ...(finishReason === null ? {} : {finish_reason: finishReason})}
    } catch (error) {
      errorType = classify(error)
      if (request.signal?.aborted) circuit.released(probe)
      else circuit.failed(new GatewayError(errorType), probe)
      throw new GatewayError(errorType)
    } finally {
      finishUsage(rawUsage,request.signal?.aborted?'cancelled':errorType!==null?'error':'success',requestId)
      this.#record(request.model, images.length, started, {
        requestId, inputTokens, outputTokens, finishReason, errorType,
      })
    }
  }

  async #post(
    body: Readonly<Record<string, JsonValue>>,
    signal?: AbortSignal,
    timeoutSeconds = this.#requestTimeout,
  ): Promise<{readonly response: Response; readonly clearRequestTimeout: () => void}> {
    if (!Number.isFinite(timeoutSeconds) || timeoutSeconds <= 0 || timeoutSeconds > 600) throw new TypeError('request timeout must be between 0 and 600 seconds')
    const timeout = new AbortController()
    const timer = setTimeout(() => {
      timeout.abort(new DOMException('The model request timed out', 'TimeoutError'))
    }, timeoutSeconds * 1000)
    const clearRequestTimeout = (): void => { clearTimeout(timer) }
    try {
      const response = await this.#fetch(this.#endpoint, {
        method: 'POST',
        redirect: this.#redirect,
        headers: {
          // The credential rides in the header and never in a log line or metric.
          ...(this.#apiKey ? {authorization: `Bearer ${rotatedCredential(this.#apiKey)}`} : {}),
          'content-type': 'application/json',
          accept: body.stream === true ? 'text/event-stream' : 'application/json',
        },
        body: JSON.stringify(body),
        signal: signal === undefined
          ? timeout.signal : AbortSignal.any([signal, timeout.signal]),
      })
      if (!response.ok) {
        // The provider's body can echo the prompt, so only the status is kept.
        throw new GatewayError(`HTTPStatus${response.status}`)
      }
      return {response, clearRequestTimeout}
    } catch (error) {
      clearRequestTimeout()
      throw error
    }
  }

  #record(
    model: string,
    imageCount: number,
    started: number,
    outcome: {
      readonly requestId: string | null
      readonly inputTokens: number | null
      readonly outputTokens: number | null
      readonly finishReason: string | null
      readonly errorType: string | null
    },
  ): void {
    try { this.#metrics.record({
      model,
      image_count: imageCount,
      request_id: outcome.requestId,
      latency: this.#clock.now() - started,
      input_tokens: outcome.inputTokens,
      output_tokens: outcome.outputTokens,
      finish_reason: outcome.finishReason,
      error_type: outcome.errorType,
    }) } catch { /* Diagnostics cannot break model work. */ }
  }
}

function classify(error: unknown): string {
  if (error instanceof GatewayError) {
    return error.classification
  }
  if (error instanceof SyntaxError || error instanceof z.ZodError) return 'InvalidResponse'
  if (error instanceof Error) {
    return error.name === 'TimeoutError' || error.name === 'AbortError'
      ? error.name
      : 'TransportError'
  }
  return 'UnknownError'
}

/**
 * Parse a `text/event-stream` body into decoded `data:` payloads.
 *
 * Events are separated by a blank line and a single event may carry several `data:`
 * lines joined with newlines. `[DONE]` terminates the stream without being delivered.
 */
export async function *readServerSentEvents(
  response: Response,
  options: {readonly idleTimeoutMs?: number} = {},
): AsyncIterable<unknown> {
  const body = response.body
  if (body === null) throw new GatewayError('EmptyBody')
  const decoder = new TextDecoder()
  let buffered = ''
  const reader = body.getReader()
  let completed = false
  try {
    for (;;) {
      const {done, value} = await readBodyChunk(reader, options.idleTimeoutMs)
      if (done) {
        completed = true
        break
      }
      buffered += decoder.decode(value, {stream: true})
      let boundary = nextBoundary(buffered)
      while (boundary !== null) {
        const block = buffered.slice(0, boundary.index)
        buffered = buffered.slice(boundary.index + boundary.length)
        const payload = dataOf(block)
        if (payload === '[DONE]') return
        if (payload !== null) yield JSON.parse(payload)
        boundary = nextBoundary(buffered)
      }
    }
  } finally {
    if (!completed) await reader.cancel().catch(() => undefined)
    reader.releaseLock()
  }
  const trailing = dataOf(buffered)
  if (trailing !== null && trailing !== '[DONE]') yield JSON.parse(trailing)
}

async function readBodyChunk(
  reader: ReadableStreamDefaultReader<Uint8Array>,
  idleTimeoutMs: number | undefined,
): Promise<Awaited<ReturnType<ReadableStreamDefaultReader<Uint8Array>['read']>>> {
  if (idleTimeoutMs === undefined) return await reader.read()
  let timer: ReturnType<typeof setTimeout> | undefined
  const timedOut = new Promise<never>((_resolve, reject) => {
    timer = setTimeout(() => {
      reject(new DOMException('The model stream became idle', 'TimeoutError'))
    }, idleTimeoutMs)
  })
  try {
    return await Promise.race([reader.read(), timedOut])
  } finally {
    if (timer !== undefined) clearTimeout(timer)
  }
}

function nextBoundary(buffered: string): {readonly index: number, readonly length: number} | null {
  const doubleNewline = buffered.indexOf('\n\n')
  const crlf = buffered.indexOf('\r\n\r\n')
  if (crlf !== -1 && (doubleNewline === -1 || crlf < doubleNewline)) {
    return {index: crlf, length: 4}
  }
  return doubleNewline === -1 ? null : {index: doubleNewline, length: 2}
}

function dataOf(block: string): string | null {
  const payloads = block
    .split(/\r?\n/u)
    .filter(line => line.startsWith('data:'))
    .map(line => line.slice('data:'.length).replace(/^ /u, ''))
  return payloads.length === 0 ? null : payloads.join('\n')
}

function openAIBody(body: Readonly<Record<string,JsonValue>>):Record<string,JsonValue> {
 const {max_tokens,...rest}=body
 return {...rest,reasoning_effort:'none',...(max_tokens === undefined ? {} : {max_completion_tokens:max_tokens})}
}

/** Only documented hybrid models accept these controls; legacy VL models keep their own protocol. */
function qwenBody(body: Readonly<Record<string, JsonValue>>, request: CompleteRequest): Readonly<Record<string, JsonValue>> {
  const capable = ['qwen-plus','qwen-plus-latest'].includes(request.model)||['qwen3-vl-plus','qwen3-vl-flash','qwen3.8-max'].some(model => request.model === model || request.model.startsWith(model+'-'))
  if (!capable || request.reasoning === undefined) return body
  const controlled:Record<string,JsonValue>={...body,enable_thinking:request.reasoning === 'enabled',...(request.reasoning === 'enabled' && request.reasoningBudget !== undefined ? {thinking_budget:request.reasoningBudget} : {})}
  // Qwen VL guarantees JSON mode only without thinking; mixed mode can emit scalar JSON instead of the requested object.
  if(request.reasoning === 'enabled')delete controlled.response_format
  return controlled
}

/** Bind durable task identity without changing shared gateway state. */
export function gatewayWithUsage(gateway:ModelGateway,context:UsageContext):ModelGateway {
 return {complete:request=>gateway.complete({...request,usage:{...context,...request.usage}}),stream:request=>gateway.stream({...request,usage:{...context,...request.usage}})}
}
