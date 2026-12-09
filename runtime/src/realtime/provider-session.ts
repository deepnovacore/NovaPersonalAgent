import type {PromptLanguage} from './prompt-language.js'
import { jsonValueSchema } from '../core/events.js'
import { canonicalJson } from '../text/canonical-json.js'
import {
  MAX_REALTIME_PCM_BYTES,
  hostContextItemSchema,
  hostResponseIntentSchema,
  itemIdentitySchema,
  realtimeIdentifierSchema,
  realtimeProviderEventSchema,
  responseAdaptationContextSchema,
  RealtimeProtocolError,
  ProviderResponseRejectedError,
  sessionIdentitySchema,
  workspaceContextInjectionSchema,
  type HostContextItem,
  type HostResponseIntent,
  type ItemIdentity,
  type JsonObject,
  type RealtimeProvider,
  type RealtimeProviderEvent,
  type ResponseAdaptationContext,
  type SessionIdentity,
  type WorkspaceContextDeliveryRecord,
} from './protocol.js'


export type RealtimeProviderSessionState =
  | 'new'
  | 'connecting'
  | 'connected'
  | 'disconnected'
  | 'closed'

export interface InjectHostItemOptions {
  readonly confirmationTimeout?: number | null
  readonly asUserActivation?: boolean
  readonly signal?: AbortSignal
}

const jsonObjectSchema = jsonValueSchema.refine(
  value => value !== null && !Array.isArray(value) && typeof value === 'object',
  'tool schema must be a JSON object',
)

interface ConnectionOwner {
  readonly controller: AbortController
  readonly identity: SessionIdentity
}

export interface RealtimeProviderSessionOptions {
  /** A provider-specific asynchronous authorization refresh, or a legacy synchronous cache. */
  readonly responseAdaptation?: (signal?:AbortSignal) => ResponseAdaptationContext | undefined | Promise<ResponseAdaptationContext | undefined>
  /** New memory contexts are revalidated before input and withdrawn when unverifiable; legacy reply-style advice remains advisory. */
  readonly responseAdaptationRequired?:()=>boolean
  /** Advisory: worth a fresh read before text an automatic provider answers on its own. */
  readonly responseAdaptationDue?: () => boolean
  readonly onResponseAdaptationApplied?: (context: ResponseAdaptationContext, epoch: number) => void
  readonly onDiagnostic?: (diagnostic: {
    readonly kind: 'response_adaptation'
    readonly reason: 'read_failed' | 'invalid' | 'replace_failed'
    readonly epoch: number
    readonly revision: number | null
  }) => void
}

class InternalProtocolError extends RealtimeProtocolError {}
const WITHDRAWN_SIGNATURE = JSON.stringify({content: null})

