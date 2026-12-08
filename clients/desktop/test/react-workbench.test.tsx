import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body><div id="personal-root"></div><div id="personal-orb-host"></div></body></html>',{url:'http://localhost'})
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,MutationObserver:dom.window.MutationObserver,CustomEvent:dom.window.CustomEvent,localStorage:dom.window.localStorage,IS_REACT_ACT_ENVIRONMENT:true})
dom.window.HTMLMediaElement.prototype.pause=function(){}
const {act,fireEvent,waitFor}=await import('@testing-library/react')
const {mountPersonalView}=await import('../src/renderer/react/personal-view.tsx')
const {personalState,fixedNow}=await import('./react-fixtures/personal-state.mjs')
const views:any[]=[]
afterEach(async()=>{for(const view of views.splice(0))await act(async()=>view.dispose());document.body.innerHTML='<div id="personal-root"></div><div id="personal-orb-host"></div>';localStorage.clear()})
async function mount(extra:Record<string,any>={}){
 let view:any;const sent:any[]=[];const listeners=new Map<string,Function>();let stops=0
 const on=(name:string)=>(callback:Function)=>{listeners.set(name,callback);return()=>{stops++;listeners.delete(name)}}
 const api={personal:{onPresentationRequest:on('presentation'),onCollapsed:on('collapsed'),onMaximized:on('maximized'),setUnread:async()=>{}},orbMenu:{openSettings:()=>{}},windowControls:{},computerUse:{onStop:on('computer-stop'),overlay:()=>{},clear:()=>{}}}
 const send=(frame:any)=>{sent.push(frame);queueMicrotask(()=>{if(frame.type==='personal.command')view.receive({type:'personal.result',request_id:frame.request_id,ok:true,data:frame.method==='presentation.set'?{mode:frame.params.mode}:frame.method==='conversations.select'?{...view.controller.snapshot.conversations,selected_id:frame.params.id}:{}});if(frame.type==='input.text')view.receive({type:'input.text_result',request_id:frame.request_id,conversation_id:frame.conversation_id,ok:true})});return true}
 await act(async()=>{view=mountPersonalView({api,send,start:async()=>{},stop:async()=>{},tasks:()=>({tasks:[]}),results:()=>[],...extra});views.push(view);await view.controller.connect();view.receive({type:'client.ready',input_instance_id:'ui-test',capabilities:['text_input']});view.receive(personalState())})
 return {view,sent,listeners,stops:()=>stops}
}
test('React workbench preserves left chat and right workspace while keyboard tabs move focus',async()=>{
 const {view}=await mount()
 const root=document.getElementById('personal-workspace')!,chat=root.querySelector('.nova-column')!,workspace=root.querySelector('.workspace')!
 assert.equal(chat.nextElementSibling,workspace)
 const first=root.querySelector<HTMLButtonElement>('[role="tab"][data-page="timeline"]')!
 assert.equal(first.getAttribute('aria-selected'),'true')
 await act(async()=>fireEvent.keyDown(first,{key:'ArrowRight'}))
 const next=root.querySelector<HTMLButtonElement>('[data-page="tasks"]')!
 assert.equal(next.getAttribute('aria-selected'),'true');assert.equal(document.activeElement,next)
 assert.equal(document.getElementById('workbench-panel')!.getAttribute('aria-labelledby'),next.id)
 assert.equal(view.controller.selectedId,'chat:main')
})
test('proactive work appears as one 工作 tab only when the runtime offers orchestration',async()=>{
 const {view}=await mount()
 const root=document.getElementById('personal-workspace')!
 assert.equal(root.querySelector('[data-page="work"]'),null)
 const {createFixture}=await import('../src/renderer/react/orchestration/fixture.ts')
 const fixture=createFixture('empty')
 try{await act(async()=>view.receive({...personalState(2),orchestration:fixture.snapshot()}))}finally{fixture.dispose()}
 const tabs=[...root.querySelectorAll('[role="tab"][data-page]')].map(tab=>tab.getAttribute('data-page'))
 assert.deepEqual(tabs.slice(0,2),['timeline','work'])
 await act(async()=>fireEvent.click(root.querySelector('[data-page="work"]')!))
 const sub=[...root.querySelectorAll('[aria-label="工作类型"] [role="tab"]')].map(tab=>tab.textContent)
 assert.deepEqual(sub,['飞书','智能体','工作区','规则'])
 assert.equal(root.querySelector('[aria-label="工作类型"] [role="tab"]')!.getAttribute('aria-selected'),'true')
})
test('controller updates preserve focused composer text, and disconnect retains the draft',async()=>{
 const {view}=await mount(),draft=document.querySelector<HTMLTextAreaElement>('[aria-label="消息草稿"]')!
 await act(async()=>fireEvent.change(draft,{target:{value:'未发送的草稿'}}))
 draft.focus();const controller=view.controller
 await act(async()=>view.receive(personalState(2)))
 assert.equal(view.controller,controller);assert.equal(document.querySelector('[aria-label="消息草稿"]'),draft);assert.equal(draft.value,'未发送的草稿');assert.equal(document.activeElement,draft)
 await act(async()=>view.controller.disconnect())
 assert.equal(draft.value,'未发送的草稿');assert.equal(view.controller.draft,'未发送的草稿')
 assert.ok(document.querySelector('.workbench-status')!.textContent!.includes('草稿保留'))
})
test('disposing the workbench releases presentation/window/overlay subscriptions',async()=>{
 const {view,listeners,stops}=await mount();assert.equal(listeners.size,4)
 await act(async()=>view.dispose());views.splice(views.indexOf(view),1)
 assert.equal(stops(),4);assert.equal(listeners.size,0);assert.equal(document.getElementById('personal-workspace'),null)
})

