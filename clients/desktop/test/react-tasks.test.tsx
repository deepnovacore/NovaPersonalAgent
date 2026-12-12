import test, { afterEach } from 'node:test'
import assert from 'node:assert/strict'
import React, { createRef } from 'react'
import { JSDOM } from 'jsdom'
const dom = new JSDOM('<!doctype html><html><body></body></html>', { url: 'http://localhost' })
Object.assign(globalThis, { window: dom.window, document: dom.window.document, HTMLElement: dom.window.HTMLElement, MutationObserver: dom.window.MutationObserver, IS_REACT_ACT_ENVIRONMENT: true })
const { render, fireEvent, waitFor, cleanup, act } = await import('@testing-library/react')
const { TasksPage, TaskDetail, ScheduledTasksPage, ScheduleEditor, ArtifactsPage } = await import('../src/renderer/react/tasks.tsx')
const { ScheduleDraft } = await import('../src/renderer/react/tasks/helpers.mjs')
afterEach(() => { cleanup(); dom.window.localStorage.clear() })
const task = (extra: any = {}) => ({ id:'t',conversation_id:'chat:t',goal:'Fix login',phase:'running',control_revision:0,goal_revision:0,controller:{kind:'nova'},session_ids:['s1','s2'],events:{items:[],next:0},artifact_refs:[],approvals:[],viewer:{client_id:'client',can_takeover:true},capabilities:{detail:'conversation',input:true},...extra })
const schedule = (extra: any = {}) => ({id:'s',revision:1,enabled:true,title:'Daily',goal:'Review priorities',acceptance:['Summary'],rule:{kind:'daily',time:'09:00',timezone:'UTC'},context:{todos:true,goals:true,tasks:true,memory:false,knowledge:false,messages:false,search:false},...extra})
const controller = (command: any, snapshot: any = {}) => ({ command, snapshot, connected:true, selectedId:'chat:t', voiceId:null, state:()=>({}), changed(){} })

test('conversation task status favors waiting and active work over old stopped records', async () => {
 let selected = '',created = 0,opened = ''
 const c:any = controller(async()=>{}, {conversations:{items:[{id:'chat:t',title:'Conversation',updated_at:new Date().toISOString()}]},tasks:[task({phase:'cancelled',updated_at:'2026-01-01'}),task({id:'new',phase:'waiting',waiting_reason:'task_effect_unknown',updated_at:'2026-10-28'})]})
 c.select=async(id:string)=>{selected=id}; c.create=async()=>{created++}
 const v=render(<TasksPage c={c} run={(f:any)=>f()} openTask={(id:string)=>{opened=id}} />)
 assert.equal(v.container.querySelector('.conversation-task')?.getAttribute('data-state'),'waiting')
 fireEvent.click(v.getByText('Conversation')); await waitFor(()=>assert.equal(selected,'chat:t'))
 fireEvent.click(v.getByText('创建任务')); await waitFor(()=>assert.equal(created,1))
 fireEvent.click(v.getAllByText('Fix login')[0]); await waitFor(()=>assert.equal(opened,'t'))
})

test('takeover is single flight and only receipted control enables the session composer', async () => {
 let resolve:any; const calls:any[]=[]; let current=task()
 const c=controller(async(method:string,params:any)=>{calls.push([method,params]);if(method==='tasks.control')return new Promise(r=>{resolve=r});return current})
 const ref=createRef<any>(),v=render(<TaskDetail ref={ref} id="t" c={c} run={(f:any)=>f()} onClose={()=>{}} />)
 await waitFor(()=>assert.ok(v.getByText('接管并回复')))
 assert.equal((v.getByLabelText('回复执行器') as HTMLTextAreaElement).disabled,true)
 fireEvent.click(v.getByText('接管并回复'));fireEvent.click(v.getByText('接管并回复'))
 assert.equal(calls.filter(c=>c[0]==='tasks.control').length,1)
 assert.equal((v.getByLabelText('回复执行器') as HTMLTextAreaElement).disabled,true)
 current=task({controller:{kind:'user',client_id:'client'},control_revision:1});await act(async()=>resolve(current))
 await waitFor(()=>assert.equal((v.getByLabelText('回复执行器') as HTMLTextAreaElement).disabled,false))
 assert.deepEqual(calls.find(c=>c[0]==='tasks.control')[1],{task_id:'t',control_revision:0,goal_revision:0,action:'takeover'})
 fireEvent.change(v.getByLabelText('回复执行器'),{target:{value:'session one'}})
 fireEvent.change(v.getByLabelText('执行器会话'),{target:{value:'s2'}})
 fireEvent.change(v.getByLabelText('回复执行器'),{target:{value:'session two'}})
 fireEvent.change(v.getByLabelText('执行器会话'),{target:{value:'s1'}})
 assert.equal((v.getByLabelText('回复执行器') as HTMLTextAreaElement).value,'session one')
})

