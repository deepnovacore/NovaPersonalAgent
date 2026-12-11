/* eslint-disable @typescript-eslint/require-await -- Async ports reject validation errors as promises. */
import {randomUUID} from 'node:crypto'
import {abortable} from '../../core/camera-session.js'
import {readBoundedResponse} from '../../http/bounded-response.js'
import {rotatedCredential} from '../../config/credential-rotation.js'
import {wav} from '../cascaded/openai-compatible-speech.js'
import type {AsrFactory} from '../cascaded/ports.js'
import {reportUsage, type UsageReporter} from '../usage.js'

/**
 * Doubao recording-file recognition, flash edition: one HTTP request per finished recording.
 * More accurate than the streaming model for dictation, where the whole clip is known up front.
 * The same console key as streaming recognition; the account needs `volc.bigasr.auc_turbo` enabled.
 * https://www.volcengine.com/docs/6561/1631584
 */
export const VOLCENGINE_FLASH_ASR_ENDPOINT = 'https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash'
export const VOLCENGINE_FLASH_ASR_RESOURCE = 'volc.bigasr.auc_turbo'
/** Whether a streaming endpoint is Volcengine's own, so the flash endpoint shares its key (a proxy may not). */
export function servesOfficialVolcengine(endpoint: string): boolean {
  try { return new URL(endpoint).hostname === 'openspeech.bytedance.com' } catch { return false }
}
/** Dictation is capped at 60 s upstream; this leaves room without letting a session grow unbounded. */
const MAX_PCM_BYTES = 16000 * 2 * 120

export class VolcengineFlashAsrError extends Error {
  constructor(readonly code: string) {
    super(`Volcengine flash ASR ${code}`)
    this.name = 'VolcengineFlashAsrError'
  }
}

export interface VolcengineFlashAsrOptions {
  readonly apiKey: string
  readonly endpoint?: string
  readonly timeoutMs?: number
  readonly fetchImpl?: typeof fetch
  readonly onUsage?: UsageReporter
}

const failure = (code: string) => new VolcengineFlashAsrError(code)

async function recognize(options: VolcengineFlashAsrOptions, pcm: Uint8Array, signal: AbortSignal): Promise<string> {
  const requestId = randomUUID()
  const body = JSON.stringify({
    user: {uid: 'nearside'},
    audio: {data: Buffer.from(wav(pcm)).toString('base64'), format: 'wav'},
    request: {model_name: 'bigmodel', enable_itn: true, enable_punc: true},
  })
  let response: Response
  try {
    response = await abortable((options.fetchImpl ?? fetch)(options.endpoint ?? VOLCENGINE_FLASH_ASR_ENDPOINT, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'X-Api-Key': rotatedCredential(options.apiKey),
        'X-Api-Resource-Id': VOLCENGINE_FLASH_ASR_RESOURCE,
        'X-Api-Request-Id': requestId,
        'X-Api-Sequence': '-1',
      },
      body, signal, redirect: 'error',
    }), signal)
  } catch (error) {
    if (signal.aborted) throw failure('aborted')
    throw error instanceof VolcengineFlashAsrError ? error : failure('network')
  }
  const status = response.headers.get('x-api-status-code') ?? ''
  if (!response.ok || !/^2000000[0-3]$/u.test(status)) {
    void response.body?.cancel().catch(() => undefined)
    throw failure(response.ok ? `status_${status.replace(/\D/gu, '').slice(0, 12) || 'missing'}` : `http_${response.status}`)
  }
  // 20000003: the recording held no speech; that is an empty transcript, not a failure.
  if (status === '20000003') {
    void response.body?.cancel().catch(() => undefined)
    return ''
  }
  const bytes = await readBoundedResponse(response, {limit: 1024 * 1024, signal, failure})
  let parsed: unknown
  try { parsed = JSON.parse(Buffer.from(bytes).toString('utf8')) } catch { throw failure('invalid_response') }
  const result = parsed && typeof parsed === 'object' && 'result' in parsed ? parsed.result : undefined
  const text = result && typeof result === 'object' && 'text' in result ? result.text : undefined
  if (typeof text !== 'string' || text.length > 4000) throw failure('invalid_response')
  const info = parsed && typeof parsed === 'object' && 'audio_info' in parsed ? parsed.audio_info : undefined
  const duration = info && typeof info === 'object' && 'duration' in info && Number.isSafeInteger(info.duration) ? info.duration as number : Math.round(pcm.length / 32)
  reportUsage(options.onUsage, {id: requestId, provider: 'volcengine', service: 'asr', model: VOLCENGINE_FLASH_ASR_RESOURCE,
    status: 'complete', audioDurationMs: duration, providerRequestId: response.headers.get('x-tt-logid')?.slice(0, 256) ?? requestId})
  return text.trim()
}

/** Buffers the recording, recognises it on `finish`, then yields one final transcript. */
export function createVolcengineFlashAsrFactory(options: VolcengineFlashAsrOptions): AsrFactory {
  if (!options.apiKey.trim()) throw failure('missing_key')
  return {openClient: () => ({open: async signal => {
    signal?.throwIfAborted()
    const controller = new AbortController()
    let chunks: Uint8Array[] = [], size = 0, finished = false
    let settle!: (text: string) => void, reject!: (error: Error) => void
    const result = new Promise<string>((resolve, fail) => { settle = resolve; reject = fail })
    void result.catch(() => undefined)
    return {
      append: async (pcm, signal) => {
        signal?.throwIfAborted()
        if (finished || controller.signal.aborted) throw failure('session_finished')
        if (pcm.length % 2 || size + pcm.length > MAX_PCM_BYTES) throw failure('invalid_audio')
        chunks.push(pcm.slice()); size += pcm.length
      },
      finish: async signal => {
        if (finished || controller.signal.aborted) throw failure('session_finished')
        finished = true
        const pcm = Buffer.concat(chunks); chunks = []
        const owned = AbortSignal.any([controller.signal, AbortSignal.timeout(options.timeoutMs ?? 30_000), ...(signal ? [signal] : [])])
        try { settle(size ? await recognize(options, pcm, owned) : '') } catch (error) {
          const wrapped = owned.aborted ? failure('aborted') : error instanceof VolcengineFlashAsrError ? error : failure('invalid_response')
          reject(wrapped); throw wrapped
        }
      },
      events: async function* (signal) {
        const text = signal ? await abortable(result, signal) : await result
        yield {text, final: true}
      },
      close: async () => { chunks = []; controller.abort(); reject(failure('closed')) },
    }
  }})}
}
