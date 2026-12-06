import {createHash, timingSafeEqual} from 'node:crypto'
import type {WebSocket} from 'ws'

/** The headless host's Space actions (13 §6), for `novapersonal-server space`; the desktop app reaches them over IPC. */
export const SPACE_ADMIN_PATH = '/client/space-admin'
/** What a host started from a terminal needs to make a Space and let a phone join it; never join/recover/erase. */
const ACTIONS = new Set(['status', 'create', 'probe', 'recovery_saved', 'invite', 'requests', 'admit', 'remove', 'sync'])

const digest = (value: string): Buffer => createHash('sha256').update(value).digest()

export class SpaceAdmin {
  /** `handleSpace` over the composition's Space, set once it is built; until then `space_unavailable`. */
  answer: ((params: Record<string, unknown>) => Promise<unknown>) | undefined
  readonly #master: Buffer
  #sockets = 0

  constructor(master: string) { this.#master = digest(master) }

  /** One bounded request per socket, authenticated with the master token like `/client/pair-admin`. */
  handle(socket: WebSocket, path: string | undefined): boolean {
    if (path !== SPACE_ADMIN_PATH) return false
    if (this.#sockets >= 4) { socket.terminate(); return true }
    this.#sockets++
    // Creating a Space or admitting a device waits on the hub.
    const timeout = setTimeout(() => socket.terminate(), 60_000)
    socket.once('close', () => { clearTimeout(timeout); this.#sockets-- })
    socket.once('message', (data, binary) => {
      void (async () => {
        let result: unknown = {error: 'invalid_request'}
        try {
          const bytes = Array.isArray(data) ? Buffer.concat(data) : Buffer.from(data as ArrayBuffer)
          if (binary || bytes.byteLength > 8192) throw new Error('invalid frame')
          const frame = JSON.parse(bytes.toString('utf8')) as {type?: unknown, token?: unknown, params?: unknown}
          if (frame.type !== 'space.action' || typeof frame.token !== 'string'
            || !timingSafeEqual(digest(frame.token), this.#master)) throw new Error('authentication failed')
          const params = frame.params as {action?: unknown} | null
          if (params === null || typeof params !== 'object' || !ACTIONS.has(String(params.action))) result = {error: 'invalid_action'}
          else {
            const answer = (this.answer === undefined ? {error: 'space_unavailable'} : await this.answer(params as Record<string, unknown>)) as Record<string, unknown>
            // The terminal draws its own QR from the invitation text.
            const {qr: _qr, ...rest} = answer
            result = rest
          }
        } catch { /* Never echo a credential, input or upstream error. */ }
        socket.send(JSON.stringify(result), () => socket.close(1000))
      })()
    })
    return true
  }
}