test('unknown executor input persists its request and clears only the exact accepted receipt', async () => {
 const calls:any[]=[];let current=task({controller:{kind:'user',client_id:'client'},control_revision:2})
 const c=controller(async(method:string,params:any,options:any)=>{calls.push([method,params,options]);if(method==='tasks.input')throw Error('task_input_unknown');return current})
 const ref=createRef<any>(),v=render(<TaskDetail ref={ref} id="t" c={c} onClose={()=>{}} />)
 await waitFor(()=>assert.equal((v.getByLabelText('回复执行器') as HTMLTextAreaElement).disabled,false))
 fireEvent.change(v.getByLabelText('回复执行器'),{target:{value:'Keep exact draft'}});fireEvent.click(v.getByText('发送给执行器'))
 await waitFor(()=>assert.ok(v.getByText('刷新发送状态')))
 const request=calls.find(c=>c[0]==='tasks.input')[2].request_id
 assert.equal((v.getByLabelText('回复执行器') as HTMLTextAreaElement).value,'Keep exact draft')
 assert.equal((v.getByText('发送给执行器') as HTMLButtonElement).disabled,true)
 current={...current,input_receipt:{request_id:'other',status:'accepted'}};await act(async()=>ref.current.receive({type:'personal.state',tasks:[current]}))
 assert.equal((v.getByLabelText('回复执行器') as HTMLTextAreaElement).value,'Keep exact draft')
 current={...current,input_receipt:{request_id:request,status:'accepted'}};await act(async()=>ref.current.receive({type:'personal.state',tasks:[current]}))
 await waitFor(()=>assert.equal((v.getByLabelText('回复执行器') as HTMLTextAreaElement).value,''))
 assert.equal(calls.filter(c=>c[0]==='tasks.input').length,1)
})

test('public activity paginates exact cursors, retains warnings and escapes executor output', async () => {
 const events=Array.from({length:100},(_,i)=>({seq:i+1,kind:'message',sender:'executor',text:`Event ${i}`})); const calls:any[]=[]
 const c=controller(async(method:string,params:any)=>{calls.push([method,params]);return params.after===0?task({events:{items:events,next:100,incomplete:true,truncated:true}}):task({events:{items:[{seq:101,kind:'verification',text:JSON.stringify({kind:'correct',instruction:'Add regression'}),refs:['proof']},{seq:102,kind:'message',text:'<img src=x onerror=alert(1)>'}],next:102}})})
 const v=render(<TaskDetail id="t" c={c} onClose={()=>{}} />)
 await waitFor(()=>assert.ok(v.getByText('Event 0')));fireEvent.click(v.getByText('加载更多活动'))
 await waitFor(()=>assert.ok(v.getByText('需要修正：Add regression')))
 assert.equal(calls.at(-1)[1].after,100);assert.ok(v.getByText('Event 0'));assert.ok(v.getByText('部分公开活动缺失，请核对执行器与任务结果。'));assert.ok(v.getByText('较早活动已截断；任务与发送回执仍保留。'))
 assert.ok(v.getByText('<img src=x onerror=alert(1)>'));assert.equal(v.container.querySelector('img'),null)
})

