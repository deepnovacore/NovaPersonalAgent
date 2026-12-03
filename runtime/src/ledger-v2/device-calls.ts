import {randomBytes} from 'node:crypto'
import type {LiveAck, LiveFrame} from './live-channel.js'
import {openRecord, sealRecord, type JsonRecord, type JsonValue} from './sync-crypto.js'

// 12-hub-spec §7.1: one question, one answer between online devices over the live channel, sealed end to end.
// Mirrors clients/flutter/lib/sync/device_calls.dart. The transport knows no methods: the served handler does.

/** The hub's single-frame body limit (12 §7). */
export const FRAME_LIMIT = 256 * 1024
const SKEW_MS = 5 * 60_000
const SEEN_MS = 10 * 60_000
const METHOD = /^[a-z0-9_.]{1,64}$/
const CODE = /^[a-z_]{1,64}$/
const CALL_ID = /^c[A-Za-z0-9_-]{22}$/
const DEVICE = /^[A-Za-z0-9_-]{1,256}$/

/** A call that did not produce a value: `offline`, `busy`, `timeout`, `too_large`, or the callee's own code. */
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
}

export type CallHandler = (from: string, method: string, params: JsonValue) => Promise<JsonValue>

interface Pending {to: string, resolve(value: JsonValue): void, reject(error: DeviceCallError): void, timer: ReturnType<typeof setTimeout>}

export const callAd = (space: string, from: string, to: string, epoch: number, id: string): string => `${space}|${from}|${to}|${epoch}|${id}`

const isObject = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value)

export class DeviceCalls {
  private readonly pending = new Map<string, Pending>()
  private readonly seen = new Map<string, number>()

  constructor(private readonly transport: CallTransport, private readonly keys: () => CallKeys | null,
    private readonly handler: CallHandler, private readonly now: () => number = Date.now) {}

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
    void this.transport.send(to, id, body).then(ack => {
      if (ack !== 'sent') this.settle(id, new DeviceCallError(ack))
    })
    return answer
  }

  /** The live channel's onFrame. */
  receive(frame: LiveFrame): void {
    const keys = this.keys()
    // Only while the hub session and the frame are both on the newest key: right after reconnecting to a newer epoch,
    // an older-epoch frame (possibly from a removed device) is not run.
    if (keys === null || frame.epoch !== keys.epoch || this.transport.epoch !== keys.epoch) return
    const text = openRecord(keys.key, callAd(keys.space, frame.from, keys.device, frame.epoch, frame.id), frame.body)
    if (text === null) return
    let message: unknown
    try {
      message = JSON.parse(text)
    } catch {
      return
    }
    if (!isObject(message) || message.v !== 1) return
    if (message.kind === 'call') this.serve(frame, message)
    else if (message.kind === 'result') this.answered(frame, message)
  }

  /** The channel dropped: every waiting call ends as `offline`. */
  disconnected(): void {
    for (const id of [...this.pending.keys()]) this.settle(id, new DeviceCallError('offline'))
  }

  private serve(frame: LiveFrame, message: Record<string, unknown>): void {
    const {method, at} = message
    if (!CALL_ID.test(frame.id) || typeof method !== 'string' || !METHOD.test(method) || !('params' in message)) return
    const now = this.now()
    if (typeof at !== 'number' || !Number.isFinite(at) || Math.abs(now - at) > SKEW_MS) return
    for (const [seen, until] of this.seen) if (until <= now) this.seen.delete(seen)
    const seenKey = `${frame.from}|${frame.id}`
    if (this.seen.has(seenKey)) return
    this.seen.set(seenKey, now + SEEN_MS)
    void (async () => {
      const id = `${frame.id}-r`
      const reply = (fields: JsonRecord) => this.seal(frame.from, id, {v: 1, kind: 'result', re: frame.id, ...fields})
      let body: ReturnType<typeof reply>
      try {
        body = reply({ok: true, value: (await this.handler(frame.from, method, message.params as JsonValue)) ?? null})
      } catch (error) {
        body = reply({ok: false, error: error instanceof DeviceCallError && CODE.test(error.code) ? error.code : 'failed'})
      }
      if (body === 'too_large') body = reply({ok: false, error: 'too_large'})
      if (body !== 'offline' && body !== 'too_large') void this.transport.send(frame.from, id, body)
    })()
  }

  private answered(frame: LiveFrame, message: Record<string, unknown>): void {
    const re = message.re
    if (typeof re !== 'string' || frame.id !== `${re}-r`) return
    const pending = this.pending.get(re)
    if (pending === undefined || pending.to !== frame.from) return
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

  private seal(to: string, id: string, message: JsonValue): string | 'offline' | 'too_large' {
    const keys = this.keys()
    // The hub routes by the session's epoch: one this device holds no newest key for cannot carry a call.
    if (keys === null || this.transport.epoch !== keys.epoch) return 'offline'
    const body = sealRecord(keys.key, callAd(keys.space, keys.device, to, keys.epoch, id), JSON.stringify(message))
    return body.length > FRAME_LIMIT ? 'too_large' : body
  }
}
