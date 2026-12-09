import type {RealtimeProvider} from './protocol.js'

/** The sanitized connect code a provider without its credential fails with; the service reports it as voice_unavailable. */
export const REALTIME_CREDENTIAL_MISSING = 'realtime_credential_missing'

/**
 * Stands in for a realtime or text provider whose credential is not configured. Every connect fails with
 * `realtime_credential_missing`, so the service records `voice_unavailable code=realtime_credential_missing` and keeps
 * serving (a per-conversation graph, under 'stop', ends and its owner tells the user). Nothing is ever sent anywhere.
 */
export function credentialMissingProvider(options: {
  readonly textInput?: boolean
  readonly transcribeDraft?: (pcm: Uint8Array, signal: AbortSignal) => Promise<string>
} = {}): RealtimeProvider {
  const unavailable = (): Promise<never> => Promise.reject(new Error(REALTIME_CREDENTIAL_MISSING))
  return {
    connect: unavailable,
    sendAudio: unavailable,
    injectHostItem: unavailable,
    createResponse: unavailable,
    cancelResponse: unavailable,
    // Present so a Codex project graph can start; like every other call it is refused until a key is configured.
    injectWorkspaceContext: unavailable,
    ...(options.textInput === true ? {submitText: unavailable} : {}),
    ...(options.transcribeDraft === undefined ? {} : {transcribeDraft: options.transcribeDraft}),
    async *events(signal: AbortSignal) {
      if (signal.aborted) return
      await new Promise<void>(resolve => { signal.addEventListener('abort', () => resolve(), {once: true}) })
    },
    close: () => Promise.resolve(),
  }
}
