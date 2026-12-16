import type {TestContext} from 'node:test'
import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm,realpath,readFile,writeFile,stat} from 'node:fs/promises'
import {readFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join,resolve as resolvePath} from 'node:path'
import {createHash} from 'node:crypto'
import {affirmsCompletion,TimelineBrief,type TimelineInput,type TimelineGenerator} from '../src/personal-agent/timeline-brief.js'
const input:TimelineInput={id:'message',version:'v1',kind:'im',text:'Synthetic node is still down',observed_at:'2026-10-17T01:00:00Z',relation:'participant'}
const reply={cards:[{category:'需要关注',title:'Check the node',why_now:'Repeated alert needs checking',facts:[{text:'The node is down',quote:'node is still down',ref:'message'}],uncertainty:'No recovery confirmed',actions:[{label:'Draft a question',kind:'draft' as const}],refs:['message']}]}
test('timeline uses ordinary evidence, caches across restart, and keeps a fact whose quote no longer matches without the quote',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-brief-'));let calls=0
 const make=()=>new TimelineBrief(join(dir,'timeline.json'),()=>{calls++;return Promise.resolve(reply)},()=>undefined)
 let brief=make()
 try{
  await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');assert.equal(calls,0,'update does not wait for generation')
  await brief.refresh();assert.equal(brief.snapshot().cards.length,1);assert.equal(calls,1)
  await brief.close();brief=make();await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');assert.equal(brief.snapshot().cards.length,1);assert.equal(calls,1)
  brief.update([{...input,version:'v2',text:'recovered'}],'2026-10-17','Asia/Shanghai');assert.equal(brief.snapshot().cards.length,1);assert.equal(brief.snapshot().cards[0]!.sources_available,true,'a message whose permission bookkeeping drifted is still the same message')
  await brief.refresh();assert.equal(brief.snapshot().cards.length,1,'a quote mismatch removes the quote, not the fact or the card')
  assert.equal(brief.snapshot().diagnostics?.quotes_dropped,1);assert.equal(brief.snapshot().diagnostics?.published,1)
  assert.equal(brief.snapshot().cards[0]!.facts[0]!.text,'The node is down');assert.equal(brief.snapshot().cards[0]!.facts[0]!.quote,undefined)
  brief.update([],'2026-10-17','Asia/Shanghai');assert.equal(brief.snapshot().cards.length,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})
test('a timeline cached before claim scope review is regenerated with unchanged sources',async(t)=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-claim-scope-')),path=join(dir,'timeline.json');let calls=0
 const make=()=>new TimelineBrief(path,()=>{calls++;return Promise.resolve(reply)},()=>undefined)
 let brief=make()
 try{
  await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');await brief.refresh();await brief.close()
  const saved=JSON.parse(await readFile(path,'utf8')) as Record<string,unknown>
  // Simulate a state written by the previous scope revision (state v1, no checkpoint).
  const key=createHash('sha256').update(JSON.stringify(['timeline-scope-v14','2026-10-17','Asia/Shanghai',[{id:'message',version:'v1'}]])).digest('hex')
  const disk:Record<string,unknown>={...saved,version:1,key,last_attempt:0};delete disk.checkpoint
  await writeFile(path,JSON.stringify(disk))
  brief=make();await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai')
  t.mock.timers.enable({apis:['setTimeout']});brief.startGeneration();t.mock.timers.tick(1000)
  assert.equal(brief.snapshot().status,'working','the old synthesis must be reviewed again even when its sources have not changed')
  await brief.refresh();assert.equal(calls,2)
 }finally{t.mock.timers.reset();await brief.close();await rm(dir,{recursive:true,force:true})}
})
test('timeline drops a late model result after revocation and close cancels non-cooperative generation',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-revoke-'));let release!:(value:typeof reply)=>void
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>new Promise(resolve=>{release=resolve}),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');const run=brief.refresh()
  while(!release)await new Promise(resolve=>setTimeout(resolve,1))
  brief.update([],'2026-10-17','Asia/Shanghai');release(reply);await run;assert.equal(brief.snapshot().cards.length,0)
  brief.update([input],'2026-10-17','Asia/Shanghai');release=undefined as unknown as typeof release;const hanging=brief.refresh()
  while(!release)await new Promise(resolve=>setTimeout(resolve,1))
  await brief.close();await hanging
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('briefing retains evidence time across days and omits static background or fabricated dates',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-time-cache-'))
 const card=reply.cards[0]!
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({cards:[
  {...card,temporal:{kind:'synthesis',dates:[]}},
  {...card,title:'Static background',temporal:{kind:'background',dates:[]}},
  {...card,title:'Invented date',temporal:{kind:'event',dates:[{role:'occurred',date:'2026-10-17',ref:input.id,quote:input.text}]}},
 ]}),()=>undefined)
 try{
  await brief.open();brief.update([{...input,observed_at:'2026-10-12T18:00:00Z'}],'2026-10-17','Asia/Shanghai');await brief.refresh()
  // The unverifiable date claim is dropped alone; its card falls back to the reported anchor.
  assert.deepEqual(brief.snapshot().cards.map(card=>card.title),['Check the node','Invented date']);assert.equal(brief.snapshot().cards[0]!.time.anchor_date,'2026-10-13')
  const invented=brief.snapshot().cards[1]!;assert.equal(invented.time.occurred_on,null);assert.equal(invented.time.anchor_basis,'reported');assert.equal(invented.time.anchor_date,'2026-10-13');assert.deepEqual(invented.temporal.dates,[])
  assert.equal(brief.snapshot().diagnostics?.date_claims_dropped,1)
  brief.update([{...input,observed_at:'2026-10-12T18:00:00Z'}],'2026-10-18','Asia/Shanghai');await brief.refresh()
  assert.equal(brief.snapshot().cards[0]!.time.anchor_date,'2026-10-13');assert.equal(brief.snapshot().cards[0]!.time.as_of,'2026-10-18')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('timeline distinguishes pending generation, timeout, and an actual empty result',async(t)=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-status-'))
 const controller=new AbortController();t.mock.method(AbortSignal,'timeout',()=>controller.signal)
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>new Promise(()=>{/* This fixture deliberately has no side effects. */}),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai')
  assert.equal(brief.snapshot().status,'queued')
  const run=brief.refresh();controller.abort(new DOMException('Timed out','TimeoutError'));await run
  assert.equal(brief.snapshot().status,'failed');assert.equal(brief.snapshot().error,'timeline_generation_timeout')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('superseded generation restarts after a minute instead of a five minute failure backoff or at once',async(t)=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-reschedule-'));let calls=0
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>++calls===1?new Promise(()=>{/* This fixture deliberately has no side effects. */}):Promise.resolve({cards:[]}),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');const old=brief.refresh()
  while(calls===0)await new Promise(resolve=>setImmediate(resolve))
  t.mock.timers.enable({apis:['setTimeout']});brief.startGeneration()
  brief.invalidate();brief.update([{...input,version:'v2'}],'2026-10-17','Asia/Shanghai');await old
  assert.equal(brief.snapshot().status,'queued');t.mock.timers.tick(1000)
  assert.equal(brief.snapshot().status,'queued','a run stopped by changed inputs is not restarted at once: changes often come in bursts')
  t.mock.timers.tick(60_000)
  assert.equal(brief.snapshot().status,'working','the superseding input starts a minute later')
  await brief.refresh();assert.equal(calls,2);assert.equal(brief.snapshot().status,'ready');assert.equal(brief.snapshot().cards.length,0)
 }finally{t.mock.timers.reset();await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('a stream of updates does not keep pushing a due run back',async(t)=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-burst-'))
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>new Promise(()=>{/* stays working */}),()=>undefined)
 try{
  await brief.open();t.mock.timers.enable({apis:['setTimeout']});brief.startGeneration()
  // A new message every half second: each update reschedules, but the first run's one-second timer must still fire.
  const arrived=[input]
  for(let i=0;i<6;i++){arrived.push({...input,id:'m'+i});brief.update([...arrived],'2026-10-17','Asia/Shanghai');t.mock.timers.tick(500)}
  assert.equal(brief.snapshot().status,'working','the run started within the burst instead of after it')
 }finally{t.mock.timers.reset();await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('old reports stay out of recent briefing while future deadlines remain, and memory discussions use original evidence',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-relevance-'))
 const old={...input,id:'old',observed_at:'2026-09-30T01:00:00Z',text:'2026-10-20 交付'}
 const memory={...input,id:'memory:stated',kind:'memory',evidence_refs:['original-evidence']}
 const base=reply.cards[0]!
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({cards:[
  {...base,title:'Old report',refs:['old'],facts:[{text:old.text,quote:old.text,ref:'old'}],temporal:{kind:'event',dates:[]}},
  {...base,title:'Future deadline',refs:['old'],facts:[{text:old.text,quote:old.text,ref:'old'}],temporal:{kind:'deadline',dates:[{role:'deadline',date:'2026-10-20',quote:old.text,ref:'old'}]}},
  {...base,title:'Future schedule',refs:['old'],facts:[{text:old.text,quote:old.text,ref:'old'}],temporal:{kind:'scheduled',dates:[{role:'scheduled',date:'2026-10-20',quote:old.text,ref:'old'}]}},
  {...base,title:'Saved context',refs:[memory.id],facts:[{text:memory.text,quote:memory.text,ref:memory.id}],temporal:{kind:'unknown',dates:[]}},
 ]}),()=>undefined)
 try{
  await brief.open();brief.update([old,memory],'2026-10-17','Asia/Shanghai');await brief.refresh()
  assert.deepEqual(brief.snapshot().cards.map(card=>card.title),['Future deadline','Future schedule','Saved context'])
  for(const card of brief.snapshot().cards.slice(0,2)){
   assert.equal(card.time.anchor_date,'2026-09-30');assert.equal(card.time.anchor_basis,'reported','planned dates retain cards even when their report anchor is outside the window')
  }
  const saved=brief.snapshot().cards[2]!;assert.deepEqual(brief.discussion(saved.id,saved.version).evidence_refs,['original-evidence'])
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('source rechecks keep published cards visible without cancelling synthesis',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-recheck-'));let release!:(value:typeof reply)=>void,signal:AbortSignal|undefined
 const brief=new TimelineBrief(join(dir,'timeline.json'),(_inputs,_context,current)=>{signal=current;return new Promise(resolve=>{release=resolve})},()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');const running=brief.refresh()
  while(!release)await new Promise(resolve=>setImmediate(resolve))
  brief.suspend();assert.equal(brief.snapshot().cards.length,0);assert.equal(signal!.aborted,false)
  brief.update([input],'2026-10-17','Asia/Shanghai');assert.equal(signal!.aborted,false)
  release(reply);await running;assert.equal(brief.snapshot().cards.length,1)
  brief.suspend();assert.equal(brief.snapshot().cards.length,1)
  brief.update([input],'2026-10-17','Asia/Shanghai');assert.equal(brief.snapshot().cards.length,1)
  brief.suspend();brief.update([],'2026-10-17','Asia/Shanghai');assert.equal(brief.snapshot().cards.length,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('more than six independent briefings survive storage and restart',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-many-'))
 const cards=Array.from({length:13},(_,i)=>({...reply.cards[0]!,title:['Billing reminder','Deploy window','Security patch','Vendor contract','Office move','Hiring plan','Budget review','Travel booking','Training course','Audit finding','Backup check','License renewal','Customer escalation'][i]!}))
 let brief=new TimelineBrief(join(dir,'timeline.json'),()=>{try{return Promise.resolve(({cards}))}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  assert.equal(brief.snapshot().cards.length,13)
  await brief.close();brief=new TimelineBrief(join(dir,'timeline.json'),()=>{try{return Promise.resolve(({cards:[]}))}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},()=>undefined)
  await brief.open();brief.update([input],'2026-10-17','UTC');assert.equal(brief.snapshot().cards.length,13)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('batch diagnostics survive persistence alongside the grounded cards',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-diagnostics-'))
 const diagnostics={input_count:1,selected_inputs:1,screened_topics:2,composition_batches:2,pending_batches:0,failed_batches:[{batch:1,reason:'invalid_evidence'}],stages:[{batch:0,phase:'compose' as const,received:2,accepted:1,dropped:{unsupported_quote:1}}],host_received:0,published:0,host_dropped:{}}
 let brief=new TimelineBrief(join(dir,'timeline.json'),()=>{try{return Promise.resolve(({...reply,diagnostics}))}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh();await brief.close()
  brief=new TimelineBrief(join(dir,'timeline.json'),()=>{try{return Promise.resolve(({cards:[]}))}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},()=>undefined);await brief.open();brief.update([input],'2026-10-17','UTC')
  assert.equal(brief.snapshot().diagnostics?.published,1)
  assert.deepEqual(brief.snapshot().diagnostics?.failed_batches,[{batch:1,reason:'invalid_evidence'}])
  assert.equal(brief.snapshot().diagnostics?.stages[0]?.dropped.unsupported_quote,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('checked batches survive timeouts and source withdrawal as history',async(t)=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-progress-'))
 const timeout=new AbortController();t.mock.method(AbortSignal,'timeout',()=>timeout.signal)
 let published=false
 const brief=new TimelineBrief(join(dir,'timeline.json'),async(_inputs,_context,_signal,progress)=>{
  await progress?.(reply);published=true;return new Promise(()=>{/* This fixture deliberately has no side effects. */})
 },()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');const run=brief.refresh()
  while(!published)await new Promise(resolve=>setImmediate(resolve))
  assert.equal(brief.snapshot().status,'working');assert.equal(brief.snapshot().cards.length,1)
  timeout.abort(new DOMException('Timed out','TimeoutError'));await run
  assert.equal(brief.snapshot().status,'failed');assert.equal(brief.snapshot().cards.length,1)
  brief.update([],'2026-10-17','UTC');assert.equal(brief.snapshot().cards.length,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('new messages do not starve an authorized generation; edits and revocation still cancel it',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-arrivals-'))
 let release!:(value:typeof reply)=>void,signal:AbortSignal|undefined
 const brief=new TimelineBrief(join(dir,'timeline.json'),(_inputs,_context,current)=>{signal=current;return new Promise(resolve=>{release=resolve})},()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');const run=brief.refresh()
  while(!release)await new Promise(resolve=>setImmediate(resolve))
  brief.update([input,{...input,id:'new-message'}],'2026-10-17','UTC')
  assert.equal(signal?.aborted,false)
  release(reply);await run;assert.equal(brief.snapshot().cards.length,1)
  const next=brief.refresh();while(signal?.aborted)await new Promise(resolve=>setImmediate(resolve))
  brief.update([{...input,version:'changed'}, {...input,id:'new-message'}],'2026-10-17','UTC')
  await next;assert.equal(brief.snapshot().cards.length,1);assert.equal(brief.snapshot().cards[0]!.sources_available,true)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('people tags retain only names grounded in the card sources and prose, and survive restart',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-people-'))
 const peer={...input,text:'林舟负责 Windows 复现，陈雨提供测试素材。'}
 const card={...reply.cards[0]!,title:'林舟与陈雨协作复现',facts:[{text:peer.text,quote:peer.text,ref:peer.id}],people:[
  {name:'林舟',quote:'林舟负责 Windows 复现',ref:peer.id},
  {name:'陈雨',quote:'陈雨提供测试素材',ref:peer.id},
  {name:'林舟',quote:peer.text,ref:peer.id},
  {name:'杜撰姓名',quote:peer.text,ref:peer.id},
  {name:'路人',quote:'路人负责',ref:'missing'},
 ]}
 const make=()=>new TimelineBrief(join(dir,'timeline.json'),()=>{try{return Promise.resolve(({cards:[card]}))}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},()=>undefined)
 let brief=make()
 try{
  await brief.open();brief.update([peer],'2026-10-17','Asia/Shanghai');await brief.refresh()
  assert.deepEqual(brief.snapshot().cards[0]!.people.map(p=>p.name),['林舟','陈雨'])
  await brief.close();brief=make();await brief.open();brief.update([peer],'2026-10-17','Asia/Shanghai')
  assert.deepEqual(brief.snapshot().cards[0]!.people.map(p=>p.name),['林舟','陈雨'])
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('source edits preserve all published cards while unavailable citations cannot be reused',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-independent-'))
 const other={...input,id:'other',version:'v1'}
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>{try{return Promise.resolve(({cards:[reply.cards[0]!,{...reply.cards[0]!,title:'Other issue',refs:['other'],facts:[{text:other.text,quote:other.text,ref:'other'}]}]}))}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},()=>undefined)
 try{
  await brief.open();brief.update([input,other],'2026-10-17','Asia/Shanghai');await brief.refresh()
  brief.update([input],'2026-10-17','Asia/Shanghai')
  assert.deepEqual(brief.snapshot().cards.map(c=>c.title),['Check the node','Other issue'])
  assert.deepEqual(brief.basis(),[{id:input.id,version:input.version}])
  brief.update([],'2026-10-17','Asia/Shanghai');assert.equal(brief.snapshot().cards.length,2);assert.deepEqual(brief.basis(),[])
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})


test('older policy results remain readable as historical results while awaiting regeneration',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-policy-')),path=join(dir,'timeline.json')
 const make=()=>new TimelineBrief(path,()=>{try{return Promise.resolve(reply)}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},()=>undefined)
 let brief=make()
 try{
  await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');await brief.refresh();await brief.close()
  const saved=JSON.parse(await readFile(path,'utf8')) as Record<string,unknown>;delete saved.perspective_revision;for(const card of saved.cards as Record<string,unknown>[]){delete card.artifact_scope;delete card.evidence_basis;delete card.policy_revision}await writeFile(path,JSON.stringify(saved))
  brief=make();await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai')
  assert.equal(brief.snapshot().cards.length,1);assert.equal(brief.snapshot().cards[0]!.historical,true)
  await brief.refresh();assert.equal(brief.snapshot().cards.length,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})


test('a colleague name may be grounded in sender metadata but not an unrelated name or bot',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-named-author-'))
 const peer={...input,text:'我已经完成复现。',author:{key:'peer',name:'林舟',kind:'person' as const,is_user:false}}
 const card={...reply.cards[0]!,title:'林舟已完成复现',facts:[{text:'林舟已完成复现。',quote:peer.text,ref:peer.id}],people:[{name:'林舟',quote:peer.text,ref:peer.id}]}
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>{try{return Promise.resolve(({cards:[card]}))}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},()=>undefined)
 try{
  await brief.open();brief.update([peer],'2026-10-17','Asia/Shanghai');await brief.refresh()
  assert.deepEqual(brief.snapshot().cards[0]!.people.map(person=>person.name),['林舟'])
  brief.update([{...peer,version:'v2',author:{...peer.author,name:'别人'}}],'2026-10-17','Asia/Shanghai');await brief.refresh()
  assert.deepEqual(brief.snapshot().cards[0]!.people,[])
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('midnight and later empty refreshes preserve authorized history without rewriting its as-of date',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-history-'));let generated=reply
 const make=()=>new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(generated),()=>undefined)
 let brief=make()
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  const original=brief.snapshot().cards[0]!
  brief.update([input],'2026-10-18','UTC')
  assert.deepEqual(brief.snapshot().cards,[original])
  generated={cards:[]};await brief.refresh();assert.deepEqual(brief.snapshot().cards,[original])
  await brief.close();brief=make();await brief.open();brief.update([input],'2026-10-19','UTC')
  assert.deepEqual(brief.snapshot().cards,[original]);assert.equal(brief.snapshot().cards[0]!.time.as_of,'2026-10-17')
  brief.update([input],'2026-10-19','Asia/Shanghai');assert.deepEqual(brief.snapshot().cards,[original]);assert.equal(brief.snapshot().cards[0]!.timezone,'UTC')
  brief.suspend();assert.equal(brief.snapshot().cards.length,1)
  brief.update([input],'2026-10-19','UTC');assert.equal(brief.snapshot().cards.length,1)
  brief.update([{...input,version:'changed'}],'2026-10-19','UTC');assert.equal(brief.snapshot().cards.length,1)
  await brief.refresh();assert.equal(brief.snapshot().cards.length,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('refresh adds independent cards and updates stable identities without erasing history whose citations are withdrawn',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-incremental-'))
 const other={...input,id:'other'},second={...reply.cards[0]!,title:'Second issue',refs:['other'],facts:[{text:other.text,quote:other.text,ref:'other'}]}
 let generated=reply
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(generated),()=>undefined)
 try{
  await brief.open();brief.update([input,other],'2026-10-17','UTC');await brief.refresh()
  const original=brief.snapshot().cards[0]!
  brief.update([input,other],'2026-10-18','UTC');generated={cards:[second]};await brief.refresh()
  assert.equal(brief.snapshot().cards.length,2)
  assert.deepEqual(brief.basis().map(ref=>ref.id).sort(),['message','other'])
  generated={cards:[{...reply.cards[0]!,why_now:'Updated grounded assessment'}]};await brief.refresh()
  assert.equal(brief.snapshot().cards.length,2)
  const updated=brief.snapshot().cards.find(card=>card.id===original.id)!
  assert.equal(updated.why_now,'Updated grounded assessment');assert.equal(updated.time.as_of,'2026-10-18')
  brief.update([other],'2026-10-19','UTC');generated={cards:[]};await brief.refresh()
  assert.deepEqual(brief.snapshot().cards.map(card=>card.title),['Check the node','Second issue']);assert.equal(brief.snapshot().cards[0]!.sources_available,false)
  brief.update([],'2026-10-19','UTC');assert.equal(brief.snapshot().cards.length,2)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('retained citations survive the generation selection cap and historical originals are not sent for synthesis',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-retained-'));let observed:readonly TimelineInput[]=[]
 const brief=new TimelineBrief(join(dir,'timeline.json'),(inputs)=>{observed=inputs;return Promise.resolve(reply)},()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  assert.deepEqual(brief.retainedEvidenceIds(),['message'])
  const newer=Array.from({length:5200},(_,i)=>({...input,id:'new-'+i}))
  brief.update([...newer,input],'2026-10-18','UTC');assert.equal(brief.snapshot().cards.length,1)
  brief.update([{...input,history_only:true}],'2026-10-25','UTC');await brief.refresh()
  assert.equal(brief.snapshot().cards.length,1);assert.equal(observed[0]!.id,'message','no historical-only generation')
  brief.update([{...input,history_only:true},newer[0]!],'2026-10-25','UTC');await brief.refresh()
  assert.deepEqual(observed.map(i=>i.id),['new-0']);assert.equal(brief.snapshot().cards.length,1)
  brief.update([],'2026-10-25','UTC');assert.equal(brief.snapshot().cards.length,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})


test('deleted originals leave durable history but cannot be discussed or sent for synthesis',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-deleted-'));let calls=0
 const make=()=>new TimelineBrief(join(dir,'timeline.json'),()=>{calls++;return Promise.resolve(reply)},()=>undefined)
 let brief=make()
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  const saved=brief.snapshot().cards[0]!
  brief.update([],'2026-10-19','UTC');await brief.refresh()
  assert.equal(calls,1);assert.equal(brief.snapshot().cards[0]!.title,saved.title)
  assert.equal(brief.snapshot().cards[0]!.sources_available,false)
  assert.throws(()=>brief.discussion(saved.id,saved.version),/stale_reference/)
  await brief.close();brief=make();await brief.open();brief.update([],'2026-10-20','UTC')
  assert.equal(brief.snapshot().cards[0]!.time.as_of,'2026-10-17')
  await brief.dismiss(saved.id);assert.equal(brief.snapshot().cards.length,0)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('historical cards remain isolated to their published account even after all sources are deleted',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-accounts-'))
 const access=(scope:string,refs:string[]=[])=>({scope,allowed:true,legacy_refs:refs})
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(reply),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC',access('account-a',[input.id]));await brief.refresh()
  brief.update([],'2026-10-18','UTC',access('account-b'));assert.equal(brief.snapshot().cards.length,0)
  brief.update([],'2026-10-18','UTC',access('account-a'));assert.equal(brief.snapshot().cards.length,1)
  brief.unavailable();assert.equal(brief.snapshot().cards.length,1);assert.equal(brief.snapshot().cards[0]!.sources_available,false)
  brief.invalidate();assert.equal(brief.snapshot().cards.length,1)
  brief.setAccess({...access('account-a'),allowed:false});assert.equal(brief.snapshot().cards.length,0)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('identical local-source cards and dismissals remain independent between account spaces',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-scoped-dismiss-'))
 const access=(scope:string)=>({scope,allowed:true,legacy_refs:[input.id]})
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(reply),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC',access('a'));await brief.refresh()
  const id=brief.snapshot().cards[0]!.id;await brief.dismiss(id)
  brief.update([input],'2026-10-18','UTC',access('b'));await brief.refresh()
  assert.equal(brief.snapshot().cards.length,1)
  brief.update([],'2026-10-19','UTC',access('a'));assert.equal(brief.snapshot().cards.length,0)
  brief.update([],'2026-10-19','UTC',access('b'));assert.equal(brief.snapshot().cards.length,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('a v1 state migrates to a v2 checkpoint idempotently and an unchanged checkpoint needs no model call',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-migrate-')),path=join(dir,'timeline.json');let calls=0
 const make=()=>new TimelineBrief(path,()=>{calls++;return Promise.resolve(reply)},()=>undefined)
 let brief=make()
 try{
  await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');await brief.refresh();await brief.close()
  const saved=JSON.parse(await readFile(path,'utf8')) as Record<string,unknown>,legacyKey=String(saved.key)
  const legacy:Record<string,unknown>={...saved,version:1,updated_at:'2026-10-18T00:00:00.000Z',last_attempt:0};delete legacy.checkpoint
  await writeFile(path,JSON.stringify(legacy))
  brief=make();await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai')
  assert.equal(brief.snapshot().cards.length,1)
  const id=brief.snapshot().cards[0]!.id
  await brief.dismiss(id)
  const migrated=JSON.parse(await readFile(path,'utf8')) as {version:number;checkpoint:{last_success_at:string|null;input_versions:{id:string;version:string}[];generation:string}}
  assert.equal(migrated.version,2)
  assert.equal(migrated.checkpoint.last_success_at,'2026-10-18T00:00:00.000Z','the migrated checkpoint keeps the last successful time')
  assert.deepEqual(migrated.checkpoint.input_versions,[{id:'message',version:'v1'}])
  assert.equal(migrated.checkpoint.generation,legacyKey)
  await brief.refresh({force:false});assert.equal(calls,1,'the migrated checkpoint matches the current inputs')
  await brief.close()
  // Re-opening an already migrated state is a no-op, not a second rewrite.
  brief=make();await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');await brief.refresh({force:false});assert.equal(calls,1)
  const again=JSON.parse(await readFile(path,'utf8')) as {version:number}
  assert.equal(again.version,2)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('unchanged automatic refreshes spend no model call and identical output never moves updated_at',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-skip-'))
 let generated:{cards:unknown[]}={cards:[reply.cards[0]!]},count=0
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>{count++;return Promise.resolve(generated as typeof reply)},()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  const first=brief.snapshot();assert.equal(count,1);assert.ok(first.updated_at)
  await brief.refresh({force:false});await brief.refresh({force:false})
  assert.equal(count,1,'an unchanged checkpoint is not re-synthesized')
  assert.equal(brief.snapshot().updated_at,first.updated_at)
  await brief.refresh()
  assert.equal(count,2,'a user refresh still asks the model')
  assert.equal(brief.snapshot().updated_at,first.updated_at,'an identical answer is not a real change')
  generated={cards:[{...reply.cards[0]!,title:'Check the node again'}]}
  await brief.refresh()
  assert.notEqual(brief.snapshot().updated_at,first.updated_at,'a changed card moves the briefing timestamp')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('incremental synthesis receives prior card summaries and only the changed input ids',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-delta-'))
 const contexts:{prior_cards?:{id:string;evidence_ids?:string[]}[];new_input_ids?:string[]}[]=[]
 const brief=new TimelineBrief(join(dir,'timeline.json'),(_inputs,context)=>{contexts.push(context);return Promise.resolve(reply)},()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  assert.deepEqual(contexts[0]!.new_input_ids,['message'],'the first synthesis treats every input as new')
  assert.equal(contexts[0]!.prior_cards,undefined)
  await brief.refresh({force:false});assert.equal(contexts.length,1)
  await brief.refresh()
  assert.equal(contexts[1]!.prior_cards?.length,1);assert.equal(contexts[1]!.prior_cards[0]!.id,brief.snapshot().cards[0]!.id)
  assert.deepEqual(contexts[1]!.prior_cards[0]!.evidence_ids,['message'],'prior cards carry the originals they were built from')
  assert.deepEqual(contexts[1]!.new_input_ids,[],'nothing changed since the checkpoint')
  brief.update([{...input,version:'v2',text:'The node recovered'}],'2026-10-17','UTC');await brief.refresh()
  assert.deepEqual(contexts[2]!.new_input_ids,['message'])
  assert.equal(contexts[2]!.prior_cards?.length,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('a delta revision keeps the published identity and an unknown prior id is not trusted',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-prior-id-'))
 const updated={...input,id:'node-2',version:'v1',text:'Node is still down again'}
 const card=(ref:string,quote:string,title:string)=>({...reply.cards[0]!,title,why_now:'The node was reported again',facts:[{text:'The node is down',quote,ref}],refs:[ref]})
 let generated:{cards:unknown[]}=reply
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(generated as typeof reply),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  const original=brief.snapshot().cards[0]!
  generated={cards:[{...card('node-2','Node is still down again','Check the node again'),prior_id:original.id}]}
  brief.update([input,updated],'2026-10-17','UTC');await brief.refresh()
  const cards=brief.snapshot().cards
  assert.equal(cards.length,1,'a revision updates the published card instead of adding a duplicate')
  assert.equal(cards[0]!.id,original.id);assert.equal(cards[0]!.title,'Check the node again')
  generated={cards:[{...card('node-3','Another node alert','Independent issue'),prior_id:'not-a-published-card'}]}
  brief.update([input,updated,{...updated,id:'node-3',text:'Another node alert'}],'2026-10-17','UTC');await brief.refresh()
  assert.equal(brief.snapshot().cards.length,2,'an unknown prior id falls back to a new grounded identity')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('a revision with no new evidence is dropped instead of rewriting a published conclusion',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-unsupported-revision-'))
 const updated={...input,id:'node-2',version:'v1',text:'Node is still down again'}
 let generated:{cards:unknown[]}=reply
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(generated as typeof reply),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  const original=brief.snapshot().cards[0]!
  // The revision keeps the previous original only; new node-2 evidence is never cited.
  generated={cards:[{...reply.cards[0]!,prior_id:original.id,title:'Check the node again'}]}
  brief.update([input,updated],'2026-10-17','UTC');await brief.refresh()
  const snapshot=brief.snapshot()
  assert.equal(snapshot.cards.length,1)
  assert.equal(snapshot.cards[0]!.title,original.title,'unchanged sources cannot justify a rewrite')
  assert.equal(snapshot.diagnostics?.host_dropped.unsupported_revision,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('a card that cites one published card plus new evidence keeps that card identity without prior_id',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-supersede-'))
 const updated={...input,id:'node-2',version:'v1',text:'Node is still down again'}
 let generated:{cards:unknown[]}=reply
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(generated as typeof reply),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  const original=brief.snapshot().cards[0]!
  generated={cards:[{...reply.cards[0]!,title:'Check the node again',why_now:'No recovery was reported again',facts:[{text:'The node is down',quote:'node is still down',ref:'message'},{text:'Still down',quote:'Node is still down again',ref:'node-2'}],refs:['message','node-2']}]}
  brief.update([input,updated],'2026-10-17','UTC');await brief.refresh()
  const cards=brief.snapshot().cards
  assert.equal(cards.length,1,'one overlapping published card makes the identity unambiguous')
  assert.equal(cards[0]!.id,original.id)
  assert.equal(cards[0]!.title,'Check the node again')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('snapshot separates active and archived cards and keeps the page key stable across source rechecks',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-counts-'))
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(reply),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  const before=brief.snapshot()
  assert.equal(before.active_count,1);assert.equal(before.archived_count,0);assert.equal(typeof before.pagination_key,'string')
  brief.update([],'2026-10-17','UTC')
  const after=brief.snapshot()
  assert.equal(after.active_count,0);assert.equal(after.archived_count,1,'withdrawn evidence is retained as archived history')
  assert.equal(after.pagination_key,before.pagination_key,'the page key follows the generation, not the recheck timestamp')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('refresh hands the cache, the current account scope and the force flag to the generator',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-run-options-'))
 const runs:{cache:unknown;scope:string;force:boolean}[]=[]
 const cache={open:()=>Promise.resolve(),beginRun:()=>({getTopics:()=>[],getScreened:()=>[],appendBatchResult:()=>undefined,getStage:()=>undefined,putStage:()=>undefined,deleteStage:()=>undefined,commit:()=>Promise.resolve()}),forget:()=>Promise.resolve(),clear:()=>Promise.resolve(),flush:()=>Promise.resolve()}
 const brief=new TimelineBrief(join(dir,'timeline.json'),(_inputs,_context,_signal,_progress,run)=>{if(run)runs.push({cache:run.cache,scope:run.scope,force:run.force});return Promise.resolve(reply)},()=>undefined,{cache})
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC',{scope:'account-a',allowed:true,legacy_refs:[input.id]})
  await brief.refresh()
  assert.equal(runs.length,1);assert.equal(runs[0]!.cache,cache);assert.equal(runs[0]!.scope,'account-a');assert.equal(runs[0]!.force,true)
  brief.update([{...input,version:'v2'}],'2026-10-17','UTC',{scope:'account-a',allowed:true,legacy_refs:[input.id]})
  await brief.refresh({force:false})
  assert.equal(runs.length,2);assert.equal(runs[1]!.force,false,'the scheduled path reads the cache')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('incremental cache counters default to zero and survive persistence',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-cache-counters-'))
 const diagnostics={input_count:1,selected_inputs:1,screened_topics:1,composition_batches:1,stages:[]}
 let brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({...reply,diagnostics}),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  assert.equal(brief.snapshot().diagnostics?.cache_reused_topics,0)
  assert.equal(brief.snapshot().diagnostics?.cache_reused_inputs,0)
  assert.equal(brief.snapshot().diagnostics?.cache_screened_inputs,0)
  assert.equal(brief.snapshot().diagnostics?.cache_stage_hits,0)
  assert.equal(brief.snapshot().diagnostics?.cache_stage_misses,0)
  await brief.close();brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({cards:[]}),()=>undefined)
  await brief.open();brief.update([input],'2026-10-17','UTC')
  assert.equal(brief.snapshot().diagnostics?.cache_stage_misses,0,'defaults are persisted, not stripped by the schema')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('the writer receives identities for every visible card beyond thirty two',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-all-identities-'))
 const inputs=Array.from({length:33},(_,i)=>({...input,id:'m'+i,text:'result '+i}))
 let calls=0
 const brief=new TimelineBrief(join(dir,'timeline.json'),(items,context)=>{
  if(calls++)assert.equal(context.prior_cards?.length,33)
  return Promise.resolve({cards:items.map(item=>({...reply.cards[0]!,title:item.text,refs:[item.id],facts:[{text:item.text,quote:item.text,ref:item.id}]}))})
 },()=>undefined)
 try{
  await brief.open();brief.update(inputs,'2026-10-17','UTC');await brief.refresh()
  assert.equal(brief.snapshot().cards.length,33)
  await brief.refresh({force:true});assert.equal(calls,2)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('version drift on a message keeps its card; a drifted file or memory does not; only really deleted messages retire cards',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-retire-'))
 const file:TimelineInput={id:'source:file',version:'f1',kind:'file',text:'Synthetic node is still down',observed_at:'2026-10-17T01:00:00Z'}
 const fileCard={...reply.cards[0]!,title:'File card',refs:['source:file'],facts:[{text:file.text,quote:file.text,ref:'source:file'}]}
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({cards:[reply.cards[0]!,fileCard]}),()=>undefined)
 try{
  await brief.open();brief.update([input,file],'2026-10-17','UTC');await brief.refresh()
  assert.equal(brief.snapshot().cards.length,2)
  brief.update([{...input,version:'fence-moved'},{...file,version:'f2'}],'2026-10-17','UTC')
  const byTitle=Object.fromEntries(brief.snapshot().cards.map(c=>[c.title,c.sources_available]))
  assert.equal(byTitle['Check the node'],true);assert.equal(byTitle['File card'],false)
  // A paused or re-authorized source leaves its messages out of the inputs; that alone never removes a card.
  brief.update([{...file,version:'f2'}],'2026-10-17','UTC')
  assert.equal(brief.snapshot().cards.length,2);assert.deepEqual(brief.missingMessageRefs(),[input.id])
  assert.equal(await brief.retire(new Set()),0);assert.equal(brief.snapshot().cards.length,2)
  assert.equal(await brief.retire(new Set([input.id])),1)
  assert.deepEqual(brief.snapshot().cards.map(c=>c.title),['File card'])
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('a quick source recheck does not flip cards to unavailable, so their buttons do not blink',async(t)=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-grace-'))
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(reply),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  t.mock.timers.enable({apis:['Date']})
  brief.suspend()
  const during=brief.snapshot().cards[0]!
  assert.equal(during.sources_available,true);assert.equal(during.sources_checking,false);assert.equal(during.historical,false)
  t.mock.timers.tick(5000)
  const slow=brief.snapshot().cards[0]!
  assert.equal(slow.sources_checking,true,'a slow recheck is shown as checking');assert.equal(slow.sources_available,false)
  brief.update([input],'2026-10-17','UTC')
  assert.equal(brief.snapshot().cards[0]!.sources_available,true)
 }finally{t.mock.timers.reset();await brief.close();await rm(dir,{recursive:true,force:true})}
})

const batchFixture=async(t:TestContext,body:(brief:TimelineBrief,more:(n:number)=>TimelineInput[],calls:()=>number)=>void)=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-batch-'));let calls=0
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>{calls++;return Promise.resolve(reply)},()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh();assert.equal(calls,1)
  t.mock.timers.enable({apis:['setTimeout','Date'],now:Date.now()});brief.startGeneration()
  body(brief,n=>Array.from({length:n},(_,i)=>({...input,id:'extra-'+i})),()=>calls)
 }finally{t.mock.timers.reset();await brief.close();await rm(dir,{recursive:true,force:true})}
}
test('scheduled synthesis ignores permission drift and waits hours for a trickle of new messages',async(t)=>{
 await batchFixture(t,(brief,more,calls)=>{
  brief.update([{...input,version:'fence-moved'}],'2026-10-17','UTC');t.mock.timers.tick(2*3600_000);assert.equal(calls(),1,'drift on a covered message never triggers')
  brief.update([input,...more(3)],'2026-10-17','UTC');t.mock.timers.tick(3600_000);assert.equal(calls(),1,'three messages do not run before the four-hour mark')
  assert.equal(brief.snapshot().status==='working',false)
 })
})
test('batches left over by the call budget resume a minute later, not after hours',async(t)=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-pending-'));let calls=0
 const pending={input_count:4,selected_inputs:4,screened_topics:2,composition_batches:2,pending_batches:1,failed_batches:[],stages:[],host_received:0,published:0,host_dropped:{}}
 // The second run covers only the original message: three new ones wait in a batch the budget did not reach.
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(++calls===2?{...reply,diagnostics:pending,completed_input_ids:[input.id]}:reply),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  brief.update([input,...['a','b','c'].map(id=>({...input,id}))],'2026-10-17','UTC');await brief.refresh();assert.equal(calls,2)
  assert.equal(brief.snapshot().diagnostics?.pending_batches,1)
  t.mock.timers.enable({apis:['setTimeout','Date'],now:Date.now()});brief.startGeneration()
  t.mock.timers.tick(30_000);assert.equal(brief.snapshot().status==='working',false,'not at once')
  t.mock.timers.tick(31_000);assert.equal(brief.snapshot().status,'working','three uncovered messages would otherwise wait four hours')
 }finally{t.mock.timers.reset();await brief.close();await rm(dir,{recursive:true,force:true})}
})
test('a month of a busy account (a state past 4 MB) still saves and runs',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-large-'));let calls=0
 const many=Array.from({length:6000},(_,i)=>({...input,id:'m'+i,version:'v'.repeat(400)+i}))
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>{calls++;return Promise.resolve(reply)},()=>undefined)
 try{
  await brief.open();brief.update(many,'2026-10-17','UTC');await brief.refresh()
  assert.equal(calls,1);assert.equal(brief.snapshot().status,'ready')
  assert.ok((await stat(join(dir,'timeline.json'))).size>4*1024*1024,'the fixture really is past the old limit')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})
test('a backlog that did not shrink waits the batch spacing instead of every minute',async(t)=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-stalled-'));let calls=0
 const pending={input_count:4,selected_inputs:4,screened_topics:2,composition_batches:2,pending_batches:1,failed_batches:[],stages:[],host_received:0,published:0,host_dropped:{}}
 // Every run leaves the same batch pending.
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>{calls++;return Promise.resolve({...reply,diagnostics:pending,completed_input_ids:[input.id]})},()=>undefined)
 try{
  await brief.open();brief.update([input,...['a','b','c'].map(id=>({...input,id}))],'2026-10-17','UTC')
  await brief.refresh({force:false});await brief.refresh({force:false});assert.equal(calls,2)
  t.mock.timers.enable({apis:['setTimeout','Date'],now:Date.now()});brief.startGeneration()
  t.mock.timers.tick(2*60_000);assert.equal(brief.snapshot().status==='working',false,'no retry every minute')
  t.mock.timers.tick(9*60_000);assert.equal(brief.snapshot().status,'working')
 }finally{t.mock.timers.reset();await brief.close();await rm(dir,{recursive:true,force:true})}
})
test('a first synthesis cut by the call budget also resumes a minute later',async(t)=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-pending-first-'));let calls=0
 const pending={input_count:4,selected_inputs:4,screened_topics:2,composition_batches:2,pending_batches:1,failed_batches:[],stages:[],host_received:0,published:0,host_dropped:{}}
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(++calls===1?{...reply,diagnostics:pending,completed_input_ids:[input.id]}:reply),()=>undefined)
 try{
  await brief.open();brief.update([input,...['a','b','c'].map(id=>({...input,id}))],'2026-10-17','UTC');await brief.refresh();assert.equal(calls,1)
  t.mock.timers.enable({apis:['setTimeout','Date'],now:Date.now()});brief.startGeneration()
  t.mock.timers.tick(30_000);assert.equal(brief.snapshot().status==='working',false,'no immediate rerun while the first synthesis is incomplete')
  t.mock.timers.tick(31_000);assert.equal(brief.snapshot().status,'working')
 }finally{t.mock.timers.reset();await brief.close();await rm(dir,{recursive:true,force:true})}
})
test('a batch of new messages triggers synthesis once the minimum spacing has passed',async(t)=>{
 await batchFixture(t,(brief,more)=>{
  t.mock.timers.tick(60_000);brief.update([input,...more(25)],'2026-10-17','UTC')
  t.mock.timers.tick(5*60_000);assert.equal(brief.snapshot().status==='working',false,'not before ten minutes since the last run')
  t.mock.timers.tick(6*60_000);assert.equal(brief.snapshot().status,'working')
 })
})

test('a card citing an input that is not there is the only reference failure that drops it',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-unknown-ref-'))
 const card=reply.cards[0]!
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({cards:[
  {...card,title:'Invented source',facts:[{text:'The node is down',quote:'node is still down',ref:'missing'}]},
  {...card,title:'Invented date source',temporal:{kind:'event',dates:[{role:'occurred',date:'2026-10-16',ref:'missing',quote:'昨天'}]}},
  {...card,title:'Loose quote',facts:[{text:'The node is down',quote:'paraphrased words',ref:'message'}]},
 ]}),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');await brief.refresh()
  assert.deepEqual(brief.snapshot().cards.map(card=>card.title),['Loose quote'])
  assert.equal(brief.snapshot().diagnostics?.host_dropped.unknown_reference,2);assert.equal(brief.snapshot().diagnostics?.quotes_dropped,1)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('companion fields: a malformed question is dropped alone, a closing needs host time showing the matter ended, and the opening is stored',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-companion-'))
 const card=reply.cards[0]!,ended={...input,id:'ended',text:'2026-10-15 发布已完成',observed_at:'2026-10-16T01:00:00Z'}
 let opening:unknown='先看看节点告警 e12'
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({opening,cards:[
  {...card,title:'Malformed question',question:{text:'Still down?',options:[{label:'Yes'}]},closing:'Done'},
  {...card,title:'Good question',refs:['second'],facts:[{text:'Second node down',quote:'Second node',ref:'second'}],question:{text:'Is the node still down (e3)?',options:[{label:'Still down'},{label:'Recovered'}]}},
  {...card,title:'Ended release',refs:['ended'],facts:[{text:'Release finished',quote:'发布已完成',ref:'ended'}],temporal:{kind:'event',dates:[{role:'occurred',date:'2026-10-15',ref:'ended',quote:'2026-10-15'}]},closing:'这件事已经收尾'},
 ]} as never),()=>undefined)
 try{
  await brief.open();brief.update([input,ended,{...input,id:'second',text:'Second node is down'}],'2026-10-17','Asia/Shanghai');await brief.refresh()
  const cards=new Map(brief.snapshot().cards.map(card=>[card.title,card]))
  assert.equal(cards.size,3,'no companion field can drop a card')
  assert.equal(cards.get('Malformed question')!.question,undefined);assert.equal(cards.get('Malformed question')!.closing,undefined,'an unknown-time matter cannot be closed')
  assert.equal(cards.get('Good question')!.question?.text,'Is the node still down?','internal ids are stripped from companion text')
  assert.equal(cards.get('Ended release')!.closing,'这件事已经收尾')
  assert.equal(brief.snapshot().opening,'先看看节点告警')
  opening={not:'a line'};await brief.refresh()
  assert.equal(brief.snapshot().opening,undefined,'a malformed opening never fails the batch; a finished synthesis without one clears the old line')
  assert.equal(brief.snapshot().cards.length,3)
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('only an affirmative statement supports completion: negations, plans, conditions and questions do not',()=>{
 const sentences=JSON.parse(readFileSync(resolvePath(import.meta.dirname,import.meta.dirname.includes('/dist/')?'../../..':'../..','tests/fixtures/personal-agent/v1/contract/completion.json'),'utf8')) as {affirms:string[];does_not_affirm:string[]}
 assert.ok(sentences.affirms.length>=6&&sentences.does_not_affirm.length>=18)
 for(const quote of sentences.affirms)assert.equal(affirmsCompletion(quote),true,quote)
 for(const quote of sentences.does_not_affirm)assert.equal(affirmsCompletion(quote),false,quote)
})

test('a closing claiming completion needs a cited quote that says so; a passed deadline only supports saying the date passed',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-closing-'))
 const card=reply.cards[0]!,started={...input,id:'started',text:'昨天开始联调',observed_at:'2026-10-16T01:00:00Z'},due={...input,id:'due',text:'10月10日截止提交',observed_at:'2026-10-09T01:00:00Z'}
 const pending={...input,id:'pending',text:'验收尚未完成，周五再试',observed_at:'2026-10-16T01:00:00Z'}
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({cards:[
  {...card,title:'Not yet done',refs:['pending'],facts:[{text:'Acceptance pending',quote:'验收尚未完成',ref:'pending'}],temporal:{kind:'ongoing',dates:[]},closing:'验收已完成'},
  {...card,title:'Started only',refs:['started'],facts:[{text:'Integration started',quote:'昨天开始联调',ref:'started'}],temporal:{kind:'event',dates:[{role:'started',date:'2026-10-15',ref:'started',quote:'昨天开始联调'}]},closing:'联调已经完成'},
  {...card,title:'Due passed, claims done',refs:['due'],facts:[{text:'Submission due',quote:'10月10日截止提交',ref:'due'}],temporal:{kind:'deadline',dates:[{role:'deadline',date:'2026-10-10',ref:'due',quote:'10月10日截止提交'}]},closing:'提交已完成'},
 ]} as never),()=>undefined)
 const brief2=new TimelineBrief(join(dir,'timeline2.json'),()=>Promise.resolve({cards:[
  {...card,title:'Due passed, says so',refs:['due'],facts:[{text:'Submission due',quote:'10月10日截止提交',ref:'due'}],temporal:{kind:'deadline',dates:[{role:'deadline',date:'2026-10-10',ref:'due',quote:'10月10日截止提交'}]},closing:'截止日已过'},
 ]} as never),()=>undefined)
 try{
  await brief.open();brief.update([started,due,pending],'2026-10-17','Asia/Shanghai');await brief.refresh()
  const cards=new Map(brief.snapshot().cards.map(item=>[item.title,item]))
  assert.ok(cards.get('Not yet done'),'only the closing goes, the card stays');assert.equal(cards.get('Not yet done')!.closing,undefined,'a negated completion is not a completion')
  assert.equal(cards.get('Started only')!.closing,undefined,'a start is not a completion')
  assert.equal(cards.get('Due passed, claims done')!.closing,undefined,'a passed deadline is not a completion')
  await brief2.open();brief2.update([due],'2026-10-17','Asia/Shanghai');await brief2.refresh()
  assert.equal(brief2.snapshot().cards[0]!.closing,'截止日已过')
 }finally{await brief.close();await brief2.close();await rm(dir,{recursive:true,force:true})}
})

test('the opening belongs to its account and its cards: another account, a hidden last card or withdrawn sources never show it',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-opening-'))
 const access=(scope:string,refs:string[]=[])=>({scope,allowed:true,legacy_refs:refs})
 let opening:string|undefined='先看看节点告警'
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({...reply,...(opening?{opening,opening_refs:['message']}:{})}),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC',access('account-a',[input.id]));await brief.refresh()
  assert.equal(brief.snapshot().opening,'先看看节点告警')
  // Account B has cards of its own but no opening of its own: A's line never appears there.
  const other={...input,version:'v-b'}
  opening=undefined;brief.update([other],'2026-10-17','UTC',access('account-b',[other.id]));await brief.refresh({force:true})
  assert.ok(brief.snapshot().cards.length>0);assert.equal(brief.snapshot().opening,undefined)
  // Back on A, after B's finished synthesis cleared the stored line, nothing stale shows either.
  brief.update([input],'2026-10-17','UTC',access('account-a',[input.id]));assert.equal(brief.snapshot().opening,undefined)
  opening='先看看节点告警';await brief.refresh({force:true});assert.equal(brief.snapshot().opening,'先看看节点告警')
  brief.unavailable();assert.equal(brief.snapshot().opening,undefined,'withdrawn sources hide the line with its cards')
  brief.update([input],'2026-10-17','UTC',access('account-a',[input.id]));assert.equal(brief.snapshot().opening,'先看看节点告警')
  await brief.dismiss(brief.snapshot().cards[0]!.id);assert.equal(brief.snapshot().opening,undefined,'hiding the last card it was written for hides it')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('an opening written for several cards leaves as soon as any one of them is hidden, and works without an account scope',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-opening-batch-'))
 const second={...input,id:'second',text:'Synthetic backup job failed'}
 const cardB={...reply.cards[0]!,title:'Check the backup',facts:[{text:'The backup failed',quote:'backup job failed',ref:'second'}],refs:['second']}
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({cards:[reply.cards[0]!,cardB],opening:'先看看节点告警',opening_refs:['message','second']} as never),()=>undefined)
 try{
  await brief.open();brief.update([input,second],'2026-10-17','UTC');await brief.refresh()
  assert.equal(brief.snapshot().cards.length,2);assert.equal(brief.snapshot().opening,'先看看节点告警')
  const node=brief.snapshot().cards.find(card=>card.title==='Check the node')!
  await brief.dismiss(node.id)
  assert.equal(brief.snapshot().cards.length,1);assert.equal(brief.snapshot().opening,undefined,'the line may be about the hidden card, so it goes')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('a hidden matter rewritten by a manual refresh under a new title keeps its id and stays hidden',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-hidden-'))
 let title='Check the node'
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({cards:[{...reply.cards[0]!,title}]} as never),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC');await brief.refresh()
  await brief.dismiss(brief.snapshot().cards[0]!.id);assert.equal(brief.snapshot().cards.length,0)
  title='The node outage, rewritten';await brief.refresh({force:true})
  assert.equal(brief.snapshot().cards.length,0,'no new id resurrects the hidden matter')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

for(const count of [3,1])test(`a new matter sharing only background with a hidden card is not hidden with it (${count} own source${count>1?'s':''})`,async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-hidden-background-'))
 const source=(id:string,text:string)=>({...input,id,text})
 const minutes=source('minutes','Meeting notes: purchase and office move'),buy=source('buy','Purchase order sent'),moves=['m1','m2','m3'].slice(0,count).map(id=>source(id,'Office move step '+id)),moveFacts=moves.slice(0,2)
 const fact=(item:TimelineInput)=>({text:item.text,quote:item.text,ref:item.id})
 const purchase={...reply.cards[0]!,title:'Purchase',facts:[fact(minutes),fact(buy)],refs:['minutes','buy']}
 const move={...reply.cards[0]!,title:'Office move',facts:[fact(minutes),...moveFacts.map(fact)],refs:['minutes',...moves.map(item=>item.id)]}
 let cards:unknown[]=[purchase]
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({cards} as never),()=>undefined)
 try{
  await brief.open();brief.update([minutes,buy],'2026-10-17','UTC');await brief.refresh()
  await brief.dismiss(brief.snapshot().cards[0]!.id);assert.equal(brief.snapshot().cards.length,0)
  // An incremental refresh: the meeting notes are shared background, the move is grounded in three new sources.
  cards=[purchase,move];brief.update([minutes,buy,...moves],'2026-10-17','UTC');await brief.refresh()
  assert.deepEqual(brief.snapshot().cards.map(card=>card.title),['Office move'],'the hidden purchase stays hidden, the move is shown')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('cards leave with the two-week window and take their dismissals with them, without resurrecting old dismissals',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-retire-')),path=join(dir,'timeline.json')
 const card=reply.cards[0]!,old={...input,id:'old',text:'Old node is down',observed_at:'2026-10-01T01:00:00Z'}
 let cards=[{...card,title:'Old card',refs:['old'],facts:[{text:'Old node down',quote:'Old node is down',ref:'old'}]},card]
 const brief=new TimelineBrief(path,()=>Promise.resolve({cards}),()=>undefined)
 try{
  await brief.open();brief.update([old,input],'2026-10-14','Asia/Shanghai');await brief.refresh()
  assert.equal(brief.snapshot().cards.length,2)
  const oldId=brief.snapshot().cards.find(card=>card.title==='Old card')!.id
  await brief.dismiss(oldId)
  cards=[card];brief.update([old,input],'2026-10-20','Asia/Shanghai');await brief.refresh()
  assert.deepEqual(brief.snapshot().cards.map(card=>card.title),['Check the node'])
  assert.equal(brief.snapshot().diagnostics?.cards_retired,1)
  const saved=JSON.parse(await readFile(path,'utf8')) as {cards:{id:string}[];dismissed:string[]}
  assert.ok(!saved.cards.some(card=>card.id===oldId),'the retired card leaves storage');assert.deepEqual(saved.dismissed,[],'its dismissal goes with it')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('more than 256 dismissals are all kept while their cards exist',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-dismiss-')),path=join(dir,'timeline.json')
 const inputs=Array.from({length:300},(_,i)=>({...input,id:'m'+i,text:'Synthetic node '+i+' is down'}))
 const brief=new TimelineBrief(path,()=>Promise.resolve({cards:inputs.map(item=>({...reply.cards[0]!,title:'Node '+item.id,refs:[item.id],facts:[{text:'Down',quote:item.text,ref:item.id}]}))}),()=>undefined)
 try{
  await brief.open();brief.update(inputs,'2026-10-17','Asia/Shanghai');await brief.refresh()
  const ids=brief.snapshot().cards.map(card=>card.id);assert.equal(ids.length,300)
  for(const id of ids)await brief.dismiss(id)
  assert.equal(brief.snapshot().cards.length,0,'the first dismissals are not cut off and resurrected')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('each card stores the newest source time of its verified references',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-observed-'))
 const note={...input,id:'memory:note',kind:'memory',text:'Saved note about the node',observed_at:'2026-10-17T03:00:00Z'}
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve({cards:[{...reply.cards[0]!,refs:['message','memory:note']}]}),()=>undefined)
 try{
  await brief.open();brief.update([{...input,source:{evidence_id:'message',type:'im',label:'Chat',observed_at:'2026-10-17T01:00:00Z'}},note],'2026-10-17','Asia/Shanghai');await brief.refresh()
  assert.equal((brief.snapshot().cards[0] as {observed_at?:string}).observed_at,'2026-10-17T03:00:00Z','an unlabelled reference still counts')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})

test('a run with no new input keeps the revisions it writes instead of dropping them as unsupported',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-force-revision-'))
 const input:TimelineInput={id:'m',version:'1',kind:'im',text:'Release passed',observed_at:'2026-10-31T00:00:00Z'}
 let round=0
 const generate:TimelineGenerator=async(_inputs,context)=>{
  round++
  const prior=context.prior_cards?.[0]
  return {cards:[{category:'Release',title:round===1?'Release passed':'Release passed review',why_now:'A result was recorded',facts:[{text:input.text,quote:input.text,ref:input.id}],uncertainty:'',actions:[],refs:[input.id],...(prior?{prior_id:prior.id}:{})}],revisions_resolved:true}
 }
 const brief=new TimelineBrief(join(dir,'timeline.json'),generate,()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-31','UTC');await brief.refresh()
  const first=brief.snapshot().cards;assert.equal(first.length,1)
  // A manual refresh with nothing new: the writer revises the published card.
  await brief.refresh({force:true})
  const after=brief.snapshot().cards
  assert.equal(after.length,1);assert.equal(after[0]!.id,first[0]!.id);assert.equal(after[0]!.title,'Release passed review')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})
test('after invalidate the timeline cannot tell which cards are current until its inputs are read again; an update with no inputs can',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-invalidate-loaded-'))
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>Promise.resolve(reply),()=>undefined)
 try{
  await brief.open();brief.update([input],'2026-10-17','Asia/Shanghai');await brief.refresh()
  assert.notEqual(brief.snapshotFor('local'),null)
  brief.invalidate();assert.equal(brief.snapshotFor('local'),null,'the inputs it dropped were not read as empty')
  brief.update([input],'2026-10-17','Asia/Shanghai');assert.notEqual(brief.snapshotFor('local'),null,'read again')
  brief.update([],'2026-10-17','Asia/Shanghai');assert.notEqual(brief.snapshotFor('local'),null,'a read that finds nothing is still a read')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})
test('a synthesis keeps its inputs retained while it runs, so one aging out of the window mid-run is not a withdrawal',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'timeline-pinned-'));let release:(value:Awaited<ReturnType<TimelineGenerator>>)=>void=()=>undefined,started:()=>void=()=>undefined
 const running=new Promise<void>(resolve=>{started=resolve})
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>{started();return new Promise(resolve=>{release=resolve})},()=>undefined)
 const fresh:TimelineInput={...input,id:'fresh',text:'Synthetic node restarted'}
 try{
  await brief.open();brief.update([input,fresh],'2026-10-17','Asia/Shanghai');const run=brief.refresh();await running
  assert.ok(brief.retainedEvidenceIds().includes('message'),'the host reads a retained message past the window')
  // The host's next read: 'message' is past the window but retained, so it still arrives and the run goes on.
  brief.update([input,fresh],'2026-10-17','Asia/Shanghai');assert.equal(brief.snapshot().status,'working')
  release(reply);await run
  assert.equal(brief.snapshot().cards.length,1);assert.ok(!brief.retainedEvidenceIds().includes('fresh'),'nothing stays pinned after the run')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})
