import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {scheduledRun} from './support/scheduled-run.js'
const context={todos:true,goals:false,tasks:false,memory:false,knowledge:false,messages:false,search:false}
const input={title:'Review',goal:'Review priorities',acceptance:['State priorities'],rule:{kind:'daily' as const,timezone:'UTC',time:'10:00'},context}
const authority={user_scope:'test',source:'ui' as const,origin_ref:'ui:create',source_refs:[],allowed_context:context}
async function fixture(run:(host:PersonalAgentHost,reopen:()=>Promise<PersonalAgentHost>)=>Promise<void>){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-unattended-')),path=join(dir,'personal.json')
 const make=()=>new PersonalAgentHost({path,userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 let host=make()
 try{await host.open();await run(host,async()=>{await host.close();host=make();await host.open();return host})}finally{await host.close();await rm(dir,{recursive:true,force:true})}
}
const main=(host:PersonalAgentHost)=>host.conversationSnapshot().messages

test('a run whose task record has retired ends without stopping other runs or host startup',()=>fixture(async(host,reopen)=>{
 const first=await host.schedules.create('a',input,authority),run=await scheduledRun(host,'run-a',first.id,1)
 const task=await host.tasks.delegate('scheduled:'+run.run_id,run.input);await host.schedules.bindTask(run.run_id,task.id)
 await host.tasks.cancel('stop',{task_id:task.id,control_revision:task.control_revision,goal_revision:task.goal_revision},{kind:'nova'})
 for(let i=0;i<205;i++){
  const item=await host.tasks.delegate('ordinary:'+i,{conversation_id:'chat:main',goal:'Small task',acceptance:[],origin_ref:'user:'+i})
  await host.tasks.cancel('cancel:'+i,{task_id:item.id,control_revision:0,goal_revision:0},{kind:'nova'})
 }
 assert.throws(()=>host.tasks.findByRun(run.run_id),/task_retired/)
 const second=await host.schedules.create('b',input,authority),other=await scheduledRun(host,'run-b',second.id,1)
 await host.scheduledTaskTick()
 assert.equal(host.schedules.getRun(run.run_id).terminal_summary?.outcome,'failed')
 assert.ok(host.schedules.getRun(other.run_id).task_id)
 host=await reopen();assert.equal(host.schedules.getRun(run.run_id).stage,'terminal')
}))

test('a run the verifier cannot accept ends and tells the user; a host wait keeps its run',()=>fixture(async host=>{
 const schedule=await host.schedules.create('a',input,authority),run=await scheduledRun(host,'run-a',schedule.id,1)
 // No runtime is attached, so the first tick leaves the task in a coded host wait.
 await host.scheduledTaskTick()
 const taskId=host.schedules.getRun(run.run_id).task_id!
 assert.equal(host.tasks.get(taskId).waiting_reason,'task_runtime_unavailable')
 await host.scheduledTaskTick();assert.equal(host.schedules.getRun(run.run_id).terminal_summary,null)
 // A reason that looks like a code is still the verifier's when the verifier decided it.
 const fenceOf=(id:string)=>{const task=host.tasks.get(id);return {task_id:id,goal_revision:task.goal_revision,control_revision:task.control_revision}}
 await host.tasks.applyDecision(fenceOf(taskId),{kind:'wait',reason:'missing_info',evidence_refs:[]},{stage:'verifier'})
 await host.scheduledTaskTick();await host.scheduledTaskTick()
 const finished=host.schedules.getRun(run.run_id)
 assert.equal(finished.terminal_summary?.outcome,'failed');assert.equal(finished.terminal_summary?.published,true)
 assert.equal(host.tasks.get(taskId).phase,'cancelled')
 const notice=main(host).filter(message=>message.id==='scheduled-outcome:'+run.run_id)
 assert.equal(notice.length,1);assert.equal(notice[0]!.schedule_ref,undefined);assert.ok(notice[0]!.text.startsWith('Review\n'))
 assert.match(notice[0]!.text,/只读取和整理信息/)
 // The rule is free again and the notice is not repeated.
 await scheduledRun(host,'run-again',schedule.id,1);await host.scheduledTaskTick()
 assert.equal(main(host).filter(message=>message.id==='scheduled-outcome:'+run.run_id).length,1)
 // An execution error is free text too, but it is a failure: the run ends without telling the user to change the goal.
 const again=host.schedules.activeRuns()[0]!,failing=again.task_id!
 await host.tasks.wait(fenceOf(failing),'fetch failed: ECONNRESET')
 await host.scheduledTaskTick();await host.scheduledTaskTick()
 assert.equal(host.schedules.getRun(again.run_id).terminal_summary?.outcome,'failed')
 const failure=main(host).find(message=>message.id==='scheduled-outcome:'+again.run_id)!
 assert.match(failure.text,/没有完成/);assert.doesNotMatch(failure.text,/只读取和整理信息|ECONNRESET/)
 // A verifier's reason too long for its event record is still the verifier's.
 await scheduledRun(host,'run-long',schedule.id,1);await host.scheduledTaskTick()
 const long=host.schedules.activeRuns()[0]!
 await host.tasks.applyDecision(fenceOf(long.task_id!),{kind:'wait',reason:'\u0001'.repeat(3999)+'x',evidence_refs:[]},{stage:'verifier'})
 await host.scheduledTaskTick();await host.scheduledTaskTick()
 assert.match(main(host).find(message=>message.id==='scheduled-outcome:'+long.run_id)!.text,/只读取和整理信息/)
}))

test('a run waiting on changed authorization ends at once with the withheld notice; an uncertain delivery ends after the window',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-unattended-')),path=join(dir,'personal.json')
 let now=new Date('2026-10-12T02:00:00Z')
 const host=new PersonalAgentHost({path,userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null,now:()=>now})
 try{
  await host.open()
  const a=await host.schedules.create('a',input,authority),first=await scheduledRun(host,'run-a',a.id,1)
  const b=await host.schedules.create('b',{...input,title:'Other'},authority),second=await scheduledRun(host,'run-b',b.id,1)
  await host.scheduledTaskTick()
  await host.tasks.recoveryWait(host.schedules.getRun(first.run_id).task_id!,'context_authorization_changed')
  await host.tasks.recoveryWait(host.schedules.getRun(second.run_id).task_id!,'task_delivery_uncertain')
  await host.scheduledTaskTick();await host.scheduledTaskTick()
  assert.equal(host.schedules.getRun(first.run_id).terminal_summary?.published,true)
  assert.match(main(host).find(message=>message.id==='scheduled-outcome:'+first.run_id)!.text,/相关资料已变化/u)
  assert.equal(host.schedules.getRun(second.run_id).terminal_summary,null)
  now=new Date('2026-10-12T04:01:00Z');await host.scheduledTaskTick();await host.scheduledTaskTick()
  assert.equal(host.schedules.getRun(second.run_id).terminal_summary?.outcome,'failed')
  assert.equal(host.tasks.get(host.schedules.getRun(second.run_id).task_id!).phase,'cancelled')
  assert.equal(host.schedules.activeRuns().length,0)
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})


test('a finished one-off rule reaches the desktop snapshot as spent, not as paused',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-unattended-')),path=join(dir,'personal.json')
 let now=new Date('2026-10-12T02:00:00Z')
 const host=new PersonalAgentHost({path,userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null,now:()=>now})
 try{
  await host.open()
  const once=await host.schedules.create('once',{...input,rule:{kind:'once',timezone:'UTC',date:'2026-10-12',time:'03:00'}},authority)
  const daily=await host.schedules.create('daily',input,authority);await host.schedules.pause('pause',daily.id,1)
  assert.equal(host.snapshot().schedules.items.find(item=>item.id===once.id)!.spent,undefined)
  now=new Date('2026-10-12T03:00:30Z');await host.scheduledTaskTick()
  const items=host.snapshot().schedules.items
  assert.deepEqual([items.find(item=>item.id===once.id)!.enabled,items.find(item=>item.id===once.id)!.spent],[false,true])
  assert.equal(items.find(item=>item.id===daily.id)!.spent,undefined,'a rule the user paused is only paused')
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})