test('schedule editing preserves stale text, requires reload and keeps timezone and ISO Sunday', async () => {
 const calls:any[]=[];const item=schedule({rule:{kind:'weekly',weekdays:[1],time:'09:00',timezone:'Asia/Shanghai'}})
 const c=controller(async(method:string,params:any)=>{calls.push([method,params]);if(method==='schedules.get')return item;if(method==='schedules.history')return {items:[]};if(method==='schedules.preview')return {next_slot:{scheduled_at:'2026-11-01T01:00:00Z'}};if(method==='schedules.update')throw Object.assign(Error('stale_schedule'),{refusal_code:'stale_schedule'});return {items:[]}}, {schedules:{items:[item],active_runs:[]}})
 const v=render(<ScheduledTasksPage c={c} openTask={()=>{}} selectedId="s" />)
 await waitFor(()=>assert.ok(v.getByText('编辑')));fireEvent.click(v.getByText('编辑'))
 await waitFor(()=>assert.ok(v.getByLabelText('任务名称')))
 fireEvent.change(v.getByLabelText('让 NearSide 做什么'),{target:{value:'Preserved goal'}})
 fireEvent.click(v.getByText('周一'));fireEvent.click(v.getByText('周日'))
 await waitFor(()=>assert.equal((v.getByText('保存定时任务') as HTMLButtonElement).disabled,false));fireEvent.click(v.getByText('保存定时任务'))
 await waitFor(()=>assert.ok(v.getByText('规则已更新，请载入最新版本后再保存。')))
 assert.equal((v.getByLabelText('让 NearSide 做什么') as HTMLTextAreaElement).value,'Preserved goal')
 assert.equal((v.getByText('保存定时任务') as HTMLButtonElement).disabled,true)
 assert.ok(v.getByText('载入最新版本'));assert.deepEqual(calls.find(c=>c[0]==='schedules.update')[1].input.rule,{kind:'weekly',weekdays:[7],time:'09:00',timezone:'Asia/Shanghai'})
})

test('schedule pause and task cancellation stay separate; active runs disable run now', async () => {
 const calls:any[]=[],item=schedule(); const c=controller(async(method:string,params:any)=>{calls.push([method,params]);if(method==='schedules.get'||method==='schedules.pause')return item;return {items:[]}}, {schedules:{items:[item],active_runs:[{schedule_id:'s',task_id:'t'}]},tasks:[task()]})
 const v=render(<ScheduledTasksPage c={c} selectedId="s" openTask={()=>{}} />)
 await waitFor(()=>assert.ok(v.getByText('暂停定时')));assert.equal((v.getByText('立即执行') as HTMLButtonElement).disabled,true)
 fireEvent.click(v.getByText('暂停定时'));await waitFor(()=>assert.ok(calls.find(c=>c[0]==='schedules.pause')));assert.equal(calls.some(c=>c[0]==='tasks.cancel'),false)
 fireEvent.click(v.getByText('停止当前任务'));await waitFor(()=>assert.ok(calls.find(c=>c[0]==='tasks.cancel')))
 assert.deepEqual(calls.find(c=>c[0]==='tasks.cancel')[1],{task_id:'t',control_revision:0,goal_revision:0})
})

test('task approvals are single flight, task-scoped and disabled without a connection', async()=>{
  const calls:any[]=[];let settle:any
  const detail=task({approvals:[{pending_approval_id:'approval-1',operation_summary:'Run check',allowed_decisions:['accept','decline']}]})
  const c=controller(async(method:string,params:any)=>{calls.push([method,params]);if(method==='conversations.approve')return new Promise(resolve=>{settle=resolve});return detail})
  const v=render(<TaskDetail id="t" c={c} onClose={()=>{}} />)
  await waitFor(()=>assert.ok(v.getByText('允许一次')));fireEvent.click(v.getByText('允许一次'));fireEvent.click(v.getByText('拒绝'))
  assert.equal(calls.filter(c=>c[0]==='conversations.approve').length,1);assert.deepEqual(calls.find(c=>c[0]==='conversations.approve')[1],{id:'chat:t',approval_id:'approval-1',approved:true})
  await act(async()=>settle({}));await waitFor(()=>assert.equal((v.getByText('拒绝') as HTMLButtonElement).disabled,false))
  c.connected=false;v.rerender(<TaskDetail id="t" c={c} onClose={()=>{}} />)
  for(const button of v.container.querySelectorAll('.task-controls button, section[aria-label="任务审批"] button'))assert.equal((button as HTMLButtonElement).disabled,true)
})

