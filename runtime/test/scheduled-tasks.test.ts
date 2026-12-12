import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,realpath,rm,stat} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {ScheduleService,type ScheduleInput,type ScheduleCreateAuthority} from '../src/personal-agent/scheduled-tasks.js'
import {TaskService} from '../src/personal-agent/tasks.js'

const input:ScheduleInput={title:'Morning review',goal:'Review current priorities',acceptance:['Explain the highest priorities'],rule:{kind:'daily',timezone:'Asia/Shanghai',time:'10:30'},context:{todos:true,goals:true,tasks:true,memory:false,knowledge:false,messages:false,search:false}}
const authority:ScheduleCreateAuthority={user_scope:'local',source:'ui',origin_ref:'ui:create',source_refs:[],allowed_context:input.context}
async function fixture(run:(s:ScheduleService,t:TaskService,setNow:(iso:string)=>void,path:string)=>Promise<void>){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-schedules-')),path=join(dir,'schedules.json')
 let now=new Date('2026-10-12T02:29:00Z')
 const s=new ScheduleService(path,()=>{/* no observer */},()=>now),t=new TaskService(join(dir,'tasks.json'))
 try{await s.open();await t.open();await run(s,t,iso=>{now=new Date(iso)},path)}finally{await s.close();await t.close();await rm(dir,{recursive:true,force:true})}
}
test('scoped create and manual run retries survive restart and reject different payloads',()=>fixture(async(s,t,_set,path)=>{
 const created=await s.create('same',input,authority)
 assert.equal((await s.create('same',input,authority)).id,created.id)
 await assert.rejects(s.create('same',{...input,goal:'Other goal'},authority),/request_conflict/)
 const manual=await s.runNow('manual',created.id,1)
 assert.equal((await s.runNow('manual',created.id,1)).run_id,manual.run_id)
 const task=await t.delegate('scheduled:'+manual.run_id,manual.input);await s.bindTask(manual.run_id,task.id)
 assert.equal(t.findByRun(manual.run_id)?.id,task.id)
 assert.equal((await t.delegate('another-request',manual.input)).id,task.id)
 await assert.rejects(t.delegate('malformed',{...manual.input,goal:'Another'}),/run_conflict/)
 const restored=new ScheduleService(path);await restored.open()
 try{assert.equal((await restored.runNow('manual',created.id,1)).task_id,task.id)}finally{await restored.close()}
}))
test('parallel ticks claim one slot; edits freeze existing runs and active runs skip later slots',()=>fixture(async(s,_t,set)=>{
 const created=await s.create('create',input,authority);set('2026-10-12T02:30:00Z')
 const ticks=await Promise.all([s.claimDue(),s.claimDue()]),runs=ticks.flat()
 assert.equal(runs.length,1);const run=runs[0]!
 await s.update('edit',created.id,1,{...input,goal:'New goal'})
 assert.equal(s.getRun(run.run_id).input.goal,input.goal)
 set('2026-10-13T02:30:00Z');assert.equal((await s.claimDue()).length,0)
 assert.equal(s.history(created.id).items[0]?.terminal_summary?.outcome,'skipped')
 await s.delete('delete',created.id,2)
 assert.equal(s.getRun(run.run_id).stage,'claimed');assert.equal(s.get(created.id).archived,true)
}))
test('pause and resume start from now, never catch up paused slots or rewind the cursor',()=>fixture(async(s,_t,set)=>{
 const created=await s.create('create',input,authority)
 await s.pause('pause',created.id,1);set('2026-10-14T03:00:00Z')
 await s.resume('resume',created.id,2);assert.equal((await s.claimDue()).length,0)
 const cursor=s.get(created.id).cursor;set('2026-10-12T01:00:00Z');await s.claimDue()
 assert.equal(s.get(created.id).cursor,cursor)
 set('2026-10-15T02:30:00Z');assert.equal((await s.claimDue()).length,1)
}))
test('once rules reject past instants and selected context cannot exceed user authority',()=>fixture(async(s)=>{
 await assert.rejects(s.create('past',{...input,rule:{kind:'once',timezone:'Asia/Shanghai',date:'2026-10-11',time:'10:30'}},authority),/schedule_in_past/)
 await assert.rejects(s.create('expand',{...input,context:{...input.context,search:true}},authority),/context_not_authorized/)
 const first=await s.create('same',input,authority)
 const other=await s.create('same',input,{...authority,user_scope:'other'})
 assert.notEqual(first.id,other.id)
}))
test('retired Task receipts prevent a second execution even after the detailed Task is pruned',()=>fixture(async(s,t)=>{
 const created=await s.create('create',input,authority),run=await s.runNow('manual',created.id,1)
 const task=await t.delegate('scheduled:'+run.run_id,run.input)
 await t.cancel('cancel',{task_id:task.id,control_revision:0,goal_revision:0},{kind:'nova'})
 for(let i=0;i<205;i++){
  const item=await t.delegate('ordinary:'+i,{conversation_id:'chat:main',goal:'Small task',acceptance:[],origin_ref:'user:'+i})
  await t.cancel('cancel:'+i,{task_id:item.id,control_revision:0,goal_revision:0},{kind:'nova'})
 }
 assert.throws(()=>t.findByRun(run.run_id),/task_retired/)
 await assert.rejects(t.delegate('new-request',run.input),/task_retired/)
}))