test('a system notification opens main chat even when an unrelated approval is pending',async()=>{
 const {view,sent,listeners}=await mount(),state=personalState(2)
 state.pending_approvals=[{approval_id:'other-approval',conversation_id:'topic:review',task_id:'other-task',summary:'Unrelated approval'}] as any
 await act(async()=>view.receive(state))
 await act(async()=>view.controller.select('topic:review'))
 await act(async()=>{listeners.get('presentation')!('workbench',{attention:true,conversationId:'chat:main'})})
 await waitFor(()=>assert.equal(view.controller.selectedId,'chat:main'))
 assert.equal(sent.some(frame=>frame.method==='tasks.get'&&frame.params.task_id==='other-task'),false)
 assert.equal((document.getElementById('chat-pane') as HTMLElement).hidden,false)
})

test('unsaved workspace edits survive Tasks and return without changing the conversation',async()=>{
 const {view}=await mount()
 const tab=(page:string)=>document.querySelector<HTMLButtonElement>(`[role="tab"][data-page="${page}"]`)!
 await act(async()=>fireEvent.click(tab('goals')))
 await act(async()=>fireEvent.click([...document.querySelectorAll<HTMLButtonElement>('#workbench-panel [role="tab"]')].find(b=>b.textContent==='想法')!))
 const edit=[...document.querySelectorAll<HTMLButtonElement>('#workbench-panel button')].find(button=>button.textContent==='编辑')!
 await act(async()=>fireEvent.click(edit))
 const title=document.querySelector<HTMLInputElement>('[aria-label="想法标题"]')!
 await act(async()=>fireEvent.change(title,{target:{value:'保留跨页面草稿'}}))
 await act(async()=>fireEvent.click(tab('tasks')))
 await act(async()=>fireEvent.click(tab('goals')))
 await act(async()=>fireEvent.click([...document.querySelectorAll<HTMLButtonElement>('#workbench-panel [role="tab"]')].find(b=>b.textContent==='想法')!))
 assert.equal(document.querySelector<HTMLInputElement>('[aria-label="想法标题"]')?.value,'保留跨页面草稿')
 assert.equal(view.controller.selectedId,'chat:main')
})

