import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdir,mkdtemp,rm,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {SubstrateMemoryResource} from '../src/memory-substrate/resource.js'
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js'
import {ComposioConnector} from '../src/connectors/composio/index.js'
import type {ModelGateway} from '../src/model/model-gateway.js'
import type {GitHubIssue,GitHubReader} from '../src/connectors/github/client.js'
import {githubQueries} from '../src/connectors/github/provider.js'
import {PERSONAL_SETTINGS_METHODS} from '../src/desktop/desktop-control.js'
import {personalCommandSchema} from '../src/personal-agent/contracts.js'
const iso=(offset=0)=>new Date(Date.now()+offset).toISOString()
const pull=(extra:Partial<GitHubIssue>={}):GitHubIssue=>({node_id:'PR1',number:1,title:'Synthetic parser change',body:'Reworks the tokenizer',state:'open',html_url:'https://github.com/o/r/pull/1',repository_url:'https://api.github.com/repos/o/r',comments:0,created_at:iso(-86400000),updated_at:iso(60000),user:{id:9,login:'bob',type:'User'},assignees:[],pull_request:{merged_at:null},...extra})
async function fixture(){
 const root=await mkdtemp(join(tmpdir(),'nova-github-sync-')),calls={model:0}
 const gateway:ModelGateway={async *stream(){ /* unused */ },complete(){calls.model++;return Promise.resolve({text:'{"entries":[]}'})}}
 const memory=new SubstrateMemoryResource({client:new MemoryLedgerClient(join(root,'memory.sqlite')),userId:'fixture',gateway,model:'fixture',conversationProviders:['chat']})
 const remote={user:{id:'7',login:'me'},review:[pull()],involved:[] as GitHubIssue[],incomplete:false}
 const github:GitHubReader={user:()=>Promise.resolve(remote.user),repos:()=>Promise.resolve({items:[{id:'o/r',name:'o/r'}],next:null}),comments:()=>Promise.resolve([]),events:()=>Promise.resolve([]),
  search:query=>{const q=githubQueries('me'),items=query.startsWith(q[4]!.query)?remote.review:query.startsWith(q[1]!.query)?remote.involved:[];return Promise.resolve({total_count:items.length,incomplete_results:remote.incomplete,items})}}
 const connector=new ComposioConnector({memory:()=>memory,client:null,github,onChange:()=>{ /* snapshot only */ },automatic:false})
 await memory.open();await connector.open()
 const {id}=await connector.command('connector.github_connect') as {id:string}
 const row=()=>connector.snapshot().connections.find(c=>c.id===id)!
 const sync=async()=>{do await connector.syncOnce(id);while(row().has_pending&&!row().error);await memory.flush()}
 const brief=()=>memory.dailyBriefEvidence({localDate:iso().slice(0,10),timezone:'UTC'})
 const objects=async()=>(await memory.options.client.memory('source_pending',{id}) as {objects:{status:string;source_id:string}[]}).objects
 return {root,memory,connector,github,remote,id,row,sync,brief,objects,calls,scope:{kind:'github',repos:[] as string[],pastDays:30},close:async()=>{await connector.close();await memory.close();await rm(root,{recursive:true,force:true})}}
}
test('review requests reach timeline and brief, leave when merged, and never enter ordinary memory',async()=>{
 const f=await fixture()
 try{
  assert.equal(f.connector.snapshot().github_available,true);assert.equal(f.row().identity,'me')
  assert.deepEqual(await f.connector.command('connector.scopes',{id:f.id}),{items:[{id:'o/r',name:'o/r'}],next:null})
  await assert.rejects(f.connector.command('connector.configure',{id:f.id,scope:{kind:'gmail',labels:['INBOX'],pastDays:1},processingConsent:true}),/scope_denied/)
  await f.connector.command('connector.configure',{id:f.id,scope:f.scope,processingConsent:true});await f.sync()
  assert.equal(f.row().error,null);assert.equal(f.row().scan_limited,false)
  const c=await f.memory.options.client.memory('source_connection',{action:'get',id:f.id}) as {sync_status:{retry_at:number}};assert(c.sync_status.retry_at>Date.now()+250000)
  // The fixture's item is updated a minute ahead so it falls after consent; synthesis reads only what already happened.
  f.remote.review=[pull({updated_at:iso()})];await f.sync()
  const entry=(await f.memory.timelineEvidence()).find(e=>e.source.provider==='github')!
  assert.equal(entry.group,'o/r#1');assert.equal(entry.relation,'addressed');assert.equal(entry.author.name,'bob')
  assert.deepEqual((await f.brief()).map(e=>e.locator),['https://github.com/o/r/pull/1'])
  assert.equal((await f.memory.sourceTags([entry.id]))[0]?.provider,'github')
  assert.equal((await f.memory.profileSources())[0]?.source?.project,'GitHub')
  assert.equal(f.calls.model,0,'no extraction call for issue text')
  const search=async()=>(await f.memory.recallSources('parser tokenizer',{consumer:'chat',scope:'any',limit:8,filter:{kind:'im',provider:'github'}})).hits
  assert.equal((await search())[0]?.evidence_id,entry.id)
  // My review was submitted and the pull request merged: the same object stays, no longer addressed to me.
  f.remote.review=[];f.remote.involved=[pull({state:'closed',pull_request:{merged_at:iso()},updated_at:iso()})];await f.sync()
  assert.deepEqual(await f.brief(),[]);assert.deepEqual(await f.memory.timelineEvidence(),[]);assert.deepEqual(await f.memory.timelineRetired([entry.id]),[entry.id],'a card citing the open version is withdrawn');assert.deepEqual((await f.objects()).map(o=>o.status),['current']);assert.equal(f.calls.model,0)
  assert.equal((await search()).length,1,'still searchable once merged')
 }finally{await f.close()}
})
test('an item that left the results is withdrawn, but not on a partial scan',async()=>{
 const f=await fixture()
 try{
  await f.connector.command('connector.configure',{id:f.id,scope:f.scope,processingConsent:false});await f.sync()
  f.remote.review=[];f.remote.incomplete=true;await f.sync();assert.deepEqual((await f.objects()).map(o=>o.status),['current']);assert.equal(f.row().scan_limited,true)
  f.remote.incomplete=false;await f.sync();assert.deepEqual((await f.objects()).map(o=>o.status),['current'],'one whole scan after a partial one is not proof')
  await f.sync();assert.deepEqual((await f.objects()).map(o=>o.status),['coverage_removed']);assert.equal(f.row().scan_limited,false)
  f.remote.review=[pull()];await f.sync();assert.deepEqual((await f.objects()).map(o=>o.status),['current'],'a returning item is current again')
  f.remote.review=[];await f.sync();assert.deepEqual((await f.objects()).map(o=>o.status),['current'],'missed once');f.remote.review=[pull()];await f.sync();f.remote.review=[];await f.sync();assert.deepEqual((await f.objects()).map(o=>o.status),['current'],'seen in between');await f.sync();assert.deepEqual((await f.objects()).map(o=>o.status),['coverage_removed'])
 }finally{await f.close()}
})
test('allowing processing withdraws nothing, does not promote the backlog, and keeps its time across scope edits',async()=>{
 const f=await fixture(),captured=()=>(f.row().scope as {captureAfter:string|null}).captureAfter
 try{
  f.remote.review=[pull({updated_at:iso(-3600000)})]
  await f.connector.command('connector.configure',{id:f.id,scope:f.scope,processingConsent:false});await f.sync();assert.equal(captured(),null)
  // Updated after the connection was made but before processing was allowed.
  f.remote.review=[pull({updated_at:iso()})];await f.sync();assert.deepEqual(await f.brief(),[],'no consent, no brief')
  await f.connector.command('connector.pause',{id:f.id})
  await f.connector.command('connector.consent',{id:f.id,processingConsent:true});const after=captured()!;assert(after)
  assert.equal(f.row().state,'paused');assert.deepEqual((await f.objects()).map(o=>o.status),['current'],'the local copy stays')
  await f.connector.command('connector.resume',{id:f.id});assert.deepEqual(await f.brief(),[]);assert.deepEqual(await f.memory.timelineEvidence(),[])
  const c=await f.memory.options.client.memory('source_connection',{action:'get',id:f.id}) as {sync_status:{retry_at:number}};assert(c.sync_status.retry_at<=Date.now(),'a change syncs at once')
  await f.sync();assert.deepEqual(await f.brief(),[],'updated before consent');assert.deepEqual(await f.memory.timelineEvidence(),[])
  f.remote.review=[pull({updated_at:iso()})];await f.sync();assert.equal((await f.brief()).length,1);assert.equal((await f.memory.timelineEvidence()).length,1)
  await f.connector.command('connector.consent',{id:f.id,processingConsent:true});assert.equal(captured(),after)
  await f.connector.command('connector.configure',{id:f.id,scope:{...f.scope,repos:['o/r']},processingConsent:true});assert.equal(captured(),after)
  await f.sync();await f.connector.command('connector.consent',{id:f.id,processingConsent:false});assert.equal(captured(),null);assert.deepEqual(await f.memory.timelineEvidence(),[]);assert.deepEqual((await f.objects()).map(o=>o.status),['current'])
  f.remote.review=[pull({updated_at:iso(1),title:'Changed while revoked'})];await f.sync();await f.connector.command('connector.consent',{id:f.id,processingConsent:true});assert.deepEqual(await f.brief(),[],'what changed while revoked is not promoted')
  // Captured under the first consent, then revoked and allowed again with no sync in between.
  await f.connector.command('connector.consent',{id:f.id,processingConsent:false});await f.connector.command('connector.consent',{id:f.id,processingConsent:true})
  f.remote.review=[pull({updated_at:iso()})];await f.sync();assert.equal((await f.brief()).length,1);assert.equal((await f.memory.timelineEvidence()).length,1);const [seen]=await f.memory.timelineEvidence()
  await f.connector.command('connector.consent',{id:f.id,processingConsent:false});await new Promise(done=>{setTimeout(done,2)});await f.connector.command('connector.consent',{id:f.id,processingConsent:true})
  assert.deepEqual(await f.brief(),[],'an earlier consent does not carry over');assert.deepEqual(await f.memory.timelineEvidence(),[]);assert.deepEqual(await f.memory.timelineEvidence([seen!.id]),[],'nor through a card that cites it')
 }finally{await f.close()}
})
test('a different account pauses the connection and deletion removes the local copy',async()=>{
 const f=await fixture()
 try{
  await f.connector.command('connector.configure',{id:f.id,scope:f.scope,processingConsent:true});await f.sync()
  f.remote.user={id:'8',login:'me'};await f.connector.syncOnce(f.id);assert.equal(f.row().state,'paused');assert.equal(f.row().error,'identity_mismatch')
  const second=await f.connector.command('connector.github_connect') as {id:string};assert.notEqual(second.id,f.id)
  await f.connector.command('connector.delete',{id:f.id});assert.deepEqual(await f.objects(),[]);assert.deepEqual(await f.memory.timelineEvidence(),[])
  assert.deepEqual((await f.memory.recallSources('parser tokenizer',{consumer:'chat',scope:'any',limit:8})).hits,[])
 }finally{await f.close()}
})
test('another account can neither list repositories, resume, configure nor finish a restored reconcile',async()=>{
 const f=await fixture()
 try{
  await f.connector.command('connector.configure',{id:f.id,scope:f.scope,processingConsent:true});await f.sync()
  // Stop exactly at the point where the pages are read and reconciling is next.
  for(let i=0;i<5;i++)await f.connector.syncOnce(f.id)
  const state=await f.memory.options.client.memory('source_connection',{action:'get',id:f.id}) as {continuation:{reconciling:boolean}|null};assert.equal(state.continuation?.reconciling,true)
  f.remote.user={id:'8',login:'me'};await f.connector.syncOnce(f.id);assert.equal(f.row().state,'paused');assert.equal(f.row().error,'identity_mismatch')
  for(const [method,extra] of [['scopes',{}],['resume',{}],['configure',{scope:f.scope,processingConsent:true}]] as const)await assert.rejects(f.connector.command('connector.'+method,{id:f.id,...extra}),/identity_mismatch/)
  assert.equal(f.row().state,'paused')
 }finally{await f.close()}
})
test('deleting forgets what was chosen and allowed, so reconnecting starts over',async()=>{
 const f=await fixture()
 try{
  await f.connector.command('connector.configure',{id:f.id,scope:f.scope,processingConsent:true});await f.sync()
  await f.connector.command('connector.delete',{id:f.id});assert.equal(f.row().scope,null);assert.equal(f.row().processing_allowed,false)
  assert.deepEqual(await f.connector.command('connector.github_connect'),{id:f.id});await assert.rejects(f.connector.command('connector.resume',{id:f.id}),/scope_denied/)
  await f.connector.command('connector.configure',{id:f.id,scope:f.scope,processingConsent:false});await f.sync();assert.equal(f.row().processing_allowed,false);assert.equal((await f.objects()).length,1);assert.deepEqual(await f.memory.timelineEvidence(),[])
 }finally{await f.close()}
})
test('a deletion that stops early is finished on the next start, choice and consent included',async()=>{
 const f=await fixture()
 try{
  await f.connector.command('connector.configure',{id:f.id,scope:f.scope,processingConsent:true});await f.sync()
  const memory=f.memory.options.client.memory.bind(f.memory.options.client)
  let stopped=false
  f.memory.options.client.memory=((operation,input,options)=>{
   if(stopped)return Promise.reject(Error('stopped'))
   stopped=operation==='source_connection'&&(input as {action?:string}).action==='delete_begin'
   return memory(operation,input,options)
  })
  await assert.rejects(f.connector.command('connector.delete',{id:f.id}),/stopped/);await f.connector.close()
  f.memory.options.client.memory=memory
  const next=new ComposioConnector({memory:()=>f.memory,client:null,github:f.github,onChange:()=>{ /* snapshot only */ },automatic:false});await next.open()
  const row=next.snapshot().connections.find(c=>c.id===f.id)!;assert.equal(row.scope,null);assert.equal(row.processing_allowed,false);assert.equal(row.state,'paused');assert.equal(row.has_pending,false)
  const grant=await memory('source_grant',{source_id:f.id,action:'get'}) as {extraction_provider:unknown;conversation_providers:unknown};assert.equal(grant.extraction_provider,null);assert.deepEqual(grant.conversation_providers,[])
  assert.deepEqual(await f.objects(),[]);await next.command('connector.github_connect');await assert.rejects(next.command('connector.resume',{id:f.id}),/scope_denied/);await next.close()
 }finally{await f.close()}
})
test('consent can be withdrawn while the editable memory files need repair',async()=>{
 const f=await fixture(),client=f.memory.options.client
 try{
  await f.connector.command('connector.configure',{id:f.id,scope:f.scope,processingConsent:true});await f.sync();await client.memory('enable_files',{})
  const entries=join(f.root,'memory.sqlite.memory','entries');await mkdir(entries,{recursive:true});await writeFile(join(entries,'broken.md'),'not a memory document')
  await assert.rejects(client.memory('list',{}))
  await f.connector.command('connector.consent',{id:f.id,processingConsent:false})
  assert.equal(f.row().processing_allowed,false);assert.equal(f.row().state,'connected');assert.equal((f.row().scope as {captureAfter:unknown}).captureAfter,null)
  for(const object of await f.objects())assert.equal((await client.memory('source_grant',{source_id:object.source_id,action:'get'}) as {extraction_provider:unknown}).extraction_provider,null,'every item is withdrawn, not only the connection')
 }finally{await f.close()}
})
test('without a token the connector is unavailable, and the command is allowlisted',async()=>{
 const f=await fixture()
 try{
  const bare=new ComposioConnector({memory:()=>f.memory,client:null,onChange:()=>{ /* none */ },automatic:false});await bare.open()
  assert.equal(bare.snapshot().github_available,false);await assert.rejects(bare.command('connector.github_connect'),/key_required/);await bare.close()
  assert(PERSONAL_SETTINGS_METHODS.includes('connector.github_connect'));assert.equal(personalCommandSchema.safeParse({type:'personal.command',request_id:'1',method:'connector.github_connect',params:{}}).success,true)
 }finally{await f.close()}
})
test('the notification feed triggers a scan when someone addresses me in a chosen repository; an unchanged feed does nothing and the periodic scan slows down',async t=>{
 t.mock.timers.enable({apis:['setTimeout','Date'],now:Date.now()})
 const root=await mkdtemp(join(tmpdir(),'nova-github-watch-'))
 const gateway:ModelGateway={async *stream(){ /* unused */ },complete(){return Promise.resolve({text:'{"entries":[]}'})}}
 const memory=new SubstrateMemoryResource({client:new MemoryLedgerClient(join(root,'memory.sqlite')),userId:'fixture',gateway,model:'fixture',conversationProviders:['chat']})
 const feed:{threads:{reason:string;repo:string;updated_at:string}[]|null}={threads:[]},seen:(string|null)[]=[];let searches=0
 const github:GitHubReader={user:()=>Promise.resolve({id:'7',login:'me'}),repos:()=>Promise.resolve({items:[],next:null}),comments:()=>Promise.resolve([]),events:()=>Promise.resolve([]),
  search:()=>{searches++;return Promise.resolve({total_count:0,incomplete_results:false,items:[]})},
  notifications:since=>{seen.push(since);const threads=feed.threads;return Promise.resolve(threads===null?{changed:false as const,interval:60}:{changed:true as const,since:'Fri, 11 Dec 2026 05:00:00 GMT',interval:60,threads})}}
 const connector=new ComposioConnector({memory:()=>memory,client:null,github,onChange:()=>{ /* snapshot only */ }})
 // Real I/O (the ledger) finishes between turns; mocked timers only move when told.
 // Bounded by real time (performance.now is not mocked), so a loaded machine gets as long as an idle one.
 const until=async(done:()=>boolean,ms:number)=>{const end=performance.now()+ms;while(!done()&&performance.now()<end)await new Promise(resolve=>setImmediate(resolve))}
 const advance=async(ms:number,done?:()=>boolean)=>{t.mock.timers.tick(ms);await until(done??(()=>false),done?10000:300)}
 try{
  await memory.open();await connector.open()
  const {id}=await connector.command('connector.github_connect') as {id:string}
  await connector.command('connector.configure',{id,scope:{kind:'github',repos:['o/r'],pastDays:30},processingConsent:true})
  const status=async()=>(await memory.options.client.memory('source_connection',{action:'get',id}) as {sync_status:{retry_at:number;complete_at:number|null}}).sync_status
  const scanned=async(after:number)=>{for(let i=0;i<30&&((await status()).complete_at??0)<=after;i++)await advance(3000)}
  await advance(1000,()=>searches>0);await scanned(0)
  assert.deepEqual(seen,[null],'the first ask carries no validator');const first=searches;assert.ok(first>0,'the first scan runs')
  const c={sync_status:await status()}
  assert.ok(c.sync_status.retry_at>Date.now()+14*60000,'with the feed answering, the periodic scan waits 15 minutes')
  feed.threads=[{reason:'mention',repo:'x/elsewhere',updated_at:iso()}];await advance(60000)
  assert.equal(searches,first,'activity outside the chosen repositories does not scan')
  feed.threads=[{reason:'mention',repo:'o/r',updated_at:iso(-3600000)}];await advance(60000)
  assert.equal(searches,first,'an unread thread the last scan already covered does not scan again')
  feed.threads=null;await advance(60000);assert.equal(searches,first,'an unchanged feed does not scan');assert.equal(seen.at(-1),'Fri, 11 Dec 2026 05:00:00 GMT','asked with If-Modified-Since')
  feed.threads=[{reason:'review_requested',repo:'O/R',updated_at:iso()}];const before=Date.now();await advance(60000,()=>searches>first);await scanned(before)
  assert.ok(searches>first,'a review request in a chosen repository scans at once')
 }finally{await connector.close();await memory.close();await rm(root,{recursive:true,force:true})}
})