export class RealtimeProviderSession {
  async setLanguage(language?: PromptLanguage): Promise<void> { await this.#provider.setLanguage?.(language) }

  readonly #provider: RealtimeProvider
  #state: RealtimeProviderSessionState = 'new'
  #identity: SessionIdentity | null = null
  #lastEpoch = 0
  #connectionAbort: AbortController | null = null
  /** Ends drafts transcribed with no connection when the session closes. */
  readonly #standaloneDrafts = new AbortController()
  #reading: AbortController | null = null
  #closing: Promise<void> | null = null
  readonly #responseAdaptation: RealtimeProviderSessionOptions['responseAdaptation']
  readonly #responseAdaptationRequired:RealtimeProviderSessionOptions['responseAdaptationRequired']
  readonly #responseAdaptationDue: RealtimeProviderSessionOptions['responseAdaptationDue']
  readonly #onResponseAdaptationApplied: RealtimeProviderSessionOptions['onResponseAdaptationApplied']
  readonly #onDiagnostic: RealtimeProviderSessionOptions['onDiagnostic']
  #responseAdaptationTail: Promise<void> = Promise.resolve()
  #audioAdaptationRefresh: Promise<void> | undefined
  #audioFenceVerified: {readonly epoch: number; readonly at: number} | undefined
  #audioFenceRead: Promise<void> | undefined
  #responseAdaptationReadFailureDiagnosedEpoch: number | null = null
  #responseAdaptationAttempt: {
    readonly epoch: number
    readonly revision: number
    readonly signature: string
    readonly confirmed: boolean
  } | null = null
  readonly #connectedObservers = new Set<(
    identity: SessionIdentity,
  ) => void | Promise<void>>()

  constructor(provider: RealtimeProvider, options: RealtimeProviderSessionOptions = {}) {
    this.#provider = provider
    this.#responseAdaptation = options.responseAdaptation
    this.#responseAdaptationRequired=options.responseAdaptationRequired
    this.#responseAdaptationDue = options.responseAdaptationDue
    this.#onResponseAdaptationApplied = options.onResponseAdaptationApplied
    this.#onDiagnostic = options.onDiagnostic
  }

  get capabilities() { return this.#provider.capabilities }

  get userResponseMode(): 'automatic' | 'requested' {
    return this.#provider.userResponseMode ?? 'automatic'
  }

  get state(): RealtimeProviderSessionState {
    return this.#state
  }

  get identity(): SessionIdentity | null {
    return this.#identity === null ? null : structuredClone(this.#identity)
  }

  observeConnected(observer: (identity: SessionIdentity) => void | Promise<void>): () => void {
    this.#connectedObservers.add(observer)
    return () => { this.#connectedObservers.delete(observer) }
  }

  connect(options: {
    readonly tools: readonly Record<string, unknown>[]
  }, signal?: AbortSignal): Promise<SessionIdentity>
  connect(tools?: readonly JsonObject[], signal?: AbortSignal): Promise<SessionIdentity>
  async connect(
    input: readonly JsonObject[] | {
      readonly tools: readonly Record<string, unknown>[]
    } = [],
    signal?: AbortSignal,
  ): Promise<SessionIdentity> {
    if (this.#state === 'closed') throw new Error('realtime provider session is closed')
    if (this.#state !== 'new' && this.#state !== 'disconnected') {
      throw new Error(`realtime provider session cannot connect from ${this.#state}`)
    }
    const tools: readonly unknown[] = Array.isArray(input)
      ? input
      : (input as {readonly tools: readonly Record<string, unknown>[]}).tools
    const parsedTools = tools.map(tool => jsonObjectSchema.parse(tool) as JsonObject)
    const connectionAbort = new AbortController()
    this.#connectionAbort = connectionAbort
    this.#state = 'connecting'
    try {
      const identity = sessionIdentitySchema.parse(await this.#provider.connect({
        tools: this.capabilities?.model.functionCalling === false ? [] : structuredClone(parsedTools),
        signal: combinedSignal(connectionAbort.signal, signal),
      }))
      if (identity.epoch <= this.#lastEpoch) {
        throw new InternalProtocolError('provider session epoch must increase')
      }
      if (this.#isClosed() || this.#connectionAbort !== connectionAbort) {
        throw new InternalProtocolError('provider connection completed after cancellation')
      }
      this.#lastEpoch = identity.epoch
      this.#identity = Object.freeze({...identity})
      this.#responseAdaptationTail = Promise.resolve()
      this.#audioAdaptationRefresh = undefined
      this.#audioFenceVerified = undefined
      this.#audioFenceRead = undefined
      this.#responseAdaptationReadFailureDiagnosedEpoch = null
      this.#responseAdaptationAttempt = null
      this.#state = 'connected'
      const owner = this.#requiredConnectionOwner()
      await this.#refreshResponseAdaptation(owner, signal)
      this.#assertCurrentConnection(owner)
      for (const observer of [...this.#connectedObservers]) {
        await observer(structuredClone(identity))
      }
      return structuredClone(identity)
    } catch (error) {
      connectionAbort.abort()
      if (this.#connectionAbort === connectionAbort) this.#connectionAbort = null
      if (!this.#isClosed()) {
        try {
          await this.#provider.close()
        } catch {
          // The original bounded connect failure remains the useful verdict.
        }
        if (!this.#isClosed()) this.#state = 'disconnected'
      }
      this.#identity = null
      // A sanitized connect code (see RealtimeConnectError) is what the user can act on; keep it.
      if (error instanceof Error && /^realtime_[a-z_]{1,64}$/u.test(error.message)) throw new RealtimeProtocolError(error.message)
      throw protocolFailure('provider connect failed', error)
    }
  }

  async reconnect(
    tools: readonly Record<string, unknown>[] = [],
    signal?: AbortSignal,
  ): Promise<SessionIdentity> {
    if (this.#state === 'closed') throw new Error('realtime provider session is closed')
    if (this.#state === 'connecting') throw new Error('realtime provider session is connecting')
    this.#connectionAbort?.abort()
    this.#connectionAbort = null
    this.#identity = null
    this.#state = 'connecting'
    try {
      await this.#provider.close()
    } catch (error) {
      if (!this.#isClosed()) this.#state = 'disconnected'
      throw protocolFailure('provider reconnect close failed', error)
    }
    if (this.#isClosed()) throw new Error('realtime provider session is closed')
    this.#state = 'disconnected'
    return this.connect({tools}, signal)
  }

  async submitText(text: string, signal?: AbortSignal): Promise<void> {
    if (this.capabilities?.model.textInput === false) throw new RealtimeProtocolError('text input unavailable')
    if (typeof text !== 'string' || !text.trim() || text.length > 4000 || !this.#provider.submitText) throw new RealtimeProtocolError('text input unavailable')
    const owner = this.#requiredConnectionOwner()
    const due = this.userResponseMode === 'automatic' && this.#responseAdaptationDue?.() === true
    // One attempt per text: a change that was never confirmed is sent again with the next one.
    if (due || this.#responseAdaptationRequired?.() === true) await this.#refreshResponseAdaptation(owner, signal, true, due)
    this.#assertCurrentConnection(owner)
    signal?.throwIfAborted()
    await this.#provider.submitText(text, combinedSignal(owner.controller.signal, signal))
    this.#assertCurrentConnection(owner)
  }

  async transcribeDraft(pcm: Uint8Array, signal?: AbortSignal): Promise<string> {
    if (!this.#provider.transcribeDraft) throw new RealtimeProtocolError('dictation unavailable')
    if (this.#isClosed()) throw new Error('realtime provider session is closed')
    // A draft needs no conversation: with no connection (e.g. the text key is missing) the provider transcribes it alone,
    // or rejects if its dictation does depend on a connected session.
    if (this.#state !== 'connected') {
      const text = await this.#provider.transcribeDraft(pcm, signal ? combinedSignal(this.#standaloneDrafts.signal, signal) : this.#standaloneDrafts.signal)
      if (this.#isClosed()) throw new Error('realtime provider session is closed')
      return text
    }
    const owner = this.#requiredConnectionOwner()
    const text = await this.#provider.transcribeDraft(pcm, combinedSignal(owner.controller.signal, signal))
    this.#assertCurrentConnection(owner)
    return text
  }

  async sendAudio(pcm: Uint8Array, signal?: AbortSignal): Promise<void> {
    if (!(pcm instanceof Uint8Array) || pcm.byteLength === 0 || pcm.byteLength % 2 !== 0) {
      throw new RealtimeProtocolError('input PCM must be non-empty aligned PCM16 bytes')
    }
    if (pcm.byteLength > MAX_REALTIME_PCM_BYTES) {
      throw new RealtimeProtocolError('input PCM frame is too large')
    }
    if (this.capabilities?.model.audioInput === false) throw new RealtimeProtocolError('audio input unavailable')
    const owned = pcm.slice()
    const owner = this.#requiredConnectionOwner()
    try {
      // Requested-response providers only transcribe PCM here. Their model sees memory at
      // createResponse/ensureResponse, which revalidate authorization before generating.
      // Automatic providers can generate directly from PCM and still need the input fence.
      if (this.userResponseMode === 'automatic') await this.#audioAdaptationFence(owner, signal)
      this.#assertCurrentConnection(owner)
      signal?.throwIfAborted()
      await this.#provider.sendAudio(
        owned,
        combinedSignal(owner.controller.signal, signal),
      )
      this.#assertCurrentConnection(owner)
    } catch (error) {
      throw protocolFailure('provider audio send failed', error)
    }
  }

  /**
   * The memory context is read once per provider session and reused for every later audio frame.
   * Frames wait only until that first read has succeeded (a read that cannot be verified still fails closed for a required fence);
   * after that a frame never waits for memory, so the serial audio path cannot be stalled by a slow read.
   */
  async #audioAdaptationFence(owner: ConnectionOwner, signal?: AbortSignal): Promise<void> {
    const epoch = owner.identity.epoch
    if (this.#audioFenceVerified?.epoch === epoch) return
    if (this.#audioAdaptationRefresh === undefined) {
      const read = this.#refreshResponseAdaptation(owner, signal).then(() => { this.#audioFenceVerified = {epoch, at: Date.now()} })
      const tracked = read.catch(() => undefined).finally(() => { if (this.#audioAdaptationRefresh === tracked) this.#audioAdaptationRefresh = undefined })
      this.#audioAdaptationRefresh = tracked
      this.#audioFenceRead = read
    }
    if (this.#responseAdaptationRequired?.() === true) await this.#audioFenceRead
  }

  async injectHostItem(
    input: HostContextItem,
    options: InjectHostItemOptions = {},
  ): Promise<ItemIdentity> {
    if (this.capabilities?.protocol.conversationItems === false) throw new RealtimeProtocolError('conversation items unavailable')
    const item = hostContextItemSchema.parse(input)
    if (item.kind === 'workspace_context') {
      throw new RealtimeProtocolError(
        'workspace context delivery is unavailable until provider capability is proven',
      )
    }
    const confirmationTimeout = options.confirmationTimeout ?? null
    if (
      confirmationTimeout !== null
      && (!Number.isFinite(confirmationTimeout) || confirmationTimeout < 0)
    ) throw new RangeError('confirmation timeout must be a non-negative finite number')
    const owner = this.#requiredConnectionOwner()
    let result: ItemIdentity
    try {
      result = itemIdentitySchema.parse(await this.#provider.injectHostItem(
        structuredClone(item),
        {
          confirmationTimeout,
          asUserActivation: options.asUserActivation ?? false,
          signal: combinedSignal(owner.controller.signal, options.signal),
        },
      ))
      this.#assertCurrentConnection(owner)
    } catch (error) {
      throw protocolFailure('host item injection failed', error)
    }
    if (
      result.session_epoch !== owner.identity.epoch
      || result.host_item_id !== item.host_item_id
    ) throw new RealtimeProtocolError('host item confirmation identity mismatch')
    return structuredClone(result)
  }

  async retireHostItem(input: string, signal?: AbortSignal): Promise<boolean> {
    const providerItemId = realtimeIdentifierSchema.parse(input)
    const owner = this.#requiredConnectionOwner()
    if (this.#provider.retireHostItem === undefined) return false
    try {
      await this.#provider.retireHostItem(
        providerItemId,
        combinedSignal(owner.controller.signal, signal),
      )
      this.#assertCurrentConnection(owner)
      return true
    } catch (error) {
      throw protocolFailure('host item retirement failed', error)
    }
  }

  async injectWorkspaceContext(
    input: HostContextItem,
    options: Omit<InjectHostItemOptions, 'asUserActivation'> = {},
  ): Promise<WorkspaceContextDeliveryRecord> {
    const item = hostContextItemSchema.parse(input)
    if (item.kind !== 'workspace_context') {
      throw new RealtimeProtocolError('workspace context requires the dedicated item kind')
    }
    if (this.#provider.injectWorkspaceContext === undefined) {
      throw new RealtimeProtocolError(
        'workspace context delivery is unavailable until provider capability is proven',
      )
    }
    const confirmationTimeout = options.confirmationTimeout ?? null
    if (
      confirmationTimeout !== null
      && (!Number.isFinite(confirmationTimeout) || confirmationTimeout < 0)
    ) throw new RangeError('confirmation timeout must be a non-negative finite number')
    const owner = this.#requiredConnectionOwner()
    try {
      const record = workspaceContextInjectionSchema.parse(await this.#provider.injectWorkspaceContext(
        structuredClone(item),
        {
          confirmationTimeout,
          signal: combinedSignal(owner.controller.signal, options.signal),
        },
      ))
      this.#assertCurrentConnection(owner)
      if (record.delivery.session_epoch !== owner.identity.epoch) {
        throw new InternalProtocolError('workspace context delivery identity mismatch')
      }
      if (canonicalJson(record.item) !== canonicalJson(item)) {
        throw new InternalProtocolError('workspace context delivery item mismatch')
      }
      return freezeWorkspaceContextDelivery(record)
    } catch (error) {
      throw protocolFailure('workspace context injection failed', error)
    }
  }

  async createResponse(intent: HostResponseIntent, signal?: AbortSignal): Promise<void> {
    if (this.capabilities?.protocol.clientResponses === false) throw new RealtimeProtocolError('client responses unavailable')
    const parsed = hostResponseIntentSchema.parse(intent)
    const owner = this.#requiredConnectionOwner()
    try {
      await this.#refreshResponseAdaptation(owner, signal, parsed.kind !== 'host_fact')
      this.#assertCurrentConnection(owner)
      await this.#provider.createResponse(
        structuredClone(parsed),
        combinedSignal(owner.controller.signal, signal),
      )
      this.#assertCurrentConnection(owner)
    } catch (error) {
      throw protocolFailure('provider response creation failed', error)
    }
  }

  async ensureResponse(userItemId?: string, signal?: AbortSignal, requestId?: string): Promise<boolean> {
    if (this.capabilities?.protocol.clientResponses === false || this.#provider.ensureResponse === undefined) {
      throw new RealtimeProtocolError('provider response ensuring is unavailable')
    }
    const owner = this.#requiredConnectionOwner()
    try {
      await this.#refreshResponseAdaptation(owner, signal)
      this.#assertCurrentConnection(owner)
      if (userItemId !== undefined) realtimeIdentifierSchema.parse(userItemId)
      if (requestId !== undefined) realtimeIdentifierSchema.parse(requestId)
      const accepted = await this.#provider.ensureResponse(
        combinedSignal(owner.controller.signal, signal), userItemId, requestId,
      )
      this.#assertCurrentConnection(owner)
      return accepted !== false
    } catch (error) {
      throw protocolFailure('provider response ensuring failed', error)
    }
  }

  async reportPlayback(input: {readonly session_epoch:number; readonly response_id:string; readonly played_ms:number | null; readonly disposition:string}):Promise<void> {
    if (!this.#provider.reportPlayback || this.#state !== 'connected' || this.#identity?.epoch !== input.session_epoch) return
    const owner = this.#requiredConnectionOwner()
    try {
      await this.#provider.reportPlayback(input, owner.controller.signal)
      this.#assertCurrentConnection(owner)
    } catch {
      // Playback truncation is best effort: a failed report must not end a healthy session.
    }
  }

  async cancelResponse(responseId: string, signal?: AbortSignal): Promise<void> {
    if (this.capabilities?.protocol.cancelResponse === false) throw new RealtimeProtocolError('response cancellation unavailable')
    const parsed = realtimeIdentifierSchema.parse(responseId)
    const owner = this.#requiredConnectionOwner()
    try {
      await this.#provider.cancelResponse(
        parsed,
        combinedSignal(owner.controller.signal, signal),
      )
      this.#assertCurrentConnection(owner)
    } catch (error) {
      throw protocolFailure('provider response cancellation failed', error)
    }
  }

  async *events(signal?: AbortSignal): AsyncGenerator<RealtimeProviderEvent> {
    const owner = this.#requiredConnectionOwner()
    if (this.#reading === owner.controller) {
      throw new Error('realtime provider events already have a consumer')
    }
    this.#reading = owner.controller
    const streamSignal = combinedSignal(owner.controller.signal, signal)
    try {
      for await (const raw of this.#provider.events(streamSignal)) {
        if (streamSignal.aborted || !this.#isCurrentConnection(owner)) return
        let event: RealtimeProviderEvent
        try {
          event = realtimeProviderEventSchema.parse(raw)
        } catch {
          throw new InternalProtocolError('provider emitted an invalid realtime event')
        }
        if (event.session_epoch !== owner.identity.epoch) continue
        if (this.capabilities?.model.functionCalling === false && (event.kind === 'tool_call_ready' || event.kind === 'response_yielded')) throw new InternalProtocolError('tool event from a conversation-only provider')
        yield cloneProviderEvent(event)
      }
    } catch (error) {
      if (!streamSignal.aborted) throw protocolFailure('provider event stream failed', error)
    } finally {
      if (this.#reading === owner.controller) this.#reading = null
    }
  }

  close(): Promise<void> {
    if (this.#closing !== null) return this.#closing
    this.#state = 'closed'
    this.#identity = null
    this.#standaloneDrafts.abort()
    this.#connectionAbort?.abort()
    this.#connectionAbort = null
    this.#closing = this.#provider.close().catch(error => {
      throw protocolFailure('provider close failed', error)
    })
    return this.#closing
  }

  #requiredIdentity(): SessionIdentity {
    if (this.#state !== 'connected' || this.#identity === null) {
      throw new Error('realtime provider session is not connected')
    }
    return this.#identity
  }

  #requiredConnectionOwner(): ConnectionOwner {
    const identity = this.#requiredIdentity()
    if (this.#connectionAbort === null) {
      throw new Error('realtime provider session has no connection owner')
    }
    return {controller: this.#connectionAbort, identity}
  }

  #isCurrentConnection(owner: ConnectionOwner): boolean {
    return this.#state === 'connected'
      && this.#connectionAbort === owner.controller
      && this.#identity === owner.identity
  }

  #assertCurrentConnection(owner: ConnectionOwner): void {
    if (!this.#isCurrentConnection(owner)) {
      throw new InternalProtocolError('provider operation completed for a stale session')
    }
  }

  #isClosed(): boolean {
    return this.#state === 'closed'
  }

  async #refreshResponseAdaptation(owner: ConnectionOwner, signal?: AbortSignal, includeUserSources = true, retryUnconfirmed = false): Promise<void> {
    if (this.#provider.replaceResponseAdaptation === undefined || this.#responseAdaptation === undefined) {
      if (this.#responseAdaptationRequired?.() === true && this.#isCurrentConnection(owner)) {
        await this.close()
        throw new InternalProtocolError('memory authorization refresh unavailable; session closed')
      }
      return
    }
    const operation = this.#responseAdaptationTail.then(async () => {
      if (!this.#isCurrentConnection(owner)) return
      const required=this.#responseAdaptationRequired?.()===true
      const failClosed=async()=>{if(required&&this.#isCurrentConnection(owner)){await this.close();throw new InternalProtocolError('memory authorization refresh failed; session closed')}}
      // A read that cannot be verified must not leave memory with the model, but the conversation may
      // continue without it. A fresh connection holds none; anything else on this connection, including
      // an attempt whose delivery was never confirmed, is replaced with an empty context at the same
      // revision. Only a confirmed withdrawal is skipped; one that cannot be confirmed closes the session.
      const withdrawUnverified=async()=>{
        if(!required||!this.#isCurrentConnection(owner))return
        const previous=this.#responseAdaptationAttempt
        if(previous?.epoch!==owner.identity.epoch||(previous.confirmed&&previous.signature===WITHDRAWN_SIGNATURE))return
        try{
          await this.#provider.replaceResponseAdaptation!({revision:previous.revision,content:null},combinedSignal(owner.controller.signal,signal))
          this.#assertCurrentConnection(owner)
          this.#responseAdaptationAttempt={epoch:owner.identity.epoch,revision:previous.revision,signature:WITHDRAWN_SIGNATURE,confirmed:true}
        }catch{
          if(!this.#isCurrentConnection(owner))return
          await this.close();throw new InternalProtocolError('memory authorization withdrawal failed; session closed')
        }
      }
      let raw: unknown
      const readSignal=AbortSignal.any([owner.controller.signal,...(signal?[signal]:[]),AbortSignal.timeout(10000)])
      let aborted:(()=>void)|undefined
      try {
        readSignal.throwIfAborted()
        raw=await Promise.race([Promise.resolve(this.#responseAdaptation?.(readSignal)),new Promise<never>((_,reject)=>{aborted=()=>reject(readSignal.reason instanceof Error ? readSignal.reason : new Error('memory read aborted'));readSignal.addEventListener('abort',aborted,{once:true});if(readSignal.aborted)aborted()})])
        readSignal.throwIfAborted()
      } catch {
        if(!this.#isCurrentConnection(owner))return
        signal?.throwIfAborted()
        if (this.#responseAdaptationReadFailureDiagnosedEpoch !== owner.identity.epoch) {
          this.#responseAdaptationReadFailureDiagnosedEpoch = owner.identity.epoch
          this.#reportAdaptationDiagnostic('read_failed', owner.identity.epoch, null)
        }
        await withdrawUnverified()
        return
      }finally{
        if(aborted)readSignal.removeEventListener('abort',aborted)
      }
      if(!this.#isCurrentConnection(owner))return
      signal?.throwIfAborted()
      if (raw === undefined) {await withdrawUnverified();return}
      const parsed = responseAdaptationContextSchema.safeParse(raw)
      if (!parsed.success) {
        this.#reportAdaptationDiagnostic('invalid', owner.identity.epoch, null)
        await withdrawUnverified()
        return
      }
      const context = includeUserSources && this.#provider.responseAdaptationMode !== 'session_setup' ? parsed.data : {revision: parsed.data.revision, content: parsed.data.content,
        ...(parsed.data.identity === undefined ? {} : {identity: parsed.data.identity}),
        ...(parsed.data.delivery_version === undefined ? {} : {delivery_version: parsed.data.delivery_version})}
      const signature = JSON.stringify({content: context.content, identity: context.identity, user_sources: context.user_sources})
      const previous = this.#responseAdaptationAttempt
      if (previous !== null && previous.epoch === owner.identity.epoch
        && previous.confirmed && previous.signature === signature
        && context.revision >= previous.revision) {
        this.#responseAdaptationAttempt = {
          epoch: owner.identity.epoch, revision: context.revision, signature, confirmed: true,
        }
        this.#onResponseAdaptationApplied?.(context, owner.identity.epoch)
        return
      }
      // Advisory guidance does not retry a failed attempt on every frame. Required memory never takes an
      // unconfirmed attempt (one cancelled mid-delivery) as delivered: it is sent again, and a failure
      // then closes the session, before any input can reach the provider.
      if (!required && !retryUnconfirmed && previous !== null && previous.epoch === owner.identity.epoch
        && previous.revision === context.revision && previous.signature === signature) return
      this.#responseAdaptationAttempt = {
        epoch: owner.identity.epoch, revision: context.revision, signature, confirmed: false,
      }
      try {
        await this.#provider.replaceResponseAdaptation!(
          structuredClone(context),
          combinedSignal(owner.controller.signal, signal),
        )
        this.#assertCurrentConnection(owner)
        this.#responseAdaptationAttempt = {
          epoch: owner.identity.epoch, revision: context.revision, signature, confirmed: true,
        }
        this.#onResponseAdaptationApplied?.(context, owner.identity.epoch)
      } catch {
        // Guidance cannot grant execution authority. The owner is checked again before sending.
        this.#reportAdaptationDiagnostic('replace_failed', owner.identity.epoch, context.revision)
        if(!this.#isCurrentConnection(owner))return
        signal?.throwIfAborted()
        await failClosed()
      }
    })
    this.#responseAdaptationTail = operation.then(() => undefined, () => undefined)
    await operation
  }

  #reportAdaptationDiagnostic(
    reason: 'read_failed' | 'invalid' | 'replace_failed',
    epoch: number,
    revision: number | null,
  ): void {
    try { this.#onDiagnostic?.({kind: 'response_adaptation', reason, epoch, revision}) }
    catch { /* diagnostics are never allowed to affect provider delivery */ }
  }
}


function freezeWorkspaceContextDelivery(
  record: WorkspaceContextDeliveryRecord,
): WorkspaceContextDeliveryRecord {
  const owned = structuredClone(record)
  Object.freeze(owned.item)
  Object.freeze(owned.delivery)
  return Object.freeze(owned)
}

function cloneProviderEvent(event: RealtimeProviderEvent): RealtimeProviderEvent {
  if (event.kind !== 'response_audio_delta') return structuredClone(event)
  return {...event, pcm: event.pcm.slice()}
}

function combinedSignal(primary: AbortSignal, secondary?: AbortSignal): AbortSignal {
  return secondary === undefined ? primary : AbortSignal.any([primary, secondary])
}

function protocolFailure(message: string, error: unknown): Error {
  if (error instanceof InternalProtocolError || error instanceof ProviderResponseRejectedError) return error
  return new RealtimeProtocolError(message)
}
