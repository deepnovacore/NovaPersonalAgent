import type {PersonalMemoryResource} from '../src/memory/personal-memory.js'
import test,{type TestContext} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js'
import {SubstrateMemoryResource} from '../src/memory-substrate/resource.js'
import type {ModelGateway} from '../src/model/model-gateway.js'
import type {EntryRevision} from '../src/memory-substrate/store.js'

type DiaryResource=SubstrateMemoryResource & {configureDiary?:(settings:{enabled:boolean;timezone:string})=>void;diaries?:()=>Promise<{id:string;version:number;day:string;text:string}[]>}
for(const scenario of ['success','incorrect','revoke','disable','correct','revoke-before-send','revoke-while-listing'] as const)test(`diary uses yesterday authorized revisions and fences ${scenario}`,async t=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-diary-')),client=new MemoryLedgerClient(join(root,'memory.sqlite'))
 const yesterday=Date.parse('2026-10-22T10:00:00Z');t.mock.timers.enable({apis:['Date'],now:yesterday})
 let calls=0,release!:()=>void,started!:()=>void
 const gate=new Promise<void>(resolve=>{release=resolve}),ready=new Promise<void>(resolve=>{started=resolve})
 const gateway:ModelGateway={async *stream(){ /* complete only */ },async complete(request){
  if(request.usage?.operation==='diary'){
   calls++;const p=JSON.parse(request.prompt) as {items:{ref:string}[]};started();await gate
   return {text:JSON.stringify({paragraphs:[{text:scenario==='incorrect'?'预算3元':'预算3万元',refs:[p.items[0]!.ref]}]})}
  }
  return {text:JSON.stringify({entries:[{key:'budget',text:'预算3万元',topic:'预算',kind:'fact',due:null,direction:null,status:null,valid_until:null}]})}
 }}
 const resource:DiaryResource=new SubstrateMemoryResource({client,userId:'diary',gateway,model:'fixture',inputConsent:true,closeClient:false})
 try{
  assert.equal(typeof resource.configureDiary,'function');assert.equal(typeof resource.diaries,'function')
  await resource.open();await resource.remember({sourceId:'one',sessionId:'test',sequence:1,text:'预算3万元',occurredAt:new Date().toISOString(),confirmed:true});await resource.flush()
  resource.configureDiary({enabled:true,timezone:'Asia/Shanghai'});await resource.flush();assert.equal(calls,0,'no entries from the previous local day')
  t.mock.timers.setTime(Date.parse('2026-10-22T17:00:00Z'))
  if(scenario==='revoke-before-send'||scenario==='revoke-while-listing'){
   const read=client.memory.bind(client);let revoked=false
   t.mock.method(client,'memory',async(operation:Parameters<typeof client.memory>[0],value:Parameters<typeof client.memory>[1],options:Parameters<typeof client.memory>[2])=>{
    const result=await read(operation,value,options)
    if(!revoked&&operation===(scenario==='revoke-while-listing'?'diary_evidence':'diary_closed')){revoked=true;await resource.setProcessingConsent('one',resource.processingGrant(false,2))}
    return result
   })
  }
  resource.configureDiary({enabled:true,timezone:'Asia/Shanghai'})
  if(scenario==='revoke-before-send'||scenario==='revoke-while-listing'){release();await resource.flush();assert.equal(calls,0,'revoked inputs never reach the model');return}
  await ready
  if(scenario==='revoke')await resource.setProcessingConsent('one',resource.processingGrant(false,2))
  if(scenario==='disable')resource.configureDiary({enabled:false,timezone:'Asia/Shanghai'})
  if(scenario==='correct'){const entry=(await resource.list()).entries[0]!;await resource.correct(entry.id,entry.version,'预算4万元',{type:'conversation',ref:'correction',observed_at:new Date().toISOString()})}
  release();await resource.flush()
  const diaries=await resource.diaries();assert.equal(diaries.length,scenario==='success'?1:0)
  if(scenario==='success'){
   const diary=diaries[0]!;assert.equal(diary.day,'2026-10-22');assert.equal(diary.text,'预算3万元','citations stay out of the prose')
   assert.equal((await resource.list()).entries.length,1)
   assert.ok(!(await resource.recall('预算')).hits.some(hit=>hit.memoryId===diary.id))
   assert.ok(!resource.responseAdaptation().memoryContext?.text.includes(diary.id))
   await resource.forgetEntry(diary.id,diary.version);assert.deepEqual(await resource.diaries(),[]);assert.equal((await resource.recall('预算')).hits.length,1,'deleting the diary preserves source evidence')
   resource.configureDiary({enabled:true,timezone:'Asia/Shanghai'});await resource.flush();assert.equal(calls,1,'deletion is not regenerated')
   const rows=await client.memory('list',{include_history:true}) as EntryRevision[];assert.ok(rows.some(row=>row.kind==='diary'&&row.op==='tombstone'))
   await resource.close();const reopened=new SubstrateMemoryResource({client,userId:'diary',gateway,model:'fixture',inputConsent:true,closeClient:false})
   try{await reopened.open();reopened.configureDiary({enabled:true,timezone:'Asia/Shanghai'});await reopened.flush();assert.deepEqual(await reopened.diaries(),[]);assert.equal(calls,1,'tombstone prevents regeneration after reopening')}finally{await reopened.close()}
  }else{resource.configureDiary({enabled:true,timezone:'Asia/Shanghai'});await resource.flush();assert.equal(calls,1,'no immediate retry')}
  if(scenario==='incorrect'){for(let attempt=1;attempt<=4;attempt++){t.mock.timers.setTime(Date.parse('2026-10-22T17:00:00Z')+attempt*300001);resource.configureDiary({enabled:true,timezone:'Asia/Shanghai'});await resource.flush()}assert.equal(calls,3,'at most three generation attempts per day');assert.deepEqual(await resource.diaries(),[])}
 }finally{release?.();await resource.close();await client.close();t.mock.timers.reset();await rm(root,{recursive:true,force:true})}
})