test('NearSide control permits reconciliation and Todo completion with exact version fences', async()=>{
  const calls:any[]=[];let detail=task({phase:'waiting',capabilities:{input:false,reconcile:true}})
  const c=controller(async(method:string,params:any)=>{calls.push([method,params]);return detail})
  const ref=createRef<any>(),v=render(<TaskDetail ref={ref} id="t" c={c} onClose={()=>{}} />)
  await waitFor(()=>assert.ok(v.getByText('已核对：未执行')))
  assert.equal((v.getByText('继续任务') as HTMLButtonElement).disabled,true)
  fireEvent.click(v.getByText('已核对：未执行'));await waitFor(()=>assert.ok(calls.find(c=>c[0]==='tasks.reconcile')))
  assert.deepEqual(calls.find(c=>c[0]==='tasks.reconcile')[1],{task_id:'t',control_revision:0,goal_revision:0,resolution:'not_run'})
  detail=task({phase:'completed',capabilities:{todo_conflict:true,todo:{title:'Ship',version:3}}});await act(async()=>ref.current.receive({type:'personal.state',tasks:[detail]}))
  fireEvent.click(v.getByText('标记 Todo 完成'));await waitFor(()=>assert.ok(calls.find(c=>c[0]==='tasks.complete_todo')))
  assert.deepEqual(calls.find(c=>c[0]==='tasks.complete_todo')[1],{task_id:'t',control_revision:0,goal_revision:0,todo_version:3})
})

test('changing task id ignores old reads and caches public history across inspector remounts',async()=>{
  let old:any;const calls:any[]=[]
  const history={items:new Map(),cursor:0,incomplete:false,truncated:false}
  const c=controller(async(method:string,params:any)=>{calls.push([method,params]);if(params.task_id==='old')return new Promise(resolve=>{old=resolve});return task({events:{items:params.after?[]:[{seq:7,kind:'message',text:'Saved activity'}],next:7}})})
  const v=render(<TaskDetail id="old" c={c} history={history} onClose={()=>{}} />)
  v.rerender(<TaskDetail id="t" c={c} history={history} onClose={()=>{}} />);await waitFor(()=>assert.ok(v.getByText('Saved activity')))
  await act(async()=>old(task({id:'old',goal:'Outdated task'})));assert.equal(v.queryByText('Outdated task'),null)
  v.unmount();const again=render(<TaskDetail id="t" c={c} history={history} onClose={()=>{}} />)
  await waitFor(()=>assert.ok(again.getByText('Saved activity')));assert.equal(calls.at(-1)[1].after,7)
})

test('schedule histories paginate, discuss results and adopt a goal with its current version',async()=>{
  const calls:any[]=[];let discussed='';const item=schedule()
  const result=(id:string)=>({run_id:id,task_id:'t',claimed_at:'2026-10-28T09:00:00Z',summary:{outcome:'completed',text:`Result ${id}`}})
  const c=controller(async(method:string,params:any)=>{calls.push([method,params]);if(method==='schedules.get')return item;if(method==='schedules.history')return params.cursor?{items:[result('r2')]}:{items:[result('r1')],next_cursor:'next'};return {}},{schedules:{items:[item],active_runs:[]},life:{goals:[{id:'g',title:'Ship',version:8}]}})
  const v=render(<ScheduledTasksPage c={c} selectedId="s" openTask={()=>{}} openResult={async id=>{discussed=id}} />)
  await waitFor(()=>assert.ok(v.getByText('Result r1')));fireEvent.click(v.getByText('更多记录'));await waitFor(()=>assert.ok(v.getByText('Result r2')))
  assert.ok(v.getByText('Result r1'));assert.deepEqual(calls.find(c=>c[0]==='schedules.history'&&c[1].cursor)[1],{id:'s',cursor:'next'})
  fireEvent.click(v.getAllByText('继续讨论')[0]);await waitFor(()=>assert.equal(discussed,'r1'))
  fireEvent.click(v.getAllByText('转为事项')[0]);await waitFor(()=>assert.equal((v.getByText('保存事项') as HTMLButtonElement).disabled,false));fireEvent.change(v.getByLabelText('事项类型'),{target:{value:'idea'}});fireEvent.change(v.getByLabelText('关联目标'),{target:{value:'g'}});fireEvent.click(v.getByText('保存事项'))
  await waitFor(()=>assert.ok(v.getByText('已保存到个人事项')))
  assert.deepEqual(calls.find(c=>c[0]==='schedules.adopt_result')[1],{run_id:'r1',title:'Daily',note:'Result r1',kind:'idea',goal_id:'g',goal_version:8})
})

