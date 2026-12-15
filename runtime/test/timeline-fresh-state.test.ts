import {test} from 'node:test'
import assert from 'node:assert/strict'
import {GatewayPersonalWriter} from '../src/model/personal-writer.js'
import type {CompleteRequest,GatewayCompletion,ModelGateway} from '../src/model/model-gateway.js'
import type {TimelineContext,TimelineInput} from '../src/personal-agent/timeline-brief.js'

const context:TimelineContext={local_date:'2026-10-17',timezone:'UTC'}
const input=(id:string,text:string,at:string):TimelineInput=>({id,version:'v1',kind:'im',text,observed_at:at,group:'chat'})
const card=(ref:string,quote:string,priorId?:string)=>({category:'Alert',title:'Node alert',why_now:'The node state changed',facts:[{text:'Node state',quote,ref}],uncertainty:'',actions:[],refs:[ref],...(priorId?{prior_id:priorId}:{})})

/** Replies by operation; `repair` lets a test choose what the stale-state repair returns. */
class StateGateway implements ModelGateway {
 readonly requests:CompleteRequest[]=[]
 constructor(private readonly options:{card:(request:CompleteRequest)=>unknown;repair?:(request:CompleteRequest)=>unknown}){}
 count(prefix:string){return this.requests.filter(request=>(request.usage?.operation??'').startsWith(prefix)).length}
 async *stream():AsyncIterable<never>{/* the writer only calls complete */}
 complete(request:CompleteRequest):Promise<GatewayCompletion>{
  this.requests.push(request)
  const operation=request.usage?.operation??''
  if(operation.startsWith('compose.repair'))return Promise.resolve({text:JSON.stringify({cards:[this.options.repair?.(request)??this.options.card(request)].flat()})})
  if(operation.startsWith('review')){const body=JSON.parse(request.prompt) as {cards:unknown[]};return Promise.resolve({text:JSON.stringify({cards:body.cards})})}
  if(operation.startsWith('compose'))return Promise.resolve({text:JSON.stringify({cards:[this.options.card(request)].flat()})})
  throw Error('unexpected timeline operation '+operation)
 }
}

test('identical routine alerts of one day fold into their first copy with a count',async()=>{
 const inputs=[...['00','01','02'].map((hour,i)=>({...input('d'+i,'disk usage alert on node-7',`2026-10-17T${hour}:00:00Z`),relation:'system' as const})),input('u1','unrelated project update','2026-10-17T03:00:00Z')]
 const gateway=new StateGateway({card:request=>{const body=JSON.parse(request.prompt) as {inputs:{key:string;text:string}[]};return card(body.inputs[0]!.key,body.inputs[0]!.text)}})
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,context,new AbortController().signal)
 assert.equal(result.diagnostics?.notifications_folded,2)
 const compose=gateway.requests.find(request=>(request.usage?.operation??'')==='compose')!
 const body=JSON.parse(compose.prompt) as {inputs:{key:string;text:string;similar_notifications?:{count:number}}[]}
 assert.equal(body.inputs.length,2,'one copy of the repeated alert plus the unrelated message')
 const repeated=body.inputs.find(entry=>entry.text==='disk usage alert on node-7')
 assert.equal(repeated?.similar_notifications?.count,2,'the kept copy carries how many more alerts it stands for')
 assert.ok(result.completed_input_ids?.includes('d2'),'a folded copy counts as covered')
})

test('the same alert on different days still folds into its newest copy at writing time',async()=>{
 const inputs=[...['15','16','17'].map((day,i)=>({...input('d'+i,'disk usage alert on node-7',`2026-10-${day}T00:00:00Z`),relation:'system' as const})),input('u1','unrelated project update','2026-10-17T03:00:00Z')]
 const gateway=new StateGateway({card:request=>{const body=JSON.parse(request.prompt) as {inputs:{key:string;text:string}[]};return card(body.inputs[0]!.key,body.inputs[0]!.text)}})
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,context,new AbortController().signal)
 assert.equal(result.diagnostics?.notifications_folded,0)
 assert.equal(result.diagnostics?.duplicates_folded,2)
 const compose=gateway.requests.find(request=>(request.usage?.operation??'')==='compose')!
 const body=JSON.parse(compose.prompt) as {inputs:{key:string;text:string;repeat_count?:number}[]}
 assert.equal(body.inputs.find(entry=>entry.text==='disk usage alert on node-7')?.repeat_count,3)
})