test('host persists the diary switch and exposes diaries separately from generation memories',async()=>{
 const {PersonalAgentHost}=await import('../src/personal-agent/host.js'),{SuggestionPool}=await import('../src/core/suggestions.js')
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-diary-host-')),settings:{enabled:boolean;timezone:string}[]=[]
 const diary={id:'d',version:1,day:'2026-10-22',text:'derived diary'}
 const memory={configureDiary:(s:{enabled:boolean;timezone:string})=>settings.push(s),diaries:()=>Promise.resolve([diary])}
 const make=()=>new PersonalAgentHost({path:join(root,'personal.json'),userScope:'test',memory:()=>memory as unknown as PersonalMemoryResource,pool:new SuggestionPool(),evidence:()=>null})
 let host=make()
 try{
  await host.open();await host.refreshMemory();assert.equal(settings.at(-1)?.enabled,true)
  assert.deepEqual((host.snapshot().memory as {diaries?:unknown}).diaries,[diary])
  const result=await host.command({type:'personal.command',request_id:'off',method:'discovery.configure',params:{diary_enabled:false}}) as {ok:boolean};assert.equal(result.ok,true);assert.equal(settings.at(-1)?.enabled,false)
  await host.close();host=make();await host.open();await host.refreshMemory();assert.equal(settings.at(-1)?.enabled,false)
 }finally{await host.close();await rm(root,{recursive:true,force:true})}
})

test('diary calendar boundaries use the local date, stop at three days and never write today',async()=>{
 const {diaryDays,prepareDiary}=await import('../src/memory-substrate/diary.js')
 const row=(recorded_at:string)=>({entry_id:'e',revision:1,supersedes:null,kind:'fact',origin:'stated',written_by:'user_correction',evidence_refs:['ref'],entity_refs:[],content:{text:'fact'},valid_until:null,recorded_at,op:'add'}) as EntryRevision
 for(const [now,timezone,at,day] of [
  ['2024-03-01T01:00:00Z','UTC','2024-02-29T12:00:00Z','2024-02-29'],
  ['2026-03-09T05:00:00Z','America/New_York','2026-03-08T08:00:00Z','2026-03-08'],
  ['2026-10-22T17:00:00Z','Asia/Shanghai','2026-10-21T17:00:00Z','2026-10-22']
 ]){assert.equal(diaryDays(new Date(now!),timezone!)[0],day);assert.equal(prepareDiary([row(at!)],[],day!,new Date(now!),timezone!)?.day,day)}
 assert.deepEqual(diaryDays(new Date('2026-10-23T12:00:00Z'),'UTC'),['2026-10-22','2026-10-21','2026-10-20'])
})