test('lost schedule save acknowledgement locks the draft and retries the same request',async()=>{
  const calls:any[]=[];let writes=0
  const c=controller(async(method:string,params:any,options:any)=>{calls.push([method,params,options]);if(method==='schedules.presets'||method==='schedules.list'||method==='schedules.history')return {items:[]};if(method==='schedules.preview')return {next_slot:{scheduled_at:'2026-11-01T09:00:00Z'}};if(method==='schedules.create'){if(++writes===1)throw Error('timeout');return schedule(params.input)};return {}},{schedules:{items:[]},settings:{timezone:'UTC'}})
  const v=render(<ScheduledTasksPage c={c} openTask={()=>{}} />)
  fireEvent.click(v.getByText('创建定时任务'));fireEvent.change(v.getByLabelText('任务名称'),{target:{value:'Recover'}});fireEvent.change(v.getByLabelText('让 NearSide 做什么'),{target:{value:'Retain exact input'}})
  fireEvent.change(v.getByLabelText('完成标准（每行一条）'),{target:{value:'One\n\nTwo\n'}})
  await waitFor(()=>assert.equal((v.getByText('保存定时任务') as HTMLButtonElement).disabled,false));fireEvent.click(v.getByText('保存定时任务'))
  await waitFor(()=>assert.ok(v.getByText('重试确认保存')))
  assert.equal((v.getByLabelText('任务名称') as HTMLInputElement).disabled,true);assert.equal((v.getByLabelText('完成标准（每行一条）') as HTMLTextAreaElement).value,'One\n\nTwo\n')
  fireEvent.click(v.getByText('重试确认保存'));await waitFor(()=>assert.ok(v.getByText('编辑')))
  const writesMade=calls.filter(c=>c[0]==='schedules.create');assert.equal(writesMade.length,2);assert.deepEqual(writesMade[0],writesMade[1]);assert.deepEqual(writesMade[0][1].input.acceptance,['One','Two'])
})

test('external schedule navigation while a prior detail is loading opens the newest selection',async()=>{
  let resolveOld:any
  const c=controller(async(method:string,params:any)=>{if(method==='schedules.get'){if(params.id==='old')return new Promise(r=>{resolveOld=r});return schedule({id:'new',title:'Newest schedule'})}return {items:[]}},{schedules:{items:[]}})
  const v=render(<ScheduledTasksPage c={c} selectedId="old" openTask={()=>{}} />)
  await waitFor(()=>assert.ok(resolveOld));v.rerender(<ScheduledTasksPage c={c} selectedId="new" openTask={()=>{}} />)
  await act(async()=>resolveOld(schedule({id:'old',title:'Old schedule'})))
  await waitFor(()=>assert.ok(v.getByText('Newest schedule')))
})

test('approval deep links focus once and live updates preserve the active composer',async()=>{
  const current=task({controller:{kind:'user',client_id:'client'},approvals:[{pending_approval_id:'a',operation_summary:'Run check'}]})
  const c=controller(async()=>({...current,approvals:structuredClone(current.approvals)})),ref=createRef<any>()
  const v=render(<TaskDetail ref={ref} id="t" c={c} focusApproval onClose={()=>{}} />)
  await waitFor(()=>assert.ok(document.activeElement===v.getByText('允许一次')))
  const draft=v.getByLabelText('回复执行器');draft.focus();fireEvent.change(draft,{target:{value:'Do not interrupt'}})
  await act(async()=>ref.current.receive({type:'personal.state',tasks:[current]}))
  assert.ok(document.activeElement===draft, 'Live activity must preserve composer focus')
})

