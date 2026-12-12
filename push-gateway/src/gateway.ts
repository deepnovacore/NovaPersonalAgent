import {createHash,randomBytes,timingSafeEqual} from 'node:crypto';
import {chmodSync,mkdirSync} from 'node:fs';
import {DatabaseSync} from 'node:sqlite';
import {dirname} from 'node:path';
import type {IncomingMessage,ServerResponse,RequestListener} from 'node:http';
import type {ProviderName,PushProvider,PushStatus} from './providers.js';
import {GatewayStore,MAX_LEASE_MS,deviceIdentity,type Registration} from './store.js';
import {GatewayHttpGuard,GatewayHttpError,type GatewayHttpOptions} from './http-policy.js';
import {verifyGrant} from './grant.js';
import type {KeyObject} from 'node:crypto';
export interface GatewayOptions {
 statePath:string;providers:Partial<Record<ProviderName,PushProvider>>;
 /** Hub signing keys whose registration grants are accepted (12-hub-spec §2.7); deployment configuration. */
 hubKeys:readonly KeyObject[];
 /** Daily wake attempts per handle, per device token and in total; `perHandleNotice` counts visible notices apart (12-hub-spec §2.7.1). */
 limits?:{perHandle?:number;perDevice?:number;global?:number;perHandleNotice?:number};
 /** Live handles one device token may hold (one per synced Space); the oldest is evicted beyond it. */
 handlesPerDevice?:number;registrationLimit?:number;leaseMs?:number;now?:()=>number;
 /** One line per send the provider did not accept: provider code, environment, a device hash prefix, never a token. */
 onEvent?:(line:string)=>void;
}
export interface RegistrationInput {provider:ProviderName;token:string;environment?:'sandbox'|'production';grant:string}
export class GatewayError extends Error {constructor(readonly status:number,code:string){super(code);}}
const hash=(text:string)=>createHash('sha256').update(text).digest('hex');
const opaque=()=>randomBytes(32).toString('base64url');
const equal=(a:string,b:string)=>timingSafeEqual(Buffer.from(hash(a)),Buffer.from(hash(b)));
function exact(obj:object,keys:string[]) {if(Object.keys(obj).some(k=>!keys.includes(k)))throw new GatewayError(400,'invalid_fields');}
const HANDLE=/^[A-Za-z0-9_-]{43}$/;
const TAG=/^[A-Za-z0-9_-]{1,64}$/;
/** An encrypted notice rides on a wake (12-hub-spec §2.7.1): compact JWE dir/A256GCM the phone alone can open. */
export interface Notice {ciphertext:string;tag?:string}
export function validJwe(value:unknown):value is string {
 if(typeof value!=='string'||value.length>3000||!/^[\w-]+\.\.[\w-]{16}\.[\w-]{2,}\.[\w-]{22}$/.test(value))return false;
 try {const h=JSON.parse(Buffer.from(value.split('.')[0]!,'base64url').toString()) as Record<string,unknown>;return Object.keys(h).length===2&&h.alg==='dir'&&h.enc==='A256GCM';}catch{return false;}
}
function notice(value:Record<string,unknown>):Notice|undefined {
 if(value.ciphertext===undefined&&value.tag===undefined)return undefined;
 if(!validJwe(value.ciphertext)||(value.tag!==undefined&&(typeof value.tag!=='string'||!TAG.test(value.tag))))throw new GatewayError(400,'invalid_notice');
 return {ciphertext:value.ciphertext,...(value.tag!==undefined?{tag:value.tag as string}:{})};
}

/**
 * "New data" wake gateway (12-hub-spec §2.7), optionally carrying an encrypted notice (§2.7.1). A device holding a grant from a trusted hub registers its push token and
 * gets an opaque handle plus a credential; whoever holds both (the device's hub) may wake it. The gateway never learns Spaces or device ids, and the
 * hub never learns the token.
 */
