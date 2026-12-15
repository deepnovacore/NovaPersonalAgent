import {test} from 'node:test'
import {TIMELINE_SCREENING_ROWS} from '../src/personal-agent/timeline-inputs.js'
import assert from 'node:assert/strict'
import {mkdtemp,rm,realpath,readFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import type {PersonalMemoryResource} from '../src/memory/personal-memory.js'
import type {TimelineInput} from '../src/personal-agent/timeline-brief.js'
import {GatewayPersonalWriter} from '../src/model/personal-writer.js'
import type {CompleteRequest} from '../src/model/model-gateway.js'
import {TimelineCache} from '../src/personal-agent/timeline-cache.js'

test('restart restores the saved account before presenting cached timeline without generation',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-account-restart-'));
 const input={id:'personal:restored',version:'1',kind:'im',text:'Release passed',observed_at:new Date().toISOString(),account_scope:'saved-account'};
 let calls=0;
 const memory={productSurfaces:true,timelineEvidence:()=>Promise.resolve([input])} as unknown as PersonalMemoryResource;
 const create=()=>{
  let account:string|undefined;
  const host=new PersonalAgentHost({path:join(dir,'state.json'),userScope:'local',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,generateTimeline:()=>{calls++;return Promise.resolve({cards:[{category:'Release',title:'Release passed',why_now:'A result was recorded',facts:[{text:input.text,quote:input.text,ref:input.id}],uncertainty:'',actions:[],refs:[input.id]}]})}});
  const connector={restore:()=>{account='saved-account';return Promise.resolve()},snapshot:()=>({account_id:account}),open:()=>Promise.reject(Error('network must not be needed')),close:()=>Promise.resolve(),command:()=>Promise.resolve(null)};
  host.setFeishu(connector);return host;
 };
 let host=create();
 try{
  await host.open({deferBackground:true});
  assert.equal((host.snapshot().feishu as {account_id?:string}).account_id,'saved-account');
  await host.refreshTimeline();await host.timeline.refresh();assert.equal(host.snapshot().timeline.cards.length,1);
  await host.close();host=create();await host.open({deferBackground:true});await host.refreshTimeline();
  assert.equal(host.snapshot().timeline.cards.length,1);assert.equal(calls,1,'restart reads the saved result without another model call');
 }finally{await host.close();await rm(dir,{recursive:true,force:true});}
})

