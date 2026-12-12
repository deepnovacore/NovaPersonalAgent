import {createHash} from 'node:crypto';
import {connect,type ClientHttp2Session,type ClientHttp2Stream} from 'node:http2';
import {importPKCS8, SignJWT} from 'jose';
export type ProviderName = 'apns' | 'fcm';
export type PushStatus = 'accepted' | 'invalid_token' | 'quota_exceeded' | 'rejected' | 'unknown';
/** A content-free "new data" wakeup (12-hub-spec §2.7), or with `notice` a visible encrypted notification (§2.7.1). */
export interface WakeMessage {token:string;handle:string;environment?:'sandbox'|'production';notice?:{ciphertext:string;tag?:string}}
/** `reason`: the provider's own short error code (APNs `reason`, FCM `errorCode`), never a body or a token. */
export interface SendResult {status:PushStatus;reason?:string}
export interface PushProvider {send(message:WakeMessage):Promise<SendResult>}
/** Only a plain code is kept: anything else is dropped rather than logged. */
const code=(value:string|undefined)=>value&&/^[A-Za-z_]{1,64}$/u.test(value)?value:undefined;
/** An unread body would hold its connection until garbage collection. */
const discard=async(r:Response)=>{await r.body?.cancel().catch(()=>{});};
/** A wakeup older than this is stale: the app syncs when opened anyway. */
export const WAKE_TTL_MS=60*60*1000;
/** One pending wakeup per handle: a newer one replaces it. A notice collapses per tag (one task's notices replace each other). */
const collapse=(m:WakeMessage)=>createHash('sha256').update(m.notice?`${m.handle}\0notice\0${m.notice.tag??''}`:m.handle).digest('hex').slice(0,32);
/** Shown when the phone cannot open the notice (its extension replaces it otherwise). */
export const genericNotification={title:'NearSide',body:'Open NearSide to view new updates.'} as const;
/** Credentials live only in this process. Responses and logs never include provider bodies. */
export class ApnsProvider implements PushProvider {
 private cached: {jwt:string;until:number}|undefined;
 constructor(private readonly config:{teamId:string;keyId:string;privateKey:string;topic:string}, private readonly transport = apnsHttp2) {}
 async send(m:WakeMessage):Promise<SendResult> {
  if(!this.cached || this.cached.until<Date.now()) {
   const key=await importPKCS8(this.config.privateKey,'ES256');
   this.cached={jwt:await new SignJWT({}).setProtectedHeader({alg:'ES256',kid:this.config.keyId}).setIssuer(this.config.teamId).setIssuedAt().sign(key),until:Date.now()+45*60_000};
  }
  // A background (silent) push: Apple requires priority 5 and no alert. A notice is a visible alert the notification
  // service extension decrypts (mutable-content); quiet hours are the phone's own call, made there.
  const notice=m.notice,payload=notice?{aps:{alert:genericNotification,'mutable-content':1,sound:'default'},handle:m.handle,ciphertext:notice.ciphertext,...(notice.tag?{tag:notice.tag}:{})}:{aps:{'content-available':1}};
  const r=await this.transport(m.environment==='sandbox'?'https://api.sandbox.push.apple.com':'https://api.push.apple.com',`/3/device/${encodeURIComponent(m.token)}`,{'authorization':`bearer ${this.cached.jwt}`,'apns-topic':this.config.topic,'apns-push-type':notice?'alert':'background','apns-priority':notice?'10':'5','apns-expiration':String(Math.floor((Date.now()+WAKE_TTL_MS)/1000)),'apns-collapse-id':collapse(m)},JSON.stringify(payload));
  if(r.status===200)return {status:'accepted'};
  const reason=code(r.reason)??`http_${r.status}`;
  if(r.status===410 || (r.status===400 && ['BadDeviceToken','DeviceTokenNotForTopic'].includes(r.reason))) return {status:'invalid_token',reason};
  return {status:r.status===429?'quota_exceeded':r.status>=500?'unknown':'rejected',reason};
 }
}
/** One HTTP/2 connection per APNs origin, kept open as Apple asks; dropped on error, GOAWAY or idle close. */
const apnsSessions=new Map<string,ClientHttp2Session>();
function apnsSession(origin:string):ClientHttp2Session {
 const open=apnsSessions.get(origin);if(open&&!open.closed&&!open.destroyed)return open;
 const session=connect(origin);apnsSessions.set(origin,session);
 const drop=()=>{if(apnsSessions.get(origin)===session)apnsSessions.delete(origin);session.destroy();};
 session.on('error',drop);session.on('goaway',drop);session.on('close',drop);
 // An idle connection does not keep the process alive, and is closed after an hour without traffic.
 session.unref();session.setTimeout(60*60_000,drop);
 return session;
}
export async function apnsHttp2(origin:string,path:string,headers:Record<string,string>,body:string):Promise<{status:number;reason:string}> {
 return new Promise((resolve,reject)=>{
  let complete=false;
  const finish=(error?:Error,result?:{status:number;reason:string})=>{if(complete)return;complete=true;if(error)reject(error);else resolve(result!);};
  let req:ClientHttp2Stream;
  try{req=apnsSession(origin).request({':method':'POST',':path':path,...headers});}catch{finish(new Error('provider_transport_failed'));return;}
  let status=0;let response='';
  req.setTimeout(10_000,()=>{req.close();finish(new Error('provider_timeout'));});
  req.on('response',h=>{status=Number(h[':status']);});
  req.on('data',(b:Buffer)=>{if(response.length<8192)response+=b.toString();});
  req.on('error',()=>finish(new Error('provider_transport_failed')));
  req.on('close',()=>finish(new Error('provider_transport_failed')));
  req.on('end',()=>{let reason='';try{reason=(JSON.parse(response) as {reason?:string}).reason??'';}catch{}finish(undefined,{status,reason});});req.end(body);
 });
}
export class FcmProvider implements PushProvider {
 private cached:{token:string;until:number}|undefined;
 constructor(private readonly config:{projectId:string;clientEmail:string;privateKey:string},private readonly request:typeof fetch=fetch){}
 async send(m:WakeMessage):Promise<SendResult> {
  if(!this.cached || this.cached.until<Date.now()) {
   const key=await importPKCS8(this.config.privateKey,'RS256');
   const assertion=await new SignJWT({scope:'https://www.googleapis.com/auth/firebase.messaging'}).setProtectedHeader({alg:'RS256'}).setIssuer(this.config.clientEmail).setSubject(this.config.clientEmail).setAudience('https://oauth2.googleapis.com/token').setIssuedAt().setExpirationTime('1h').sign(key);
   const response=await this.request('https://oauth2.googleapis.com/token',{method:'POST',headers:{'content-type':'application/x-www-form-urlencoded'},body:new URLSearchParams({grant_type:'urn:ietf:params:oauth:grant-type:jwt-bearer',assertion}),signal:AbortSignal.timeout(10_000)});
   if(!response.ok){await discard(response);return {status:'rejected',reason:`oauth_http_${response.status}`};}
   const body=await response.json() as {access_token?:string;expires_in?:number};
   if(!body.access_token)return {status:'rejected',reason:'oauth_no_token'};
   this.cached={token:body.access_token,until:Date.now()+Math.max(0,Math.min(body.expires_in??3600,3600)-60)*1000};
  }
  // Data-only and high priority, so the app's messaging service runs: a wake syncs, a notice is decrypted and shown there.
  const data=m.notice?{type:'notice',handle:m.handle,ciphertext:m.notice.ciphertext,...(m.notice.tag?{tag:m.notice.tag}:{})}:{type:'wake'};
  const payload={message:{token:m.token,data,android:{priority:'HIGH',ttl:`${WAKE_TTL_MS/1000}s`,collapse_key:collapse(m)}}};
  const response=await this.request(`https://fcm.googleapis.com/v1/projects/${encodeURIComponent(this.config.projectId)}/messages:send`,{method:'POST',headers:{authorization:`Bearer ${this.cached.token}`,'content-type':'application/json'},body:JSON.stringify(payload),signal:AbortSignal.timeout(10_000)});
  if(response.ok){await discard(response);return {status:'accepted'};}
  let errorCode='';try {const body=await response.json() as {error?:{details?:{errorCode?:string}[]}};errorCode=body.error?.details?.find(x=>x.errorCode)?.errorCode??'';}catch{}
  const reason=code(errorCode)??`http_${response.status}`;
  if(errorCode==='UNREGISTERED')return {status:'invalid_token',reason};
  // INVALID_ARGUMENT can describe payload errors: never revoke a token based only on HTTP 400.
  return {status:response.status===429?'quota_exceeded':response.status>=500?'unknown':'rejected',reason};
 }
}
