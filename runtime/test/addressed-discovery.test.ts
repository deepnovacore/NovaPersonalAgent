import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import type {PersonalMemoryResource} from '../src/memory/personal-memory.js'
import {UnifiedRetrieval} from '../src/memory/retrieval.js'
import {PersonalAgentHost,type DiscoverySnapshot} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {DiscoveryWindow} from '../src/personal-agent/discovery-window.js'
import {PersonalStore,initialState} from '../src/personal-agent/store.js'

interface Row {id:string;text:string;relation:'addressed'|'participant';kind?:string;captured?:boolean}

test('flush fires a pending window at once and leaves nothing pending',t=>{
 t.mock.timers.enable({apis:['setTimeout']})
 let fires=0
 const w=new DiscoveryWindow({quietMs:180_000,maxMs:900_000,fire:()=>{fires++}})
 w.touch();assert.equal(w.pending,true);w.flush()
 assert.equal(fires,1);assert.equal(w.pending,false)
 t.mock.timers.tick(900_000);assert.equal(fires,1,'the cancelled quiet timer does not fire again')
})

test('evidence addressed to the user skips the quiet window, and the snapshot names it; other arrivals keep pooling',async t=>{
 t.mock.timers.enable({apis:['setTimeout']})
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-addressed-'))
 const rows:Row[]=[{id:'old-mention',text:'an @ from last week',relation:'addressed',captured:true}]
 const observed=new Date().toISOString()
 const memory={productSurfaces:true,list:()=>Promise.resolve({entries:[],cursor:null}),timelineEvidence:()=>Promise.resolve(rows.map(row=>({id:row.id,text:row.text,kind:row.kind??'im',observed_at:observed,version:'v1',history_only:false,group:'chat',author:{key:'sender',kind:'person',is_user:false},relation:row.relation,...(row.captured?{auto_capture:true}:{}),source:{evidence_id:row.id,type:'im',observed_at:observed,summary:row.text}})))} as unknown as PersonalMemoryResource
 const snapshots:DiscoverySnapshot[]=[]
 const host=new PersonalAgentHost({path:join(root,'personal.json'),userScope:'fixture',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null,discoveryMemoryConsumer:()=>'authorized',discoveryWindow:{quietMs:180_000,maxMs:900_000},discover:snapshot=>{snapshots.push(snapshot);return Promise.resolve(snapshot.addressed_refs?.includes('new-mention')?[{kind:'question',summary:'有人等你今天 review',why_now:'对方直接 @ 你并要求今天完成',evidence_refs:['new-mention'],memory_refs:[],timing:'now'}]:[])}})
 const retrieval=new UnifiedRetrieval({memory:()=>memory})
 retrieval.evidence=id=>{const row=rows.find(r=>r.id===id);return Promise.resolve({state:row?'ok':'gone',evidence:row?{evidence_id:id,source_kind:'im',locator:id,text:row.text,observed_at:observed,trust:'untrusted_external'}:null})}
 retrieval.recall=()=>Promise.resolve({state:'empty',scope:'any',entries:[],snippets:[],degraded:false})
 try{
  host.setRetrieval(retrieval);await host.open();host.startBackgroundWork()
  await host.sourceChanged()
  const settle=async()=>{for(let i=0;i<20;i++)await new Promise(resolve=>setImmediate(resolve))}
  await settle();assert.equal(snapshots.length,0,'mentions already present at start set the baseline; they do not fire')
  rows.push({id:'chatter',text:'group chatter',relation:'participant'});await host.sourceChanged();await settle()
  assert.equal(snapshots.length,0,'an ordinary arrival waits for the quiet window')
  rows.push({id:'backfilled',text:'@me from before processing was allowed',relation:'addressed'});await host.sourceChanged();await settle()
  assert.equal(snapshots.length,0,'a backfilled @ from before consent does not count as someone waiting')
  for(let i=0;i<6;i++)rows.push({id:'chatter'+i,text:'more chatter '+i,relation:'participant'})
  rows.push({id:'new-mention',text:'@me can you review this today?',relation:'addressed',captured:true});await host.sourceChanged();await settle()
  assert.equal(snapshots.length,1,'a new addressed arrival is judged now')
  assert.ok(snapshots[0]!.addressed_refs?.includes('new-mention'),'the model sees the triggering message even behind newer chatter')
  assert.ok(!snapshots[0]!.addressed_refs?.includes('backfilled'))
  assert.ok(!snapshots[0]!.addressed_refs?.includes('chatter'))
 }finally{await host.close();await rm(root,{recursive:true,force:true})}
})

test('a now item admitted from addressed evidence is marked and delivered past the daily allowance; others still wait',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-addressed-cap-')),path=join(root,'state.json')
 const state=initialState();state.settings={discovery_enabled:true,discovery_interval_minutes:30,timezone:'Asia/Shanghai',quiet_start:'00:00',quiet_end:'00:00',proactive_daily_cap:1};await new PersonalStore(path).write(state)
 const host=new PersonalAgentHost({path,userScope:'u',pool:new SuggestionPool(),memory:()=>undefined,evidence:ref=>({subject_key:'evidence:im:'+ref,source:{type:'im',ref}})})
 const snapshot=(refs:string[],addressed:string[]):DiscoverySnapshot=>({user_scope:'u',local_date:'2026-12-11',weekday:'Friday',timezone:'Asia/Shanghai',memory:[],evidence_refs:refs,recent_delivery:[],addressed_refs:addressed})
 const proposal=(ref:string)=>({kind:'notify',summary:'事项 '+ref,why_now:'对方在等回复',evidence_refs:[ref],memory_refs:[],timing:'now'})
 const status=(ref:string)=>{const item=host.snapshot().feed.find(f=>f.evidence_refs.includes(ref));return {addressed:item?.addressed,delivered:host.notifications.snapshot().deliveries.filter(d=>d.status==='accepted').some(d=>d.title===item?.title)}}
 try{
  await host.open()
  assert.equal(await host.admit(proposal('other'),snapshot(['other'],[])),'admitted')
  assert.equal(await host.admit(proposal('waiting'),snapshot(['waiting'],[])),'admitted')
  assert.equal(await host.admit(proposal('mention'),snapshot(['mention'],['mention'])),'admitted')
  await host.flushNotifications()
  assert.deepEqual(status('other'),{addressed:undefined,delivered:true},'the first ordinary item uses the allowance of 1')
  assert.deepEqual(status('waiting'),{addressed:undefined,delivered:false},'the next ordinary item waits')
  assert.deepEqual(status('mention'),{addressed:true,delivered:true},'the addressed item is delivered anyway')
 }finally{await host.close();await rm(root,{recursive:true,force:true})}
})