test('executor progress resets revisions on reconnect and malformed frames cannot poison sequencing',async()=>{
 const {view}=await mount()
 const frame=(revision:number,title:string)=>({type:'executor.tasks',revision,active_project:'Project',tasks:[{work_id:'w',executor:'codex',project:'Project',title,phase:'working',summary:'Public progress',ts:1}]})
 await act(async()=>view.receive(frame(100,'Old executor')))
 let pill=document.querySelector<HTMLButtonElement>('.executor-float-pill')!;assert.ok(pill)
 await act(async()=>fireEvent.click(pill));assert.ok(document.querySelector('.executor-float')!.textContent!.includes('Old executor'))
 await act(async()=>view.receive({type:'client.ready',input_instance_id:'restarted',capabilities:['text_input']}))
 assert.equal((document.querySelector('.executor-float') as HTMLElement).hidden,true)
 await act(async()=>view.receive({...frame(Infinity,'Malformed'),tasks:[{bad:true}]}))
 await act(async()=>view.receive(frame(1,'Fresh executor')))
 pill=document.querySelector<HTMLButtonElement>('.executor-float-pill')!;assert.ok(pill)
 await act(async()=>fireEvent.click(pill));assert.ok(document.querySelector('.executor-float')!.textContent!.includes('Fresh executor'))
})

test('React theme sets the document language without translating user message content',async()=>{
 const {setLanguage}=await import('../src/renderer/locale.mjs')
 setLanguage('en')
 try{await mount();assert.equal(document.documentElement.lang,'en');assert.ok(document.querySelector('.chat-history')!.textContent!.includes('Help me plan a focused week.'))}finally{setLanguage('zh-CN')}
})


test('taskless executor approval entries reveal the selected workbench dock from both surfaces',async()=>{
 const {view,sent}=await mount(),state=personalState(2)
 state.pending_approvals=[{approval_id:'approval:taskless',conversation_id:'topic:review',summary:'Inspect a public file'}] as any
 await act(async()=>view.receive(state))
 const entry=document.querySelector<HTMLButtonElement>('.presentation-waiting button')!
 await act(async()=>fireEvent.click(entry))
 assert.equal(view.controller.selectedId,'topic:review')
 assert.equal(view.controller.presentationMode,'workbench')
 assert.equal((document.getElementById('chat-pane') as HTMLElement).hidden,false)
 assert.ok(document.querySelector('.approval-dock [data-approval-id="approval:taskless"]'))
 assert.equal(sent.some(frame=>frame.method==='conversations.approve'),false)
 await act(async()=>view.controller.setPresentation('orb'))
 const orb=document.querySelector<HTMLButtonElement>('#personal-orb-host .personal-orb-task')
 assert.ok(orb,'an approval without a task still has an orb entry')
 assert.ok(orb.textContent!.includes('Inspect a public file'))
 assert.equal(document.querySelector('#personal-orb-host .approval-dock'),null)
 await act(async()=>fireEvent.click(orb))
 assert.equal(view.controller.presentationMode,'workbench')
 assert.equal((document.getElementById('chat-pane') as HTMLElement).hidden,false)
 const allow=[...document.querySelectorAll<HTMLButtonElement>('.approval-dock button')].find(button=>button.textContent==='允许')!
 await act(async()=>fireEvent.click(allow))
 const approvals=sent.filter(frame=>frame.method==='conversations.approve')
 assert.equal(approvals.length,1)
 assert.deepEqual(approvals[0].params,{id:'topic:review',approval_id:'approval:taskless',approved:true})
})
test('project confirmation entry keeps its separate orb route',async()=>{
 const {view}=await mount(),state=personalState(2)
 state.pending_confirmations=[{proposal_id:'proposal:project',conversation_id:'topic:review',workspace:'Demo',session:'Current',summary:'Confirm project'}] as any
 await act(async()=>view.receive(state))
 await act(async()=>fireEvent.click(document.querySelector('.presentation-waiting button')!))
 assert.equal(view.controller.selectedId,'topic:review')
 assert.equal(view.controller.presentationMode,'orb')
})

