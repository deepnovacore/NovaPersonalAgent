import WebSocket from 'ws'
import {underBase, type HubSession} from './hub-client.js'

// 12-hub-spec §7: the hub's live channel, mirroring clients/flutter/lib/sync/live_channel.dart. One connection per
// device; it reconnects on its own and tells the caller about "log has a new entry" hints and device frames. Frames
// are opaque here: sealing and opening them belongs to whoever sends them (15-phase3-plan P3).

/** `timeout`: no ack came; the hub may still have forwarded the frame. */
export type LiveAck = 'sent' | 'offline' | 'busy' | 'timeout'
export interface LiveFrame {readonly from: string, readonly epoch: number, readonly id: string, readonly body: string}
export interface LiveHandlers {
  /** `log` reached `seq` on the hub; the caller usually starts a sync round of that log. */
  onLog(log: string, seq: number): void
  onFrame?(frame: LiveFrame): void
  /** Connected (`true`) or not (`false`). */
  onState?(connected: boolean): void
}

/** The hub pings every 25 s (12 §7); this long without one means the flow is dead. */
const SILENCE_MS = 60_000

/**
 * The desktop keeps one live connection, in the memory worker; the conversations and settings logs sync in the main
 * thread. The worker passes their hints on over this same-process channel, one per Space directory.
 */
export const logHintChannel = (directory: string): string => `nova.space.log-hint:${directory}`

/** How long to wait before the next attempt after `failures` failed ones: 1 s doubling to 60 s. */
export const liveBackoff = (failures: number): number => Math.min(60_000, 1000 * 2 ** Math.min(failures, 6))

export class LiveChannel {
  private socket: WebSocket | null = null
  private wanted = false
  private failures = 0
  private retry: ReturnType<typeof setTimeout> | null = null
  /** Bumped by stop(): an attempt that outlived it closes what it opened. */
  private generation = 0
  private readonly acks = new Map<string, (ack: LiveAck) => void>()
  connected = false
  /** The epoch the hub gave on `ready`: frames this device sends are sealed under it (12 §7.1). */
  epoch: number | null = null

  constructor(private readonly session: HubSession, private readonly handlers: LiveHandlers,
    private readonly open: (url: string, headers: Record<string, string>) => WebSocket = (url, headers) => new WebSocket(url, {headers, perMessageDeflate: false, handshakeTimeout: 15_000})) {}

  start(): void {
    if (this.wanted) return
    this.wanted = true
    void this.connect()
  }

  stop(): void {
    this.wanted = false
    this.generation++
    if (this.retry !== null) clearTimeout(this.retry)
    this.retry = null
    const socket = this.socket
    this.socket = null
    socket?.close(1000)
    this.disconnected()
  }

  /** Sends one frame to `to`; resolves with the hub's ack, `offline` when not connected or the socket drops, `timeout` when no ack came. */
  send(to: string, id: string, body: string): Promise<LiveAck> {
    const socket = this.socket
    if (!this.connected || socket === null || this.acks.has(id)) return Promise.resolve('offline')
    return new Promise(resolve => {
      // The hub acks at once; one that never comes must not keep the waiter for the socket's lifetime.
      const timer = setTimeout(() => {
        if (this.acks.get(id) !== done) return
        this.acks.delete(id)
        resolve('timeout')
      }, 30_000)
      timer.unref?.()
      const done = (ack: LiveAck): void => {
        clearTimeout(timer)
        resolve(ack)
      }
      this.acks.set(id, done)
      socket.send(JSON.stringify({type: 'send', to, id, body}))
    })
  }

  private async connect(): Promise<void> {
    this.retry = null
    if (!this.wanted || this.socket !== null) return
    const generation = this.generation
    let token: string
    try {
      token = await this.session.liveToken()
    } catch {
      if (generation === this.generation) this.later()
      return
    }
    if (!this.wanted || this.socket !== null || generation !== this.generation) return
    const url = underBase(this.session.client.base, 'v1/live')
    url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:'
    const socket = this.open(url.toString(), {authorization: `Bearer ${token}`, ...this.session.deviceHeaders})
    this.socket = socket
    // A silently dropped flow never closes on its own: hearing nothing from the hub for a while ends it.
    let silence: ReturnType<typeof setTimeout> | null = null
    const heard = (): void => {
      if (silence !== null) clearTimeout(silence)
      silence = setTimeout(() => socket.terminate(), SILENCE_MS)
      silence.unref?.()
    }
    socket.on('open', heard)
    socket.on('ping', heard)
    socket.on('message', (data, isBinary) => {
      heard()
      if (this.socket !== socket || isBinary) return
      let frame: unknown
      try {
        // ws hands over a Buffer unless binaryType is changed; the other RawData shapes are decoded the same way.
        frame = JSON.parse(Buffer.isBuffer(data) ? data.toString() : Array.isArray(data) ? Buffer.concat(data).toString() : Buffer.from(data).toString())
      } catch {
        return
      }
      if (frame !== null && typeof frame === 'object' && !Array.isArray(frame)) this.receive(frame as Record<string, unknown>)
    })
    socket.on('unexpected-response', (_request, response) => {
      // The upgrade was refused: a stale session logs in again on the next attempt.
      if (response.statusCode === 401) this.session.forget()
      socket.terminate()
    })
    socket.on('error', () => socket.terminate())
    socket.on('close', code => {
      if (silence !== null) clearTimeout(silence)
      if (this.socket !== socket) return
      this.socket = null
      this.disconnected()
      if (code === 4401) this.session.forget()
      this.later()
    })
  }

  private receive(frame: Record<string, unknown>): void {
    switch (frame.type) {
      case 'ready':
        if (!Number.isSafeInteger(frame.epoch)) return
        this.failures = 0
        this.epoch = frame.epoch as number
        this.connected = true
        this.handlers.onState?.(true)
        return
      case 'ack': {
        const resolve = typeof frame.id === 'string' ? this.acks.get(frame.id) : undefined
        if (resolve === undefined) return
        this.acks.delete(frame.id as string)
        resolve(frame.status === 'sent' || frame.status === 'busy' ? frame.status : 'offline')
        return
      }
      case 'log':
        if (typeof frame.log === 'string' && Number.isSafeInteger(frame.seq)) this.handlers.onLog(frame.log, frame.seq as number)
        return
      case 'frame':
        if (typeof frame.from === 'string' && typeof frame.id === 'string' && typeof frame.body === 'string' && Number.isSafeInteger(frame.epoch)) {
          this.handlers.onFrame?.({from: frame.from, epoch: frame.epoch as number, id: frame.id, body: frame.body})
        }
    }
  }

  private disconnected(): void {
    for (const resolve of this.acks.values()) resolve('offline')
    this.acks.clear()
    this.epoch = null
    if (!this.connected) return
    this.connected = false
    this.handlers.onState?.(false)
  }

  private later(): void {
    if (!this.wanted || this.retry !== null) return
    this.retry = setTimeout(() => void this.connect(), liveBackoff(this.failures++))
    this.retry.unref?.()
  }
}