export class Gateway {
 private readonly store:GatewayStore;private closed=false;private readonly owner:DatabaseSync;private cleanupAt=0;
 private readonly leaseMs:number;private readonly limits:{perHandle:number;perDevice:number;global:number;perHandleNotice:number};
 constructor(private readonly options:GatewayOptions) {
  this.limits={perHandle:options.limits?.perHandle??100,perDevice:options.limits?.perDevice??200,global:options.limits?.global??100_000,perHandleNotice:options.limits?.perHandleNotice??50};
  this.leaseMs=options.leaseMs??MAX_LEASE_MS;
  for(const value of [...Object.values(this.limits),options.handlesPerDevice??16,options.registrationLimit??100_000,this.leaseMs])if(!Number.isSafeInteger(value)||value<1)throw new Error('invalid_limits');
  if(this.leaseMs>MAX_LEASE_MS)throw new Error('invalid_limits');
  if(!options.hubKeys.length)throw new Error('no_hub_keys');
  mkdirSync(dirname(options.statePath),{recursive:true,mode:0o700});
  // A connection-lifetime SQLite owner lock is released by the OS after SIGKILL.
  // A separate lock database leaves the data WAL readable for backup/inspection.
  this.owner=new DatabaseSync(options.statePath+'.owner.sqlite');chmodSync(options.statePath+'.owner.sqlite',0o600);
  try {this.owner.exec('PRAGMA busy_timeout=0; PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE; CREATE TABLE IF NOT EXISTS owner(value INTEGER)');this.store=new GatewayStore(options.statePath,this.now())}catch(error){this.owner.close();throw error}
 }
 private now(){return (this.options.now??Date.now)()}
 private maintain(now=this.now()){if(this.closed)throw Error('gateway_closed');if(now>=this.cleanupAt){this.store.cleanup(now);this.cleanupAt=now+60_000}}
 close(){if(this.closed)return;this.closed=true;this.store.close();this.owner.close()}
 private validate(input:RegistrationInput){
  if(!input||typeof input!=='object')throw new GatewayError(400,'invalid_registration');exact(input,['provider','token','environment','grant']);
  if(!['apns','fcm'].includes(input.provider)||!this.options.providers[input.provider]||typeof input.token!=='string'||!input.token||input.token.length>4096||(input.environment!==undefined&&!['sandbox','production'].includes(input.environment)))throw new GatewayError(400,'invalid_registration');
 }
 private subject(input:RegistrationInput,now:number):string {
  const subject=verifyGrant(input.grant,this.options.hubKeys,now);if(!subject)throw new GatewayError(401,'invalid_grant');return subject;
 }
 private authenticate(handle:string,credential:string,now=this.now()):Registration {
  this.maintain(now);const r=HANDLE.test(handle)?this.store.registration(handle):undefined;
  if(!r||r.expiresAt<=now||!equal(r.credentialHash,hash(credential)))throw new GatewayError(401,'unauthorized');return r;
 }
 register(input:RegistrationInput):{handle:string;credential:string;expiresAt:number} {
  const now=this.now();this.maintain(now);this.validate(input);const subject=this.subject(input,now);
  const device=deviceIdentity(input),handle=opaque(),credential=opaque(),expiresAt=now+this.leaseMs;
  return this.store.transaction(()=>{
   this.store.removeSubject(subject);
   // A reinstall or a lost response leaves an orphan handle: evict the oldest rather than lock the device out.
   const live=this.store.deviceHandles(device),cap=this.options.handlesPerDevice??16;
   for(const old of live.slice(0,Math.max(0,live.length-cap+1)))this.store.removeRegistration(old);
   if(this.store.registrationCount()>=(this.options.registrationLimit??100_000))throw new GatewayError(429,'registration_limit');
   this.store.putRegistration({handle,provider:input.provider,token:input.token,...(input.environment?{environment:input.environment}:{}),credentialHash:hash(credential),device,subject,expiresAt});
   return {handle,credential,expiresAt};
  });
 }
 /** Token rotation and lease renewal; the handle and credential the hub holds stay valid. */
 renew(handle:string,credential:string,input:RegistrationInput):{handle:string;expiresAt:number} {
  const now=this.now(),old=this.authenticate(handle,credential,now);this.validate(input);
  // A removed device gets no new grant from its hub, so its lease runs out.
  if(this.subject(input,now)!==old.subject)throw new GatewayError(401,'invalid_grant');
  const expiresAt=now+this.leaseMs;
  this.store.transaction(()=>this.store.putRegistration({handle,provider:input.provider,token:input.token,...(input.environment?{environment:input.environment}:{}),credentialHash:old.credentialHash,device:deviceIdentity(input),subject:old.subject,expiresAt}));
  return {handle,expiresAt};
 }
 unregister(handle:string,credential:string){this.authenticate(handle,credential);this.store.removeRegistration(handle)}
 /** A content-free wake, or with [notice] a visible notification the phone decrypts (12-hub-spec §2.7.1). */
 async wake(handle:string,credential:string,notice?:Notice):Promise<{status:PushStatus}> {
  if(notice&&(!validJwe(notice.ciphertext)||(notice.tag!==undefined&&!TAG.test(notice.tag))))throw new GatewayError(400,'invalid_notice');
  const now=this.now(),registration=this.authenticate(handle,credential,now);
  const day=new Date(now).toISOString().slice(0,10);
  // A visible notice is easier to abuse than a silent wake: it has its own per-handle allowance besides the shared ones.
  const scopes:[string,number][]=[['global',this.limits.global],['h:'+handle,this.limits.perHandle],['d:'+registration.device,this.limits.perDevice],...(notice?[['n:'+handle,this.limits.perHandleNotice] as [string,number]]:[])];
  // Quota is spent before provider I/O: an ambiguous send still counts.
  const reserved=this.store.transaction(()=>{
   if(scopes.some(([scope,limit])=>this.store.quota(day,scope)>=limit))return false;
   for(const [scope] of scopes)this.store.incrementQuota(day,scope);return true;
  });
  const log=(status:PushStatus,reason:string,removed=0)=>{try{this.options.onEvent?.(`push_not_accepted provider=${registration.provider} environment=${registration.environment??'production'} kind=${notice?'notice':'wake'} status=${status} reason=${reason} device=${registration.device.slice(0,12)} handles_removed=${removed}`)}catch{/* logging never fails a send */}};
  if(!reserved){log('quota_exceeded','gateway_quota');return {status:'quota_exceeded'};}
  let status:PushStatus='unknown',reason='send_failed';
  try{({status,reason='none'}=await this.options.providers[registration.provider]!.send({token:registration.token,handle,...(registration.environment?{environment:registration.environment}:{}),...(notice?{notice}:{})}))}catch{}
  // Every Space's handle on that token is dead; a concurrent renew to a new token keeps its handle.
  let removed=0;
  if(status==='invalid_token')this.store.transaction(()=>{if(this.store.registration(handle)?.device===registration.device){removed=this.store.deviceHandles(registration.device).length;this.store.removeDevice(registration.device)}});
  if(status!=='accepted')log(status,reason,removed)
  return {status};
 }
}
async function body(req:IncomingMessage):Promise<Record<string,unknown>> {
 let size=0;const chunks:Buffer[]=[];for await(const chunk of req){size+=Buffer.byteLength(chunk);if(size>8192)throw new GatewayError(413,'payload_too_large');chunks.push(Buffer.from(chunk));}
 try {const value:unknown=JSON.parse(Buffer.concat(chunks).toString());if(!value || typeof value!=='object'||Array.isArray(value))throw new Error();return value as Record<string,unknown>;}catch{throw new GatewayError(400,'invalid_json')}
}
export function createGatewayServer(gateway:Gateway,options:GatewayHttpOptions={}):RequestListener {
 const guard=new GatewayHttpGuard(options);
 return (req:IncomingMessage,res:ServerResponse)=>{void(async()=>{
  const reply=(status:number,value:object)=>{res.writeHead(status,{'content-type':'application/json','cache-control':'no-store'});res.end(JSON.stringify(value))};
  try {
   guard.check(req,res);
   const auth=/^Bearer ([^ ]+)$/.exec(req.headers.authorization??'')?.[1]??'';
   if(req.method==='POST'&&req.url==='/v1/registrations'){reply(201,gateway.register(await body(req) as unknown as RegistrationInput));return}
   if(req.method==='POST'&&req.url==='/v1/wake'){const value=await body(req);exact(value,['handle','ciphertext','tag']);reply(200,await gateway.wake(String(value.handle??''),auth,notice(value)));return}
   const handle=/^\/v1\/registrations\/([\w-]{43})$/.exec(req.url??'')?.[1];
   if(req.method==='PUT'&&handle){reply(200,gateway.renew(handle,auth,await body(req) as unknown as RegistrationInput));return}
   if(req.method==='DELETE'&&handle){gateway.unregister(handle,auth);reply(200,{status:'unregistered'});return}
   reply(404,{error:'not_found'});
  }catch(e){reply(e instanceof GatewayError||e instanceof GatewayHttpError?e.status:500,{error:e instanceof GatewayError||e instanceof GatewayHttpError?e.message:'gateway_error'})}
 })();};
}
