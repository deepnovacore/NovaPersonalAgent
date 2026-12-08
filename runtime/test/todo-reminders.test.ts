import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdir,mkdtemp,realpath,rm,writeFile} from 'node:fs/promises'
import {dirname,join} from 'node:path'
import {tmpdir} from 'node:os'
import {dueReminders,reminderKey,REMINDER_GRACE_MS,TodoReminders,type ReminderTodo} from '../src/personal-agent/todo-reminders.js'

const AT='2026-12-08T15:00:00+08:00',AT_MS=Date.parse(AT)
const todo=(patch:Partial<ReminderTodo>={}):ReminderTodo=>({id:'t1',title:'给妈妈打电话',status:'open',remind_at:AT,...patch})

test('a reminder is due from its moment until the grace runs out, never early',()=>{
 const none=new Set<string>()
 assert.deepEqual(dueReminders([todo()],none,AT_MS-1000),[])
 assert.equal(dueReminders([todo()],none,AT_MS).length,1)
 assert.equal(dueReminders([todo()],none,AT_MS+59_000).length,1)
 assert.equal(dueReminders([todo()],none,AT_MS+REMINDER_GRACE_MS).length,1)
 assert.deepEqual(dueReminders([todo()],none,AT_MS+REMINDER_GRACE_MS+1),[],'too late is not caught up')
})

test('only open, doing and waiting todos with a reminder ring, and a rung one never rings again',()=>{
 const now=AT_MS+1000
 for(const status of ['open','doing','waiting'])assert.equal(dueReminders([todo({status})],new Set(),now).length,1,status)
 for(const status of ['done','cancelled'])assert.deepEqual(dueReminders([todo({status})],new Set(),now),[],status)
 assert.deepEqual(dueReminders([todo({remind_at:null}),todo({remind_at:undefined})],new Set(),now),[])
 assert.deepEqual(dueReminders([todo()],new Set([reminderKey('t1',AT)]),now),[])
 // The same instant written with another offset is another reminder: the key is the stored value.
 assert.equal(dueReminders([todo({remind_at:'2026-12-08T07:00:00Z'})],new Set([reminderKey('t1',AT)]),now).length,1)
})

async function withDir(run:(path:string)=>Promise<void>){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-todo-reminders-'))
 try{await run(join(dir,'state.todo-reminders.json'))}finally{await rm(dir,{recursive:true,force:true})}
}

test('the tick rings a due reminder once and lists it while the todo stays open at that moment',()=>withDir(async path=>{
 let now=AT_MS-30_000,changes=0;let todos=[todo(),todo({id:'t2',title:'交周报',remind_at:'2026-12-08T16:00:00+08:00'})]
 const reminders=new TodoReminders(path,()=>todos,()=>new Date(now),()=>{changes++})
 await reminders.open()
 assert.deepEqual(await reminders.tick(),[],'not yet');assert.deepEqual(reminders.active(),[])
 now=AT_MS+20_000
 const rung=await reminders.tick()
 assert.deepEqual(rung.map(r=>[r.id,r.todo_id,r.title,r.remind_at,r.fresh]),[[reminderKey('t1',AT),'t1','给妈妈打电话',AT,true]])
 assert.equal(changes,1)
 now+=60_000;assert.deepEqual(await reminders.tick(),[],'already rang');assert.equal(changes,1)
 assert.deepEqual(reminders.active().map(r=>r.todo_id),['t1'])
 todos=[todo({status:'done'}),todos[1]!];assert.deepEqual(reminders.active(),[],'done withdraws it')
 todos=[todo({status:'cancelled'})];assert.deepEqual(reminders.active(),[],'cancelled withdraws it')
 todos=[];assert.deepEqual(reminders.active(),[],'deleted withdraws it')
 await reminders.close()
}))

test('a changed remind_at withdraws the rung reminder and rings again at the new moment',()=>withDir(async path=>{
 let now=AT_MS;let todos=[todo()]
 const reminders=new TodoReminders(path,()=>todos,()=>new Date(now))
 await reminders.open();assert.equal((await reminders.tick()).length,1)
 const later='2026-12-08T15:10:00+08:00';todos=[todo({remind_at:later})]
 assert.deepEqual(reminders.active(),[],'the old moment is withdrawn')
 now=AT_MS+60_000;assert.deepEqual(await reminders.tick(),[],'the new moment has not come')
 now=Date.parse(later)+5000;assert.deepEqual((await reminders.tick()).map(r=>r.remind_at),[later])
 // Moving it back to a moment that already rang does not ring that moment twice.
 todos=[todo()];now=AT_MS+90_000;assert.deepEqual(await reminders.tick(),[])
 await reminders.close()
}))

test('a restarted runtime never records it again; it re-offers the banner only within the grace',()=>withDir(async path=>{
 let now=AT_MS+10_000;const todos=[todo()]
 const first=new TodoReminders(path,()=>todos,()=>new Date(now));await first.open()
 assert.equal((await first.tick()).length,1);await first.close()
 now+=30_000
 const second=new TodoReminders(path,()=>todos,()=>new Date(now));await second.open()
 assert.deepEqual(await second.tick(),[],'the record survives the restart')
 assert.deepEqual(second.active().map(r=>[r.todo_id,r.fresh]),[['t1',true]],'the banner may have been lost with the old process')
 now=AT_MS+REMINDER_GRACE_MS+1
 assert.deepEqual(second.active().map(r=>[r.todo_id,r.fresh]),[['t1',false]],'past the grace it stays only withdrawable')
 await second.close()
}))

test('a failed write records nothing, and the next tick inside the grace rings it',()=>withDir(async path=>{
 let now=AT_MS+5000,changes=0
 const reminders=new TodoReminders(path,()=>[todo()],()=>new Date(now),()=>{changes++});await reminders.open()
 await rm(dirname(path),{recursive:true,force:true});await writeFile(dirname(path),'a file where the directory was')
 await assert.rejects(reminders.tick());assert.deepEqual(reminders.active(),[]);assert.equal(changes,0)
 await rm(dirname(path),{force:true});await mkdir(dirname(path),{mode:0o700})
 now+=60_000;assert.equal((await reminders.tick()).length,1)
 now=AT_MS+REMINDER_GRACE_MS+1;await reminders.close()
}))

test('a write that fails until the grace passes never rings late',()=>withDir(async path=>{
 let now=AT_MS
 const reminders=new TodoReminders(path,()=>[todo()],()=>new Date(now));await reminders.open()
 await rm(dirname(path),{recursive:true,force:true});await writeFile(dirname(path),'blocked')
 await assert.rejects(reminders.tick())
 await rm(dirname(path),{force:true});await mkdir(dirname(path),{mode:0o700})
 now=AT_MS+REMINDER_GRACE_MS+1;assert.deepEqual(await reminders.tick(),[]);await reminders.close()
}))

test('an unreadable record starts empty instead of stopping the host',()=>withDir(async path=>{
 await writeFile(path,'{not json')
 const reminders=new TodoReminders(path,()=>[todo()],()=>new Date(AT_MS));await reminders.open()
 assert.equal((await reminders.tick()).length,1);await reminders.close()
}))
