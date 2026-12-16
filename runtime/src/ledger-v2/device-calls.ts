import {randomBytes} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {writeFileAtomic} from './space-ledger.js'
import type {LiveAck, LiveFrame} from './live-channel.js'
import {openRecord, sealRecord, signDetached, verifyDetached, type JsonRecord, type JsonValue} from './sync-crypto.js'

// 12-hub-spec §7.1: one question, one answer between online devices over the live channel, sealed end to end.
// Mirrors clients/flutter/lib/sync/device_calls.dart. The transport knows no methods: the served handler does.

/** The hub's single-frame body limit (12 §7). */
export const FRAME_LIMIT = 256 * 1024
const SKEW_MS = 5 * 60_000
/** Past the last moment a call can still be accepted (one stamped SKEW ahead stays valid for 2×SKEW). */
const SEEN_MS = 2 * SKEW_MS + 1000
const METHOD = /^[a-z0-9_.]{1,64}$/
const CODE = /^[a-z_]{1,64}$/
const CALL_ID = /^c[A-Za-z0-9_-]{22}$/
const DEVICE = /^[A-Za-z0-9_-]{1,256}$/
/** Remembered call ids; past this many, new calls are refused (`busy`) rather than forgetting one early. */
const SEEN_LIMIT = 4096
/** Calls served at once; more are refused (`busy`). */
const SERVING_LIMIT = 8
const SIG_TYPE = 'nova-call'

/** A call that did not produce a value: `offline`, `busy`, `timeout`, `disconnected`, `too_large`, or the callee's own code. */
export class DeviceCallError extends Error {
  constructor(readonly code: string) {
    super(code)
  }
}

export interface CallTransport {
  readonly epoch: number | null
  send(to: string, id: string, body: string): Promise<LiveAck>
}

/** This device's newest content key: calls are sealed and opened only under it, so a removed device (which kept the
 *  older keys) can neither call nor be heard after the rekey that removed it. */
export interface CallKeys {
  readonly space: string
  readonly device: string
  readonly epoch: number
  readonly key: Uint8Array
  /** This device's Ed25519 seed: every frame is signed, so a member cannot speak as another. */
  readonly seed: Uint8Array
  /** A current member's signing key (`x`), or null: frames from anyone else are dropped. */
  signer(device: string): string | null
}

export type CallHandler = (from: string, method: string, params: JsonValue) => Promise<JsonValue>

interface Pending {to: string, resolve(value: JsonValue): void, reject(error: DeviceCallError): void, timer: ReturnType<typeof setTimeout>}

export const callAd = (space: string, from: string, to: string, epoch: number, id: string): string => `${space}|${from}|${to}|${epoch}|${id}`

const isObject = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value)

/**
 * 12 §7.1: whether the callee runs a call stamped `at` (the caller's clock), read at `now` (its own): outside the skew
 * it is dropped unanswered. A replay inside the skew is caught by the seen ids, which outlive a restart; comparing the
 * stamp with this device's start instead would mix two clocks.
 */
export function callAcceptance(now: number, at: number): 'run' | 'drop' {
  return Number.isFinite(at) && Math.abs(now - at) <= SKEW_MS ? 'run' : 'drop'
}

export class DeviceCalls {
  private readonly pending = new Map<string, Pending>()
  /** `from|id` → until when; insertion order is expiry order, so pruning stops at the first live one. */
  private readonly seen = new Map<string, number>()
  private serving = 0

  /**
   * `seenFile` keeps the seen ids across restarts (written before a call runs), so a frame the hub delivers again
   * after a restart is not run twice. Without it they live in memory only (tests).
   */
  constructor(private readonly transport: CallTransport, private readonly keys: () => CallKeys | null,
    private readonly handler: CallHandler, private readonly now: () => number = Date.now, private readonly seenFile?: string) {
    if (seenFile === undefined) return
    try {
      const saved = JSON.parse(readFileSync(seenFile, 'utf8')) as unknown
      if (Array.isArray(saved)) {
        for (const entry of saved.slice(-SEEN_LIMIT)) {
          if (Array.isArray(entry) && typeof entry[0] === 'string' && typeof entry[1] === 'number') this.seen.set(entry[0], entry[1])
        }
      }
    } catch {
      // None yet, or unreadable: nothing remembered.
    }
  }

  /** False when the seen ids could not be written: the call must not run. */
  private remember(): boolean {
    if (this.seenFile === undefined) return true
    try {
      writeFileAtomic(this.seenFile, JSON.stringify([...this.seen]))
      return true
    } catch {
      return false
    }
  }

  /** Calls `method` on device `to`; rejects with a DeviceCallError. Never retried: calls are not idempotent. */
  async call(to: string, method: string, params: JsonValue, timeoutMs = 30_000): Promise<JsonValue> {
    if (!METHOD.test(method)) throw new DeviceCallError('bad_method')
    // The hub closes the whole socket on a malformed destination; no such device can be online anyway.
    if (!DEVICE.test(to)) throw new DeviceCallError('offline')
    const id = `c${randomBytes(16).toString('base64url').slice(0, 22)}`
    const body = this.seal(to, id, {v: 1, kind: 'call', method, params, at: this.now()})
    if (body === 'offline' || body === 'too_large') throw new DeviceCallError(body)
    const answer = new Promise<JsonValue>((resolve, reject) => {
      const timer = setTimeout(() => this.settle(id, new DeviceCallError('timeout')), timeoutMs)
      timer.unref?.()
      this.pending.set(id, {to, resolve, reject, timer})
    })
    // The deadline covers the ack too: the answer may even arrive before it.
    let sent: Promise<LiveAck>
    try {
      sent = this.transport.send(to, id, body)
    } catch {
      sent = Promise.resolve('offline')
    }
    sent.then(ack => {
      if (ack !== 'sent') this.settle(id, new DeviceCallError(ack))
    }, () => this.settle(id, new DeviceCallError('offline')))
    return answer
  }