test('runtime names win over the desktop profile everywhere once a snapshot exists',async()=>{
 const {view}=await mount();await act(async()=>view.identity({profile:{assistantName:'旧副本',userName:'旧称呼',namesMigrated:true}}))
 const state:any=personalState(2);state.soul={assistant_name:'小星'};state.settings={...state.settings,user_name:'小林'}
 await act(async()=>view.receive(state))
 assert.equal(document.querySelector('.chat-assistant .conversation-title')!.textContent,'小星')
 assert.equal(document.body.textContent!.includes('旧副本'),false);assert.equal(document.body.textContent!.includes('旧称呼'),false)
})

test('the assistant opens from its portrait in the chat header, beside the four phone destinations',async()=>{
 const {view}=await mount();await act(async()=>view.identity({profile:{assistantName:'小星'}}));
 assert.deepEqual([...document.querySelectorAll('.workspace-tab')].map(tab=>tab.getAttribute('data-page')),['timeline','tasks','goals','me'])
 const head=document.querySelector<HTMLButtonElement>('.chat-assistant');assert.ok(head);assert.equal(head.textContent,'小星')
 await act(async()=>fireEvent.click(head));assert.equal(head.getAttribute('aria-pressed'),'true');assert.ok(document.querySelector('.assistant-home'))
 assert.ok([...document.querySelectorAll('.workspace-tab')].every(tab=>tab.getAttribute('aria-selected')==='false'))
 await act(async()=>fireEvent.click([...document.querySelectorAll<HTMLButtonElement>('.assistant-home [role="tab"]')].find(b=>b.textContent==='人设')!));assert.ok(document.querySelector('.soul-card'))
 const {setLanguage}=await import('../src/renderer/locale.mjs');try{await act(async()=>{setLanguage('en');view.identity({profile:{assistantName:'设置'}})});assert.equal(head.textContent,'设置','user names are displayed without translation')}finally{setLanguage('zh-CN')}
 await act(async()=>fireEvent.click(document.querySelector('[data-page="timeline"]')!));assert.equal(document.querySelector('[data-page="timeline"]')?.getAttribute('aria-selected'),'true');assert.equal(head.getAttribute('aria-pressed'),'false')
})


test('a mirrored goal-proposal feed renders an actionable card in the main conversation',async()=>{
 const {view,sent}=await mount(),state=personalState(2)
 state.feed=[{id:'goal1',kind:'question',title:'想把「练口语」设为目标吗？',why_now:'建议节奏：每天陪你练一点',goal_proposal:{title:'练口语',success_criteria:'每天开口 10 分钟',cadence:'daily',topic_key:'topic',revision:'rev1',evidence_refs:['message:user']},evidence_refs:[],memory_refs:[],source:{type:'conversation',ref:'message:user'},suggestion_id:null,task_ref:null,subject_key:'goal:topic',priority:40,created_at:fixedNow,updated_at:fixedNow,expires_at:null,user_state:'new',snooze_until:null,lifecycle:'active',delivery:{presented_at:null,notified_at:null,spoken_at:null}}]
 state.conversations.messages.push({id:'feed:goal1',conversation_id:'chat:main',role:'assistant',text:'fallback'})
 await act(async()=>view.receive(state))
 const card=document.querySelector<HTMLElement>('#chat-pane .message-feed .feed-card')!
 assert.ok(card,'feed message renders its card')
 assert.equal(card.getAttribute('data-kind'),'goal_proposal')
 assert.ok(card.textContent!.includes('新目标建议'))
 const adopt=[...card.querySelectorAll<HTMLButtonElement>('button')].find(node=>node.textContent==='设为目标')!
 await act(async()=>fireEvent.click(adopt))
 const action=sent.filter(frame=>frame.method==='feed.action'&&frame.params?.action==='adopt_goal').at(-1)
 assert.ok(action,'adopt_goal command sent')
 assert.equal(action.params.goal_revision,'rev1')
})

