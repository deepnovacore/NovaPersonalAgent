import {createHash} from 'node:crypto'
import {GatewayError} from './model-gateway-error.js'
import type {UsageContext} from '../usage/context.js'

/**
 * Account-level provider failures: the balance is spent or the key was refused. Every further call on the same credential
 * would fail the same way, so background work stops calling until a probe succeeds. Rate limits, timeouts and server
 * errors are transient and stay with the caller's own retry.
 */
const ACCOUNT_FAILURES: Readonly<Record<string, ProviderUnavailableCode>> = {
  HTTPStatus402: 'insufficient_balance',
  HTTPStatus401: 'credential_rejected',
  HTTPStatus403: 'credential_rejected',
}
export type ProviderUnavailableCode = 'insufficient_balance' | 'credential_rejected'

/** Work the host starts for itself. Calls outside these (a conversation, a manual run, an untagged call) always go through. */
const BACKGROUND_FEATURES = new Set(['profile', 'timeline', 'context', 'digest', 'memory', 'compression', 'proactivity', 'news', 'understanding', 'scheduled', 'source_processing'])
export const isBackgroundCall = (context: UsageContext): boolean => context.trigger !== 'manual' && !!context.feature && BACKGROUND_FEATURES.has(context.feature)

/** Refusal of a background call while the provider is unavailable; carries the reason and when the next probe may go out. */
export class ProviderUnavailableError extends GatewayError {
  constructor(readonly code: ProviderUnavailableCode, readonly retryAt: number) {
    super('ProviderUnavailable')
  }
}
export const accountFailure = (error: unknown): ProviderUnavailableCode | undefined =>
  error instanceof ProviderUnavailableError ? error.code : error instanceof GatewayError ? ACCOUNT_FAILURES[error.classification] : undefined

/** First wait after the provider becomes unavailable, doubling on each failed probe up to the ceiling. */
export const CIRCUIT_BASE_MS = 60_000
export const CIRCUIT_MAX_MS = 30 * 60_000

/**
 * One credential's availability, shared by every gateway built on it. While open, background calls are refused without a
 * request; once the wait is over exactly one background call goes out as the probe. Any success closes it; a foreground call
 * is never refused, so a user's own request also serves as a probe after the balance is topped up.
 */
export class ProviderCircuit {
  #code: ProviderUnavailableCode | null = null
  /** Failed rounds: the opening failure and each failed probe. Calls already in flight when it opened do not count. */
  #rounds = 0
  #retryAt = 0
  /** The probe in flight, by token, so a stale call settling late never frees a newer round's slot. */
  #probe = 0
  #nextToken = 0
  constructor(readonly now: () => number = Date.now, readonly report: (line: string) => void = line => { try { process.stderr.write(line) } catch { /* diagnostics never fail a call */ } }) {}
  status(): {state: 'available'} | {state: 'unavailable'; code: ProviderUnavailableCode; retry_at: string} {
    return this.#code === null ? {state: 'available'} : {state: 'unavailable', code: this.#code, retry_at: new Date(this.#retryAt).toISOString()}
  }
  /** Admits a call or throws ProviderUnavailableError. A nonzero token marks the call that is this round's probe. */
  admit(background: boolean): {probe: number} {
    if (this.#code === null || !background) return {probe: 0}
    if (this.#probe !== 0 || this.now() < this.#retryAt) throw new ProviderUnavailableError(this.#code, this.#retryAt)
    this.#probe = ++this.#nextToken
    return {probe: this.#probe}
  }
  succeeded(probe = 0): void {
    if (this.#code !== null) this.report(`[model-diagnostic] provider_available previous_code=${this.#code}\n`)
    this.#code = null; this.#rounds = 0; this.#retryAt = 0
    if (probe === 0 || probe === this.#probe) this.#probe = 0
  }
  /**
   * An account failure opens the circuit. While it is open, only the probe's verdict moves it: failures of calls that were
   * already in flight, or of foreground calls, neither lengthen the wait nor push the next probe back.
   */
  failed(error: unknown, probe = 0): void {
    const code = accountFailure(error), current = probe !== 0 && probe === this.#probe
    if (current) this.#probe = 0
    if (this.#code === null ? !code : !current) return
    this.#code = code ?? this.#code
    this.#rounds++
    const wait = Math.min(CIRCUIT_MAX_MS, CIRCUIT_BASE_MS * 2 ** Math.min(this.#rounds - 1, 16))
    this.#retryAt = this.now() + wait
    this.report(`[model-diagnostic] provider_unavailable code=${this.#code} retry_in_ms=${wait}\n`)
  }
  /** Settles an admitted call that ended without a verdict (cancelled, or a reply with no completion). */
  released(probe: number): void { if (probe !== 0 && probe === this.#probe) this.#probe = 0 }
}

const circuits = new Map<string, ProviderCircuit>()
/** The circuit shared by every gateway that bills the same endpoint and key. */
export function providerCircuit(endpoint: string, apiKey: string): ProviderCircuit {
  const key = createHash('sha256').update(endpoint + '\0' + apiKey).digest('hex')
  let circuit = circuits.get(key)
  if (!circuit) { circuit = new ProviderCircuit(); circuits.set(key, circuit) }
  return circuit
}
/** Availability of every credential seen so far, for status and diagnostics. */
export function providerCircuitStatus() { return [...circuits.values()].map(circuit => circuit.status()) }
