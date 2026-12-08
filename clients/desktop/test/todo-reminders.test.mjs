import test from 'node:test'
import assert from 'node:assert/strict'
import {createSystemNotifier} from '../src/main/system-notifier.mjs'
import {createReminderRelay,localMoment,reminderMutation,SNOOZE_MS} from '../src/renderer/todo-reminders.mjs'
import {ENGLISH_MESSAGES} from '../src/renderer/messages.en.mjs'

const AT='2026-12-08T15:00:00+08:00'
const reminder=(patch={})=>({id:'t1@'+AT,todo_id:'t1',title:'给妈妈打电话',remind_at:AT,fired_at:'2026-12-08T07:00:10.000Z',fresh:true,...patch})

const localClock=moment=>{const d=new Date(moment);return `${String(d.getHours()).padStart(2,'0')}:${String(d.getMinutes()).padStart(2,'0')}`}
function setup({platform='darwin',enabled=true,focused=false,failShow=()=>false,reminderFailed=()=>{}}={}){
 const shown=[],actions=[],state={activations:[]}
 class FakeNotification{
  static isSupported(){return true}
  constructor(init){this.init=init;this.handlers={};this.closed=false;shown.push(this)}
  on(event,handler){this.handlers[event]=handler;return this}
  show(){if(failShow(this))throw Error('show failed')}
  close(){this.closed=true}
 }
 const notifier=createSystemNotifier({Notification:FakeNotification,platform,isEnabled:()=>enabled,
  windowState:()=>({visible:true,focused}),activate:options=>{state.activations.push(options)},shell:{},
  translate:source=>source,reminderAction:action=>{actions.push(action)},reminderFailed})
 return {notifier,shown,actions,state}
}

test('a fresh reminder rings even while the workbench is focused, with the todo as title and the time in the body',()=>{
 const {notifier,shown,state}=setup({focused:true})
 assert.equal(notifier.remind({items:[reminder()]}),'shown')
 assert.equal(shown.length,1);assert.equal(shown[0].init.title,'给妈妈打电话');assert.equal(shown[0].init.body,localClock(AT)+' · 到点了')
 shown[0].handlers.click();assert.deepEqual(state.activations,[{}],'a click opens the main window')
})

test('the banner shows the instant on this machine\'s clock, not the digits it was written with',()=>{
 const {notifier,shown}=setup(),utc='2026-12-08T07:00:00Z'
 notifier.remind({items:[reminder({id:'t1@'+utc,remind_at:utc})]})
 assert.equal(shown[0].init.body,localClock(utc)+' · 到点了');assert.equal(localClock(utc),localClock(AT))
})

test('one banner failing does not stop the next, and only shown ones count as rung',()=>{
 let broken=true
 const {notifier,shown}=setup({failShow:n=>broken&&n.init.title==='坏的'})
 assert.equal(notifier.remind({items:[reminder({title:'坏的'}),reminder({id:'t2@'+AT,todo_id:'t2',title:'好的'})]}),'partial')
 assert.deepEqual(shown.map(n=>n.init.title),['坏的','好的'])
 broken=false
 notifier.remind({items:[reminder({title:'坏的'}),reminder({id:'t2@'+AT,todo_id:'t2',title:'好的'})]})
 assert.deepEqual(shown.map(n=>n.init.title),['坏的','好的','坏的'],'the failed one is offered again, the shown one is not')
 const all=setup({failShow:()=>true});assert.equal(all.notifier.remind({items:[reminder()]}),'failed')
})

test('the same reminder rings once, and one carried over from before a restart does not ring',()=>{
 const {notifier,shown}=setup()
 notifier.remind({items:[reminder()]});assert.equal(notifier.remind({items:[reminder()]}),'duplicate')
 assert.equal(notifier.remind({items:[reminder(),reminder({id:'t2@'+AT,todo_id:'t2',fresh:false})]}),'duplicate')
 assert.equal(shown.length,1)
})

test('a reminder that leaves the list (done, cancelled, rescheduled elsewhere) is withdrawn',()=>{
 const {notifier,shown}=setup()
 notifier.remind({items:[reminder(),reminder({id:'t2@'+AT,todo_id:'t2',title:'交周报'})]})
 notifier.remind({items:[reminder({id:'t2@'+AT,todo_id:'t2',title:'交周报'})]})
 assert.deepEqual(shown.map(n=>n.closed),[true,false])
})

test('macOS and Windows get Done and Snooze buttons that report back; Linux gets a plain clickable banner',()=>{
 for(const platform of ['darwin','win32']){
  const {notifier,shown,actions}=setup({platform})
  notifier.remind({items:[reminder()]})
  assert.deepEqual(shown[0].init.actions.map(a=>a.text),['完成','稍后 10 分钟'],platform)
  shown[0].handlers.action({actionIndex:1})
  notifier.remind({items:[reminder({id:'t2@'+AT,todo_id:'t2'})]});shown[1].handlers.action(undefined,0)
  assert.deepEqual(actions,[{todo_id:'t1',remind_at:AT,action:'snooze'},{todo_id:'t2',remind_at:AT,action:'done'}],platform)
 }
 const linux=setup({platform:'linux'});linux.notifier.remind({items:[reminder()]})
 assert.equal(linux.shown[0].init.actions,undefined);assert.equal(linux.shown[0].handlers.action,undefined)
})