test('a revision that ignores a new state change is repaired once and then accepted',async()=>{
 const inputs=[input('m0','node-7 is still down','2026-10-16T00:00:00Z'),input('m1','node-7 recovered','2026-10-17T00:00:00Z')]
 const gateway=new StateGateway({card:()=>card('e0','node-7 is still down','card-1'),repair:()=>card('e1','node-7 recovered','card-1')})
 const writer=new GatewayPersonalWriter({gateway,model:'fixture'})
 const result=await writer.generateTimeline(inputs,{...context,prior_cards:[{id:'card-1',title:'Node alert',category:'Alert',why_now:'state',anchor_date:null,evidence_ids:['m0']}],new_input_ids:['m1']},new AbortController().signal)
 assert.equal(gateway.count('compose.repair'),1,'the guard asks once for the missed state change')
 assert.equal(result.diagnostics?.stale_state_repairs,1)
 assert.equal(result.diagnostics?.stale_state_dropped,0)
 assert.deepEqual(result.cards[0]?.refs,['m1'],'the repaired revision cites the new state message')
})

test('a revision that still ignores the new state change is dropped so the published card survives',async()=>{
 const inputs=[input('m0','node-7 is still down','2026-10-16T00:00:00Z'),input('m1','node-7 recovered','2026-10-17T00:00:00Z')]
 const gateway=new StateGateway({card:()=>card('e0','node-7 is still down','card-1')})
 const writer=new GatewayPersonalWriter({gateway,model:'fixture'})
 const result=await writer.generateTimeline(inputs,{...context,prior_cards:[{id:'card-1',title:'Node alert',category:'Alert',why_now:'state',anchor_date:null,evidence_ids:['m0']}],new_input_ids:['m1']},new AbortController().signal)
 assert.equal(result.diagnostics?.stale_state_repairs,1)
 assert.equal(result.diagnostics?.stale_state_dropped,1)
 assert.equal(result.cards.length,0,'no stale revision reaches the host merge')
})

const prior=(id:string,evidence:string)=>({id,title:id,category:'Alert',why_now:'state',anchor_date:null,evidence_ids:[evidence]})

test('an inferred revision cannot bypass the state guard',async()=>{
 const inputs=[input('old','node is down','2026-10-15T00:00:00Z'),input('note','investigation continues','2026-10-16T00:00:00Z'),input('new','node recovered','2026-10-17T00:00:00Z')]
 const gateway=new StateGateway({card:()=>({...card('e0','node is down'),refs:['e0','e1']})})
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{...context,prior_cards:[prior('prior','old')],new_input_ids:['note','new']},new AbortController().signal)
 assert.equal(gateway.count('compose.repair'),1)
 assert.equal(result.cards.length,0)
})

test('another card citing recovery cannot cover a stale revision',async()=>{
 const inputs=[input('old','node is down','2026-10-16T00:00:00Z'),input('new','node recovered','2026-10-17T00:00:00Z')]
 const gateway=new StateGateway({card:()=>[card('e0','node is down','prior'),card('e1','node recovered')]})
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{...context,prior_cards:[prior('prior','old')],new_input_ids:['new']},new AbortController().signal)
 assert.equal(gateway.count('compose.repair'),1)
 assert.equal(result.cards.length,1)
 assert.deepEqual(result.cards[0]?.refs,['new'])
 assert.equal(result.diagnostics?.stale_state_dropped,1)
})