test('switching to the orb during workbench voice leaves the workbench layout before the window shrinks',async()=>{
 const windowCalls:any[]=[]
 // The native presentation for the orb never settles here, like a stalled IPC or playback-mute call.
 const applyPresentation=(mode:string)=>{windowCalls.push({mode,collapsed:document.body.dataset.personalCollapsed});return mode==='orb'?new Promise(()=>{}):Promise.resolve()}
 const {view}=await mount({applyPresentation})
 const state=personalState(2);state.conversations.voice_id='chat:main'
 await act(async()=>view.receive(state));view.controller.mode='voice'
 await act(async()=>{view.refresh()})
 assert.ok(document.querySelector('.chat-voice'),'workbench voice is active')
 assert.equal(document.body.dataset.personalCollapsed,'false')
 await act(async()=>{void view.controller.setPresentation('orb').catch(()=>{})})
 await waitFor(()=>assert.ok(windowCalls.some(call=>call.mode==='orb')))
 assert.equal(windowCalls.find(call=>call.mode==='orb').collapsed,'true','the collapsed layout is in place before the window is resized')
 assert.equal(document.body.dataset.personalCollapsed,'true')
 const workspace=document.getElementById('personal-workspace') as HTMLElement
 assert.equal(workspace.style.display,'none','the workbench layout (and its voice bar) is hidden in the orb window')
 assert.equal(view.controller.voiceId,'chat:main','switching presentation never ends voice')
 assert.equal(view.controller.mode,'voice')
})

test('a realtime voice failure in the orb is shown on the orb, not only in the hidden workbench',async()=>{
 const {view}=await mount(),original=view.controller.send
 view.controller.send=(frame:any)=>{if(frame.type==='personal.command'&&frame.method==='conversations.voice'&&frame.params.enabled){queueMicrotask(()=>view.receive({type:'personal.result',request_id:frame.request_id,ok:false,error:'realtime_auth_rejected'}));return true}return original(frame)}
 await act(async()=>{await view.controller.setPresentation('orb')})
 await waitFor(()=>assert.ok(document.querySelector('#personal-orb-host .personal-orb-error')))
 assert.match(document.querySelector('#personal-orb-host .personal-orb-error')!.textContent!,/密钥/)
})

test('shared ideas use the same sample in Ideas and the greeting-only composer',async()=>{
 const sample=[{id:'tea',text:'怎么泡一杯好茶？'}]
 const {view,sent}=await mount({api:{personal:{sharedIdeas:async(language:string)=>{assert.equal(language,'zh');return sample}}}})
 const state=personalState(2)
 state.conversations.messages=[{id:'welcome',conversation_id:'chat:main',role:'assistant',origin:'proactive',text:'你好，我是 Nova。',created_at:fixedNow} as any]
 await act(async()=>view.receive(state))
 const composer=()=>document.querySelector<HTMLButtonElement>('.shared-ideas-opening button')
 assert.equal(composer()?.textContent,sample[0].text)
 assert.match(document.querySelector('#chat-pane')!.textContent!,/你好，我是 Nova/)
 const draft=document.querySelector<HTMLTextAreaElement>('[aria-label="消息草稿"]')!
 await act(async()=>fireEvent.change(draft,{target:{value:'保留我的草稿'}}))
 assert.equal(composer(),null)
 await act(async()=>view.controller.select('topic:review'))
 await act(async()=>fireEvent.click(document.querySelector('[data-page="goals"]')!))
 await act(async()=>fireEvent.click([...document.querySelectorAll<HTMLButtonElement>('#workbench-panel [role="tab"]')].find(b=>b.textContent==='想法')!))
 const card=document.querySelector<HTMLButtonElement>('.shared-ideas-list button')!
 assert.equal(card.textContent,sample[0].text)
 await act(async()=>{fireEvent.click(card);fireEvent.click(card)})
 assert.equal(view.controller.selectedId,'chat:main')
 assert.equal(draft.value,'保留我的草稿')
 const inputs=sent.filter(frame=>frame.type==='input.text')
 assert.equal(inputs.length,1)
 assert.equal(inputs[0].conversation_id,'chat:main')
 assert.equal(inputs[0].text,sample[0].text)
})