test('reminders respect the system notification switch and reject malformed payloads',()=>{
 const off=setup({enabled:false});assert.equal(off.notifier.remind({items:[reminder()]}),'disabled');assert.equal(off.shown.length,0)
 assert.throws(()=>off.notifier.remind({items:[{...reminder(),remind_at:'15:00'}]}),/invalid reminder payload/)
 assert.throws(()=>off.notifier.remind({}),/invalid reminder payload/)
})

test('the relay forwards only changes, never for a snapshot without the list, and again after a reconnect',()=>{
 const relay=createReminderRelay(),snapshot={todo_reminders:[reminder()]}
 assert.equal(relay.observe({},{connected:true}),null)
 assert.deepEqual(relay.observe(snapshot,{connected:true}),{items:[{id:'t1@'+AT,todo_id:'t1',title:'给妈妈打电话',remind_at:AT,fresh:true}]})
 assert.equal(relay.observe({...snapshot},{connected:true}),null)
 assert.deepEqual(relay.observe({todo_reminders:[]},{connected:true}),{items:[]})
 assert.equal(relay.observe(snapshot,{connected:false}),null)
 assert.ok(relay.observe({todo_reminders:[]},{connected:true}),'a reconnect resends the list')
})

test('a hand-off that did not fully show resends the same list with the next snapshot; the main process dedupes',()=>{
 const relay=createReminderRelay(),snapshot={todo_reminders:[reminder()]}
 assert.ok(relay.observe(snapshot,{connected:true}));relay.settled('failed')
 assert.ok(relay.observe({...snapshot},{connected:true}),'retried after a failure')
 relay.settled('partial');assert.ok(relay.observe({...snapshot},{connected:true}),'retried after a partial show')
 relay.settled('shown');assert.equal(relay.observe({...snapshot},{connected:true}),null,'quiet once shown')
 relay.settled('duplicate');assert.equal(relay.observe({...snapshot},{connected:true}),null)
 // End to end: the item that failed rings on the retry, the one that showed does not ring twice.
 let broken=true;const {notifier,shown}=setup({failShow:n=>broken&&n.init.title==='坏的'})
 const flow=createReminderRelay(),list={todo_reminders:[reminder({title:'坏的'}),reminder({id:'t2@'+AT,todo_id:'t2',title:'好的'})]}
 flow.settled(notifier.remind(flow.observe(list,{connected:true})));broken=false
 flow.settled(notifier.remind(flow.observe({...list},{connected:true})))
 assert.deepEqual(shown.map(n=>n.init.title),['坏的','好的','坏的'])
 assert.equal(flow.observe({...list},{connected:true}),null)
})

test('a banner the OS refuses after show() returned tells the relay, and the next snapshot rings it',()=>{
 const relay=createReminderRelay(),{notifier,shown}=setup({reminderFailed:()=>relay.settled('failed')}),list={todo_reminders:[reminder()]}
 relay.settled(notifier.remind(relay.observe(list,{connected:true})))
 assert.equal(relay.observe({...list},{connected:true}),null,'shown, so quiet')
 shown[0].handlers.failed({},'denied')
 relay.settled(notifier.remind(relay.observe({...list},{connected:true})))
 assert.equal(shown.length,2,'the refused banner is offered again');assert.equal(relay.observe({...list},{connected:true}),null)
})

test('Done and Snooze become life.mutate updates against the current todo, and a stale action does nothing',()=>{
 const todo={id:'t1',version:3,status:'open',remind_at:AT},snapshot={life:{todos:[todo]}},now=new Date('2026-12-08T07:00:30Z')
 assert.deepEqual(reminderMutation(snapshot,{action:'done',todo_id:'t1',remind_at:AT},now),{op:'update',kind:'todo',id:'t1',expected_version:3,status:'done'})
 const snooze=reminderMutation(snapshot,{action:'snooze',todo_id:'t1',remind_at:AT},now)
 assert.equal(Date.parse(snooze.remind_at),now.getTime()+SNOOZE_MS);assert.match(snooze.remind_at,/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$/)
 assert.equal(reminderMutation({life:{todos:[{...todo,status:'done'}]}},{action:'done',todo_id:'t1',remind_at:AT},now),null)
 assert.equal(reminderMutation({life:{todos:[{...todo,remind_at:'2026-12-08T16:00:00+08:00'}]}},{action:'snooze',todo_id:'t1',remind_at:AT},now),null)
 assert.equal(reminderMutation({life:{todos:[]}},{action:'done',todo_id:'t1',remind_at:AT},now),null)
})

test('localMoment writes the local wall clock with its offset',()=>{
 const date=new Date('2026-12-08T07:00:00Z'),text=localMoment(date)
 assert.equal(Date.parse(text),date.getTime())
 const offset=-date.getTimezoneOffset();assert.ok(text.endsWith(`${offset<0?'-':'+'}${String(Math.trunc(Math.abs(offset)/60)).padStart(2,'0')}:${String(Math.abs(offset)%60).padStart(2,'0')}`))
})

test('reminder copy has English',()=>{
 for(const source of ['到点了','稍后 10 分钟','完成'])assert.ok(Object.hasOwn(ENGLISH_MESSAGES,source),source)
})