interface Paragraph {text:string;refs:string[]}
type Items={ref:string;kind:string;text:string}[]
/** One ledger with a scripted diary model and an extractor that only keeps turns containing 预算. */
async function ledger(t:TestContext,write:(items:Items,prompt:string,system:string)=>Paragraph[]|string|Promise<Paragraph[]>){
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-diary-')),client=new MemoryLedgerClient(join(root,'memory.sqlite'))
 t.mock.timers.enable({apis:['Date'],now:Date.parse('2026-10-22T10:00:00Z')})
 const state={calls:0}
 const gateway:ModelGateway={async *stream(){ /* complete only */ },async complete(request){
  if(request.usage?.operation==='diary'){state.calls++;const reply=await write((JSON.parse(request.prompt) as {items:Items}).items,request.prompt,request.system??'');return {text:typeof reply==='string'?reply:JSON.stringify({paragraphs:reply})}}
  return {text:JSON.stringify({entries:request.prompt.includes('预算')?[{key:'budget',text:'预算3万元',topic:'预算',kind:'fact',due:null,direction:null,status:null,valid_until:null}]:[]})}
 }}
 const resource=new SubstrateMemoryResource({client,userId:'diary',gateway,model:'fixture',inputConsent:true,closeClient:false})
 await resource.open()
 t.after(async()=>{await resource.close();await client.close();t.mock.timers.reset();await rm(root,{recursive:true,force:true})})
 const say=async(sourceId:string,text:string)=>{await resource.remember({sourceId,sessionId:'test',sequence:1,text,occurredAt:new Date().toISOString(),confirmed:true});await resource.flush()}
 const at=async(now:string,names:{assistantName?:string;userName?:string}={})=>{t.mock.timers.setTime(Date.parse(now));resource.configureDiary({enabled:true,timezone:'UTC',...names});await resource.flush()}
 return {client,resource,state,say,at}
}

test('a diary may name its own date and a chat turn alone is enough material',async t=>{
 const l=await ledger(t,items=>[{text:'10月22日，你说想去海边走走，我也跟着期待起来。',refs:[items[0]!.ref]}])
 await l.say('chat','好想去海边走走')
 assert.equal((await l.resource.list()).entries.length,0,'nothing was extracted from the turn')
 await l.at('2026-10-23T09:00:00Z')
 assert.deepEqual((await l.resource.diaries()).map(d=>[d.day,d.text]),[['2026-10-22','10月22日，你说想去海边走走，我也跟着期待起来。']])
 assert.deepEqual(l.resource.diaryStatus(),{day:'2026-10-22',state:'written'})
})

test('an unsupported or uncited paragraph is dropped without losing the rest',async t=>{
 const l=await ledger(t,items=>[{text:'你花了900元。',refs:[items[0]!.ref]},{text:'来历不明。',refs:['zz']},{text:'你在想预算的事。',refs:[items[0]!.ref]}])
 await l.say('one','预算3万元');await l.at('2026-10-23T09:00:00Z')
 assert.deepEqual((await l.resource.diaries()).map(d=>d.text),['你在想预算的事。'])
})

test('missed days are written later, one per tick, and a deleted day stays deleted',async t=>{
 const l=await ledger(t,items=>[{text:'你跟我说了：'+items.at(-1)!.text,refs:[items.at(-1)!.ref]}])
 await l.say('a','第一天的话');t.mock.timers.setTime(Date.parse('2026-10-23T10:00:00Z'));await l.say('b','第二天的话')
 await l.at('2026-10-25T09:00:00Z');assert.deepEqual((await l.resource.diaries()).map(d=>d.day),['2026-10-23'])
 await l.at('2026-10-25T09:01:00Z');assert.deepEqual((await l.resource.diaries()).map(d=>d.day),['2026-10-23','2026-10-22'])
 const first=(await l.resource.diaries())[0]!;await l.resource.forgetEntry(first.id,first.version)
 await l.at('2026-10-25T09:30:00Z');assert.deepEqual((await l.resource.diaries()).map(d=>d.day),['2026-10-22']);assert.equal(l.state.calls,2)
 await l.at('2026-10-27T09:00:00Z');assert.equal(l.state.calls,2,'days outside the window are not backfilled')
})