test('one composer topic click submits independently of the draft and suppresses rapid repeats',async()=>{
 const sample=[{id:'tea',text:'怎么泡茶？'}]
 const {view,sent}=await mount({api:{personal:{sharedIdeas:async(language:string)=>{assert.equal(language,'zh');return sample}}}})
 const state=personalState(2)
 state.conversations.messages=[]
 await act(async()=>view.receive(state))
 const button=document.querySelector<HTMLButtonElement>('.shared-ideas-opening button')!
 await act(async()=>{fireEvent.click(button);fireEvent.click(button)})
 const inputs=sent.filter(frame=>frame.type==='input.text')
 assert.equal(inputs.length,1)
 assert.equal(inputs[0].text,sample[0].text)
 assert.equal(view.controller.draft,'')
})

test('changing App language switches the opening to its own pool',async()=>{
 const {setLanguage}=await import('../src/renderer/locale.mjs')
 const topics={zh:[{id:'tea',text:'怎么泡茶？'}],en:[{id:'stars',text:'Why do stars twinkle?'}]}
 const requests:string[]=[]
 const {view}=await mount({api:{personal:{sharedIdeas:async(language:'zh'|'en')=>{
  requests.push(language)
  return topics[language]
 }}}})
 const state=personalState(2)
 state.conversations.messages=[]
 await act(async()=>view.receive(state))
 const opening=()=>document.querySelector('.shared-ideas-opening button')?.textContent
 assert.equal(opening(),topics.zh[0].text)
 try{
  await act(async()=>{setLanguage('en');view.refresh()})
  assert.equal(opening(),topics.en[0].text)
  assert.deepEqual(requests,['zh','en'])
 }finally{setLanguage('zh-CN')}
})
test('Tasks offers artifacts as a segment only where the host can list them, and a starter never sends',async()=>{
 const {view,sent}=await mount(),state=personalState(3),tabs=()=>[...document.querySelectorAll('.schedule-tabs [role=tab]')].map(tab=>tab.textContent)
 await act(async()=>fireEvent.click(document.querySelector('[role="tab"][data-page="tasks"]')!))
 await act(async()=>view.receive({...state,capabilities:{...state.capabilities,schedules:true,artifacts:true}}))
 assert.deepEqual(tabs(),['任务','定时任务','作品'])
 await act(async()=>fireEvent.click([...document.querySelectorAll('.schedule-tabs [role=tab]')].at(-1)!))
 await waitFor(()=>assert.ok(sent.some(frame=>frame.method==='artifacts.list')))
 await act(async()=>fireEvent.click(document.querySelector('.artifact-starters button')!))
 await waitFor(()=>assert.equal(document.querySelector<HTMLTextAreaElement>('[aria-label="消息草稿"]')!.value,'做一个网页：'))
 assert.equal(sent.some(frame=>frame.type==='user.text'||frame.method==='conversations.submit'),false)
 await act(async()=>view.receive({...personalState(4),capabilities:{...state.capabilities,schedules:true}}))
 assert.deepEqual(tabs(),['任务','定时任务']);assert.equal(document.querySelector('.artifacts-page'),null)
 await act(async()=>view.receive({...personalState(5),capabilities:{...state.capabilities,schedules:false}}))
 assert.deepEqual(tabs(),[])
})
test('a burst of backend frames lands at once and renders once',async()=>{
 let changes=0;const {view}=await mount({onChange:()=>{changes++}})
 const before=changes
 await act(async()=>{for(const text of ['a','ab','abc'])view.receive({type:'caption',role:'assistant',conversation_id:'chat:main',turn_id:'burst',text,full_text:text})})
 assert.equal(changes,before,'the burst has not rendered yet')
 await act(async()=>{await new Promise(resolve=>setTimeout(resolve,80))})
 assert.equal(changes,before+1,'three frames share one render')
 assert.ok(document.querySelector('[role=log]')!.textContent!.includes('abc'))
 await act(async()=>{view.receive({type:'caption',role:'assistant',conversation_id:'chat:main',turn_id:'burst',text:'abcd',full_text:'abcd'});view.receive(personalState(20))})
 const settled=changes;assert.ok(settled>before+1,'a state frame renders at once');assert.ok(document.querySelector('[role=log]')!.textContent!.includes('abcd'),'and takes the pending caption with it')
 await act(async()=>{await new Promise(resolve=>setTimeout(resolve,80))})
 assert.equal(changes,settled,'leaving no deferred render behind')
})
