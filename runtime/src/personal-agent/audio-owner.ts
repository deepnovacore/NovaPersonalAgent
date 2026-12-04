/**
 * One Host-wide audio owner shared by the desktop renderer and the LAN phone. Every claim gets a
 * monotonically increasing lease; release requires the lease, so a stale stop can never release a newer one.
 */
export type AudioOwnerKind='desktop'|'lan_phone';
export interface AudioOwnerLease {readonly owner:AudioOwnerKind;readonly lease:number}

export class AudioOwnerArbiter {
 #current:AudioOwnerLease|null=null;
 #next=0;
 readonly #listeners=new Set<()=>void>();
 get current():AudioOwnerLease|null{return this.#current}
 owns(lease:number):boolean{return this.#current?.lease===lease}
 /** Synchronous claim; refuses with voice_active while another owner holds audio. Re-claiming one's own kind keeps the lease. */
 claim(owner:AudioOwnerKind):number{
  if(this.#current){if(this.#current.owner===owner)return this.#current.lease;throw Error('voice_active')}
  this.#current={owner,lease:++this.#next};this.#notify();return this.#current.lease;
 }
 release(lease:number):boolean{if(this.#current?.lease!==lease)return false;this.#current=null;this.#notify();return true}
 subscribe(listener:()=>void):()=>void{this.#listeners.add(listener);return()=>this.#listeners.delete(listener)}
 #notify(){for(const listener of this.#listeners){try{listener()}catch{ /* observers cannot break ownership */ }}}
}