test('executor float rejects malformed snapshots and ignores older revisions',async()=>{
  const {ExecutorFloat}=await import('../src/renderer/react/tasks.tsx')
  const ref=createRef<any>(),opened:string[]=[]
  const v=render(<ExecutorFloat ref={ref} openTask={id=>opened.push(id)} taskFor={()=>'durable'} />)
  const frame={type:'executor.tasks',revision:2,active_project:'Project',tasks:[{work_id:'w',executor:'codex',project:'Project',title:'Execution',phase:'working',summary:'Public progress',ts:1}]}
  await act(async()=>ref.current.receive(frame));fireEvent.click(v.getByText('codex · 进行中'));fireEvent.click(v.getByText('查看详情'));assert.deepEqual(opened,['durable'])
  await act(async()=>ref.current.receive({...frame,revision:3,tasks:[{...frame.tasks[0],summary:'/tmp/private-path'}]}))
  assert.ok(v.getByText('Public progress'));assert.equal(v.queryByText('/tmp/private-path'),null)
  await act(async()=>ref.current.receive({...frame,revision:1,tasks:[]}));assert.ok(v.getByText('Public progress'))
  await act(async()=>ref.current.reset());assert.equal(v.container.querySelector('aside')?.hidden,true)
})

test('a completed save from an older editor cannot replace a newly selected schedule',async()=>{
  let finishSave:any
  const c=controller(async(method:string,params:any)=>{if(method==='schedules.get')return schedule({id:params.id,title:params.id==='new'?'Newest schedule':'Old schedule'});if(method==='schedules.preview')return {next_slot:{scheduled_at:'2026-11-01T09:00:00Z'}};if(method==='schedules.update')return new Promise(resolve=>{finishSave=resolve});return {items:[]}},{schedules:{items:[]}})
  const v=render(<ScheduledTasksPage c={c} selectedId="old" openTask={()=>{}} />)
  await waitFor(()=>assert.ok(v.getByText('编辑')));fireEvent.click(v.getByText('编辑'))
  await waitFor(()=>assert.equal((v.getByText('保存定时任务') as HTMLButtonElement).disabled,false));fireEvent.click(v.getByText('保存定时任务'))
  await waitFor(()=>assert.ok(finishSave));v.rerender(<ScheduledTasksPage c={c} selectedId="new" openTask={()=>{}} />)
  await waitFor(()=>assert.ok(v.getByText('Newest schedule')))
  await act(async()=>finishSave(schedule({id:'old',title:'Saved old schedule'})))
  assert.ok(v.getByText('Newest schedule'));assert.equal(v.queryByText('Saved old schedule'),null)
})

