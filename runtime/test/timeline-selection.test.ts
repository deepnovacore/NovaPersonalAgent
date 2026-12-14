import {test} from 'node:test'
import assert from 'node:assert/strict'
import {selectTimelineEvidence,parseTimelineJson} from '../src/model/timeline-selection.js'
import {TIMELINE_SCREENING_ROWS as ROWS} from '../src/personal-agent/timeline-inputs.js'
// 201 messages exceed the local pass-through, so screening runs in batches of ROWS.
const STARTS=Array.from({length:Math.ceil(201/ROWS)},(_,i)=>String(i*ROWS))
import type {ModelGateway} from '../src/model/model-gateway.js'

test('transport wrappers are normalized without extracting embedded prose',()=>{
 const topics=[{title:'Update',refs:['e0']}]
 for(const text of [JSON.stringify(topics),JSON.stringify(JSON.stringify({topics})),'```json\n'+JSON.stringify({topics})+'\n```'])assert.deepEqual(parseTimelineJson(text,'topics'),{topics})
 assert.throws(()=>parseTimelineJson('Explanation before '+JSON.stringify({topics}),'topics'),SyntaxError)
})

test('screening reads every message, retains independent batch topics, and returns originals',async()=>{
 const inputs=Array.from({length:1200},(_,i)=>({id:String(i),version:'1',kind:'im',group:'chat'+i%8,text:'message '+i,observed_at:'2026-10-17T00:00:00Z'}))
 const read=new Set<string>();let calls=0
 const gateway={complete:(request:{prompt:string})=>{try{
  assert.ok((JSON.parse(request.prompt) as {output_schema?:unknown}).output_schema,'JSON-mode gateways also need the schema in the prompt');const {inputs:batch}=JSON.parse(request.prompt) as {inputs:{key:string;text:string}[]};calls++;batch.forEach(x=>read.add(x.text))
  return Promise.resolve({text:JSON.stringify({topics:[{title:'First topic',refs:[batch[0]!.key]},{title:'Latest update',refs:[batch.at(-1)!.key]}]})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'Asia/Shanghai'},new AbortController().signal)
 assert.equal(calls,Math.ceil(1200/ROWS));assert.equal(read.size,1200);assert.equal(result.length,2*Math.ceil(1200/ROWS))
 assert.ok(result.every(item=>inputs.some(original=>original===item)))
 assert.ok(result.some(item=>item.id==='1199'))
})
test('screening rejects references outside the batch rather than accepting invented evidence',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:String(i),version:'1',kind:'im',text:'message',observed_at:'2026-10-17T00:00:00Z'}))
 const gateway={complete:()=>{try{return Promise.resolve(({text:JSON.stringify({topics:[{title:'Invalid',refs:['invented']} ]})}))}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 await assert.rejects(selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal),/invalid_timeline_selection/)
})

