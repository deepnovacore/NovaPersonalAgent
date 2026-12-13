import {DatabaseSync} from 'node:sqlite';
import type {RelayPrincipal} from './protocol.js';

/** When each device of a Space last reached the hub, and what kind of device it says it is (12 §5, S7). Kept next
 * to the Space logs: after a restart an empty list would hand background work to whichever device syncs first. */
export type DeviceKind = 'desktop'|'phone';
export interface SeenDevice {readonly at:number;readonly kind:DeviceKind|null}

/** A stored time may lag by this much: background takeover waits half an hour or more. */
const WRITE_EVERY = 60_000;

export class SeenDevices {
  private readonly spaces = new Map<string,Map<string,SeenDevice>>();
  /** What the database holds, to write only when it is a minute behind or the kind changed. */
  private readonly stored = new Map<string,SeenDevice>();
  private readonly db:DatabaseSync|null;
  constructor(private readonly now:() => number = Date.now,path?:string) {
    if (path === undefined) {this.db = null;return;}
    this.db = new DatabaseSync(path);
    this.db.exec(`PRAGMA busy_timeout=5000;
      CREATE TABLE IF NOT EXISTS seen_devices(space TEXT NOT NULL,device TEXT NOT NULL,at INTEGER NOT NULL,kind TEXT,PRIMARY KEY(space,device));`);
    for (const row of this.db.prepare('SELECT space,device,at,kind FROM seen_devices').all()) {
      const kind:DeviceKind|null = row.kind === 'desktop' || row.kind === 'phone' ? row.kind : null;
      const seen = {at:Number(row.at),kind};
      this.devices(String(row.space)).set(String(row.device),seen);
      this.stored.set(`${String(row.space)}\0${String(row.device)}`,seen);
    }
  }

  private devices(space:string):Map<string,SeenDevice> {
    let devices = this.spaces.get(space);
    if (!devices) {devices = new Map();this.spaces.set(space,devices);}
    return devices;
  }

  touch(p:RelayPrincipal,kind:unknown):void {
    const devices = this.devices(p.space);
    const stated = kind === 'desktop' || kind === 'phone' ? kind : null;
    const seen = {at:this.now(),kind:stated ?? devices.get(p.device)?.kind ?? null};
    devices.set(p.device,seen);
    if (!this.db) return;
    const key = `${p.space}\0${p.device}`;
    const last = this.stored.get(key);
    if (last && last.kind === seen.kind && seen.at - last.at < WRITE_EVERY) return;
    try {
      this.db.prepare('INSERT INTO seen_devices VALUES(?,?,?,?) ON CONFLICT DO UPDATE SET at=excluded.at,kind=excluded.kind')
        .run(p.space,p.device,seen.at,seen.kind);
      this.stored.set(key,seen);
    } catch {/* Best effort: the next request writes it again. */}
  }

  /** After a chain change: devices no longer members are forgotten. */
  prune(space:string,isMember:(device:string) => boolean):void {
    const devices = this.spaces.get(space);
    for (const device of [...devices?.keys() ?? []]) {
      if (isMember(device)) continue;
      devices!.delete(device);this.stored.delete(`${space}\0${device}`);
      try {this.db?.prepare('DELETE FROM seen_devices WHERE space=? AND device=?').run(space,device);} catch {/* Gone from memory; a restart may list it again. */}
    }
  }

  /** The hub's clock, which devices compare `at` against. */
  time():number {return this.now();}

  list(p:RelayPrincipal):Record<string,SeenDevice> {
    return Object.fromEntries(this.spaces.get(p.space) ?? []);
  }

  close():void {this.db?.close();}
}