test('host synthesizes ordinary signals without Life writes and revalidates conversation recipient and source withdrawal',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-host-'))
 let inputs:TimelineInput[]=[{id:'personal:test:ordinary',version:'v1',kind:'im',text:'Synthetic approval is pending',observed_at:new Date().toISOString(),relation:'participant'}],calls=0,understandingCalls=0
 const memory={productSurfaces:true,timelineEvidence:()=>Promise.resolve(inputs),canReadConversationEvidence:(_id:string,consumer:string)=>Promise.resolve(consumer==='allowed')} as unknown as PersonalMemoryResource
 const host=new PersonalAgentHost({path:join(dir,'state.json'),userScope:'local',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,understand:()=>{understandingCalls++;return Promise.resolve([])},generateTimeline:items=>{calls++;return Promise.resolve({cards:[{category:'Approval',title:'Review the approval',why_now:'Its current state needs checking',facts:[{text:'An approval is pending',quote:'approval is pending',ref:items[0]!.id}],uncertainty:'No deadline known',actions:[{label:'Draft a question',kind:'draft'}],refs:[items[0]!.id]}]})}})
 try{
  await host.open({deferBackground:true});assert.equal(calls,0)
  await host.refreshTimeline();assert.equal(calls,0)
  await host.timeline.refresh();assert.equal(calls,1)
  const card=host.snapshot().timeline.cards[0]!;assert.ok(card);assert.equal(host.snapshot().life.todos.length,0)
  const reference={kind:'timeline' as const,id:card.id,version:card.version}
  assert.equal(await host.timelineAuthorized(card.id,card.version,'wrong'),false)
  assert.equal(await host.timelineAuthorized(card.id,card.version,'allowed'),true)
  const context=await host.discussionContext([reference]);assert.equal(context.prepared?.trust,'untrusted_external');assert.deepEqual(context.prepared?.evidence_refs,[inputs[0]!.id])
  host.setConversationRuntime(()=>Promise.resolve({runTurn:()=>Promise.resolve({assistant:'Draft in this conversation'}),close:()=>Promise.resolve()}),()=>undefined)
  const action=await host.command({type:'personal.command',request_id:'draft-brief',method:'conversations.discuss',params:{text:'Draft here',references:[{...reference,interaction:'draft'}]}})
  assert.equal((action as {ok:boolean}).ok,true)
  await host.waitConversation('chat:main')
  assert.equal(understandingCalls,0,'briefing actions must not be interpreted as new todo commitments')
  assert.equal(host.snapshot().life.todos.length,0)
  await host.submitConversationText('chat:main','Remember to review my plan');await host.waitConversation('chat:main')
  assert.equal(understandingCalls,1,'ordinary user messages still reach understanding')
  inputs=[];await host.sourceChanged()
  const historical=host.snapshot().timeline.cards
  assert.equal(historical.length,1);assert.equal(historical[0]!.id,card.id)
  assert.equal(historical[0]!.sources_available,false);assert.equal(historical[0]!.historical,true)
  assert.equal(await host.timelineAuthorized(card.id,card.version,'allowed'),false)
  await assert.rejects(host.discussionContext([reference]),/stale_reference/)
  assert.equal(host.snapshot().life.todos.length,0)
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('host forwards checked batch progress only after reauthorizing original sources',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-host-progress-'))
 let allowed=true,finished=false,release!:()=>void
 const input={id:'personal:batch',version:'1',kind:'im',text:'Release passed',observed_at:new Date().toISOString()}
 const memory={productSurfaces:true,timelineEvidence:()=>{try{return Promise.resolve(allowed?[input]:[])}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as PersonalMemoryResource
 const host=new PersonalAgentHost({path:join(dir,'state.json'),userScope:'local',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,generateTimeline:async(_inputs,_context,_signal,progress)=>{
  const reply={cards:[{category:'Release',title:'Release passed',why_now:'A result was recorded',facts:[{text:input.text,quote:input.text,ref:input.id}],uncertainty:'',actions:[],refs:[input.id]}]}
  await progress?.(reply);finished=true;await new Promise<void>(resolve=>{release=resolve});allowed=false
  await progress?.(reply);return reply
 }})
 try{
  await host.open({deferBackground:true});await host.refreshTimeline();const run=host.timeline.refresh()
  for(let i=0;i<1000&&!finished;i++)await new Promise(resolve=>setTimeout(resolve,1))
  assert.equal(finished,true);assert.equal(host.snapshot().timeline.cards.length,1);assert.equal(host.snapshot().timeline.status,'working')
  const card=host.snapshot().timeline.cards[0]!
  release();await run
  const historical=host.snapshot().timeline.cards
  assert.equal(historical.length,1);assert.equal(historical[0]!.id,card.id)
  assert.equal(historical[0]!.sources_available,false,'revoked progress loses source access immediately, before another refresh')
  assert.equal(historical[0]!.historical,true)
  assert.throws(()=>host.timeline.discussion(card.id,card.version),/stale_reference/)
 }finally{release?.();await host.close();await rm(dir,{recursive:true,force:true})}
})

/** Screening/reconciliation/composition fixture shared by the cache wiring tests. */
const cacheGateway=()=>({completions:0,async *stream(){/* the writer only calls complete */},complete(request:CompleteRequest){
 const operation=request.usage?.operation??''
 if(operation.startsWith('select')){
  const body=JSON.parse(request.prompt) as {inputs:{key:string;text:string}[]}
  return Promise.resolve({text:JSON.stringify({topics:[{title:'batch '+body.inputs[0]!.text,refs:body.inputs.map(entry=>entry.key)}]})})
 }
 if(operation.startsWith('reconcile')){
  const body=JSON.parse(request.prompt) as {topics:{id:string}[]}
  return Promise.resolve({text:JSON.stringify({new_groups:body.topics.map(topic=>({members:[topic.id]}))})})
 }
 if(operation.startsWith('compose'))return Promise.resolve({text:JSON.stringify({cards:[]})})
 throw Error('unexpected timeline operation '+operation)
 }})

test('host opens, scopes and flushes the incremental timeline cache',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-host-cache-'))
 const inputs=Array.from({length:201},(_,i):TimelineInput=>({id:'m'+i,version:'1',kind:'im',text:'msg '+i,observed_at:new Date().toISOString()}))
 const memory={productSurfaces:true,timelineEvidence:()=>Promise.resolve(inputs)} as unknown as PersonalMemoryResource
 const scopes:string[]=[]
 const writer=new GatewayPersonalWriter({gateway:cacheGateway(),model:'fixture'})
 const host=new PersonalAgentHost({path:join(dir,'state.json'),userScope:'local',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,generateTimeline:(...args)=>{if(args[4])scopes.push(args[4].scope+':'+String(args[4].force));return writer.generateTimeline(...args)}})
 try{
  await host.open({deferBackground:true});await host.refreshTimeline();await host.timeline.refresh()
  assert.deepEqual(scopes,['local:true'],'a manual refresh passes the account scope and recomputes')
  await host.close()
  const saved=JSON.parse(await readFile(join(dir,'state.json.timeline-cache.json'),'utf8')) as {version:number;topics:{members:{id:string}[]}[];stages:unknown[]}
  assert.equal(saved.version,1)
  assert.equal(saved.topics.length,Math.ceil(201/TIMELINE_SCREENING_ROWS),'screening results were persisted through the host wiring')
  assert.ok(saved.stages.length>=3,'stage replies were flushed on close')
 }finally{await rm(dir,{recursive:true,force:true})}
})

test('a changed account scope clears the incremental timeline cache',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-host-scope-cache-'))
 const inputs=Array.from({length:201},(_,i):TimelineInput=>({id:'m'+i,version:'1',kind:'im',text:'msg '+i,observed_at:new Date().toISOString()}))
 const memory={productSurfaces:true,timelineEvidence:()=>Promise.resolve(inputs)} as unknown as PersonalMemoryResource
 const host=new PersonalAgentHost({path:join(dir,'state.json'),userScope:'local',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,generateTimeline:new GatewayPersonalWriter({gateway:cacheGateway(),model:'fixture'}).generateTimeline})
 let account='account-a'
 const connector={restore:()=>Promise.resolve(),snapshot:()=>({account_id:account}),open:()=>Promise.resolve(),close:()=>Promise.resolve(),command:()=>Promise.resolve(null)}
 host.setFeishu(connector)
 try{
  await host.open({deferBackground:true});await host.refreshTimeline();await host.timeline.refresh()
  assert.ok((JSON.parse(await readFile(join(dir,'state.json.timeline-cache.json'),'utf8')) as {topics:unknown[]}).topics.length>0)
  account='account-b';await host.refreshTimeline()
  await new Promise(resolve=>setTimeout(resolve,20))
  await host.close()
  const cleared=JSON.parse(await readFile(join(dir,'state.json.timeline-cache.json'),'utf8')) as {topics:unknown[];screened:unknown[]}
  assert.deepEqual(cleared.topics,[]);assert.deepEqual(cleared.screened,[])
 }finally{await rm(dir,{recursive:true,force:true})}
})

test('a model call that waited is always checked against current source access before it is sent; one that did not, only after a source event',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-host-dispatch-'))
 let allowed=true,reads=0,sent=0,refused:unknown
 const input={id:'personal:queued',version:'1',kind:'im',text:'Release passed',observed_at:new Date().toISOString()}
 const memory={productSurfaces:true,timelineEvidence:()=>{reads++;return Promise.resolve(allowed?[input]:[])}} as unknown as PersonalMemoryResource
 const reply={cards:[{category:'Release',title:'Release passed',why_now:'A result was recorded',facts:[{text:input.text,quote:input.text,ref:input.id}],uncertainty:'',actions:[],refs:[input.id]}]}
 const host=new PersonalAgentHost({path:join(dir,'state.json'),userScope:'local',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,generateTimeline:async(_inputs,_context,_signal,_progress,run)=>{
  // What the writer does around each call it sends.
  const call=async(waited=false)=>{await run!.beforeModelCall!(waited);sent++}
  const before=reads;await call();await call();assert.equal(reads,before,'nothing changed: no source is read again')
  // A source event while the next call waits its turn, with access unchanged: one recheck, and the call goes out.
  host.connectionChanged();await Promise.all([call(),call()]);assert.equal(reads,before+1);assert.equal(sent,4)
  // A call that waited its turn is checked even though no event arrived.
  await call(true);assert.equal(reads,before+2);assert.equal(sent,5)
  // Access withdrawn without any event (a paused folder, an expired retention) while the next call waits: it is never sent.
  allowed=false
  try{await call(true)}catch(error){refused=error}
  return reply
 }})
 try{
  await host.open({deferBackground:true});await host.refreshTimeline();await host.timeline.refresh()
  assert.match(String(refused),/processing_consent_required/);assert.equal(sent,5)
  assert.equal(host.snapshot().timeline.cards.length,0,'nothing from the refused run is published')
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('the timeline writer sends no model call that its pre-send check refuses',async()=>{
 const gateway=cacheGateway(),writer=new GatewayPersonalWriter({gateway,model:'fixture'})
 const pool:TimelineInput[]=[{id:'one',version:'1',kind:'im',text:'Release passed',observed_at:new Date().toISOString()}]
 let asked=0
 await assert.rejects(writer.generateTimeline(pool,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal,undefined,{scope:'local',force:false,beforeModelCall:()=>{asked++;return Promise.reject(Error('processing_consent_required'))}}))
 assert.ok(asked>0);assert.equal(gateway.completions,0)
})

test('a call that waited does not trust a check that began before it arrived, and a moved version alone does not touch the cache',async t=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-host-race-'))
 const clears=t.mock.method(TimelineCache.prototype,'clear'),forgets=t.mock.method(TimelineCache.prototype,'forget')
 let allowed=true,version='1',hold:Promise<void>|undefined,sent=0,late:unknown,moved:unknown
 const input={id:'personal:race',version:'1',kind:'im',text:'Release passed',observed_at:new Date().toISOString()}
 // A read answers with what was readable when it began, however long it takes.
 const memory={productSurfaces:true,timelineEvidence:()=>{const now=allowed?[{...input,version}]:[],gate=hold;hold=undefined;return gate?gate.then(()=>now):Promise.resolve(now)}} as unknown as PersonalMemoryResource
 const reply={cards:[{category:'Release',title:'Release passed',why_now:'A result was recorded',facts:[{text:input.text,quote:input.text,ref:input.id}],uncertainty:'',actions:[],refs:[input.id]}]}
 let stage=0
 const host=new PersonalAgentHost({path:join(dir,'state.json'),userScope:'local',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,generateTimeline:async(_inputs,_context,_signal,_progress,run)=>{
  const call=async(waited:boolean)=>{await run!.beforeModelCall!(waited);sent++}
  if(stage++===0){
   // A check is in flight (begun by a source event) when access is withdrawn without any event.
   let release!:()=>void;hold=new Promise<void>(resolve=>{release=resolve});host.connectionChanged()
   const early=call(false);await new Promise(resolve=>setImmediate(resolve));allowed=false
   const waited=call(true).catch(error=>{late=error});release();await early.catch(()=>undefined);await waited
  }else{
   // A rescan moved the version; the source is still readable.
   version='2';host.connectionChanged();try{await call(false)}catch(error){moved=error}
  }
  return reply
 }})
 try{
  await host.open({deferBackground:true});await host.refreshTimeline();await host.timeline.refresh()
  assert.match(String(late),/processing_consent_required/,'the call that waited was refused');assert.equal(sent,1,'only the call checked before the withdrawal went out')
  assert.deepEqual(forgets.mock.calls.map(call=>call.arguments[0]),[[input.id]],'a source that left is forgotten, and only it');assert.equal(clears.mock.callCount(),0,'the rest of the cache stays')
  allowed=true;await host.refreshTimeline();await host.timeline.refresh()
  assert.match(String(moved),/processing_consent_required/);assert.equal(forgets.mock.callCount(),1,'a moved version alone keeps the cache');assert.equal(clears.mock.callCount(),0)
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})