test('editing or resuming during a backward clock adjustment cannot rewind the consumed calendar',()=>fixture(async(s,_t,set)=>{
 const item=await s.create('create',input,authority);set('2026-10-15T02:31:00Z');await s.claimDue();const cursor=s.get(item.id).cursor
 set('2026-10-12T01:00:00Z');await s.pause('p',item.id,1);await s.resume('r',item.id,2)
 assert.equal(s.get(item.id).cursor,cursor)
 await s.update('edit',item.id,3,{...input,rule:{...input.rule,time:'11:30'}})
 assert.equal(s.get(item.id).cursor,cursor);assert.ok(s.get(item.id).next_slot!.scheduled_at>cursor)
}))

test('upgrade preserves ordinary schedules and retires shared schedules without local execution',()=>fixture(async(s,_t,set,path)=>{
 const ordinary=await s.create('ordinary',input,authority),shared=await s.create('shared',input,authority);
 await s.runNow('shared-pending',shared.id,shared.revision);
 const {readFile,writeFile}=await import('node:fs/promises');const state=JSON.parse(await readFile(path,'utf8')) as {items:{id:string;shared?:{owner_revision:number}}[]};
 state.items.find(item=>item.id===shared.id)!.shared={owner_revision:1};await writeFile(path,JSON.stringify(state));
 set('2026-10-12T02:30:00Z');const restored=new ScheduleService(path,()=>{/* no observer */},()=>new Date('2026-10-12T02:30:00Z'));
 try{
  await restored.open();assert.deepEqual(restored.list().map(item=>item.id),[ordinary.id]);
  assert.equal(restored.get(shared.id).archived,true);assert.equal(restored.get(shared.id).enabled,false);
  assert.deepEqual(restored.activeRuns(),[]);assert.equal(restored.history(shared.id).items.length,1);
  await assert.rejects(restored.runNow('no-local-run',shared.id,1),/schedule_not_found/);
  assert.deepEqual((await restored.claimDue()).map(run=>run.schedule_id),[ordinary.id]);
  const persisted=JSON.parse(await readFile(path,'utf8')) as typeof state;assert.deepEqual(persisted.items.find(item=>item.id===shared.id)?.shared,{owner_revision:1});
 }finally{await restored.close()}
}));

