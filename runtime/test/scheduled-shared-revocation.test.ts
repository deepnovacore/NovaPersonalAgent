import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {WorkModel} from '../src/ledger-v2/work-log.js'
import {SpaceSchedules} from '../src/personal-agent/space-schedules.js'
import type {ScheduleCreateAuthority} from '../src/personal-agent/scheduled-tasks.js'

// A phone narrowed a shared task (messages true → false); this desktop's log has it, its local store not yet.
async function fixture(run:(f:{host:PersonalAgentHost,space:SpaceSchedules,write:(messages:boolean)=>Promise<void>,id:string})=>Promise<void>){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-scheduled-revocation-'))
 const host=new PersonalAgentHost({now:()=>new Date('2026-12-02T10:00:00Z'),path:join(dir,'p.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 try{
  host.setConversationRuntime(c=>{
   host.attachTaskRuntime(c.id,0,{routes:()=>['nova'],ready:()=>false,input:()=>Promise.resolve('failed'),cancel:()=>{/* none */},dispatch:()=>Promise.reject(Error('no foreground turn'))})
   return Promise.resolve({runTurn:()=>Promise.reject(Error('no user messages')),close:async()=>{/* none */}})
  },()=>{/* no observer */})
  await host.open()
  const id='phone-1',work=new WorkModel('mac'),members=new Set(['mac','iphone'])
  const authority=(schedule:string,context:ScheduleCreateAuthority['allowed_context']):ScheduleCreateAuthority=>({user_scope:'test',source:'ui',origin_ref:'space-schedule:'+schedule,source_refs:[],allowed_context:context})
  const space=new SpaceSchedules({directory:dir,schedules:host.schedules,now:()=>Date.parse('2026-12-02T10:00:00Z'),authority,logs:()=>({work,device:'mac',members,deviceName:d=>d})})
  host.spaceSchedules=space
  const write=(messages:boolean)=>work.apply([{from:'iphone',own:false,op:{type:'schedule.define',schedule:id,def:{v:1,title:'Weekly',goal:'Summarize this week',acceptance:['Summary'],rule:{kind:'weekly',timezone:'UTC',time:'17:00',weekdays:[5]},context:{todos:false,goals:false,tasks:false,memory:false,knowledge:false,messages,search:false},permission:'read_only',executor:'mac',enabled:true}}}])
  await write(true);await space.sync()
  assert.equal(host.schedules.get(id).context.messages,true)
  await run({host,space,write,id})
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
}
const runNow=(host:PersonalAgentHost,id:string,revision:number)=>(host.command({type:'personal.command',request_id:'run-'+revision+Math.random(),method:'schedules.run_now',params:{id,expected_revision:revision}},{client_id:'desktop:local',can_takeover:true}) as Promise<{ok:boolean,data?:{run_id:string},error?:unknown}>)

test('立即执行 here after another device narrowed a shared task takes the narrowing up first and refuses the older version',()=>fixture(async({host,write,id})=>{
 const old=host.schedules.get(id)
 await write(false)
 const refused=await runNow(host,id,old.revision)
 assert.equal(refused.ok,false)
 assert.match(JSON.stringify(refused),/stale_schedule/u)
 const current=host.schedules.get(id)
 assert.equal(current.context.messages,false)
 // The current version runs, without messages.
 const accepted=await runNow(host,id,current.revision)
 assert.equal(accepted.ok,true)
 assert.equal(host.schedules.getRun(accepted.data!.run_id).definition.context.messages,false)
}))

test('a run queued before another device narrowed what the task reads is not started under the older scope',()=>fixture(async({host,write,id})=>{
 const queued=await host.schedules.runNow('queued',id,host.schedules.get(id).revision)
 assert.equal(queued.definition.context.messages,true)
 await write(false)
 await host.scheduledTaskTick()
 const run=host.schedules.getRun(queued.run_id)
 assert.equal(run.task_id,null)
 assert.equal(run.stage,'terminal')
 assert.equal(run.terminal_summary?.outcome,'skipped')
}))

test('a run bound to its task while it waited for capacity is not prepared under a scope since narrowed',()=>fixture(async({host,write,id})=>{
 const queued=await host.schedules.runNow('waiting',id,host.schedules.get(id).revision)
 const task=await host.tasks.delegate('scheduled:'+queued.run_id,{...queued.input,execution_route:'nova'})
 await host.schedules.bindTask(queued.run_id,task.id)
 await write(false)
 await host.scheduledTaskTick()
 const run=host.schedules.getRun(queued.run_id)
 assert.equal(run.stage,'terminal')
 assert.equal(run.terminal_summary?.outcome,'skipped')
 assert.equal(host.tasks.get(task.id).phase,'cancelled')
}))