  /** The live channel's onFrame. */
  receive(frame: LiveFrame): void {
    const keys = this.keys()
    // Only while the hub session and the frame are both on the newest key: right after reconnecting to a newer epoch,
    // an older-epoch frame (possibly from a removed device) is not run.
    if (frame.epoch !== keys?.epoch || this.transport.epoch !== keys.epoch) return
    const signer = keys.signer(frame.from)
    if (signer === null) return
    const ad = callAd(keys.space, frame.from, keys.device, frame.epoch, frame.id)
    const text = openRecord(keys.key, ad, frame.body)
    if (text === null) return
    let message: unknown
    try {
      const signed = JSON.parse(text) as unknown
      if (!isObject(signed) || typeof signed.m !== 'string' || typeof signed.sig !== 'string') return
      if (!verifyDetached(signed.sig, `${ad}\n${signed.m}`, signer, SIG_TYPE)) return
      message = JSON.parse(signed.m)
    } catch {
      return
    }
    if (!isObject(message) || message.v !== 1) return
    if (message.kind === 'call') this.serve(frame, message)
    else if (message.kind === 'result') this.answered(frame, message)
  }

  /**
   * The channel dropped: every waiting call ends as `disconnected`. Unlike `offline` (the hub refused it, nothing was
   * delivered), the call may already have reached the callee and run.
   */
  disconnected(): void {
    for (const id of [...this.pending.keys()]) this.settle(id, new DeviceCallError('disconnected'))
  }

  private serve(frame: LiveFrame, message: Record<string, unknown>): void {
    const {method, at} = message
    if (!CALL_ID.test(frame.id) || typeof method !== 'string' || !METHOD.test(method) || !('params' in message)) return
    const now = this.now()
    if (typeof at !== 'number') return
    if (callAcceptance(now, at) === 'drop') return
    for (const [seen, until] of this.seen) {
      if (until > now) break
      this.seen.delete(seen)
    }
    const seenKey = `${frame.from}|${frame.id}`
    if (this.seen.has(seenKey)) return
    const id = `${frame.id}-r`
    const reply = (fields: JsonRecord) => this.seal(frame.from, id, {v: 1, kind: 'result', re: frame.id, ...fields})
    const send = (body: ReturnType<typeof reply>): void => {
      if (body === 'offline' || body === 'too_large') return
      try {
        this.transport.send(frame.from, id, body).catch(() => { /* The caller times out or sees offline. */ })
      } catch {
        // The socket went away; the caller times out or sees offline.
      }
    }
    // With no room to remember it, the call is dropped unanswered: a `busy` here could be followed by a replay that
    // runs it. The caller times out, which never promised it did not run.
    if (this.seen.size >= SEEN_LIMIT) return
    // Remembered before refusing, so a `busy` call can never run later.
    this.seen.set(seenKey, now + SEEN_MS)
    // Written before it runs: otherwise a restart forgets it and a redelivered frame runs it again.
    if (!this.remember()) return
    if (this.serving >= SERVING_LIMIT) {
      send(reply({ok: false, error: 'busy'}))
      return
    }
    this.serving++
    void (async () => {
      let body: ReturnType<typeof reply>
      try {
        body = reply({ok: true, value: (await this.handler(frame.from, method, message.params as JsonValue)) ?? null})
      } catch (error) {
        body = reply({ok: false, error: error instanceof DeviceCallError && CODE.test(error.code) ? error.code : 'failed'})
      } finally {
        this.serving--
      }
      if (body === 'too_large') body = reply({ok: false, error: 'too_large'})
      send(body)
    })()
  }

  private answered(frame: LiveFrame, message: Record<string, unknown>): void {
    const re = message.re
    if (typeof re !== 'string' || frame.id !== `${re}-r`) return
    const pending = this.pending.get(re)
    if (pending?.to !== frame.from) return
    if (message.ok === true && 'value' in message) this.settle(re, message.value as JsonValue)
    else if (message.ok === false && typeof message.error === 'string' && CODE.test(message.error)) this.settle(re, new DeviceCallError(message.error))
  }

  private settle(id: string, outcome: JsonValue | DeviceCallError): void {
    const pending = this.pending.get(id)
    if (pending === undefined) return
    this.pending.delete(id)
    clearTimeout(pending.timer)
    if (outcome instanceof DeviceCallError) pending.reject(outcome)
    else pending.resolve(outcome)
  }

  /** The sealed frame body, or 'offline' / 'too_large' when the message cannot go out. */
  private seal(to: string, id: string, message: JsonValue): string {
    const keys = this.keys()
    // The hub routes by the session's epoch: one this device holds no newest key for cannot carry a call.
    if (this.transport.epoch !== keys?.epoch) return 'offline'
    const ad = callAd(keys.space, keys.device, to, keys.epoch, id)
    const m = JSON.stringify(message)
    const body = sealRecord(keys.key, ad, JSON.stringify({m, sig: signDetached(`${ad}\n${m}`, keys.seed, SIG_TYPE)}))
    return body.length > FRAME_LIMIT ? 'too_large' : body
  }
}