for(const includeStale of [true,false])test(includeStale?'a failed repair retains valid revisions from unrelated topics':'an unrelated state change does not trigger repair',async()=>{
 const inputs=[input('a0','node is down','2026-10-16T00:00:00Z'),input('a1','node recovered','2026-10-17T00:00:00Z'),input('b0','design draft','2026-10-16T00:00:00Z'),input('b1','design feedback','2026-10-17T00:00:00Z')]
 const gateway=new StateGateway({card:request=>{const rows=(JSON.parse(request.prompt) as {inputs:{key:string;text:string}[]}).inputs;const key=(text:string)=>rows.find(row=>row.text===text)?.key
  // Groups may be written in separate batches (07): each batch only writes the cards whose originals it holds.
  return [...(includeStale&&key('node is down')?[card(key('node is down')!,'node is down','a')]:[]),...(key('design feedback')?[card(key('design feedback')!,'design feedback','b')]:[])]}})
 const complete=gateway.complete.bind(gateway)
 gateway.complete=async request=>{
  // Screening batches are per day, so each batch groups whatever node and design messages it holds.
  if(request.usage?.operation?.startsWith('select')){const rows=(JSON.parse(request.prompt) as {inputs:{key:string;text:string}[]}).inputs
   return {text:JSON.stringify({topics:['node','design'].map(word=>({title:word,refs:rows.filter(row=>row.text.includes(word)).map(row=>row.key)})).filter(topic=>topic.refs.length)})}}
  if(request.usage?.operation==='reconcile'){const topics=(JSON.parse(request.prompt) as {topics:{id:string;title:string}[]}).topics
   return {text:JSON.stringify({attach:[],new_groups:['node','design'].map(word=>({members:topics.filter(topic=>topic.title===word).map(topic=>topic.id)})).filter(group=>group.members.length)})}}
  return complete(request)
 }
 const cache={open:()=>Promise.resolve(),clear:()=>Promise.resolve(),forget:()=>Promise.resolve(),flush:()=>Promise.resolve(),beginRun:()=>({getTopics:()=>[],getScreened:()=>[],appendBatchResult:()=>undefined,getStage:()=>undefined,putStage:()=>undefined,deleteStage:()=>undefined,commit:()=>Promise.resolve()})}
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{...context,prior_cards:[prior('a','a0'),prior('b','b0')],new_input_ids:['a1','b1']},new AbortController().signal,undefined,{cache,scope:'local',force:false})
 assert.equal(gateway.count('compose.repair'),includeStale?1:0)
 assert.deepEqual(result.cards.map(card=>card.prior_id),['b'])
})

test('more than sixteen state updates only require the latest state',async()=>{
 const inputs=[input('old','node is down','2026-10-16T00:00:00Z'),...Array.from({length:20},(_,i)=>input('new'+i,'node recovered '+i,'2026-10-17T00:'+String(i).padStart(2,'0')+':00Z'))]
 const gateway=new StateGateway({card:()=>card('e0','node is down','prior'),repair:()=>card('e20','node recovered 19','prior')})
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{...context,prior_cards:[prior('prior','old')],new_input_ids:inputs.slice(1).map(input=>input.id)},new AbortController().signal)
 assert.deepEqual(result.cards[0]?.refs,['new19'])
 assert.equal(result.diagnostics?.stale_state_dropped,0)
})

test('a state change beyond a composition split blocks an earlier stale revision',async()=>{
 const inputs=[input('old','node is down','2026-10-16T00:00:00Z'),...Array.from({length:205},(_,i)=>input('n'+i,'investigation '+i,'2026-10-17T00:00:00Z')),input('latest','node recovered','2026-10-17T01:00:00Z')]
 const gateway=new StateGateway({card:request=>{
  const rows=(JSON.parse(request.prompt) as {inputs:{key:string;text:string}[]}).inputs
  const recovery=rows.find(row=>row.text==='node recovered'),old=rows.find(row=>row.text==='node is down')
  if(recovery)return card(recovery.key,recovery.text,'prior')
  return {...card(old!.key,old!.text,'prior'),refs:[old!.key,rows[1]!.key]}
 }})
 const complete=gateway.complete.bind(gateway)
 gateway.complete=async request=>{
  if(request.usage?.operation?.startsWith('select')){const rows=(JSON.parse(request.prompt) as {inputs:{key:string}[]}).inputs;return {text:JSON.stringify({topics:[{title:'Node',refs:rows.map(row=>row.key)}]})}}
  if(request.usage?.operation==='reconcile'){const topics=(JSON.parse(request.prompt) as {topics:{id:string}[]}).topics;return {text:JSON.stringify({new_groups:[{members:topics.map(topic=>topic.id)}]})}}
  return complete(request)
 }
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{...context,prior_cards:[prior('prior','old')],new_input_ids:inputs.slice(1).map(input=>input.id)},new AbortController().signal)
 assert.ok(result.cards.length)
 assert.ok(result.cards.every(card=>card.refs.includes('latest')))
})

