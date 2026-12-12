import React,{useCallback,useEffect,useLayoutEffect,useMemo,useRef,useState,useSyncExternalStore} from 'react'
import {Segmented} from './ui/kit'
import {createPortal} from 'react-dom'
import {Button,Tooltip} from '@radix-ui/themes'
import {Settings,Minimize2,X,Minus,Square,Clock3,Target,Zap,User,ArrowLeft,Briefcase} from 'lucide-react'
import {currentLanguage,t} from '../locale.mjs'
import {attentionTarget} from '../attention-target.mjs'
import {assistantNameIn} from '../persona-file.mjs'
import {createProactiveNotifyDetector} from '../proactive-notify.mjs'
import {createReminderRelay,reminderMutation} from '../todo-reminders.mjs'
import {OrbDragGesture} from '../drag-gesture.mjs'
import {startupMessage} from '../startup-notice.mjs'
import {createComputerUseIndicator} from '../computer-use-indicator.mjs'
import {ChatPane,PlanPreview} from './chat'
import {WorkspacePage} from './pages'
import {TasksPage,TaskDetail,ScheduledTasksPage,ArtifactsPage,ExecutorFloat} from './tasks'
import type {WorkbenchRuntime} from './personal-view'
import {OrchProvider,useOrchSource} from './orchestration/context'
import {PluginPageView} from './orchestration/pages'
import {GithubSettingsPanel} from './orchestration/settings-panel'
import {tabBadge,workTabs as orchWorkTabs,type PluginPage} from './orchestration/registry'

