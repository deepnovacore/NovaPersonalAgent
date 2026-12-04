import {RelayError, type RelayPrincipal} from './protocol.js';

/**
 * Live channel (15-phase3-plan §1, 12-hub-spec §7): device-to-device frames between online members of one Space,
 * plus content-free "log has a new entry" hints. Memory only: nothing is stored, a frame for an offline device is
 * refused at once, and a reconnect replays nothing. Anything that must survive goes through the logs.
 */
export interface LiveOptions {
  /** Longest accepted `body` (base64 text). */
  maxFrameBytes?: number;
  /** A recipient whose socket already buffers more than this gets `busy` instead of the frame. */
  maxBufferedBytes?: number;
  /** Frames one connection may send per minute. */
  framesPerMinute?: number;
}

/** One connected device as the hub sees it; the server binds it to a WebSocket. */
export interface LivePeer {
  readonly principal: RelayPrincipal;
  /** Whether the transport is still open (not closing or closed). */
  open(): boolean;
  /** Bytes the transport still holds for this peer. */
  buffered(): number;
  /** False when the transport is no longer open and nothing was queued. */
  send(text: string): boolean;
  close(code: number, reason: string): void;
}

export type LiveAck = 'sent' | 'offline' | 'busy';
interface Attached {peer: LivePeer; windowStart: number; frames: number}

const FRAME_ID = /^[A-Za-z0-9_-]{1,128}$/;
const DEVICE_ID = /^[A-Za-z0-9_-]{1,256}$/;
const BASE64 = /^[A-Za-z0-9+/]*={0,2}$/;

export class LiveHub {
  readonly maxFrameBytes: number;
  private readonly maxBufferedBytes: number;
  private readonly framesPerMinute: number;
  private readonly spaces = new Map<string, Map<string, Attached>>();
  constructor(options: LiveOptions = {}, private readonly now: () => number = Date.now) {
    this.maxFrameBytes = options.maxFrameBytes ?? 256 * 1024;
    this.maxBufferedBytes = options.maxBufferedBytes ?? 1024 * 1024;
    this.framesPerMinute = options.framesPerMinute ?? 1200;
    for (const value of [this.maxFrameBytes, this.maxBufferedBytes, this.framesPerMinute]) {
      if (!Number.isSafeInteger(value) || value < 1) throw new RelayError('invalid_options');
    }
  }

  /** Registers a device; a newer connection of the same device replaces the older one. Returns the detach. */
  attach(peer: LivePeer): () => void {
    const {space, device} = peer.principal;
    let devices = this.spaces.get(space);
    if (!devices) {devices = new Map();this.spaces.set(space, devices);}
    const previous = devices.get(device);
    const entry: Attached = {peer, windowStart: this.now(), frames: 0};
    devices.set(device, entry);
    // The replaced peer is already out of the map, so nothing reaches it while its close handshake runs.
    if (previous) previous.peer.close(4000, 'replaced');
    peer.send(JSON.stringify({type: 'ready', device, epoch: peer.principal.epoch}));
    return () => this.drop(peer);
  }

  /** Removes `peer` if it is still the registered connection of its device. */
  private drop(peer: LivePeer): void {
    const {space, device} = peer.principal;
    const current = this.spaces.get(space);
    if (current?.get(device)?.peer !== peer) return;
    current.delete(device);
    if (!current.size) this.spaces.delete(space);
  }

  /** Counts one frame of any kind (data or ping) against the connection's budget; refuses a peer that stopped reading. */
  private spend(from: LivePeer): void {
    const entry = this.spaces.get(from.principal.space)?.get(from.principal.device);
    if (entry?.peer !== from) throw new RelayError('inactive');
    const now = this.now();
    if (now - entry.windowStart >= 60_000) {entry.windowStart = now;entry.frames = 0;}
    if (++entry.frames > this.framesPerMinute) throw new RelayError('rate_limited');
    if (from.buffered() > this.maxBufferedBytes) throw new RelayError('backpressure');
  }

  /** A control frame (ping) from `from`: budgeted like data. Throws when the caller must close. */
  control(from: LivePeer): void {this.spend(from);}

  /** Handles one text frame from `from`. Throws `RelayError` for a malformed or over-budget frame (the caller closes). */
  receive(from: LivePeer, text: string): void {
    this.spend(from);
    let frame: unknown;
    try {frame = JSON.parse(text);} catch {throw new RelayError('invalid_frame');}
    if (!frame || typeof frame !== 'object' || Array.isArray(frame)) throw new RelayError('invalid_frame');
    const {type, to, id, body, ...rest} = frame as Record<string, unknown>;
    if (type !== 'send' || Object.keys(rest).length || typeof to !== 'string' || !DEVICE_ID.test(to) ||
      typeof id !== 'string' || !FRAME_ID.test(id) || typeof body !== 'string') throw new RelayError('invalid_frame');
    if (body.length > this.maxFrameBytes) throw new RelayError('message_too_large');
    if (body.length % 4 !== 0 || !BASE64.test(body) || Buffer.from(body, 'base64').toString('base64') !== body) {
      throw new RelayError('invalid_frame');
    }
    from.send(JSON.stringify({type: 'ack', id, status: this.deliver(from.principal, to, id, body)}));
  }

  private deliver(from: RelayPrincipal, to: string, id: string, body: string): LiveAck {
    if (to === from.device) return 'offline';
    const target = this.spaces.get(from.space)?.get(to)?.peer;
    // A recipient on another epoch holds a stale session and cannot open the body anyway; it reconnects soon.
    if (!target || target.principal.epoch !== from.epoch || !target.open()) return 'offline';
    if (target.buffered() > this.maxBufferedBytes) return 'busy';
    return target.send(JSON.stringify({type: 'frame', from: from.device, epoch: from.epoch, id, body})) ? 'sent' : 'offline';
  }

  /** Tells every other online device of the Space that `log` reached `seq`. No content. */
  announce(from: RelayPrincipal, log: string, seq: number): void {
    const devices = this.spaces.get(from.space);
    if (!devices) return;
    const text = JSON.stringify({type: 'log', log, seq});
    for (const [device, {peer}] of devices) {
      if (device === from.device || peer.buffered() > this.maxBufferedBytes) continue;
      try {peer.send(text);} catch {/* The socket's own error path detaches it. */}
    }
  }

  /**
   * Closes every peer (of `space`, or of all Spaces) for which `valid` is false or throws: expired session, removed
   * device, new epoch. The peer leaves the map first, so it neither sends nor receives while its socket closes.
   */
  sweep(valid: (peer: LivePeer) => boolean, space?: string): void {
    const groups = space === undefined ? [...this.spaces.values()] : [this.spaces.get(space) ?? new Map<string, Attached>()];
    for (const devices of groups) {
      for (const {peer} of [...devices.values()]) {
        let ok = false;
        try {ok = valid(peer);} catch {ok = false;}
        if (!ok) {this.drop(peer);peer.close(4401, 'unauthorized');}
      }
    }
  }

  /** Online devices of a Space (tests and diagnostics). */
  online(space: string): string[] {return [...(this.spaces.get(space)?.keys() ?? [])];}
}
