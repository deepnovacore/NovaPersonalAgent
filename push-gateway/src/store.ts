import {DatabaseSync} from 'node:sqlite';
import {chmodSync} from 'node:fs';
import {createHash} from 'node:crypto';
import type {ProviderName} from './providers.js';
export const MAX_LEASE_MS=30*86400_000;
export interface Registration {handle:string;provider:ProviderName;token:string;environment?:'sandbox'|'production';credentialHash:string;device:string;subject:string;expiresAt:number}
const hash=(value:string)=>createHash('sha256').update(value).digest('hex');
/** One physical push address: APNs sandbox and production tokens are distinct identities. */
export function deviceIdentity(r:{provider:ProviderName;token:string;environment?:'sandbox'|'production'}):string{return hash(r.provider+'\0'+r.token+(r.provider==='apns'?'\0'+(r.environment??'production'):''))}
/** Indexed, transactional storage for wake registrations and daily quotas. */
export class GatewayStore {
 readonly db:DatabaseSync;
 constructor(path:string,now:number){
  this.db=new DatabaseSync(path+'.sqlite');chmodSync(path+'.sqlite',0o600);
  this.db.exec(`PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;
   CREATE TABLE IF NOT EXISTS wake_handles(handle TEXT PRIMARY KEY,credential_hash TEXT NOT NULL,device TEXT NOT NULL,subject TEXT NOT NULL,expires_at INTEGER NOT NULL,payload TEXT NOT NULL);
   CREATE INDEX IF NOT EXISTS wake_handle_expiry ON wake_handles(expires_at);
   CREATE INDEX IF NOT EXISTS wake_handle_device ON wake_handles(device,expires_at);
   CREATE INDEX IF NOT EXISTS wake_handle_subject ON wake_handles(subject);
   CREATE TABLE IF NOT EXISTS quota(day TEXT NOT NULL,scope TEXT NOT NULL,count INTEGER NOT NULL,PRIMARY KEY(day,scope));`);
  try{this.cleanup(now);}catch(error){this.db.close();throw error;}
 }
 close(){this.db.close()}
 transaction<T>(work:()=>T):T {this.db.exec('BEGIN IMMEDIATE');try{const result=work();this.db.exec('COMMIT');return result}catch(error){this.db.exec('ROLLBACK');throw error}}
 cleanup(now:number){this.transaction(()=>{
  this.db.prepare('DELETE FROM wake_handles WHERE expires_at<=?').run(now);
  this.db.prepare('DELETE FROM quota WHERE day<?').run(new Date(now).toISOString().slice(0,10));
 })}
 registration(handle:string):Registration|undefined {const r=this.db.prepare('SELECT payload FROM wake_handles WHERE handle=?').get(handle);return r?JSON.parse(String(r.payload)) as Registration:undefined}
 registrationCount():number{return Number(this.db.prepare('SELECT count(*) AS count FROM wake_handles').get()!.count)}
 /** Live handles of one device, oldest lease first. */
 deviceHandles(device:string):string[]{return this.db.prepare('SELECT handle FROM wake_handles WHERE device=? ORDER BY expires_at').all(device).map(r=>String(r.handle))}
 putRegistration(value:Registration){this.db.prepare('INSERT INTO wake_handles(handle,credential_hash,device,subject,expires_at,payload) VALUES(?,?,?,?,?,?) ON CONFLICT(handle) DO UPDATE SET device=excluded.device,expires_at=excluded.expires_at,payload=excluded.payload').run(value.handle,value.credentialHash,value.device,value.subject,value.expiresAt,JSON.stringify(value))}
 /** One handle per grant subject (a device in one Space): a new registration replaces the old. */
 removeSubject(subject:string){this.db.prepare('DELETE FROM wake_handles WHERE subject=?').run(subject)}
 removeRegistration(handle:string){this.db.prepare('DELETE FROM wake_handles WHERE handle=?').run(handle)}
 removeDevice(device:string){this.db.prepare('DELETE FROM wake_handles WHERE device=?').run(device)}
 quota(day:string,scope:string):number{return Number(this.db.prepare('SELECT count FROM quota WHERE day=? AND scope=?').get(day,scope)?.count??0)}
 incrementQuota(day:string,scope:string){this.db.prepare('INSERT INTO quota(day,scope,count) VALUES(?,?,1) ON CONFLICT(day,scope) DO UPDATE SET count=count+1').run(day,scope)}
}