// Same four destinations, names and order as the phone (朝暮 · 任务 · 目标 · 我的). Ideas live inside 目标,
// news inside 我的, and the assistant's own page (关于你 · 记忆 · 日记 · 形象) opens from its portrait in the chat header.
const BASE_PAGES=[{id:'timeline',label:'朝暮',Icon:Clock3},{id:'tasks',label:'任务',Icon:Zap},{id:'goals',label:'目标',Icon:Target},{id:'me',label:'我的',Icon:User}]
// Older routes still open: each lands on the tab that now holds it.
const TAB_OF:Record<string,string>={ideas:'goals',feeds:'me',profile:'assistant'}
const tabOf=(id:string)=>TAB_OF[id]??id
function activeCount(c:any,work:any){const tasks=c.snapshot?.tasks??[],owned=new Set(tasks.flatMap((task:any)=>task.work_ids??[]));return tasks.filter((task:any)=>!task.trigger?.schedule_id?.startsWith('builtin-source-')&&['queued','running','verifying','waiting'].includes(task.phase)).length+(work?.tasks??[]).filter((task:any)=>!owned.has(task.work_id)&&['started','working'].includes(task.phase)).length}
function WindowGrip({api}:{api:any}){
 const gesture=useMemo(()=>new OrbDragGesture(),[])
 const finish=(cancelled=false)=>{const result=cancelled?gesture.cancel():gesture.finish();if(result.active)api.windowDrag?.end?.()}
 useEffect(()=>()=>finish(true),[])
 return <div className={`window-grip${api.windowDrag?.native?' native-window-drag':''}`} aria-hidden="true" onPointerDown={event=>{if(api.windowDrag?.native||event.button!==0)return;gesture.start(event.clientX,event.clientY);event.currentTarget.setPointerCapture?.(event.pointerId);api.windowDrag?.start?.()}} onPointerMove={event=>{if(api.windowDrag?.native)return;const delta=gesture.move(event.clientX,event.clientY);if(delta)api.windowDrag?.move?.(delta.dx,delta.dy)}} onPointerUp={()=>finish()} onPointerCancel={()=>finish(true)} onDoubleClick={()=>api.windowControls?.toggleMaximize?.()}/>
}
function BuildSwitchDialog({runtime}:{runtime:WorkbenchRuntime}){
 const dialog=useRef<HTMLDialogElement>(null)
 useEffect(()=>{if(runtime.confirmation)dialog.current?.showModal?.();else dialog.current?.close?.()},[runtime.confirmation])
 return <dialog ref={dialog} className="build-switch-dialog" onCancel={event=>{event.preventDefault();runtime.confirm(false)}}><h2>{t('任务正在运行')}</h2><p>{t('停止并保存进度后再切换，返回时点击“继续”。')}</p><div className="build-switch-actions"><Button variant="soft" onClick={()=>runtime.confirm(false)}>{t('继续执行')}</Button><Button onClick={()=>runtime.confirm(true)}>{t('停止并切换')}</Button></div></dialog>
}
function ScrollPanel({pageKey,children,...props}:{pageKey:string;children:React.ReactNode;[key:string]:any}){
 const panel=useRef<HTMLDivElement>(null),positions=useRef(new Map<string,number>()),shown=useRef<string|null>(null),fade=useRef<Animation|null>(null)
 useLayoutEffect(()=>{const node=panel.current;if(!node)return;node.scrollTop=positions.current.get(pageKey)??0;return()=>{positions.current.set(pageKey,node.scrollTop)}},[pageKey])
 // A new page fades in (opacity only: a transform here would shift menus positioned against the viewport); the old one is gone at once, so switching stays fast and a second switch simply restarts it.
 useLayoutEffect(()=>{const node=panel.current,first=shown.current===null;shown.current=pageKey;if(first||!node?.animate)return;fade.current?.cancel();fade.current=node.animate([{opacity:.35},{opacity:1}],{duration:160,easing:'cubic-bezier(.2,0,0,1)'})},[pageKey])
 return <div ref={panel} className="workbench-page" {...props}>{children}</div>
}
type SharedIdea={id:string,text:string}
function SharedIdeas({ideas,compact=false,disabled,onSend}:{ideas:SharedIdea[],compact?:boolean,disabled:boolean,onSend:(text:string)=>void}){
 if(!ideas.length)return null
 return <section className={compact?'shared-ideas-opening':'shared-ideas-list'} aria-label={t('聊点什么')}>
  {!compact&&<h3>{t('聊点什么')}</h3>}
  {ideas.map(idea=><button type="button" key={idea.id} disabled={disabled} title={idea.text} onClick={()=>onSend(idea.text)}>{idea.text}</button>)}
 </section>
}
export function Workbench({runtime}:{runtime:WorkbenchRuntime}){
 const revision=useSyncExternalStore(runtime.subscribe,runtime.snapshot,runtime.snapshot)
 const assistantName=assistantNameIn(((runtime.controller.ordinarySpace?runtime.identityValue?.profile?.assistantName:undefined)??runtime.controller.snapshot?.soul?.assistant_name??'NearSide').trim()||'NearSide',currentLanguage())
 const pageLabel=(id:string,label:string)=>id==='assistant'?assistantName:t(label)
 const c=runtime.controller,{api,tasks,speakingLevel}=runtime.options,run=runtime.run
 const [selected,setSelected]=useState('timeline'),[taskTab,setTaskTab]=useState('tasks'),[taskId,setTaskId]=useState<string|null>(null),[approvalFocus,setApprovalFocus]=useState(false),[scheduleId,setScheduleId]=useState<string|null>(null),[previewPlan,setPreviewPlan]=useState(false),[planPending,setPlanPending]=useState(false),[maximized,setMaximized]=useState(false),[clock,setClock]=useState(0)
 const language=currentLanguage()==='en'?'en':'zh'
 const [ideaSample,setIdeaSample]=useState<{language:string,topics:SharedIdea[]}>()
 const ideas=ideaSample?.language===language?ideaSample.topics:[]
 const ideaSending=useRef(false),ideasVisible=selected==='ideas'
 // Proactive work (Feishu cards, agents, workspaces) lives under one tab, only in the ordinary space and only once the runtime offers it.
 const orchSource=useOrchSource(c),orch=c.ordinarySpace?orchSource.orch:null
 const workTabs=useMemo(()=>{const pages=orchWorkTabs(orch);return pages.length?[...pages,{id:'work-settings',label:'规则',short:'规则'}]:[]},[orch?.plugins,Boolean(orch)])
 const workSettingsApi=useMemo(()=>({personalCommand:(method:string,params?:any)=>c.command(method,params??{})}),[c])
 const PAGES=useMemo(()=>workTabs.length?[BASE_PAGES[0],{id:'work',label:'工作',Icon:Briefcase},...BASE_PAGES.slice(1)]:BASE_PAGES,[workTabs.length])
 const [workTab,setWorkTab]=useState<string>('feishu-work'),[workerId,setWorkerId]=useState<string|null>(null),[workspaceId,setWorkspaceId]=useState<string|null>(null),[feishuChatId,setFeishuChatId]=useState<string|null>(null)
 const shownWork=(workTabs.some(tab=>tab.id===workTab)?workTab:workTabs[0]?.id??'feishu-work') as PluginPage|'work-settings'
 const workBadge=workTabs.reduce((sum,tab)=>sum+tabBadge(tab.id,orch),0)
 useEffect(()=>{
  let current=true
  void api.personal?.sharedIdeas?.(language).then((topics:SharedIdea[])=>{if(current)setIdeaSample({language,topics})}).catch(()=>{})
  return()=>{current=false}
 },[api,ideasVisible,c.presentationMode,language])
 // Outside the ordinary space only the OS permission state crosses over (Computer Use preflight), never the profile.
 const pageApi=useMemo(()=>c.ordinarySpace?api:{personal:{openArticle:api.personal?.openArticle},welcome:{get:async()=>({permissions:(await api.welcome?.get?.())?.permissions}),permission:api.welcome?.permission}},[api,c.ordinarySpace])
 useLayoutEffect(()=>{runtime.chat.current?.identity(c.ordinarySpace?runtime.identityValue:{defaultAvatar:runtime.identityValue?.defaultAvatar})},[runtime,c.ordinarySpace,runtime.identityValue,c.experience?.id])
 const lastWorkspacePage=useRef('timeline');if(selected!=='tasks'&&selected!=='work')lastWorkspacePage.current=selected
 const originFocus=useRef<HTMLElement|null>(null),taskHistories=useRef(new Map<string,any>()),viewedCursors=useRef(new Map<string,number>()),opening=useRef(0),initialHome=useRef(false),orbVoiceTried=useRef(false),lastPlan=useRef(''),tabRefs=useRef(new Map<string,HTMLButtonElement>())
 useLayoutEffect(()=>{const reveal=()=>tabRefs.current.get(selected)?.scrollIntoView?.({block:'nearest',inline:'nearest'});reveal();window.addEventListener('resize',reveal);return()=>window.removeEventListener('resize',reveal)},[selected,assistantName])
 const [viewedResults,setViewedResults]=useState<Set<string>>(()=>{try{const rows=JSON.parse(localStorage.getItem('nova:viewed-task-results')??'[]');return new Set(Array.isArray(rows)?rows.filter(id=>typeof id==='string').slice(-200):[])}catch{return new Set()}})
 const openSettings=(category?:string)=>api.orbMenu?.openSettings?.(category)
 const openTask=useCallback(async(id:string,approval=false)=>{const seq=++opening.current;originFocus.current=document.activeElement as HTMLElement;if(c.presentationMode!=='workbench')await c.setPresentation('workbench');if(seq!==opening.current)return;setSelected('tasks');setPreviewPlan(false);setApprovalFocus(approval);setTaskId(id);if(!taskHistories.current.has(id))taskHistories.current.set(id,{items:new Map(),cursor:0,incomplete:false,truncated:false})},[c])
 const openDecision=async(item:any)=>{if(item.task_id){await openTask(item.task_id,true);return}if(item.conversation_id&&item.conversation_id!==c.selectedId)await c.select(item.conversation_id);await c.setPresentation(item.approval_id?'workbench':'orb');if(item.approval_id)runtime.chat.current?.reveal()}
 const closeTask=()=>{opening.current++;setTaskId(null);queueMicrotask(()=>originFocus.current?.isConnected&&originFocus.current.focus({preventScroll:true}))}
 const showHome=async()=>{if(c.snapshot?.conversations?.items?.some((item:any)=>item.id==='chat:main'))await c.home();runtime.chat.current?.reveal()}
 const discuss=async(references:any[],text?:string)=>{
  if(!text){await showHome();await runtime.chat.current?.focusReference(references);return}
  // Selecting the main conversation and sending to it are independent (submitText addresses chat:main directly), so the send does not
  // wait for the selection round trip. A selection failure is still reported after the send was queued.
  const home=showHome(),sent=c.submitText(text,'chat:main',references)
  let homeError:unknown
  try{await home}catch(error){homeError=error}
  if(!sent)throw Error(t('主对话暂时无法发送，原有草稿已保留，请稍后重试。'))
  runtime.chat.current?.reveal()
  if(homeError)throw homeError
 }
 const canSendIdea=()=>{
  const main=c.snapshot?.conversations?.items?.find((item:any)=>item.id==='chat:main')
  return Boolean(main&&main.mode!=='plan'&&c.presentationReady&&c.connected&&c.inputInstance&&c.capabilities.includes('text_input')&&
   !c.state('chat:main').submission&&main.generation_status!=='pending'&&c.voiceId!=='chat:main'&&
   c.dictationConversationId!=='chat:main'&&!(c.selectedId==='chat:main'&&c.isVoiceConversation))
 }
 const sendIdea=(text:string)=>{
  if(ideaSending.current||!canSendIdea())return
  ideaSending.current=true
  void run(async()=>{
   try{
    await showHome()
    if(c.selectedId!=='chat:main'||!canSendIdea()||!c.submitText(text,'chat:main')){
     throw Error(t('主对话暂时无法发送，原有草稿已保留，请稍后重试。'))
    }
   }finally{ideaSending.current=false}
  })
 }
 const startConversation=async(request:any)=>{await c.startConversationWithReference(request);runtime.chat.current?.reveal()}
 const openSchedule=(id:string)=>{setSelected('tasks');setPreviewPlan(false);setTaskId(null);setTaskTab('schedules');setScheduleId(id)}
 const openPlan=()=>{setSelected('tasks');setTaskId(null);setPreviewPlan(true);setPlanPending(false)}
 const goalsView=useRef('goals')
 const selectPage=(id:string)=>{if(id==='profile')id='assistant';if(id==='goals'&&tabOf(selected)!=='goals')id=goalsView.current;if(id==='goals'||id==='ideas')goalsView.current=id;setSelected(id);setTaskId(null);setPreviewPlan(false);if(id==='tasks'&&planPending)openPlan()}
 const openWork=(tab:string)=>{setWorkTab(tab);selectPage('work')}
 const active=activeCount(c,c.ordinarySpace?tasks?.():[]),startupFailed=c.ordinarySpace&&runtime.startupValue?.stage==='failed',pending=[...(c.snapshot?.pending_approvals??[]),...(c.snapshot?.pending_confirmations??[])]
 useEffect(()=>{setTaskId(null);setPreviewPlan(false);taskHistories.current.clear();viewedCursors.current.clear();opening.current++},[c.experience?.id])
 useEffect(()=>{document.body.dataset.presentationMode=c.presentationMode;document.body.dataset.personalCollapsed=String(c.collapsed)},[c.presentationMode,c.collapsed])
 useEffect(()=>{document.body.dataset.maximized=maximized?'1':'0'},[maximized])
 useEffect(()=>{
  const unsubscribers=[api.personal?.onPresentationRequest?.((mode:string,options:any)=>void run(async()=>{await c.setPresentation(mode);if(mode==='workbench'&&options?.conversationId==='chat:main')await showHome();else if(options?.attention&&mode==='workbench'){const target=attentionTarget(c.snapshot);if(target?.taskId)await openTask(target.taskId,true);else if(target?.conversationId){if(target.conversationId!==c.selectedId)await c.select(target.conversationId);runtime.chat.current?.reveal()}}})),api.personal?.onCollapsed?.((value:boolean)=>c.collapse(value)),api.personal?.onMaximized?.(setMaximized)]
  const host=document.getElementById('personal-root'),open=(event:Event)=>void run(()=>openTask((event as CustomEvent).detail));host?.addEventListener('nova-workbench-open-task',open)
  const timer=setInterval(()=>setClock(value=>value+1),60000)
  return()=>{opening.current++;clearInterval(timer);host?.removeEventListener('nova-workbench-open-task',open);for(const stop of unsubscribers)if(typeof stop==='function')stop()}
 },[api,c,openTask])
 useEffect(()=>{if(!initialHome.current&&c.snapshot?.conversations?.items?.some((item:any)=>item.id==='chat:main')){initialHome.current=true;void run(()=>c.home())}},[revision])
 useEffect(()=>{
  if(c.presentationMode!=='orb'||!c.connected||c.mode==='voice'){orbVoiceTried.current=false;return}
  if(orbVoiceTried.current||!c.presentationReady||c.presentationPending||!c.selectedId||c.mode!=='text'||c.capturePending)return
  orbVoiceTried.current=true;void run(()=>c.voiceId?c.resumeVoice({wake:false}):c.voice({wake:false}))
 },[revision])
 const unread=c.connected&&c.snapshot?((c.snapshot.conversations?.unread_count??0)+(c.snapshot.notifications?.local===false?0:pending.reduce((sum,item)=>sum+1+(item.queued??0),0))):null
 useEffect(()=>{if(Number.isSafeInteger(unread)&&unread!>=0)void api.personal?.setUnread?.(unread)},[unread,api])
 // The menu-bar hover card: up to eight recent conversations with something unread, as count, title and last line.
 const unreadPreview=c.connected&&c.snapshot?JSON.stringify((c.snapshot.conversations?.items??[]).filter((item:any)=>(item.unread_count??0)>0).sort((a:any,b:any)=>String(b.updated_at??'').localeCompare(String(a.updated_at??''))).slice(0,8).map((item:any)=>({title:item.id==='chat:main'?assistantName:item.title||t('对话'),text:item.last_message??'',count:item.unread_count}))):'[]'
 useEffect(()=>{void Promise.resolve(api.personal?.setUnreadPreview?.(JSON.parse(unreadPreview))).catch(()=>{})},[unreadPreview,api])
 // Main waits for running tasks before applying settings that need a fresh backend.
 // Only the ordinary Space's own backend counts: an experience Space's snapshot says nothing about tasks on this computer.
 useEffect(()=>{const value=!c.ordinarySpace?null:c.connected&&c.snapshot?active:undefined;if(value!==undefined)void Promise.resolve(api.personal?.setActiveTasks?.(value)).catch(()=>{})},[active,c.connected,c.ordinarySpace,Boolean(c.snapshot),api])
 const notifyDetector=useRef<any>(null)
 useEffect(()=>{
  notifyDetector.current??=createProactiveNotifyDetector()
  const payload=notifyDetector.current.observe(c.snapshot,{connected:c.connected})
  if(payload)void Promise.resolve(api.personal?.notify?.(payload)).catch(()=>{ /* a missed OS banner never blocks the workbench */ })
 },[c.snapshot,c.connected,api])
 const reminderRelay=useRef<any>(null)
 useEffect(()=>{
  reminderRelay.current??=createReminderRelay()
  const payload=reminderRelay.current.observe(c.snapshot,{connected:c.connected})
  const relay=reminderRelay.current
  if(payload)void Promise.resolve(api.personal?.remind?.(payload)).then(status=>relay.settled(status),()=>relay.settled('failed'))
 },[c.snapshot,c.connected,api])
 useEffect(()=>api.personal?.onReminderFailed?.(()=>{(reminderRelay.current??=createReminderRelay()).settled('failed')}),[api])
 useEffect(()=>api.personal?.onMenuCommand?.((command:string)=>{if(command!=='new-task')return;void run(async()=>{if(c.presentationMode!=='workbench')await c.setPresentation('workbench');selectPage('tasks');setTaskTab('tasks');if(!c.connected)throw Error(t('连上后才能新建任务'));await c.create()})}),[c,run])
 useEffect(()=>api.personal?.onReminderAction?.((action:any)=>{
  const params=reminderMutation(c.snapshot,action)
  if(params)void Promise.resolve(c.command('life.mutate',params)).catch(()=>{ /* the todo stays as it was; the reminder list shows the truth */ })
 }),[api,c])
 const orbUnread=(c.snapshot?.conversations?.items??[]).reduce((sum:number,item:any)=>sum+(item.unread_count??0),0)
 useEffect(()=>{runtime.options.onUnreadChange?.(orbUnread)},[orbUnread])
 const planRef=c.selectedConversation?.mode==='plan'&&c.selectedConversation.plan?JSON.stringify([c.selectedId,c.selectedConversation.plan.id,c.selectedConversation.plan.version]):''
 useEffect(()=>{if(planRef===lastPlan.current)return;lastPlan.current=planRef;if(planRef){if(selected==='tasks'&&!taskId&&taskTab==='tasks'&&!previewPlan)openPlan();else setPlanPending(true)}else{setPreviewPlan(false);setPlanPending(false)}},[planRef])
 useEffect(()=>{try{localStorage.setItem('nova:viewed-task-results',JSON.stringify([...viewedResults].slice(-200)))}catch{}},[viewedResults])
 // Overlay projection is a DOM-free bridge; React owns its visible controls.
 const indicatorRef=useRef<any>(null)
 useEffect(()=>{let stop:(()=>void)|undefined;const bridge={...api,computerUse:{...api.computerUse,onStop:(callback:any)=>{stop=api.computerUse?.onStop?.(callback);return stop}}};const indicator=createComputerUseIndicator({c,api:bridge});indicatorRef.current=indicator;const listener=(event:Event)=>indicator.receive((event as CustomEvent).detail);const host=document.getElementById('personal-root');host?.addEventListener('nova-computer-frame',listener);indicator.update();return()=>{indicatorRef.current=null;stop?.();host?.removeEventListener('nova-computer-frame',listener);api.computerUse?.clear?.()}},[c,api])
 useEffect(()=>{indicatorRef.current?.update()},[revision])
 const capabilities=c.snapshot?.capabilities,taskTabs=[['tasks','任务'],...(capabilities?.schedules?[['schedules','定时任务']]:[]),...(capabilities?.artifacts?[['artifacts','作品']]:[])],shownTab=taskTabs.some(([id])=>id===taskTab)?taskTab:'tasks'
 // Only something worth knowing is shown: a running connection says nothing (its tasks show on the 任务 tab's badge).
 const status=startupFailed?t('启动失败'):c.connected?'':c.everConnected?t('已断开 · 草稿保留'):t('正在连接')
 const stateNotice=c.snapshot?.conversations?.state_notice
 const orbTasks=(c.snapshot?.tasks??[]),activeTasks=orbTasks.filter((task:any)=>!['completed','cancelled'].includes(task.phase)),decision=pending.find((item:any)=>item.task_id),completedTasks=orbTasks.filter((task:any)=>task.phase==='completed'&&!viewedResults.has(task.id)),orbTaskId=decision?.task_id??completedTasks[0]?.id??activeTasks[0]?.id,untaskedDecision=(c.snapshot?.pending_approvals??[]).find((item:any)=>!item.task_id)
 const orbHost=document.getElementById('personal-orb-host')
 // Inline so the orb window never shows workbench layout even before body[data-personal-collapsed] is applied;
 // the subtree stays mounted so drafts, scroll and voice continue across the switch.
 return <><main id="personal-workspace" className="workbench personal-workspace" data-task-detail={String(Boolean(taskId))} data-clock={clock} style={c.collapsed?{display:'none'}:undefined}>
  <section className="nova-column" aria-label={assistantName}>
   <header className="page-head"><WindowGrip api={api}/><span className="workbench-status" role="status" data-state={startupFailed?'disconnected':c.connected?'connected':c.everConnected?'disconnected':'connecting'}>{status}</span><Tooltip content={t('打开设置')}><button type="button" className="workspace-utility" aria-label={`${t('设置')} · ${t('打开设置')}`} onClick={()=>openSettings()}><Settings/><span className="utility-label">{t('设置')}</span></button></Tooltip><Tooltip content={t('收起为悬浮球')}><button type="button" className="workspace-utility" aria-label={`${t('收起')} · ${t('收起为悬浮球')}`} onClick={()=>void run(()=>c.setPresentation('orb'))}><Minimize2/><span className="utility-label">{t('收起')}</span></button></Tooltip></header>
   {(c.ordinarySpace||runtime.startupValue?.stage==='credentials')&&startupMessage(runtime.startupValue)&&<p id="startup-notice" data-stage={runtime.startupValue?.stage} className={startupFailed?'page-error':'page-notice'} role={startupFailed?'alert':'status'}>{startupMessage(runtime.startupValue)}{startupFailed&&<Button variant="soft" onClick={()=>openSettings()}>{t('打开设置')}</Button>}</p>}
   {c.experience&&<Button variant="soft" onClick={()=>openSettings('experience')}>{t('体验中：{0}',c.snapshot?.experience?.name??'')}</Button>}
   {stateNotice&&<details className="page-notice" role="status"><summary>{t('上次的状态没能读出来，已重新开始；原文件做了备份。')}</summary>{t('状态文件无法读取（{0}），已从空状态启动。原文件：{1}；已保留备份：{2}。',stateNotice.code,stateNotice.original_path,stateNotice.backup_path)}</details>}
   {c.error&&<p className="page-error" role="alert">{t(c.error)}</p>}{c.taskNotice&&<p className="chat-notice" role="status" aria-live="polite">{t(c.taskNotice)}</p>}
   <ChatPane key={c.experience?.id??'personal'} ref={runtime.chat} c={c} run={run} api={pageApi} onHome={showHome} assistantName={assistantName} onAssistant={()=>selectPage('assistant')} assistantOpen={selected==='assistant'} openTask={(id:string)=>void run(()=>openTask(id))} openSchedule={openSchedule} onPreviewPlan={openPlan} speakingLevel={speakingLevel} revision={revision} companionForm={runtime.companionForm} openingIdeas={canSendIdea()&&<SharedIdeas ideas={ideas.slice(0,3)} compact disabled={false} onSend={sendIdea}/>}/>
  </section>
  <section className="workspace" aria-label={t('工作区')}>
   <nav className="workspace-topbar" aria-label={t('工作区')}><div className="workspace-tabs" role="tablist" aria-label={t('工作区')} aria-orientation="horizontal">{PAGES.map(({id,label,Icon})=><button key={id} ref={node=>{if(node)tabRefs.current.set(id,node);else tabRefs.current.delete(id)}} type="button" className="workspace-tab" id={`workspace-tab-${id}`} role="tab" data-page={id} aria-selected={tabOf(selected)===id} aria-controls="workbench-panel" tabIndex={tabOf(selected)===id||(tabOf(selected)==='assistant'&&id===PAGES[0].id)?0:-1} title={pageLabel(id,label)} onClick={()=>selectPage(id)} onKeyDown={event=>{const index=PAGES.findIndex(page=>page.id===id),next=event.key==='Home'?0:event.key==='End'?PAGES.length-1:event.key==='ArrowLeft'?(index+PAGES.length-1)%PAGES.length:event.key==='ArrowRight'?(index+1)%PAGES.length:null;if(next===null)return;event.preventDefault();selectPage(PAGES[next].id);tabRefs.current.get(PAGES[next].id)?.focus()}}><Icon aria-hidden="true"/><span className="workspace-tab-label">{pageLabel(id,label)}</span>{id==='tasks'&&active>0&&<span className="workspace-tab-badge">{active}</span>}{id==='work'&&workBadge>0&&<span className="workspace-tab-badge" aria-label={t('{0} 项待处理',workBadge)}>{workBadge}</span>}{id==='tasks'&&planPending&&<span className="workspace-tab-plan-badge" aria-hidden="true"/>}</button>)}</div></nav>
   {taskId&&<h2 className="page-title">{t('任务详情')}</h2>}
   <div className="presentation-waiting">{pending.map((item:any)=><Button key={item.id??item.request_id??item.summary} variant="soft" disabled={!c.connected} onClick={()=>void run(()=>openDecision(item))}>{t('处理审批：{0}',item.summary)}</Button>)}</div>
   <OrchProvider value={{...orchSource,orch,api:pageApi,run,openSettings,openWorker:(id:string)=>{setWorkerId(id);openWork('agents')},openWorkspace:(id:string)=>{setWorkspaceId(id);openWork('workspaces')},openFeishuChat:(id:string)=>{setFeishuChatId(id);openWork('feishu-work')},openTask:(id:string)=>openTask(id),openPage:(id:string)=>id==='work'||workTabs.some(tab=>tab.id===id)?openWork(id==='work'?shownWork:id):selectPage(id)}}>
   <ScrollPanel pageKey={taskId?`detail:${taskId}`:selected==='tasks'?`${selected}:${previewPlan?'plan':shownTab}`:selected==='work'?`work:${shownWork}`:selected} id="workbench-panel" role="tabpanel" tabIndex={0} aria-labelledby={selected==='assistant'?undefined:`workspace-tab-${tabOf(selected)}`} aria-label={selected==='assistant'?assistantName:undefined}>
    {taskId?<TaskDetail ref={runtime.detail} id={taskId} c={c} run={run} onClose={closeTask} history={taskHistories.current.get(taskId)} after={viewedCursors.current.get(taskId)??0} focusApproval={approvalFocus} visible={c.presentationMode==='workbench'} onViewed={(id:string,cursor:number,phase:string)=>{if(c.presentationMode!=='workbench')return;viewedCursors.current.set(id,cursor);if(phase==='completed')setViewedResults(prior=>prior.has(id)?prior:new Set([...prior,id]))}}/>:previewPlan?<section className="workbench-plan-preview" tabIndex={-1} aria-label={t('计划预览')}><header className="workbench-plan-preview-head"><h2>{t('计划预览')}</h2><Button variant="ghost" disabled={!c.connected} onClick={()=>{setPreviewPlan(false);setTaskTab('tasks')}}><ArrowLeft size={15}/>{t('返回任务列表')}</Button></header><PlanPreview c={c} run={run} api={pageApi}/></section>:selected==='tasks'?<>
     {taskTabs.length>1&&<Segmented className="schedule-tabs" label={t('任务类型')} value={shownTab} options={taskTabs.map(([id,label])=>({value:id,label:t(label)}))} onChange={value=>setTaskTab(value as any)}/>}
     {shownTab==='schedules'?<ScheduledTasksPage c={c} run={run} api={{...pageApi,revealChat:()=>runtime.chat.current?.reveal()}} openTask={openTask} selectedId={scheduleId??undefined}/>:shownTab==='artifacts'?<ArtifactsPage c={c} run={run} api={pageApi} openTask={openTask} openConversation={async(id:string)=>{await c.select(id);runtime.chat.current?.reveal()}} compose={(text:string)=>runtime.chat.current?.focusDraft(text)}/>:<TasksPage c={c} run={run} openTask={openTask} api={pageApi}/>}
    </>:selected==='work'&&workTabs.length?<>
     {workTabs.length>1&&<div className="schedule-tabs" role="tablist" aria-label={t('工作类型')}>{workTabs.map(tab=><button type="button" key={tab.id} role="tab" aria-selected={shownWork===tab.id} onClick={()=>setWorkTab(tab.id)}>{t(tab.short??tab.label)}{tabBadge(tab.id,orch)>0&&<span className="workspace-tab-badge">{tabBadge(tab.id,orch)}</span>}</button>)}</div>}
     {shownWork==='work-settings'?<GithubSettingsPanel api={workSettingsApi}/>:<PluginPageView page={shownWork} workerId={workerId} onWorker={setWorkerId} workspaceId={workspaceId} onWorkspace={setWorkspaceId} feishuChatId={feishuChatId} clearFeishuChat={()=>setFeishuChatId(null)}/>}
    </>:null}
    <div className="workspace-page-host" hidden={Boolean(taskId)||previewPlan||selected==='tasks'||selected==='work'}><WorkspacePage key={c.experience?.id??'personal'} identity={c.ordinarySpace?runtime.identityValue:undefined} page={lastWorkspacePage.current} c={c} run={run} api={pageApi} discuss={discuss} startConversation={startConversation} openTask={openTask} selectPage={selectPage} openSettings={c.ordinarySpace?openSettings:undefined} delegate={(text:string)=>runtime.chat.current?.focusDraft(text)} continueChat={(text:string)=>runtime.chat.current?.focusDraft(`关于「${text}」：`)}/>{ideasVisible&&<SharedIdeas ideas={ideas} disabled={!canSendIdea()} onSend={sendIdea}/>}</div>
   </ScrollPanel>
   </OrchProvider>
  </section>
  <div className="window-controls" role="group" aria-label={t('窗口控制')}>{[{action:'close',label:'关闭窗口',title:'关闭（藏到后台）',className:'window-close',Icon:X},{action:'minimize',label:'最小化',title:'最小化',className:'window-minimize',Icon:Minus},{action:'toggleMaximize',label:'最大化或还原',title:'最大化或还原',className:'window-maximize',Icon:Square}].map(({action,label,title,className,Icon})=><button key={action} type="button" className={`window-control ${className}`} aria-label={t(label)} title={t(title)} onClick={()=>api.windowControls?.[action]?.()}><Icon size={12}/></button>)}</div>
  <ExecutorFloat ref={runtime.executorFloat} frame={c.ordinarySpace?runtime.executorFrame:null} openTask={openTask} taskFor={(work:string)=>c.snapshot?.tasks?.find((task:any)=>task.id===work||task.work_ids?.includes(work))?.id??null}/>
  <BuildSwitchDialog runtime={runtime}/>
 </main>{orbHost&&createPortal(<><div className="personal-orb-extras">{(orbTaskId||untaskedDecision)&&<button type="button" className="personal-orb-task" disabled={!c.connected} onClick={()=>void run(()=>orbTaskId?openTask(orbTaskId):openDecision(untaskedDecision))}>{!orbTaskId&&untaskedDecision?t('处理审批：{0}',untaskedDecision.summary||t('需要你处理')):t('任务：{0} 进行中 · {1} 待处理 · {2} 新结果',activeTasks.length,Math.max(orbTasks.filter((task:any)=>task.phase==='waiting').length,decision?1:0),completedTasks.length)}</button>}{c.taskNotice&&<p role="status" aria-live="polite">{t(c.taskNotice)}</p>}</div>{c.error&&c.presentationMode==='orb'&&<p className="personal-orb-error" role="alert">{t(c.error)}</p>}</>,orbHost)}</>
}