test('idempotent schedule replays neither rewrite state nor signal a change',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-schedules-noop-')),path=join(dir,'schedules.json')
 let changes=0
 const s=new ScheduleService(path,()=>{changes++},()=>new Date('2026-10-12T02:29:00Z'))
 try{
  await s.open()
  const created=await s.create('same',input,authority)
  assert.equal(changes,1)
  const written=(await stat(path)).mtimeMs
  // A replayed request resolves from its receipt: no observer churn, which would otherwise advance context authority.
  for(let i=0;i<5;i++)assert.equal((await s.create('same',input,authority)).id,created.id)
  assert.equal(changes,1)
  assert.equal((await stat(path)).mtimeMs,written)
 }finally{await s.close();await rm(dir,{recursive:true,force:true})}
})

test('an idle tick neither rewrites state nor signals a change; a reached slot does',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-schedules-idle-')),path=join(dir,'schedules.json')
 let changes=0,now=new Date('2026-10-12T02:00:00Z')
 const s=new ScheduleService(path,()=>{changes++},()=>now)
 try{
  await s.open();const created=await s.create('create',input,authority),written=(await stat(path)).mtimeMs,cursor=s.get(created.id).cursor
  for(const minute of [1,2,3]){now=new Date(Date.UTC(2026,9,12,2,minute));assert.deepEqual(await s.claimDue(),[])}
  assert.equal(changes,1);assert.equal((await stat(path)).mtimeMs,written);assert.equal(s.get(created.id).cursor,cursor)
  now=new Date('2026-10-12T02:30:00Z');assert.equal((await s.claimDue()).length,1);assert.equal(changes,2)
  assert.equal(s.get(created.id).next_slot?.local_date,'2026-10-13')
 }finally{await s.close();await rm(dir,{recursive:true,force:true})}
})

test('a content edit keeps the pending slot and a paused rule stays unscheduled',()=>fixture(async(s,_t,set)=>{
 const once={...input,rule:{kind:'once' as const,timezone:'Asia/Shanghai',date:'2026-10-12',time:'10:30'}}
 const item=await s.create('create',once,authority),slot=s.get(item.id).next_slot
 // The slot has passed but no tick has claimed it yet: renaming must not reject or drop it.
 set('2026-10-12T02:45:00Z');await s.update('rename',item.id,1,{...once,title:'Renamed'})
 assert.deepEqual(s.get(item.id).next_slot,slot)
 assert.equal((await s.claimDue()).length,1)
 const daily=await s.create('daily',input,authority);await s.pause('pause',daily.id,1)
 await s.update('edit',daily.id,2,{...input,goal:'Other goal'})
 assert.equal(s.get(daily.id).next_slot,null);assert.equal(s.get(daily.id).enabled,false)
 await s.update('retime',daily.id,3,{...input,rule:{...input.rule,time:'11:30'}})
 assert.equal(s.get(daily.id).next_slot,null)
}))

test('a changed calendar starts from now instead of replaying slots behind a stale cursor',()=>fixture(async(s,_t,set)=>{
 const item=await s.create('create',input,authority)
 // Three days without a tick: the cursor still points at creation time.
 set('2026-10-15T01:00:00Z');await s.update('retime',item.id,1,{...input,rule:{...input.rule,time:'11:30'}})
 assert.equal(s.get(item.id).next_slot?.local_date,'2026-10-15')
 assert.deepEqual(await s.claimDue(),[]);assert.equal(s.get(item.id).missed_count,0)
}))

test('a one-off rule stops after its slot, stays editable and runs again with a new time',()=>fixture(async(s,_t,set)=>{
 const once={...input,rule:{kind:'once' as const,timezone:'Asia/Shanghai',date:'2026-10-12',time:'10:30'}}
 const item=await s.create('create',once,authority)
 set('2026-10-12T02:30:00Z');assert.equal((await s.claimDue()).length,1)
 assert.equal(s.get(item.id).enabled,false);assert.equal(s.get(item.id).next_slot,null);assert.equal(s.get(item.id).spent,true)
 const revision=s.get(item.id).revision
 set('2026-10-12T03:00:00Z');assert.deepEqual(await s.claimDue(),[])
 await s.update('rename',item.id,revision,{...once,title:'Renamed'})
 assert.equal(s.get(item.id).title,'Renamed');assert.equal(s.get(item.id).enabled,false)
 await s.update('again',item.id,revision+1,{...once,title:'Renamed',rule:{...once.rule,date:'2026-10-13'}})
 assert.equal(s.get(item.id).enabled,true);assert.equal(s.get(item.id).next_slot?.local_date,'2026-10-13');assert.equal(s.get(item.id).spent,undefined)
}))