for(const [name,reply,code] of [
 ['fenced and invalid',()=>'```json\n{"nope":1}\n```','invalid_output'],
 ['an invented amount',(items:Items)=>[{text:'你花了900元。',refs:[items[0]!.ref]}],'fact_mismatch'],
 ['a model error',()=>Promise.reject(Error('down')),'model_unavailable'],
] as const)test(`a failed diary reports a content-free reason: ${name}`,async t=>{
 const l=await ledger(t,reply);await l.say('one','预算3万元');await l.at('2026-10-23T09:00:00Z')
 assert.deepEqual(await l.resource.diaries(),[]);assert.deepEqual(l.resource.diaryStatus(),{day:'2026-10-22',state:code})
})

test('no material and unauthorized material are told apart without a model call',async t=>{
 const l=await ledger(t,()=>[]);await l.at('2026-10-23T09:00:00Z');assert.equal(l.resource.diaryStatus()?.state,'no_material')
 await l.say('one','随便聊聊');await l.resource.setProcessingConsent('one',l.resource.processingGrant(false,2))
 await l.at('2026-10-24T09:00:00Z');assert.equal(l.resource.diaryStatus()?.state,'unauthorized');assert.equal(l.state.calls,0)
})

for(const removal of ['delete','revoke','purge'] as const)test(`a diary disappears when one of its sources is removed: ${removal}`,async t=>{
 const l=await ledger(t,items=>[{text:'你跟我说了很多。',refs:items.map(item=>item.ref)}])
 await l.say('one','预算3万元');await l.say('two','好想去海边走走');await l.at('2026-10-23T09:00:00Z')
 assert.equal((await l.resource.diaries()).length,1)
 if(removal==='delete')await l.resource.forgetSource('two')
 if(removal==='revoke')await l.resource.setProcessingConsent('two',l.resource.processingGrant(false,2))
 if(removal==='purge'){const entry=(await l.resource.list()).entries[0]!;await l.resource.purgeEntry(entry.id,entry.version,'purge-1')}
 assert.deepEqual(await l.resource.diaries(),[])
 const live=(await l.client.memory('list',{include_history:true}) as EntryRevision[]).filter(row=>row.kind==='diary')
 if(removal==='delete')assert.equal(live.at(-1)?.op,'tombstone')
 if(removal==='purge')assert.deepEqual(live,[])
 await l.at('2026-10-23T10:00:00Z');assert.equal(l.state.calls,1,'the removed day is not written again')
})

test('the prompt speaks as the assistant, uses the names and keeps ledger ids away from the model',async t=>{
 let seen={prompt:'',system:''}
 const l=await ledger(t,(items,prompt,system)=>{seen={prompt,system};return [{text:'小舟今天提到预算。',refs:[items[0]!.ref]}]})
 await l.say('one','预算3万元');await l.at('2026-10-23T09:00:00Z',{assistantName:'阿星',userName:'小舟'})
 const prompt=JSON.parse(seen.prompt) as Record<string,unknown>
 assert.equal(prompt.assistant_name,'阿星');assert.equal(prompt.user_name,'小舟');assert.doesNotMatch(seen.prompt,/personal:/u);assert.match(seen.system,/第一人称/u)
})

test('an entry written before citations left the prose is shown without them',async()=>{
 const {diaryText}=await import('../src/memory-substrate/diary.js')
 assert.equal(diaryText('今天很好。 [personal:ab:x@1, personal:ab:y@12]\n\n[重要] 见面@3点 [a b@1]'),'今天很好。\n\n[重要] 见面@3点 [a b@1]')
})

