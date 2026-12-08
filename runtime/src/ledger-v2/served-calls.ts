import {randomUUID} from 'node:crypto'
import {BroadcastChannel} from 'node:worker_threads'
import {DeviceCallError, type CallHandler} from './device-calls.js'
import type {JsonValue} from './sync-crypto.js'

// 12 §7.1 on the desktop: the memory worker owns the live channel and receives the calls, but what they ask about (a
// delegated task's progress) lives on the main thread. The worker hands each call it does not serve itself across this
// channel and answers with what comes back. One channel per Space directory, like the log hints (live-channel.ts).

export const servedCallChannel = (directory: string): string => `nova.space.served-call:${directory}`

/** How long the worker waits for the main thread before it answers `unavailable`. */
export const SERVED_CALL_TIMEOUT_MS = 5_000

type Message =
  | {t: 'call', id: string, from: string, method: string, params: JsonValue}
  | {t: 'reply', id: string, ok: true, value: JsonValue}
  | {t: 'reply', id: string, ok: false, error: string}

const CODE = /^[a-z_]{1,64}$/u

/** The worker's side: forwards calls to whichever main thread serves this directory. */
export class ServedCallForwarder {
  readonly #channel: BroadcastChannel
  readonly #waiting = new Map<string, {resolve: (value: JsonValue) => void, reject: (error: Error) => void, timer: ReturnType<typeof setTimeout>}>()

  constructor(directory: string, private readonly timeoutMs = SERVED_CALL_TIMEOUT_MS) {
    this.#channel = new BroadcastChannel(servedCallChannel(directory))
    this.#channel.onmessage = event => {
      const message = (event as {data: Message}).data
      if (message?.t !== 'reply') return
      const waiter = this.#waiting.get(message.id)
      if (waiter === undefined) return
      this.#waiting.delete(message.id)
      clearTimeout(waiter.timer)
      if (message.ok) waiter.resolve(message.value)
      else waiter.reject(new DeviceCallError(CODE.test(message.error) ? message.error : 'failed'))
    }
    this.#channel.unref()
  }

  forward(from: string, method: string, params: JsonValue): Promise<JsonValue> {
    const id = randomUUID()
    return new Promise((resolve, reject) => {
      // Nobody serving (the runtime is starting or gone) is the same as a busy device: the caller shows "连不上".
      const timer = setTimeout(() => { this.#waiting.delete(id); reject(new DeviceCallError('unavailable')) }, this.timeoutMs)
      timer.unref?.()
      this.#waiting.set(id, {resolve, reject, timer})
      this.#channel.postMessage({t: 'call', id, from, method, params} satisfies Message)
    })
  }

  close(): void {
    for (const [id, waiter] of this.#waiting) { clearTimeout(waiter.timer); waiter.reject(new DeviceCallError('unavailable')); this.#waiting.delete(id) }
    this.#channel.close()
  }
}

/** The main thread's side: answers the worker's forwarded calls with `handler`. Returns a stop function. */
export function serveForwardedCalls(directory: string, handler: CallHandler): () => void {
  const channel = new BroadcastChannel(servedCallChannel(directory))
  channel.onmessage = event => {
    const message = (event as {data: Message}).data
    if (message?.t !== 'call' || typeof message.id !== 'string') return
    void (async () => {
      let reply: Message
      try {
        reply = {t: 'reply', id: message.id, ok: true, value: (await handler(message.from, message.method, message.params)) ?? null}
      } catch (error) {
        reply = {t: 'reply', id: message.id, ok: false, error: error instanceof DeviceCallError ? error.code : 'failed'}
      }
      try { channel.postMessage(reply) } catch { /* closed meanwhile: the worker times out */ }
    })()
  }
  channel.unref()
  return () => channel.close()
}
