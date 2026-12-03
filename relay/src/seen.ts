import type {RelayPrincipal} from './protocol.js';

/** When each device of a Space last reached the hub, and what kind of device it says it is
 * (12 §5, S7). Kept in memory: after a restart devices reappear within a minute of syncing. */
export type DeviceKind = 'desktop'|'phone';
export interface SeenDevice {readonly at:number;readonly kind:DeviceKind|null}

export class SeenDevices {
  private readonly spaces = new Map<string,Map<string,SeenDevice>>();
  constructor(private readonly now:() => number = Date.now) {}

  touch(p:RelayPrincipal,kind:unknown):void {
    let devices = this.spaces.get(p.space);
    if (!devices) {devices = new Map();this.spaces.set(p.space,devices);}
    const stated = kind === 'desktop' || kind === 'phone' ? kind : null;
    devices.set(p.device,{at:this.now(),kind:stated ?? devices.get(p.device)?.kind ?? null});
  }

  /** The hub's clock, which devices compare `at` against. */
  time():number {return this.now();}

  list(p:RelayPrincipal):Record<string,SeenDevice> {
    return Object.fromEntries(this.spaces.get(p.space) ?? []);
  }
}