test('a role revoked while the day is being prepared never reaches the model',async t=>{
 const systems:string[]=[]
 const l=await ledger(t,(items,_,system)=>{systems.push(system);return [{text:'我听你说起预算。',refs:[items[0]!.ref]}]})
 await l.say('one','预算3万元');await l.resource.setSoul('像海盗一样说话',undefined,'r1')
 const soul=(await l.client.memory('list',{}) as EntryRevision[]).find(row=>row.kind==='soul')!
 const evidence=(await l.client.memory('evidence',{ids:soul.evidence_refs}) as {source_id:string}[])[0]!
 const read=l.client.memory.bind(l.client);let revoked=false
 t.mock.method(l.client,'memory',async(operation:Parameters<typeof l.client.memory>[0],value:Parameters<typeof l.client.memory>[1],options:Parameters<typeof l.client.memory>[2])=>{
  const result=await read(operation,value,options)
  if(!revoked&&operation==='diary_evidence'){revoked=true;const grant=await read('source_grant',{source_id:evidence.source_id,action:'get'}) as {revision:number}|null;await read('source_grant',{source_id:evidence.source_id,expected_revision:grant?.revision??0,grant:l.resource.processingGrant(false,(grant?.revision??0)+1)})}
  return result
 })
 await l.at('2026-10-23T09:00:00Z');assert.equal(l.state.calls,0)
 await l.at('2026-10-23T09:10:00Z');assert.equal(l.state.calls,1);assert.doesNotMatch(systems[0]!,/海盗/u)
})

test('a busy day never hides the turns of another',async()=>{
 const {DatabaseSync}=await import('node:sqlite'),{initializeMemory,memoryOperation}=await import('../src/memory-substrate/store.js')
 const db=new DatabaseSync(':memory:'),prefix='personal:busy:';initializeMemory(db)
 const add=(id:string,observed_at:string)=>memoryOperation(db,'append_evidence',{id:prefix+id,source_id:prefix+id,source_kind:'conversation',locator:id,raw_text:'说了一句 '+id,hash:id,observed_at,recorded_at:observed_at,trust:'trusted_user'})
 add('first','2026-10-22T08:00:00.000Z')
 for(let i=0;i<520;i++)add('later'+String(i),new Date(Date.parse('2026-10-23T08:00:00Z')+i*1000).toISOString())
 const rows=memoryOperation(db,'diary_evidence',{source_prefix:prefix,from:'2026-10-21T00:00:00.000Z',to:'2026-10-24T00:00:00.000Z',days:['2026-10-22'],timezone:'UTC'}) as {id:string}[]
 assert.deepEqual(rows.map(row=>row.id),[prefix+'first']);db.close()
})

test('disconnecting or revoking a connection withdraws what came from it',async()=>{
 const {DatabaseSync}=await import('node:sqlite'),{initializeMemory}=await import('../src/memory-substrate/store.js'),{processingWithdrawn}=await import('../src/memory-substrate/source-state.js')
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const fence={connection_id:'c',generation:0,epoch:0,scope_revision:0}
 const connection=(state:string)=>db.prepare('INSERT OR REPLACE INTO source_connections VALUES(?,?)').run('c',JSON.stringify({fence,namespace:'n',state,scope:null,checkpoint:null,continuation:null,pending_ids:[],batch:0,completed_batch:0,deleting:[]}))
 const grant=(id:string,provider:string|null)=>db.prepare('INSERT OR REPLACE INTO source_grants VALUES(?,?)').run(id,JSON.stringify({revision:1,scope_revision:0,extraction_provider:provider,embedding_provider:null}))
 db.prepare('INSERT INTO source_objects VALUES(?,?,?,?)').run('c',0,'o',JSON.stringify({connection_id:'c',generation:0,object_key:'o',source_id:'s',semantic_hash:'h',metadata:{},current_evidence_ids:[],activation_revision:0,status:'current',observed_at:'2026-10-22T00:00:00Z'}))
 grant('s','model');connection('connected');assert.equal(processingWithdrawn(db,'s'),false)
 connection('paused');assert.equal(processingWithdrawn(db,'s'),false,'a pause stops syncing, not what was written')
 connection('disconnected');assert.equal(processingWithdrawn(db,'s'),true)
 connection('connected');grant('c',null);assert.equal(processingWithdrawn(db,'s'),true)
 db.close()
})