test('a paused one-off rule stays paused when retimed, and one that expired offline reports a missed run',()=>fixture(async(s,_t,set)=>{
 const once={...input,rule:{kind:'once' as const,timezone:'Asia/Shanghai',date:'2026-10-12',time:'10:30'}}
 const paused=await s.create('paused',once,authority);await s.pause('pause',paused.id,1)
 const away=await s.create('away',once,authority)
 set('2026-10-12T08:00:00Z');assert.deepEqual(await s.claimDue(),[])
 await s.update('retime',paused.id,2,{...once,rule:{...once.rule,date:'2026-10-13'}})
 assert.equal(s.get(paused.id).enabled,false);assert.equal(s.get(paused.id).next_slot,null)
 assert.equal(s.get(away.id).enabled,false);assert.equal(s.get(away.id).spent,true)
 const missed=s.history(away.id).items;assert.equal(missed.length,1)
 assert.equal(missed[0]!.terminal_summary?.outcome,'missed');assert.equal(missed[0]!.terminal_summary?.published,false)
 assert.deepEqual(await s.claimDue(),[]);assert.equal(s.history(away.id).items.length,1)
}))

test('reordered weekdays are the same calendar, and a retired rule answers a replayed create as retired',()=>fixture(async(s,_t,set)=>{
 const weekly={...input,rule:{kind:'weekly' as const,timezone:'Asia/Shanghai',time:'10:30',weekdays:[1,3]}}
 const item=await s.create('weekly',weekly,authority),slot=s.get(item.id).next_slot
 set('2026-10-12T02:45:00Z');await s.update('same',item.id,1,{...weekly,rule:{...weekly.rule,weekdays:[3,1]}})
 assert.deepEqual(s.get(item.id).next_slot,slot)
 const first=await s.create('first',input,authority);await s.delete('first-delete',first.id,1)
 for(let i=0;i<257;i++){const extra=await s.create('c'+i,input,authority);await s.delete('d'+i,extra.id,1)}
 assert.throws(()=>s.get(first.id),/schedule_not_found/)
 await assert.rejects(s.create('first',input,authority),/schedule_request_retired/)
 await assert.rejects(s.create('first',{...input,goal:'Other goal'},authority),/request_conflict/)
}))
test('a device timezone change moves rules written in the old zone and keeps their wall-clock time',()=>fixture(async(s,_t,set)=>{
 set('2026-12-09T03:00:00Z')
 const ny=await s.create('ny',{...input,rule:{kind:'daily',timezone:'America/New_York',time:'07:30'}},authority)
 const tokyo=await s.create('tokyo',{...input,rule:{kind:'daily',timezone:'Asia/Tokyo',time:'07:30'}},authority)
 const past=await s.create('past',{...input,rule:{kind:'once',timezone:'America/New_York',date:'2026-12-09',time:'07:00'}},authority)
 assert.equal(await s.retimezone('America/New_York','Asia/Shanghai'),1)
 const moved=s.get(ny.id)
 assert.deepEqual(moved.rule,{kind:'daily',timezone:'Asia/Shanghai',time:'07:30'})
 assert.equal(moved.next_slot?.scheduled_at,'2026-12-09T23:30:00.000Z')
 assert.equal(moved.revision,2)
 assert.equal(s.get(tokyo.id).rule.timezone,'Asia/Tokyo')
 // 07:00 in Shanghai today has passed; the one-off keeps New York rather than silently never running.
 assert.equal(s.get(past.id).rule.timezone,'America/New_York')
 assert.equal(await s.retimezone('Asia/Shanghai','Asia/Shanghai'),0)
}))