test('identical person statements keep both speakers and user attribution',async()=>{
 const inputs:TimelineInput[]=[
  {...input('self','I will submit the report tomorrow','2026-10-17T00:00:00Z'),relation:'self',author:{key:'self',name:'User',kind:'person',is_user:true}},
  {...input('peer','I will submit the report tomorrow','2026-10-17T01:00:00Z'),relation:'participant',author:{key:'peer',name:'Peer',kind:'person',is_user:false}},
 ]
 const gateway=new StateGateway({card:()=>[]})
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,context,new AbortController().signal)
 const body=JSON.parse(gateway.requests.find(request=>request.usage?.operation==='compose')!.prompt) as {inputs:{author:{name:string;is_user:boolean}}[]}
 assert.deepEqual(body.inputs.map(input=>[input.author.name,input.author.is_user]),[['User',true],['Peer',false]])
 assert.equal(result.diagnostics?.duplicates_folded,0)
})

test("a batch cannot revise a published card that belongs to another group's batch",async()=>{
 const inputs=[input('a0','node is down','2026-10-16T00:00:00Z'),input('a1','node recovered','2026-10-17T00:00:00Z'),input('b0','design draft','2026-10-16T00:00:00Z'),input('b1','design feedback','2026-10-17T00:00:00Z')]
 // Every draft names card `a` explicitly, including the design batch's, which owns only card `b`.
 const gateway=new StateGateway({card:request=>{const rows=(JSON.parse(request.prompt) as {inputs:{key:string;text:string}[]}).inputs;const key=(text:string)=>rows.find(row=>row.text===text)?.key
  return [...(key('node recovered')?[card(key('node recovered')!,'node recovered','a')]:[]),...(key('design feedback')?[card(key('design feedback')!,'design feedback','a')]:[])]}})
 const complete=gateway.complete.bind(gateway)
 gateway.complete=async request=>{
  if(request.usage?.operation?.startsWith('select')){const rows=(JSON.parse(request.prompt) as {inputs:{key:string;text:string}[]}).inputs
   return {text:JSON.stringify({topics:['node','design'].map(word=>({title:word,refs:rows.filter(row=>row.text.includes(word)).map(row=>row.key)})).filter(topic=>topic.refs.length)})}}
  if(request.usage?.operation==='reconcile'){const topics=(JSON.parse(request.prompt) as {topics:{id:string;title:string}[]}).topics
   return {text:JSON.stringify({new_groups:['node','design'].map(word=>({members:topics.filter(topic=>topic.title===word).map(topic=>topic.id)})).filter(group=>group.members.length)})}}
  return complete(request)
 }
 const cache={open:()=>Promise.resolve(),clear:()=>Promise.resolve(),forget:()=>Promise.resolve(),flush:()=>Promise.resolve(),beginRun:()=>({getTopics:()=>[],getScreened:()=>[],appendBatchResult:()=>undefined,getStage:()=>undefined,putStage:()=>undefined,deleteStage:()=>undefined,commit:()=>Promise.resolve()})}
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{...context,prior_cards:[prior('a','a0'),prior('b','b0')],new_input_ids:['a1','b1']},new AbortController().signal,undefined,{cache,scope:'local',force:false})
 const design=result.cards.find(card=>card.refs.includes('b1'))
 assert.ok(design)
 // The design batch was never shown card `a`, so its explicit claim is dropped: it does not overwrite the node group's card.
 assert.notEqual(design.prior_id,'a')
 assert.equal(result.cards.filter(card=>card.prior_id==='a').length,1)
})