test('a purged diary leaves both host projections before any refresh',async()=>{
 const {PersonalAgentHost}=await import('../src/personal-agent/host.js'),{SuggestionPool}=await import('../src/core/suggestions.js')
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-diary-purge-'));let blocked=false
 const memory={configureDiary:()=>undefined,diaries:()=>blocked?Promise.reject(Error('blocked')):Promise.resolve([{id:'d',version:1,day:'2026-10-22',text:'private'},{id:'e',version:1,day:'2026-10-21',text:'other'}]),
  purgeEntry:()=>{blocked=true;return Promise.resolve({status:'incomplete',operation_id:'op',removed_entries:2,removed_evidence:0,removed_entry_ids:['d'],removed_evidence_ids:[],backup_cleanup:{status:'complete'}})}}
 const host=new PersonalAgentHost({path:join(root,'personal.json'),userScope:'test',memory:()=>memory as unknown as PersonalMemoryResource,pool:new SuggestionPool(),evidence:()=>null})
 try{
  await host.open();await host.refreshMemory();assert.equal(host.diaries().length,2)
  await host.command({type:'personal.command',request_id:'purge',method:'memory.purge',params:{id:'m',expected_version:1}})
  assert.deepEqual(host.diaries().map(row=>row.id),['e']);assert.doesNotMatch(JSON.stringify(host.snapshot().memory),/private/u)
 }finally{await host.close();await rm(root,{recursive:true,force:true})}
})

test('revoking a turn only a diary cites still tells the host',async t=>{
 const l=await ledger(t,items=>[{text:'你说想去海边走走。',refs:[items[0]!.ref]}])
 await l.say('chat','好想去海边走走');await l.at('2026-10-23T09:00:00Z');assert.equal((await l.resource.diaries()).length,1)
 let changes=0;l.resource.setOnChange(()=>{changes++})
 await l.resource.setProcessingConsent('chat',l.resource.processingGrant(false,2))
 assert.equal(changes,1);assert.deepEqual(await l.resource.diaries(),[])
})

test('a reason outlives the ticks that only find older, empty days',async t=>{
 const l=await ledger(t,()=>Promise.reject(Error('down')));await l.say('one','预算3万元')
 const failed={day:'2026-10-22',state:'model_unavailable'}
 await l.at('2026-10-23T09:00:00Z');assert.deepEqual(l.resource.diaryStatus(),failed)
 await l.at('2026-10-23T09:01:00Z');assert.deepEqual(l.resource.diaryStatus(),failed,'cooling down')
 await l.at('2026-10-23T09:10:00Z');await l.at('2026-10-23T09:20:00Z');assert.equal(l.state.calls,3)
 await l.at('2026-10-23T10:00:00Z');assert.deepEqual(l.resource.diaryStatus(),failed,'out of attempts')
 await l.say('two','随便聊聊');await l.resource.setProcessingConsent('two',l.resource.processingGrant(false,2))
 await l.at('2026-10-23T10:01:00Z');assert.deepEqual(l.resource.diaryStatus(),failed)
})

test('a written day is not followed by a claim that there was nothing to write',async t=>{
 const l=await ledger(t,items=>[{text:'你在想预算的事。',refs:[items[0]!.ref]}]);await l.say('one','预算3万元')
 await l.at('2026-10-23T09:00:00Z');await l.at('2026-10-23T09:01:00Z')
 assert.deepEqual(l.resource.diaryStatus(),{day:'2026-10-22',state:'written'})
})

async function soulGrant(l:Awaited<ReturnType<typeof ledger>>,read:typeof l.client.memory){
 const soul=(await read('list',{}) as EntryRevision[]).find(row=>row.kind==='soul')!,source=(await read('evidence',{ids:soul.evidence_refs}) as {source_id:string}[])[0]!
 const grant=await read('source_grant',{source_id:source.source_id,action:'get'}) as {revision:number}|null
 await read('source_grant',{source_id:source.source_id,expected_revision:grant?.revision??0,grant:l.resource.processingGrant(false,(grant?.revision??0)+1)})
}
for(const change of ['edit','clear','add','revoke'] as const)test(`a diary written under a role that changed meanwhile is discarded: ${change}`,async t=>{
 const l=await ledger(t,async items=>{
  if(l.state.calls===1){if(change==='revoke')await soulGrant(l,l.client.memory.bind(l.client));else await l.resource.setSoul(change==='clear'?'':'像诗人一样说话',undefined,'r2')}
  return [{text:'我听你说起预算。',refs:[items[0]!.ref]}]
 })
 await l.say('one','预算3万元');if(change!=='add')await l.resource.setSoul('像海盗一样说话',undefined,'r1')
 await l.at('2026-10-23T09:00:00Z');assert.equal(l.state.calls,1);assert.deepEqual(await l.resource.diaries(),[]);assert.equal(l.resource.diaryStatus()?.state,'stale')
 await l.at('2026-10-23T09:10:00Z');assert.equal((await l.resource.diaries()).length,1)
})

