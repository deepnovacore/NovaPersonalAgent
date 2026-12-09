import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {PersonalStore,initialState} from '../src/personal-agent/store.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {DeviceCallError} from '../src/ledger-v2/device-calls.js'
import {devProactiveCall,type DevProactiveAction,type DevProactiveStatus} from '../src/personal-agent/dev-proactive.js'
import type {PreparedMaterial} from '../src/personal-agent/contracts.js'

// Development only: `dev.proactive` forces what a time would bring through the real paths, skipping only time, quiet hours and the allowance.
const material:PreparedMaterial={prepared:{trust:'untrusted_external',text:'Grounded brief text',evidence_refs:['file:1']},memory_refs:[],action_label:'继续讨论'}
// 23:00 in Shanghai: inside the default quiet hours and far from every slot.
const night=new Date('2026-09-14T15:00:00Z')

async function finished(host:PersonalAgentHost,action:DevProactiveAction):Promise<DevProactiveStatus>{
 const {run}=host.devProactive(action)
 for(let i=0;i<200;i++){const status=host.devProactiveStatus(run)!;if(status.state!=='running')return status;await new Promise(resolve=>setTimeout(resolve,10))}
 throw Error('dev run did not finish')
}

async function withHost(settings:Record<string,unknown>,extra:Partial<ConstructorParameters<typeof PersonalAgentHost>[0]>,body:(host:PersonalAgentHost,store:PersonalStore)=>Promise<void>):Promise<void>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-dev-proactive-')),path=join(dir,'state.json'),store=new PersonalStore(path)
 const state=initialState();state.settings={...state.settings,discovery_interval_minutes:30,timezone:'Asia/Shanghai',...settings};await store.write(state)
 const host=new PersonalAgentHost({path,userScope:'local',pool:new SuggestionPool(),memory:()=>undefined,evidence:ref=>({subject_key:'project:1',source:{type:'file',ref}}),evidenceRefs:()=>['file:1'],now:()=>night,...extra})
 try{await host.open();await body(host,store)}finally{await host.close();await rm(dir,{recursive:true,force:true})}
}

test('a forced brief is written and sent at night, switched off, under its own keys',async()=>{
 let calls=0
 await withHost({discovery_enabled:false},{prepareBrief:()=>{calls++;return Promise.resolve(material)}},async(host,store)=>{
  const status=await finished(host,'brief:review')
  assert.equal(calls,1);assert.equal(status.state,'done');assert.equal(status.sent,1);assert.equal(status.brief,'success')
  assert.match(status.group!,/^digest:dev-\d+-[0-9a-f]{8}:Asia\/Shanghai:2026-09-14:evening$/u)
  const message=host.conversationSnapshot().messages.at(-1)!
  assert.equal(message.origin,'proactive');assert.equal(message.text,'今日回顾\n'+material.prepared.text)
  const state=await store.read()
  // The real slot and brief of the day are left for their own time.
  assert.ok(!state.dedupe.includes('digest:Asia/Shanghai:2026-09-14:evening'));assert.equal(state.brief_runs['brief:Asia/Shanghai:2026-09-14:review'],undefined)
  assert.equal((await finished(host,'brief:review')).sent,1,'a second press writes another one');assert.equal(calls,2)
 })
})

test('a forced digest keeps the brief switch and says when nothing waits',async()=>{
 let calls=0
 await withHost({discovery_enabled:false,briefing_outlook_enabled:false},{prepareBrief:()=>{calls++;return Promise.resolve(material)}},async host=>{
  const status=await finished(host,'digest:morning')
  assert.equal(calls,0);assert.equal(status.state,'done');assert.equal(status.sent,0);assert.equal(status.note,'nothing_waiting')
  assert.equal(host.conversationSnapshot().messages.length,0)
 })
 await withHost({discovery_enabled:false,briefing_outlook_enabled:true},{prepareBrief:()=>{calls++;return Promise.resolve(material)}},async host=>{
  const status=await finished(host,'digest:morning')
  assert.equal(calls,1);assert.equal(status.sent,1);assert.equal(host.conversationSnapshot().messages.at(-1)?.text,'今日前瞻\n'+material.prepared.text)
 })
})

test('a forced message runs discovery and sends what it found through the one exit',async()=>{
 let discovered=0
 await withHost({discovery_enabled:true},{discover:()=>{discovered++;return Promise.resolve([{kind:'notify',summary:'Contract renewal is due',why_now:'The file changed today',evidence_refs:['file:1'],memory_refs:[]}])}},async host=>{
  const status=await finished(host,'message')
  assert.equal(discovered,1);assert.equal(status.state,'done',status.note);assert.equal(status.generated,1);assert.equal(status.sent,1)
  const message=host.conversationSnapshot().messages.at(-1)!
  assert.equal(message.origin,'proactive');assert.match(message.text,/Contract renewal is due/u)
 })
})

test('a forced message without discovery fails plainly',async()=>{
 await withHost({discovery_enabled:false},{},async host=>{
  const status=await finished(host,'message')
  assert.equal(status.state,'failed');assert.equal(status.note,'discovery_disabled')
 })
})

test('a device that does not own background work refuses plainly instead of running nothing',async()=>{
 let calls=0
 await withHost({discovery_enabled:true,briefing_outlook_enabled:true},{backgroundAllowed:()=>false,prepareBrief:()=>{calls++;return Promise.resolve(material)},discover:()=>{calls++;return Promise.resolve([])}},async host=>{
  for(const action of ['message','digest:morning','brief:outlook'] as const)assert.throws(()=>host.devProactive(action),/not_background_owner/u)
  assert.throws(()=>devProactiveCall(host,{action:'brief:outlook'}),(e:unknown)=>e instanceof DeviceCallError&&e.code==='not_background_owner')
  assert.equal(calls,0);assert.equal(host.conversationSnapshot().messages.length,0)
 })
})

test('the device call starts runs, reports them and refuses anything else',()=>{
 const runs:string[]=[]
 const host={devProactive:(action:DevProactiveAction)=>{runs.push(action);return {run:'r1'}},devProactiveStatus:(run:string)=>run==='r1'?{action:'message' as const,state:'done' as const,started_at:'',sent:1,items:1}:null}
 assert.deepEqual(devProactiveCall(host,{action:'digest:afternoon'}),{run:'r1'});assert.deepEqual(runs,['digest:afternoon'])
 assert.equal((devProactiveCall(host,{run:'r1'}) as {sent:number}).sent,1)
 assert.throws(()=>devProactiveCall(host,{run:'r2'}),(e:unknown)=>e instanceof DeviceCallError&&e.code==='unknown_run')
 assert.throws(()=>devProactiveCall(host,{action:'digest:noon'}),(e:unknown)=>e instanceof DeviceCallError&&e.code==='invalid_params')
 assert.throws(()=>devProactiveCall({...host,devProactive:()=>{throw Error('unavailable')}},{action:'message'}),(e:unknown)=>e instanceof DeviceCallError&&e.code==='unavailable')
})