test('screening repairs alternate reference fields once for JSON-mode providers',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:String(i),version:'1',kind:'im',text:'message',observed_at:'2026-10-17T00:00:00Z'}))
 let repairs=0
 const gateway={complete:(request:{prompt:string})=>{try{
  if(request.prompt.includes('上一轮格式未通过')){repairs++;return Promise.resolve({text:JSON.stringify({topics:[{title:'Grounded topic',refs:['e0']}]})});}
  assert.ok((JSON.parse(request.prompt) as {output_schema?:unknown}).output_schema)
  return Promise.resolve({text:JSON.stringify({topics:[{title:'Grounded topic',keys:['e0']}]})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(repairs,STARTS.length);assert.deepEqual(result.map(x=>x.id),STARTS)
})

test('screening topic indexes can retain more than sixteen related messages',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:String(i),version:'1',kind:'im',text:'message',observed_at:'2026-10-17T00:00:00Z'}))
 const gateway={complete:(request:{prompt:string})=>{try{
  const batch=(JSON.parse(request.prompt) as {inputs:{key:string}[]}).inputs
  return Promise.resolve({text:JSON.stringify({topics:[{title:'Repeated alerts and their recovery',refs:batch.slice(0,40).map(x=>x.key)}]})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(result.length,STARTS.reduce((sum,start)=>sum+Math.min(40,201-Number(start)),0));assert(result.some(x=>x.id==='39'))
})

test('a batch with extra grounded topics and provider metadata still reaches composition',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:String(i),version:'1',kind:'im',text:'message',observed_at:'2026-10-17T00:00:00Z'}))
 const gateway={complete:(request:{prompt:string})=>{try{
  const batch=(JSON.parse(request.prompt) as {inputs:{key:string}[]}).inputs
  return Promise.resolve({text:JSON.stringify({type:'json_object',topics:batch.slice(0,20).map(x=>({title:'Independent topic '.repeat(12),refs:[x.key],note:'unused metadata'}))})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(result.length,STARTS.reduce((sum,start)=>sum+Math.min(20,201-Number(start)),0));assert.ok(result.some(x=>x.id===STARTS.at(-1)))
})

test('large pools retain every selected original rather than silently truncating at 60000 characters',async()=>{
 const inputs=Array.from({length:500},(_,i)=>({id:String(i),version:'1',kind:'im',text:String(i).padEnd(1000,'x'),observed_at:'2026-10-17T00:00:00Z'}))
 let read=0
 const gateway={complete:(request:{prompt:string})=>{try{const batch=(JSON.parse(request.prompt) as {inputs:{key:string}[]}).inputs;read+=batch.length;return Promise.resolve({text:JSON.stringify({topics:[{title:'Batch topic',refs:batch.map(x=>x.key)}]})});}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(read,500);assert.equal(result.length,500)
 assert.ok(result.some(x=>Number(x.id)>=480),'late batches remain represented')
})

test('a transient batch failure retries only that batch once',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:String(i),version:'1',kind:'im',text:String(i),observed_at:'2026-10-17T00:00:00Z'}))
 const attempts=new Map<string,number>()
 const gateway={complete:(request:{prompt:string})=>{try{
  const body=request.prompt.split('\n上一轮')[0]!,first=((JSON.parse(body) as {inputs:{key:string;text:string}[]}).inputs)[0]!;const count=(attempts.get(first.text)??0)+1;attempts.set(first.text,count)
  if(first.text==='0'&&count===1)throw Error('temporary transport failure')
  return Promise.resolve({text:JSON.stringify({topics:[{title:'Update',refs:[first.key]}]})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(attempts.get('0'),2);assert.ok(STARTS.slice(1).every(start=>attempts.get(start)===1));assert.equal(result.length,STARTS.length)
})

test('composition batches keep all topics and shared updates within bounded requests',async()=>{
 const {timelineCompositionBatches}=await import('../src/model/timeline-selection.js')
 const inputs=Array.from({length:201},(_,i)=>({id:String(i),version:'1',kind:'im',text:String(i).padEnd(1000,'x'),observed_at:'2026-10-17T00:00:00Z'}))
 const topics=inputs.map(input=>({title:input.id,inputs:[input]}))
 topics.push({title:'Recovery',inputs:[inputs[0]!,inputs[200]!]})
 const batches=timelineCompositionBatches(topics)
 assert.equal(new Set(batches.flat(2).flatMap(topic=>topic.inputs.map(input=>input.id))).size,201)
 assert.ok(batches.every(batch=>batch.reduce((sum,topic)=>sum+topic.inputs.reduce((n,input)=>n+input.text.length,0),0)<=60000))
 assert.ok(batches.some(batch=>batch.some(topic=>topic.inputs.some(input=>input.id==='0')&&topic.inputs.some(input=>input.id==='200'))))
})

test('global topic reconciliation co-locates non-overlapping old plans and later completion',async()=>{
 const {reconcileTimelineTopics,timelineCompositionBatches}=await import('../src/model/timeline-selection.js')
 const old={id:'old',version:'1',kind:'im',group:'chat-a',text:'我会开通登录权限',observed_at:'2026-10-04T00:00:00Z'},done={...old,id:'done',group:'chat-b',text:'登录权限已开通并验证',observed_at:'2026-10-18T00:00:00Z'}
 const gateway={complete:()=>Promise.resolve({text:JSON.stringify({groups:[{members:['t0','t1']}]})})} as unknown as ModelGateway
 const result=await reconcileTimelineTopics(gateway,'fixture',[{title:'开通权限',inputs:[old]},{title:'权限开通完成',inputs:[done]}],{local_date:'2026-10-18',timezone:'UTC'},new AbortController().signal)
 assert.equal(result.length,1);assert.deepEqual(result[0]!.inputs.map(i=>i.id),['old','done']);assert.equal(timelineCompositionBatches(result)[0]![0]!.history_complete,true)
 // A non-compliant reply is asked for once more; a second failure keeps every topic independent instead of failing the briefing.
 let calls=0,degraded=0
 const invalid={complete:()=>{calls++;return Promise.resolve({text:JSON.stringify({groups:[{members:['t0','t9']}]})})}} as unknown as ModelGateway
 const fallback=await reconcileTimelineTopics(invalid,'fixture',[{title:'a',inputs:[old]},{title:'b',inputs:[done]}],{local_date:'2026-10-18',timezone:'UTC'},new AbortController().signal,undefined,()=>degraded++)
 assert.equal(calls,2);assert.equal(degraded,1);assert.deepEqual(fallback.map(topic=>topic.title),['a','b'])
 calls=0;degraded=0
 const repaired={complete:()=>Promise.resolve({text:JSON.stringify({groups:calls++?[]:[{members:['t0','t0']}]})})} as unknown as ModelGateway
 assert.equal((await reconcileTimelineTopics(repaired,'fixture',[{title:'a',inputs:[old]},{title:'b',inputs:[done]}],{local_date:'2026-10-18',timezone:'UTC'},new AbortController().signal,undefined,()=>degraded++)).length,2)
 assert.equal(calls,2);assert.equal(degraded,0,'a compliant retry is not a degradation')
})

test('a long index drops its excerpts, and topics left out of every group stay independent',async()=>{
 const {reconcileTimelineTopics}=await import('../src/model/timeline-selection.js')
 const topics=Array.from({length:300},(_,i)=>({title:'topic '+i,inputs:[{id:String(i),version:'1',kind:'im',group:'g'+(i%7),text:'正文 '.repeat(200)+i,observed_at:'2026-10-17T00:00:00Z'}]}))
 let prompt:Record<string,unknown>|undefined,degraded=0
 const gateway={complete:(request:{prompt:string})=>{prompt=JSON.parse(request.prompt) as Record<string,unknown>;return Promise.resolve({text:JSON.stringify({groups:[{members:['t3','t5']}]})})}} as unknown as ModelGateway
 const result=await reconcileTimelineTopics(gateway,'fixture',topics,{local_date:'2026-10-18',timezone:'UTC'},new AbortController().signal,undefined,()=>degraded++)
 assert.equal(degraded,0)
 assert.ok((prompt!.topics as Record<string,unknown>[]).every(row=>!('excerpts' in row)))
 assert.equal(result.length,299)
 assert.deepEqual(result[3]!.inputs.map(input=>input.id),['3','5'])
 assert.deepEqual(result[0]!.inputs.map(input=>input.id),['0'])
})

test('a merge keeps every other topic in its place',async()=>{
 const {reconcileTimelineTopics}=await import('../src/model/timeline-selection.js')
 const topics=Array.from({length:5},(_,i)=>({title:'topic '+i,inputs:[{id:String(i),version:'1',kind:'im',text:'message '+i,observed_at:'2026-10-17T00:00:00Z'}]}))
 const gateway={complete:()=>Promise.resolve({text:JSON.stringify({groups:[{members:['t3','t1']}]})})} as unknown as ModelGateway
 const result=await reconcileTimelineTopics(gateway,'fixture',topics,{local_date:'2026-10-18',timezone:'UTC'},new AbortController().signal)
 assert.deepEqual(result.map(topic=>topic.inputs.map(input=>input.id).sort().join('+')),['0','1+3','2','4'])
})

test('a topic index beyond the reconciliation budget composes every topic independently without a model call',async()=>{
 const {reconcileTimelineTopics}=await import('../src/model/timeline-selection.js')
 const topics=Array.from({length:513},(_,i)=>({title:'topic '+i,inputs:[{id:String(i),version:'1',kind:'im',text:'message '+i,observed_at:'2026-10-17T00:00:00Z'}]}))
 let calls=0,degraded=0
 const gateway={complete:()=>{calls++;return Promise.reject(Error('not called'))}} as unknown as ModelGateway
 const result=await reconcileTimelineTopics(gateway,'fixture',topics,{local_date:'2026-10-18',timezone:'UTC'},new AbortController().signal,undefined,()=>degraded++)
 assert.equal(result.length,513);assert.equal(calls,0);assert.equal(degraded,1)
})

test('screening offers reused topic titles as read-only hints without treating them as evidence',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:String(i),version:'1',kind:'im',text:'message '+i,observed_at:'2026-10-17T00:00:00Z'}))
 let prompt:(Record<string,unknown>|undefined)
 const gateway={complete:(request:{prompt:string})=>{try{
  prompt=JSON.parse(request.prompt) as Record<string,unknown>
  const batch=(prompt.inputs as {key:string}[])
  return Promise.resolve({text:JSON.stringify({topics:[{title:'New topic',refs:[batch[0]!.key]}]})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 await selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal,{hints:['旧主题','已完成事项']})
 assert.deepEqual(prompt?.existing_topics,['旧主题','已完成事项'])
})

test('a cached screening reply skips the model and an invalid reply is dropped and recomputed',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:String(i),version:'1',kind:'im',text:'message '+i,observed_at:'2026-10-17T00:00:00Z'}))
 const entries=new Map<string,{kind:'select';payload:unknown}>()
 let calls=0,hits=0,misses=0
 const stage={get:(key:string)=>entries.get(key),put:(key:string,_kind:'select',payload:unknown)=>{entries.set(key,{kind:'select',payload})},delete:(key:string)=>{entries.delete(key)},hit:()=>{hits++},miss:()=>{misses++}}
 const gateway={complete:()=>{calls++;return Promise.resolve({text:JSON.stringify({topics:[{title:'Model topic',refs:['e0']}]})})}} as unknown as ModelGateway
 await selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal,{stage})
 assert.equal(calls,STARTS.length,'a cold cache still screens every batch')
 assert.equal(misses,STARTS.length);assert.equal(entries.size,STARTS.length)
 calls=0
 const cached=await selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal,{stage})
 assert.equal(calls,0,'cached batches skip the model')
 assert.equal(hits,STARTS.length);assert.equal(cached.length,STARTS.length)

 for(const [key,entry] of entries)entries.set(key,{...entry,payload:{text:JSON.stringify({topics:[{title:'invented',refs:['outside']}]})}})
 calls=0
 const repaired=await selectTimelineEvidence(gateway,'fixture',inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal,{stage})
 assert.equal(calls,STARTS.length,'an invalid cached reply is discarded instead of trusted')
 assert.equal(repaired.length,STARTS.length)
})

test('screening and reconciliation replies survive a new local date and new reused-topic hints',async()=>{
 const {selectTimelineTopics,reconcileTimelineTopics}=await import('../src/model/timeline-selection.js')
 const entries=new Map<string,{kind:string;payload:unknown}>();let hits=0,misses=0
 const stage={get:(key:string)=>entries.get(key) as never,put:(key:string,kind:string,payload:unknown)=>{entries.set(key,{kind,payload})},delete:(key:string)=>{entries.delete(key)},hit:()=>{hits++},miss:()=>{misses++}}
 let calls=0
 const gateway={complete:(request:{prompt:string;usage?:{operation?:string}})=>{
  calls++
  const body=JSON.parse(request.prompt) as {output_schema?:unknown;inputs?:{key:string}[];topics?:{id:string}[]}
  // The PC gateway sends response_format json_object only, so the schema must stay in the prompt.
  assert.ok(body.output_schema,'JSON-mode providers read the schema from the prompt')
  if(request.usage?.operation==='select')return Promise.resolve({text:JSON.stringify({topics:[{title:'t',refs:body.inputs!.map(row=>row.key)}]})})
  return Promise.resolve({text:JSON.stringify({groups:body.topics!.map(topic=>({members:[topic.id]}))})})
 }} as unknown as ModelGateway
 const inputs=Array.from({length:240},(_,i)=>({id:String(i),version:'1',kind:'im',group:'chat',text:'message '+i,observed_at:'2026-10-17T00:00:00Z'}))
 const run=async(local_date:string,hints?:string[])=>{
  const topics=await selectTimelineTopics(gateway,'fixture',inputs,{local_date,timezone:'UTC'},new AbortController().signal,{stage,screen:true,...(hints?{hints}:{})})
  return reconcileTimelineTopics(gateway,'fixture',topics,{local_date,timezone:'UTC'},new AbortController().signal,stage)
 }
 await run('2026-10-17')
 const batches=Math.ceil(240/ROWS),firstCalls=calls;assert.equal(misses,batches+1,'every screening batch and one reconciliation')
 await run('2026-10-18',['an older topic'])
 assert.equal(calls,firstCalls,'a new day and a new hint spend no model call')
 assert.equal(hits,batches+1)
 const edited=inputs.map((input,i)=>i===0?{...input,text:'edited'}:input)
 await selectTimelineTopics(gateway,'fixture',edited,{local_date:'2026-10-18',timezone:'UTC'},new AbortController().signal,{stage,screen:true})
 assert.equal(calls,firstCalls+1,'only the batch whose text changed is screened again')
})

test('stage keys move with the recipe inputs but not with fields the caller leaves out',async()=>{
 const {timelineStageKey,TIMELINE_RECIPE_VERSION}=await import('../src/model/timeline-selection.js')
 const request={model:'m',system:'s'}
 assert.equal(timelineStageKey('select',request,{inputs:[1]}),timelineStageKey('select',request,{inputs:[1]}))
 assert.notEqual(timelineStageKey('select',request,{inputs:[1]}),timelineStageKey('select',request,{inputs:[2]}))
 assert.notEqual(timelineStageKey('select',request,{inputs:[1]}),timelineStageKey('reconcile',request,{inputs:[1]}))
 assert.notEqual(timelineStageKey('select',request,{inputs:[1]}),timelineStageKey('select',{...request,system:'s2'},{inputs:[1]}))
 assert.notEqual(timelineStageKey('select',request,{inputs:[1]}),timelineStageKey('select',{...request,model:'m2'},{inputs:[1]}))
 assert.match(TIMELINE_RECIPE_VERSION,/^timeline-recipe-\d+$/u)
})

test('a cold start asks for new groups only, so no reply can name a group that does not exist',async()=>{
 const {reconcileTimelineIncrement}=await import('../src/model/timeline-selection.js')
 const requests:{system:string;prompt:string;jsonSchema?:unknown}[]=[]
 const gateway={complete:(request:{system:string;prompt:string;jsonSchema?:unknown})=>{requests.push(request);return Promise.resolve({text:JSON.stringify({new_groups:[{members:['n0','n1']}]})})}} as unknown as ModelGateway
 const topics=[{title:'a',refs:['r0']},{title:'b',refs:['r1']}]
 const reply=await reconcileTimelineIncrement(gateway,'fixture',[],topics,[{topic:0,overlaps:[]},{topic:1,overlaps:[]}],id=>({at:'2026-10-01T00:00:00Z',chat:'c',text:id}),{local_date:'2026-10-18',timezone:'UTC'},new AbortController().signal)
 assert.deepEqual(reply,{attach:[],new_groups:[{members:['n0','n1']}]})
 const body=JSON.parse(requests[0]!.prompt) as Record<string,unknown>
 assert.equal('groups' in body,false)
 assert.equal('attach' in ((requests[0]!.jsonSchema as {properties:Record<string,unknown>}).properties),false)
 assert.ok(!requests[0]!.system.includes('attach'))
})