test('the ledger itself refuses a diary whose role was revoked just before the commit',async t=>{
 const l=await ledger(t,items=>[{text:'我听你说起预算。',refs:[items[0]!.ref]}])
 await l.say('one','预算3万元');await l.resource.setSoul('像海盗一样说话',undefined,'r1')
 const read=l.client.memory.bind(l.client);let revoked=false
 t.mock.method(l.client,'memory',async(operation:Parameters<typeof l.client.memory>[0],value:Parameters<typeof l.client.memory>[1],options:Parameters<typeof l.client.memory>[2])=>{
  if(!revoked&&operation==='commit_diary'){revoked=true;await soulGrant(l,read)}
  return read(operation,value,options)
 })
 await l.at('2026-10-23T09:00:00Z');assert.equal(revoked,true);assert.deepEqual(await l.resource.diaries(),[]);assert.equal(l.resource.diaryStatus()?.state,'stale')
})

test('withdrawing a connection refreshes the diary projections, and an unreadable ledger empties them',async()=>{
 const {PersonalAgentHost}=await import('../src/personal-agent/host.js'),{SuggestionPool}=await import('../src/core/suggestions.js')
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-diary-withdraw-')),diary={id:'d',version:1,day:'2026-10-22',text:'private'},other={...diary,id:'e',text:'other'}
 let rows=[diary,other],blocked=false
 const memory={configureDiary:()=>undefined,diaries:()=>blocked?Promise.reject(Error('blocked')):Promise.resolve(rows)}
 const host=new PersonalAgentHost({path:join(root,'personal.json'),userScope:'test',memory:()=>memory as unknown as PersonalMemoryResource,pool:new SuggestionPool(),evidence:()=>null})
 const connector={snapshot:()=>({}),command:()=>Promise.resolve({}),open:()=>Promise.resolve(),close:()=>Promise.resolve()}
 host.setConnectors(connector);host.setFeishu(connector)
 const run=(request_id:string,method:string)=>host.command({type:'personal.command',request_id,method,params:{id:'c'}})
 const shown=()=>[host.diaries().map(row=>row.id),((host.snapshot().memory as {diaries?:{id:string}[]}).diaries??[]).map(row=>row.id)]
 try{
  await host.open();await host.refreshMemory();assert.deepEqual(shown(),[['d','e'],['d','e']])
  rows=[other];assert.equal((await run('1','connector.disconnect') as {ok:boolean}).ok,true);assert.deepEqual(shown(),[['e'],['e']])
  rows=[];assert.equal((await run('2','feishu.disconnect') as {ok:boolean}).ok,true);assert.deepEqual(shown(),[[],[]])
  rows=[diary];await host.refreshMemory();assert.deepEqual(shown(),[['d'],['d']])
  blocked=true;assert.equal((await run('3','connector.consent') as {ok:boolean}).ok,true);assert.deepEqual(shown(),[[],[]])
 }finally{blocked=false;await host.close();await rm(root,{recursive:true,force:true})}
})

test('a new name reaches the diary as soon as it is saved',async()=>{
 const {PersonalAgentHost}=await import('../src/personal-agent/host.js'),{SuggestionPool}=await import('../src/core/suggestions.js')
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-diary-name-')),settings:{assistantName?:string;userName?:string}[]=[]
 const memory={configureDiary:(value:{assistantName?:string;userName?:string})=>settings.push(value),diaries:()=>Promise.resolve([])}
 const host=new PersonalAgentHost({path:join(root,'personal.json'),userScope:'test',memory:()=>memory as unknown as PersonalMemoryResource,pool:new SuggestionPool(),evidence:()=>null})
 try{
  await host.open();settings.length=0
  await host.command({type:'personal.command',request_id:'name',method:'identity.configure',params:{assistant_name:'阿星',user_name:'小舟'}})
  assert.deepEqual(settings.map(row=>[row.assistantName,row.userName]).at(-1),['阿星','小舟'])
 }finally{await host.close();await rm(root,{recursive:true,force:true})}
})
