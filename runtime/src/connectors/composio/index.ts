import {type MacMailClient,macMailScopeSchema} from '../macos/mail.js'
import {hostname,userInfo} from 'node:os'
import type {MacCalendarClient} from '../macos/calendar.js'
import {createGitHubBudget,type GitHubReader} from '../github/client.js'
import {githubPage,githubScopeSchema,githubSelectionSchema,type GitHubObject} from '../github/provider.js'
import {randomUUID,createHash} from 'node:crypto'
import {z} from 'zod'
import {ComposioClient,ComposioFailure,createComposioBudget,toolkitSchema,googleScopeSchema,bindingSchema,type GoogleBinding} from './client.js'
import {GoogleProvider,type GooglePage,type GoogleObject} from './google.js'
import type {SubstrateMemoryResource} from '../../memory-substrate/resource.js'
import {connectionSchema,sourceObjectSchema,connectorSourceId,processingGrantSchema,type SourceConnection,type ProcessingGrant} from '../../memory-substrate/source-state.js'
import {EvidenceRecordSchema} from '../../memory-substrate/store.js'
import type {ApplyPage} from '../../memory-substrate/source-operations.js'
import {canonicalJson} from '../../text/canonical-json.js'
const hash=(s:string)=>createHash('sha256').update(s).digest('hex')
const configSchema=z.object({provider:z.enum(['composio','macos_calendar','macos_mail','github']),toolkit:z.union([toolkitSchema,z.enum(['macos_calendar','macos_mail','github'])]),userId:z.string(),authConfigId:z.string(),accountId:z.string(),identity:z.string().nullable(),selection:z.union([googleScopeSchema,macMailScopeSchema,githubScopeSchema]).nullable()}).strict()
/** Which kind of selection each connection accepts. */
const SCOPE_KIND:Record<z.infer<typeof configSchema>['toolkit'],string>={gmail:'gmail',googlecalendar:'calendar',macos_calendar:'calendar',macos_mail:'macos_mail',github:'github'}
/** Offset or search scans are not a stable inventory: a short one must not retire what it did not reach. */
const PARTIAL_SCANS=new Set(['macos_mail','github'])
/** GitHub allows 30 searches a minute per account, shared with everything else the user runs. */
const GITHUB_PAGE=2500,GITHUB_POLL=300000,GITHUB_RECONCILE=15*60000
const stateSchema=z.object({providerCursor:z.json().nullable(),anchor:z.number(),snapshot:z.boolean(),reconciling:z.boolean(),after:z.string().nullable(),nextCheckpoint:z.json().nullable()}).strict()
const checkpointSchema=z.object({historyId:z.string().optional(),fullAt:z.number(),limited:z.boolean().optional()})
const inventorySchema=z.object({connections:z.array(connectionSchema),next:z.string().nullable()})
type Client=Pick<ComposioClient,'createAuthConfig'|'link'|'inspect'|'verify'>&Partial<Pick<ComposioClient,'scopes'>>
type Provider=Pick<GoogleProvider,'page'>
interface Options {memory:()=>SubstrateMemoryResource|undefined;client:Client|null;provider?:Provider;onChange:()=>void;automatic?:boolean;local?:MacCalendarClient;mail?:MacMailClient;github?:GitHubReader|null}
/** One host owns this manager; the existing personal host lock owns its SQLite namespace. */
export class ComposioConnector {
 #timer:ReturnType<typeof setTimeout>|undefined
 #closed=true
 #active=new Map<string,{abort:AbortController;promise:Promise<void>}>()
 /** GitHub's notification feed per connection: the trigger for a scan. `ok` while it answers; `seen` the newest thread time already covered. */
 #githubWatch=new Map<string,{since:string|null;next:number;ok:boolean;seen:number}>()
 /** A trigger arrived while a scan was already past some of its queries: one more whole scan follows it. */
 #githubRescan=new Set<string>()
 /** When the last whole scan began (its anchor): what was updated before then it covered. Lost on restart, when one extra scan is the price. */
 #githubCovered=new Map<string,number>()
 #commands:Promise<unknown>=Promise.resolve()
 #rows:Record<string,unknown>[]=[]
 readonly #provider:Provider|null
 constructor(readonly options:Options){this.#provider=options.provider??(options.client instanceof ComposioClient?new GoogleProvider(options.client):null)}
 snapshot(){return {available:!!this.options.client,memory_available:!!this.options.memory(),local_available:!!this.options.local,mail_available:!!this.options.mail,github_available:!!this.options.github,connections:structuredClone(this.#rows)}}
 #memory():SubstrateMemoryResource{const m=this.options.memory();if(!m)throw new ComposioFailure('memory_unavailable');return m}
 async #get(id:string):Promise<SourceConnection>{
  const m=this.#memory();if(!id.startsWith(m.prefix+'connector:'))throw new ComposioFailure('connection_unverified')
  const c=connectionSchema.parse(await m.options.client.memory('source_connection',{action:'get',id}));configSchema.parse(c.scope);return c
 }
 async #list():Promise<SourceConnection[]>{
  const m=this.#memory(),result:SourceConnection[]=[];let after:string|null=null
  do{const p=inventorySchema.parse(await m.options.client.memory('source_connection',{action:'list',prefix:m.prefix+'connector:',after,limit:100}));result.push(...p.connections.filter(c=>configSchema.safeParse(c.scope).success));after=p.next}while(after&&result.length<100)
  return result
 }
 async #refresh():Promise<void>{
  const rows:Record<string,unknown>[]=[]
  for(const c of await this.#list()){
   const conf=configSchema.parse(c.scope),grant=await this.#grant(c),expected=this.#memory().processingGrant(true,grant.revision,c.fence.scope_revision)
   rows.push({id:c.fence.connection_id,toolkit:conf.toolkit,identity:conf.identity,state:conf.identity?c.state:'authorizing',scope:conf.selection,mode:conf.toolkit==='gmail'?'history':'window_snapshot',processing_allowed:this.#allowed(grant,expected),has_pending:!!c.continuation||c.deleting.length>0,error:c.sync_status?.error??null,last_attempt:c.sync_status?.attempt_at??null,last_complete:c.sync_status?.complete_at??null,scan_limited:c.checkpoint!==null&&checkpointSchema.parse(c.checkpoint).limited===true,checkpoint_present:!!c.checkpoint})
  }
  this.#rows=rows
  this.options.onChange()
 }
 async open():Promise<void>{this.#closed=false;if(this.options.memory()){for(const c of await this.#list())if(c.deleting.length)await this.#deleteStep(c.fence.connection_id);await this.#refresh();}this.#schedule(1000)}
 async close():Promise<void>{this.#closed=true;clearTimeout(this.#timer);for(const a of this.#active.values())a.abort.abort();await Promise.allSettled([...this.#active.values()].map(x=>x.promise));await this.#commands}
 #schedule(delay:number):void{if(this.#closed||this.options.automatic===false)return;clearTimeout(this.#timer);this.#timer=setTimeout(()=>{void this.#tick()},delay);this.#timer.unref()}
 async #tick():Promise<void>{
  try{
   const connections=await this.#list();let next=0
   await Promise.all(Array.from({length:Math.min(4,connections.length)},async()=>{
    while(next<connections.length&&!this.#closed){
     const c=connections[next++]!
     try{if(c.deleting.length){await this.#deleteStep(c.fence.connection_id);await this.#refresh()}else if(c.state==='connected'&&(await this.#watchGitHub(c)||(c.sync_status?.retry_at??0)<=Date.now()))await this.#run(c.fence.connection_id)}catch{ /* One unavailable connection must not block the others. */ }
    }
   }))
  }catch{ /* unavailable memory retries at the next tick */ }
  this.#schedule(this.#rows.some(r=>r.has_pending)||this.#githubRescan.size?1000:60000)
 }
 #allowed(grant:ProcessingGrant,expected:ProcessingGrant):boolean{return !!grant.extraction_provider&&grant.extraction_provider===expected.extraction_provider&&grant.embedding_provider===expected.embedding_provider}
 async #deleteStep(id:string):Promise<void>{await this.#memory().options.client.memory('source_connection',{action:'delete_step',id,limit:200})}
 command(method:string,params:unknown={}):Promise<unknown>{
  const result=this.#commands.then(()=>this.#command(method,params));this.#commands=result.catch(()=>undefined);return result
 }
 syncOnce(id:string):Promise<void>{if(this.#closed)return Promise.reject(new ComposioFailure('connector_closed'));return this.#run(id)}
 async #command(method:string,params:unknown):Promise<unknown>{
  if(this.#closed)throw new ComposioFailure('connector_closed')
  if(method==='connector.status'){await this.#refresh();return this.snapshot()}
  const m=this.#memory(),client=this.options.client
  if(['connector.mail_status','connector.mail_access','connector.mail_connect'].includes(method)){
   z.object({}).strict().parse(params)
   const mail=this.options.mail;if(!mail)throw new ComposioFailure('native_unavailable')
   if(method!=='connector.mail_connect')return mail.request({command:method==='connector.mail_access'?'request_access':'status'})
   if((await mail.request({command:'status'})).status!=='granted')throw new ComposioFailure('permission_denied')
   const identity=hash(hostname()+':'+userInfo().uid),id=m.prefix+'connector:macos-mail:'+identity.slice(0,16)
   if(await m.options.client.memory('source_connection',{action:'get',id})===null){const c=connectionSchema.parse(await m.options.client.memory('source_connection',{action:'create',id,namespace:id}));await m.options.client.memory('source_connection',{action:'scope',id,expected_scope_revision:c.fence.scope_revision,scope:{provider:'macos_mail',toolkit:'macos_mail',userId:identity,authConfigId:'local',accountId:'local',identity:'Apple Mail',selection:null}})}
   await this.#refresh();return {id}
  }
  if(method==='connector.local_status'||method==='connector.local_access'){
   z.object({}).strict().parse(params)
   if(!this.options.local)throw new ComposioFailure('native_unavailable')
   return this.options.local.request({command:method==='connector.local_status'?'status':'request_access'})
  }
  if(method==='connector.local_connect'){
   z.object({}).strict().parse(params)
   if(!this.options.local||(await this.options.local.request({command:'status'})).status!=='granted')throw new ComposioFailure('permission_denied')
   const identity=hash(hostname()+':'+userInfo().uid),id=m.prefix+'connector:macos-calendar:'+identity.slice(0,16)
   let c=await m.options.client.memory('source_connection',{action:'get',id})
   if(c===null){c=await m.options.client.memory('source_connection',{action:'create',id,namespace:id});await m.options.client.memory('source_connection',{action:'scope',id,expected_scope_revision:connectionSchema.parse(c).fence.scope_revision,scope:{provider:'macos_calendar',toolkit:'macos_calendar',userId:identity,authConfigId:'local',accountId:'local',identity:'本机日历',selection:null}})}
   await this.#refresh();return {id}
  }
  if(method==='connector.github_connect'){
   z.object({}).strict().parse(params)
   if(!this.options.github)throw new ComposioFailure('key_required')
   // The numeric id, not the login, is the account: a login can be renamed and then taken by someone else.
   const user=await this.options.github.user(),id=m.prefix+'connector:github:'+user.id
   if(await m.options.client.memory('source_connection',{action:'get',id})===null){
    if((await this.#list()).length>=20)throw new ComposioFailure('connection_limit')
    const c=connectionSchema.parse(await m.options.client.memory('source_connection',{action:'create',id,namespace:id}))
    await m.options.client.memory('source_connection',{action:'scope',id,expected_scope_revision:c.fence.scope_revision,scope:{provider:'github',toolkit:'github',userId:user.id,authConfigId:'local',accountId:user.id,identity:user.login,selection:null}})
   }
   await this.#refresh();return {id}
  }
  if(method==='connector.link'){
   if(!client)throw new ComposioFailure('key_required')
   const {toolkit}=z.object({toolkit:toolkitSchema}).strict().parse(params)
   if((await this.#list()).length>=20)throw new ComposioFailure('connection_limit')
   const budget=createComposioBudget(),userId='nova-'+randomUUID(),authConfigId=await client.createAuthConfig(toolkit,budget),link=await client.link(authConfigId,userId,budget),id=m.prefix+'connector:'+randomUUID()
   const c=connectionSchema.parse(await m.options.client.memory('source_connection',{action:'create',id,namespace:id}))
   await m.options.client.memory('source_connection',{action:'scope',id,expected_scope_revision:c.fence.scope_revision,scope:{provider:'composio',toolkit,userId,authConfigId,accountId:link.accountId,identity:null,selection:null}})
   await this.#refresh();return {id,url:link.url,expiresAt:link.expiresAt}
  }
  const p=z.object({id:z.string().min(1).max(256)}).passthrough().parse(params),c=await this.#get(p.id),config=configSchema.parse(c.scope)
  if(method==='connector.scopes'){
   const q=z.object({id:z.string(),pageToken:z.string().max(16384).optional()}).strict().parse(params)
   if(config.provider==='github')return (await this.#githubFor(config.accountId)).repos(q.pageToken)
   if(config.provider==='macos_mail'){if(!this.options.mail)throw new ComposioFailure('native_unavailable');const r=await this.options.mail.request({command:'list_mailboxes'});if(r.complete!==true)throw new ComposioFailure('snapshot_incomplete');return {items:r.items,next:null}}
   if(config.provider==='macos_calendar'){if(!this.options.local)throw new ComposioFailure('native_unavailable');const r=await this.options.local.request({command:'list_calendars'});return {items:r.items,next:null}}
   if(!config.identity||!client?.scopes)throw new ComposioFailure('connection_unverified')
   return client.scopes(bindingSchema.parse({toolkit:config.toolkit,userId:config.userId,accountId:config.accountId,authConfigId:config.authConfigId,identity:config.identity}),q.pageToken)
  }
  if(method==='connector.complete'){
   z.object({id:z.string()}).strict().parse(params)
   if(!client||config.toolkit==='macos_calendar'||config.toolkit==='macos_mail'||config.toolkit==='github')throw new ComposioFailure('key_required')
   const identity=await client.inspect(config.toolkit,config.userId,config.accountId,config.authConfigId,createComposioBudget())
   await m.options.client.memory('source_connection',{action:'scope',id:p.id,expected_scope_revision:c.fence.scope_revision,scope:{...config,identity:identity.identity}})
  }else if(method==='connector.configure'){
   const q=z.object({id:z.string(),scope:z.union([googleScopeSchema,macMailScopeSchema,githubSelectionSchema]),processingConsent:z.boolean()}).strict().parse(params)
   if(!config.identity||SCOPE_KIND[config.toolkit]!==q.scope.kind)throw new ComposioFailure('scope_denied')
   if(config.provider==='github')await this.#githubFor(config.accountId)
   this.#active.get(p.id)?.abort.abort()
   const next=connectionSchema.parse(await m.options.client.memory('source_connection',{action:'scope',id:p.id,expected_scope_revision:c.fence.scope_revision,scope:{...config,selection:q.scope.kind==='github'?{...q.scope,captureAfter:await this.#captureAfter(c,config.selection,q.processingConsent)}:q.scope}}))
   await this.#setGrant(next,q.processingConsent)
   await m.options.client.memory('source_connection',{action:'fence',id:p.id,expected_epoch:next.fence.epoch,state:'connected'})
  }else if(method==='connector.consent'){
   const q=z.object({id:z.string(),processingConsent:z.boolean()}).strict().parse(params)
   this.#active.get(p.id)?.abort.abort()
   let paused=connectionSchema.parse(await m.options.client.memory('source_connection',{action:'fence',id:p.id,expected_epoch:c.fence.epoch,state:'paused'}))
   if(config.selection?.kind==='github'){
    // Allowing processing now must not turn the backlog synced before it into fresh requests.
    const captureAfter=await this.#captureAfter(c,config.selection,q.processingConsent)
    if(captureAfter!==config.selection.captureAfter)paused=connectionSchema.parse(await m.options.client.memory('source_connection',{action:'scope_detail',id:p.id,expected_epoch:paused.fence.epoch,scope:{...config,selection:{...config.selection,captureAfter}}}))
   }
   await this.#setGrant(paused,q.processingConsent)
   await m.options.client.memory('source_connection',{action:'fence',id:p.id,expected_epoch:paused.fence.epoch,state:c.state})
  }else if(method==='connector.sync'){
   z.object({id:z.string()}).strict().parse(params);void this.#run(p.id).catch(()=>{ /* durable error or closed storage; tick retries */ })
  }else if(['connector.pause','connector.resume','connector.disconnect','connector.delete'].includes(method)){
   z.object({id:z.string()}).strict().parse(params);this.#active.get(p.id)?.abort.abort()
   if(method==='connector.resume'&&(c.deleting.length>0||!config.selection||!config.identity))throw new ComposioFailure('scope_denied')
   if(method==='connector.resume'&&config.provider==='github')await this.#githubFor(config.accountId)
   if(method==='connector.delete'){
    // Reconnecting the same GitHub account finds this row again, so what was chosen and allowed must not outlive the data.
    if(!c.deleting.length)await m.options.client.memory('source_connection',{action:'delete_begin',id:p.id,expected_epoch:c.fence.epoch,...(config.provider==='github'?{scope:{...config,selection:null}}:{})})
    while((await m.options.client.memory('source_connection',{action:'delete_step',id:p.id,limit:200}) as {remaining:boolean}).remaining){ /* bounded worker transactions, old generation only */ }
   }else await m.options.client.memory('source_connection',{action:'fence',id:p.id,expected_epoch:c.fence.epoch,state:method==='connector.resume'?'connected':method==='connector.disconnect'?'disconnected':'paused'})
  }else throw new ComposioFailure('unsupported_command')
  if(config.provider==='github'&&['connector.configure','connector.consent','connector.resume'].includes(method))await this.#wakeGitHub(p.id)
  await this.#refresh();this.#schedule(1000);return this.snapshot()
 }
 /** Null while processing is not allowed; kept while it stays allowed, so editing the repositories does not reset it. */
 async #captureAfter(c:SourceConnection,selection:z.infer<typeof configSchema>['selection'],consent:boolean):Promise<string|null>{
  if(!consent)return null
  const grant=await this.#grant(c),kept=selection?.kind==='github'&&this.#allowed(grant,this.#memory().processingGrant(true,grant.revision,c.fence.scope_revision))?selection.captureAfter:null
  return kept??new Date().toISOString()
 }
 /** The client, only while its credential still belongs to the account this connection was made for. */
 async #githubFor(accountId:string,signal?:AbortSignal):Promise<GitHubReader>{
  const github=this.options.github;if(!github)throw new ComposioFailure('key_required')
  if((await github.user(createGitHubBudget(signal))).id!==accountId)throw new ComposioFailure('identity_mismatch')
  return github
 }
 /** A change the user just made should not wait out the polling interval, but a provider's own limit still holds. True when a scan may run now. */
 async #wakeGitHub(id:string,keepBackoff=false):Promise<boolean>{
  const c=await this.#get(id),status=c.sync_status
  // A provider limit always holds; a failure's backoff holds too when the feed, not the user, asks.
  if(status&&status.retry_at>Date.now()&&(status.error==='rate_limited'||keepBackoff&&status.error!==null))return false
  if(status&&status.retry_at>Date.now())await this.#memory().options.client.memory('source_connection',{action:'sync_status',id,expected_epoch:c.fence.epoch,status:{...status,retry_at:0}})
  return true
 }
 /**
  * GitHub's notification feed triggers the scan: a participating thread (a mention, a review request, an assignment) in a
  * chosen repository, updated after what was already covered, wakes it at once. Asked with If-Modified-Since at the
  * interval GitHub sets, an unchanged feed costs nothing. When the feed cannot be read (some token types cannot) the
  * scan keeps its own short interval.
  */
 async #watchGitHub(c:SourceConnection):Promise<boolean>{
  const config=configSchema.parse(c.scope),read=this.options.github?.notifications,id=c.fence.connection_id
  if(config.provider!=='github'||config.selection?.kind!=='github'||!read)return false
  const now=Date.now(),stored=this.#githubWatch.get(id)??{since:null,next:0,ok:false,seen:0},watch={...stored,seen:Math.max(stored.seen,this.#githubCovered.get(id)??0)}
  if(watch.next>now||c.sync_status?.error==='rate_limited'&&c.sync_status.retry_at>now)return false
  let answer:Awaited<ReturnType<typeof read>>
  try{answer=await read.call(this.options.github,watch.since)}catch(error){
   this.#githubWatch.set(id,{...watch,ok:false,next:now+Math.max(GITHUB_POLL,error instanceof ComposioFailure&&error.retryAfter?error.retryAfter*1000:0)})
   // The feed stopped answering, and the scan's long interval assumed it: the short one starts now. A rate limit is not a reason to ask GitHub again at once.
   const limited=error instanceof ComposioFailure&&error.code==='rate_limited'
   return !limited&&(c.sync_status?.retry_at??0)>now+GITHUB_POLL&&await this.#wakeGitHub(id,true)
  }
  const wanted=new Set(config.selection.repos.map(repo=>repo.toLowerCase()))
  const fresh=answer.changed?answer.threads.filter(thread=>Date.parse(thread.updated_at)>watch.seen&&(!wanted.size||wanted.has(thread.repo.toLowerCase()))):[]
  this.#githubWatch.set(id,{since:answer.changed?answer.since:watch.since,next:now+answer.interval*1000,ok:true,seen:Math.max(watch.seen,...fresh.map(thread=>Date.parse(thread.updated_at)))})
  if(!fresh.length)return false
  if(c.continuation!==null||this.#active.has(id))this.#githubRescan.add(id)
  return this.#wakeGitHub(id,true)
 }
 async #grant(c:SourceConnection):Promise<ProcessingGrant>{
  const m=this.#memory(),raw=await m.options.client.memory('source_grant',{source_id:c.fence.connection_id,action:'get'})
  return raw===null?m.processingGrant(false,0,c.fence.scope_revision):processingGrantSchema.parse(raw)
 }
 async #setGrant(c:SourceConnection,allowed:boolean):Promise<void>{
  const m=this.#memory(),old=await this.#grant(c),grant=m.processingGrant(allowed,old.revision+1,c.fence.scope_revision)
  await m.setProcessingConsent(c.fence.connection_id,grant)
  let after:string|null=null
  do{const page=await this.#objects(c,after);for(const o of page.objects)await m.setProcessingConsent(o.source_id,grant);after=page.next}while(after)
 }
 async #objects(c:SourceConnection,after:string|null){return z.object({objects:z.array(sourceObjectSchema),next:z.string().nullable()}).parse(await this.#memory().options.client.memory('source_pending',{id:c.fence.connection_id,...(after?{after}:{}),limit:200}))}
 /** True when this object already stores a real body, so a page whose body could not be read must not replace it. */
 async #storedBody(c:SourceConnection,objectKey:string):Promise<boolean>{
  const page=z.object({objects:z.array(sourceObjectSchema)}).parse(await this.#memory().options.client.memory('source_pending',{id:c.fence.connection_id,object_key:objectKey,limit:1}))
  return page.objects.some(o=>o.status==='current'&&o.current_evidence_ids.length>0&&o.metadata.body_unavailable!==true)
 }
 async #run(id:string):Promise<void>{
  while(!this.#active.has(id)&&this.#active.size>=4&&!this.#closed)await Promise.race([...this.#active.values()].map(active=>active.promise)).catch(()=>{/* Failed workers still release their slots. */})
  if(this.#closed)return
  const active=this.#active.get(id);if(active)return active.promise
  const abort=new AbortController(),promise=this.#sync(id,abort.signal).catch(async(error:unknown)=>{
   if(abort.signal.aborted)return
   let c=await this.#get(id)
   if(error instanceof ComposioFailure&&['permission_denied','authorization_required','identity_mismatch','connection_unverified'].includes(error.code)&&c.state==='connected')c=connectionSchema.parse(await this.#memory().options.client.memory('source_connection',{action:'fence',id,expected_epoch:c.fence.epoch,state:'paused'}))
   const failures=(c.sync_status?.failures??0)+1,seconds=Math.max(Math.min(60*2**Math.min(failures-1,4),900),error instanceof ComposioFailure?error.retryAfter??0:0)
   await this.#memory().options.client.memory('source_connection',{action:'sync_status',id,expected_epoch:c.fence.epoch,status:{attempt_at:c.sync_status?.attempt_at??Date.now(),complete_at:c.sync_status?.complete_at??null,error:error instanceof ComposioFailure?error.code:'sync_failed',failures,retry_at:Date.now()+seconds*1000+Math.floor(Math.random()*1000)}})
  }).finally(async()=>{this.#active.delete(id);if(!this.#closed)await this.#refresh()})
  this.#active.set(id,{abort,promise});return promise
 }
 async #sync(id:string,signal:AbortSignal):Promise<void>{
  const m=this.#memory(),client=this.options.client,provider=this.#provider,c=await this.#get(id),config=configSchema.parse(c.scope)
  if(!config.identity||!config.selection||c.state!=='connected')return
  if(config.provider==='composio'&&(!client||!provider))throw new ComposioFailure('key_required')
  if((c.continuation!==null&&Date.now()-stateSchema.parse(c.continuation).anchor>=86400000)||(c.continuation===null&&c.checkpoint!==null&&Date.now()-checkpointSchema.parse(c.checkpoint).fullAt>=86400000)){
   await m.options.client.memory('source_connection',{action:'reset_sync',id,expected_epoch:c.fence.epoch});return
  }
  await m.options.client.memory('source_connection',{action:'sync_status',id,expected_epoch:c.fence.epoch,status:{attempt_at:Date.now(),complete_at:c.sync_status?.complete_at??null,error:null,failures:c.sync_status?.failures??0,retry_at:0}})
  if(c.continuation===null)this.#githubRescan.delete(id)
  const old=c.continuation===null?null:stateSchema.parse(c.continuation),state=old??{providerCursor:null,anchor:Date.now(),snapshot:!c.checkpoint||config.toolkit!=='gmail',reconciling:false,after:null,nextCheckpoint:null}
  const batch=c.batch>c.completed_batch?c.batch:c.completed_batch+1,changes:ApplyPage['changes']=[]
  let complete=false
  if(state.reconciling){
   if(config.provider==='github')await this.#githubFor(config.accountId,signal)
    // Search results can shift under a scan without changing their count, so one whole scan is not proof: an item goes
    // only after two in a row missed it. A limited or reset scan in between starts the count again.
    const previous=config.provider!=='github'?null:c.checkpoint===null?undefined:checkpointSchema.parse(c.checkpoint)
    const missed=(seen:unknown)=>previous===null?seen!==batch:previous!==undefined&&previous.limited!==true&&typeof seen==='number'&&seen<batch-1
    const rows=await this.#objects(c,state.after)
   for(const o of rows.objects)if(o.status==='current'&&missed(o.metadata.scan_batch))changes.push({object_key:o.object_key,source_id:o.source_id,semantic_hash:hash('coverage_removed'),metadata:o.metadata,evidence:[],status:'coverage_removed'})
   state.after=rows.next;complete=rows.next===null
  }else{
   const checkpoint=state.snapshot?null:checkpointSchema.parse(c.checkpoint)
   let page:Omit<GooglePage,'continuation'|'objects'>&{objects:(GoogleObject|GitHubObject)[];continuation:z.infer<typeof stateSchema>['providerCursor'];scanLimited?:boolean}
   if(config.provider==='github'){
    if(!this.options.github)throw new ComposioFailure('key_required')
    page=await githubPage(this.options.github,githubScopeSchema.parse(config.selection),config.accountId,state.providerCursor,state.anchor,signal)
   }else if(config.provider==='macos_mail'){
    if(!this.options.mail)throw new ComposioFailure('native_unavailable')
    page=await this.options.mail.page(macMailScopeSchema.parse(config.selection),state.providerCursor,state.anchor,signal).catch(async(error:unknown)=>{if(error instanceof ComposioFailure&&error.code==='snapshot_expired'&&!signal.aborted)await m.options.client.memory('source_connection',{action:'reset_sync',id,expected_epoch:c.fence.epoch});throw error})
   }else if(config.provider==='macos_calendar'){
    if(!this.options.local)throw new ComposioFailure('native_unavailable')
    page=await this.options.local.page(googleScopeSchema.parse(config.selection),signal)
   }else{
    if(!client||!provider)throw new ComposioFailure('key_required')
    const budget=createComposioBudget(signal,state.anchor),binding:GoogleBinding=bindingSchema.parse({toolkit:config.toolkit,userId:config.userId,accountId:config.accountId,authConfigId:config.authConfigId,identity:config.identity}),verified=await client.verify(binding,googleScopeSchema.parse(config.selection),budget)
    page=await provider.page(verified,state.providerCursor,budget,checkpoint?.historyId?{historyId:checkpoint.historyId}:null).catch(async(error:unknown)=>{if(error instanceof ComposioFailure&&['cursor_expired','snapshot_expired','history_too_large'].includes(error.code)&&!signal.aborted)await m.options.client.memory('source_connection',{action:'reset_sync',id,expected_epoch:c.fence.epoch});throw error})
   }
   if(!page.complete&&!page.objects.length&&canonicalJson(page.continuation)===canonicalJson(state.providerCursor))throw new ComposioFailure('no_progress')
   const grant=await this.#grant(c)
   for(const o of page.objects){
    // A body that could not be read must not retire one read earlier: this page has no better content, so the stored
    // object stays current. A later real body arrives as a normal change with a different hash and still replaces it.
    if(o.metadata.body_unavailable===true&&await this.#storedBody(c,o.key))continue
    const change=this.#change(c,o,batch);await m.setProcessingConsent(change.source_id,grant);changes.push(change)
   }
   state.providerCursor=page.continuation;state.nextCheckpoint={...page.checkpoint,fullAt:state.snapshot?state.anchor:checkpoint?.fullAt??state.anchor,...(PARTIAL_SCANS.has(config.provider)?{limited:page.scanLimited===true}:{})}
   if(page.complete){if(state.snapshot&&!(PARTIAL_SCANS.has(config.provider)&&!page.snapshot)){state.reconciling=true;state.after=null}else complete=true}
  }
  signal.throwIfAborted()
  await m.applySourcePage({fence:c.fence,batch_id:String(batch),page_id:hash(canonicalJson(c.continuation)),changes,pending_ids:state.providerCursor&&typeof state.providerCursor==='object'&&!Array.isArray(state.providerCursor)&&Array.isArray(state.providerCursor.pending)?state.providerCursor.pending.map(item=>hash('mail::'+z.object({id:z.string()}).parse(item).id)):[],continuation:complete?null:state,checkpoint:complete?state.nextCheckpoint:c.checkpoint,complete})
  if(complete&&config.provider==='github')this.#githubCovered.set(id,state.anchor)
  await m.options.client.memory('source_connection',{action:'sync_status',id,expected_epoch:c.fence.epoch,status:{attempt_at:Date.now(),complete_at:complete?Date.now():c.sync_status?.complete_at??null,error:null,failures:0,retry_at:config.provider==='github'?Date.now()+(complete?(this.#githubRescan.has(id)?0:this.#githubWatch.get(id)?.ok?GITHUB_RECONCILE:GITHUB_POLL):state.reconciling?0:GITHUB_PAGE):complete?Date.now()+60000:0}})
 }
 #change(c:SourceConnection,o:GoogleObject|GitHubObject,batch:number):ApplyPage['changes'][number]{
  const m=this.#memory(),source_id=connectorSourceId(c.namespace,c.fence.generation,o.key)
  const config=configSchema.parse(c.scope),sender=typeof o.metadata.sender==='string'?o.metadata.sender.trim().toLowerCase():''
  const address=/^(?:[^<>]*<)?([^<>\s]+@[^<>\s]+)>?$/.exec(sender)?.[1]
  const recipients=typeof o.metadata.recipients==='string'?[...o.metadata.recipients.matchAll(/[A-Za-z0-9.!#$%&'*+\/=?^_`{|}~-]+@[A-Za-z0-9.-]+/gu)].map(match=>match[0].toLowerCase()).slice(0,50):[]
  const ownMail=o.kind==='mail'&&Array.isArray(o.metadata.labels)&&o.metadata.labels.includes('SENT')&&config.provider==='composio'&&!!config.identity&&address===config.identity.toLowerCase()
  const evidence=o.status==='current'?[EvidenceRecordSchema.parse({id:m.prefix+'e:'+hash(source_id+':'+o.semanticHash),source_id,source_kind:o.kind,...(o.kind==='im'?{source_metadata:o.im}:ownMail?{source_metadata:{sender_id:address,account_id:config.identity!.toLowerCase(),provider:'gmail',...(typeof o.metadata.thread_id==='string'&&o.metadata.thread_id?{chat_id:o.metadata.thread_id}:{}),recipient_ids:recipients,...(sender.includes('<')?{sender_name:sender.slice(0,sender.indexOf('<')).trim().slice(0,120)}:{})}}:{}),locator:o.locator,raw_text:o.text,hash:hash(o.text),observed_at:o.observedAt,recorded_at:new Date().toISOString(),retention_until:o.retentionUntil,trust:'untrusted_external'})]:[]
  return {object_key:o.key,source_id,semantic_hash:o.semanticHash,metadata:{...o.metadata,scan_batch:batch},evidence,status:o.status}
 }
}