test('schedule editor shows a draft change made before its subscription and previews once', async () => {
 const next={scheduled_at:'2030-01-01T01:00:00.000Z'};let previews=0
 const model:any=new ScheduleDraft({title:'Before',goal:'g',acceptance:['a'],rule:{kind:'daily',time:'09:00',timezone:'Asia/Shanghai'}},async(method:string)=>{if(method==='schedules.preview'){previews++;return {next_slot:next}}return {}})
 const subscribe=model.subscribe
 // Simulates a change landing between render and subscription: it must not be dropped.
 model.subscribe=(listener:()=>void)=>{model.set('title','Late edit');return subscribe(listener)}
 const v=render(<ScheduleEditor model={model} onSaved={()=>{}} onCancel={()=>{}} onReload={()=>{}} />)
 await waitFor(()=>assert.equal((v.getByLabelText('任务名称') as HTMLInputElement).value,'Late edit'))
 await waitFor(()=>assert.match(v.container.querySelector('.schedule-preview')!.textContent!,/首次执行/))
 assert.equal(previews,1)
})
test('a finished one-off schedule is renamed without a future slot, and a new time needs one', async () => {
 const sent:any[]=[],rule={kind:'once',date:'2020-01-01',time:'09:00',timezone:'Asia/Shanghai'}
 const model:any=new ScheduleDraft({id:'s1',revision:3,title:'Before',goal:'g',acceptance:['a'],rule,context:{}},async(method:string,params:any)=>{if(method==='schedules.preview')return {next_slot:params.rule.date.startsWith('2020')?null:{scheduled_at:'2030-01-01T01:00:00.000Z'}};sent.push({method,params});return {id:'s1'}})
 const v=render(<ScheduleEditor model={model} onSaved={()=>{}} onCancel={()=>{}} onReload={()=>{}} />)
 // assert.match, not assert.ok: a failing assert.ok re-parses the rest of this file to build its message, on every poll.
 await waitFor(()=>assert.match(v.container.querySelector('.schedule-preview')!.textContent!,/已经执行过/))
 assert.equal(model.error,'');assert.equal((v.getByText('保存定时任务') as HTMLButtonElement).disabled,false)
 model.set('title','After');await model.save()
 assert.equal(sent[0].method,'schedules.update');assert.equal(sent[0].params.input.title,'After');assert.equal(sent[0].params.expected_revision,3)
 model.set('rule',{timezone:rule.timezone,time:rule.time,date:rule.date,kind:'once'});assert.equal(model.keepsRule,true)
 model.set('rule',{...rule,date:'2020-01-02'});await model.preview()
 assert.equal(model.keepsRule,false);await assert.rejects(model.save(),/preview_required/)
})

const artifact = (extra: any = {}) => ({id:'a1',title:'landing',name:'index.html',type:'web',size:10,updated_at:'2026-01-01T00:00:00Z',source:{kind:'task',conversation_id:'chat:t',task_id:'t',title:'做官网',ref:'workspace-file:index.html'},...extra})
const rows = () => [artifact(),artifact({id:'a2',title:'数据',name:'数据.csv',type:'sheet',source:{kind:'build',conversation_id:'build:1',title:'周报'}})]

test('artifact gallery searches, filters, opens by id and reveals its source', async () => {
 const calls:any[]=[],opened:string[]=[]
 const c=controller(async(method:string,params:any)=>{calls.push([method,params]);if(method==='artifacts.list')return {items:rows()};if(method==='artifacts.preview')return {kind:'html',media_type:'text/html',data_base64:''};return {opened:true}},{capabilities:{artifacts:true}})
 const v=render(<ArtifactsPage c={c} run={(f:any)=>f()} api={{personal:{artifactThumbnail:async()=>null}}} openTask={(id:string)=>opened.push(id)} openConversation={(id:string)=>opened.push(id)} now={Date.parse('2026-01-03T00:00:00Z')}/>)
 await waitFor(()=>v.getByText('landing'))
 assert.match(v.container.querySelector('.artifact-meta')!.textContent!,/做官网 · /)
 // A thumbnail that cannot be made leaves the icon, never a broken image.
 await waitFor(()=>assert.ok(calls.some(([method])=>method==='artifacts.preview')));assert.equal(v.container.querySelector('.artifact-cover img'),null)
 fireEvent.change(v.getByLabelText('搜索作品'),{target:{value:'周报'}});assert.equal(v.queryByText('landing'),null);assert.ok(v.getByText('数据'))
 fireEvent.change(v.getByLabelText('搜索作品'),{target:{value:'nothing'}});assert.ok(v.getByText('没有匹配的作品'))
 fireEvent.change(v.getByLabelText('搜索作品'),{target:{value:''}});fireEvent.change(v.getByLabelText('作品类型'),{target:{value:'sheet'}});assert.equal(v.queryByText('landing'),null)
 fireEvent.change(v.getByLabelText('作品类型'),{target:{value:'all'}})
 fireEvent.click(v.getByLabelText('列表'));assert.equal(v.container.querySelector('.artifact-grid')!.getAttribute('data-view'),'list');assert.equal(dom.window.localStorage.getItem('nova:artifacts-view'),'list')
 fireEvent.click(v.getByText('landing'));await waitFor(()=>assert.deepEqual(calls.at(-1),['artifacts.open',{id:'a1'}]))
 fireEvent.click(v.getByLabelText('更多操作：landing'));fireEvent.click(v.getByText('在文件夹中显示'));await waitFor(()=>assert.deepEqual(calls.at(-1),['artifacts.open',{id:'a1',reveal:true}]))
 fireEvent.click(v.getByLabelText('更多操作：landing'));fireEvent.click(v.getByText('查看来源任务'));await waitFor(()=>assert.deepEqual(opened,['t']))
 fireEvent.click(v.getByLabelText('更多操作：数据'));fireEvent.click(v.getByText('查看来源任务'));await waitFor(()=>assert.deepEqual(opened,['t','build:1']))
})

test('artifact gallery shows a thumbnail when one is made and refetches only when work moved', async () => {
 let lists=0;const image='data:image/jpeg;base64,AA=='
 const c:any=controller(async(method:string)=>{if(method==='artifacts.list'){lists++;return {items:[artifact({id:'thumb'})]}}return {kind:'html',media_type:'text/html',data_base64:''}},{revision:1,tasks:[task()]})
 const page=()=><ArtifactsPage c={c} api={{personal:{artifactThumbnail:async()=>image}}}/>,v=render(page())
 await waitFor(()=>assert.equal(v.container.querySelector('.artifact-cover img')?.getAttribute('src'),image))
 c.snapshot={...c.snapshot,revision:2};v.rerender(page());await new Promise(resolve=>setTimeout(resolve,700));assert.equal(lists,1)
 c.snapshot={...c.snapshot,revision:3,tasks:[task({artifact_refs:['workspace-file:index.html']})]};v.rerender(page());await waitFor(()=>assert.equal(lists,2),{timeout:2000})
})

test('artifact starters only prefill a draft and the empty state explains itself', async () => {
 const drafts:string[]=[],calls:string[]=[]
 const c=controller(async(method:string)=>{calls.push(method);return {items:[]}})
 const v=render(<ArtifactsPage c={c} run={(f:any)=>f()} compose={(text:string)=>drafts.push(text)}/>)
 await waitFor(()=>v.getByText('NearSide 做好的网页和文档会出现在这里'))
 fireEvent.click(v.getByText('网页'));await waitFor(()=>assert.deepEqual(drafts,['做一个网页：']));assert.deepEqual(calls,['artifacts.list'])
})

test('artifact gallery explains a missing file and a failed load', async () => {
 let fail=true,lists=0
 const c=controller(async(method:string)=>{if(method==='artifacts.list'){lists++;if(fail)throw Error('internal_error');return {items:[artifact({id:'gone',type:'document',name:'a.pdf'})]}}throw Object.assign(Error('操作未完成，请刷新后重试'),{refusal_code:'artifact_unavailable'})})
 const v=render(<ArtifactsPage c={c}/>)
 await waitFor(()=>v.getByText('无法读取作品，请重试'));fail=false;fireEvent.click(v.getByText('重试'))
 await waitFor(()=>v.getByText('landing'));fireEvent.click(v.getByText('landing'));await waitFor(()=>v.getByText('文件已移动或删除'))
 // The list refreshes because of it; the explanation stays.
 await act(async()=>{await new Promise(resolve=>setTimeout(resolve,800))});assert.equal(lists,3);assert.ok(v.getByText('文件已移动或删除'))
})

test('task detail opens only refs that are finished artifacts of this task', async () => {
 const calls:any[]=[]
 const c=controller(async(method:string,params:any)=>{calls.push([method,params]);return method==='artifacts.list'?{items:[artifact(),artifact({id:'other',source:{kind:'task',task_id:'else',conversation_id:'x',title:'',ref:'workspace-file:app.ts'}})]}:method==='artifacts.open'?{}:task({artifact_refs:['workspace-file:index.html','workspace-file:app.ts']})},{capabilities:{artifacts:true}})
 const v=render(<TaskDetail id="t" c={c} run={(f:any)=>f()} onClose={()=>{}}/>)
 await waitFor(()=>assert.equal(v.container.querySelectorAll('.artifact-ref').length,1))
 fireEvent.click(v.container.querySelector('.artifact-ref')!);await waitFor(()=>assert.deepEqual(calls.at(-1),['artifacts.open',{id:'a1'}]))
})
