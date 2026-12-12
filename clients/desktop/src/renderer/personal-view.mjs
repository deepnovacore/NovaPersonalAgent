import {renderScheduledTasksPage} from './scheduled-tasks-page.mjs'
import {createComputerUseIndicator} from './computer-use-indicator.mjs'
import {renderTimeline,timelineDate} from './timeline-view.mjs'
import {renderOwnerGateNotice} from './owner-gate-notice.mjs'
import {summarizeTasks} from './task-banner.mjs'
import {createStartupNotice} from './startup-notice.mjs'
import {t} from './locale.mjs'
import {renderLife,renderProfile} from './life-view.mjs'
import {renderNews} from './news-view.mjs'
import {PersonalController} from './personal-controller.mjs'
import {mountWorkspaceTabs,WORKSPACE_PAGES} from './workbench-tabs.mjs'
import {mountWindowChrome} from './window-chrome.mjs'
import {mountChatPane} from './chat-pane.mjs'
import {renderMemorySection} from './memory-page.mjs'
import {mountTaskDetail} from './task-detail.mjs'
import {renderConversationTasks,activeTaskCount} from './tasks-page.mjs'
import {renderSourceSuggestions} from './workbench-suggestions.mjs'
import {disposeSources} from './source-popover.mjs'
import {attentionTarget} from './attention-target.mjs'
import {mountExecutorFloat} from './executor-float.mjs'
const el=(tag,text,className)=>{const node=document.createElement(tag);if(text!==undefined)node.textContent=String(text);if(className)node.className=className;return node}
const PAGE_TITLE=Object.fromEntries(WORKSPACE_PAGES.map(item=>[item.id,item.label===item.title?item.label:`${item.label} · ${item.title}`]))
/** The workbench keeps NearSide on the left and switches contextual pages on the right. */
export function mountPersonalView({send,start,stop,tasks,taskAction,results,api,applyPresentation,speakingLevel}) {
 const timelineExpanded=new Set(),lifeLocal={},newsLocal={},preferencesLocal={},scheduleLocal={}
 let taskTab='tasks',scheduleView=null
 let unreadProjection=null,waitingKey=null
 const root=el('main',undefined,'workbench personal-workspace');root.id='personal-workspace';document.body.prepend(root)
 const pendingActions=new Set()
 // Stable object keys keep in-flight controls locked when snapshots rebuild the page.
 const syncPending=()=>{
  for(const node of root.querySelectorAll('button,select,input,textarea')){
   if(!node.pendingKey)continue
   const busy=pendingActions.has(node.pendingKey)
   if(busy&&!node.pendingDisabled){node.idleDisabled=node.disabled;node.pendingDisabled=true}
   else if(!busy&&node.pendingDisabled){node.disabled=!c.connected||Boolean(node.idleDisabled);node.pendingDisabled=false}
   if(busy)node.disabled=true
   node.setAttribute('aria-busy',String(busy))
   if(node.pendingIndicator)node.pendingIndicator.hidden=!busy
  }
 }
 const bindPending=(node,key,action,event='click',indicator)=>{
  node.pendingKey=key;node.pendingIndicator=indicator
  node.addEventListener(event,()=>{
   if(pendingActions.has(key)||node.disabled)return
   pendingActions.add(key);syncPending()
   return run(action).finally(()=>{pendingActions.delete(key);syncPending();update()})
  })
  return node
 }
 const run=async(action)=>{try{c.error='';await action()}catch(e){c.error=e.message==='version_conflict'?'内容已在其他操作中更新，请核对最新状态后重试。':e.message;if(c.presentationMode==='background')void api.personal.showPresentationError?.(c.error);update();if((e.refusal_code==='version_conflict'||e.refusal_code?.endsWith('_conflict')||/conflict|version/i.test(e.message))&&c.connected)await c.command('state').catch(()=>{})}update()}
 const button=(label,action,parent,key=Symbol())=>{const b=el('button',label);b.type='button';bindPending(b,key,action);parent.append(b);return b}
 const chips=(parent,values)=>{const row=el('div',undefined,'chips');for(const value of values.filter(Boolean))row.append(el('span',value));parent.append(row)}
 let computerUse=null
 const c=new PersonalController({send,start,stop,applyPresentation,changed:update,confirmBuildSwitch:()=>new Promise(resolve=>{
  const modal=el('dialog',undefined,'build-switch-dialog');modal.append(el('h2',t('Build 正在执行')),el('p',t('停止并保存进度后再切换，返回时点击“继续”。')))
  const stay=el('button',t('继续执行'),'soft'),leave=el('button',t('停止并切换')),actions=el('div',undefined,'build-switch-actions');stay.type=leave.type='button';actions.append(stay,leave);modal.append(actions)
  const done=value=>{modal.close();modal.remove();resolve(value)};stay.addEventListener('click',()=>done(false));leave.addEventListener('click',()=>done(true));modal.addEventListener('cancel',event=>{event.preventDefault();done(false)});root.append(modal);modal.showModal();stay.focus()
 })})
 computerUse=createComputerUseIndicator({c,api})
 const openSettings=category=>api.orbMenu.openSettings?.(category)
 // The conversation and workspace keep independent state.
 let selected='timeline',previewPlan=false,planPending=false,lastPlanRef='',initialHome=false,inspector=null,inspectedId=null,returnFocus=null,openSequence=0
 // Each page keeps its own scroll offset, including the plan preview, so tab switches never lose place.
 const pageScroll=new Map()
 let renderedScrollKey=null
 // Viewed results survive restarts so an already-read result is not counted as new again.
 const VIEWED_KEY='nova:viewed-task-results',viewedStore=globalThis.localStorage
 const viewedCursors=new Map(),viewedResults=new Set((()=>{try{const saved=JSON.parse(viewedStore?.getItem(VIEWED_KEY)??'[]');return Array.isArray(saved)?saved.filter(id=>typeof id==='string').slice(-200):[]}catch{return []}})()),taskHistories=new Map()
 const saveViewed=()=>{try{viewedStore?.setItem(VIEWED_KEY,JSON.stringify([...viewedResults].slice(-200)))}catch{/* the count only resets on restart */}}
 const durableTasks=()=>({tasks:c.snapshot?.tasks??[]})
 function closeTask({restoreFocus=true}={}){const hadInspector=Boolean(inspector);openSequence++;inspector?.dispose();inspector=null;const originId=inspectedId,focus=returnFocus;returnFocus=null;inspectedId=null;root.dataset.taskDetail='false';if(hadInspector)renderedScrollKey=null;renderPanel();if(!hadInspector||!restoreFocus)return;if(focus?.isConnected!==false)focus?.focus();else panel.querySelector?.(`[data-task-id="${originId}"] button`)?.focus()}
 async function openTask(id,approval=false){previewPlan=false;const sequence=++openSequence,originFocus=document.activeElement;if(c.presentationMode!=='workbench')await c.setPresentation('workbench');if(!taskHistories.has(id))taskHistories.set(id,{items:new Map(),cursor:0,incomplete:false,truncated:false});const history=taskHistories.get(id);const next=await c.command('tasks.get',{task_id:id,after:history.cursor});if(sequence!==openSequence)return;if(inspectedId!==id){inspector?.dispose();returnFocus=originFocus;if(renderedScrollKey!==null)pageScroll.set(renderedScrollKey,panel.scrollTop);renderedScrollKey=null;panel.replaceChildren();const holder=el('section');panel.append(holder);inspector=mountTaskDetail(holder,{command:(...args)=>c.command(...args),onClose:closeTask,history,after:viewedCursors.get(id)??0,onViewed:(taskId,cursor,phase)=>{if(c.presentationMode==='workbench'&&taskId&&Number.isSafeInteger(cursor)){viewedCursors.set(taskId,cursor);if(phase==='completed'&&!viewedResults.has(taskId)){viewedResults.add(taskId);saveViewed();update()}}}});inspectedId=id}selected='tasks';root.dataset.taskDetail='true';syncLayout();pageTitle.textContent=t('任务详情');inspector.setVisible(c.presentationMode==='workbench');inspector.update(next);if(c.presentationMode==='workbench'){if(next.phase==='completed')viewedResults.add(id);saveViewed();if(approval)inspector.focusApproval();else inspector.focus()}}
 const novaColumn=el('section',undefined,'nova-column');novaColumn.setAttribute('aria-label',t('NearSide · 主对话'));root.append(novaColumn)
 const workspace=el('section',undefined,'workspace');workspace.setAttribute('aria-label',t('工作区'));root.append(workspace)
 const tabs=mountWorkspaceTabs(workspace,{onSelect:id=>{selected=id;previewPlan=false;closeTask({restoreFocus:false});if(id==='tasks'&&planPending)openPlan(false)}})
 const pageTitle=el('h2','','page-title');pageTitle.hidden=true;workspace.append(pageTitle)
 const pageHead=el('header',undefined,'page-head');const status=el('span','正在连接','workbench-status');status.setAttribute('role','status')
 const presentation=el('select');presentation.setAttribute('aria-label',t('显示模式'));for(const [value,label]of [['workbench','工作台'],['orb','悬浮球'],['background','隐藏']]){const option=el('option',t(label));option.value=value;presentation.append(option)}presentation.addEventListener('change',()=>run(()=>c.setPresentation(presentation.value)))
 const chrome=mountWindowChrome(root,{api,el})
 const settings=button(t('设置'),()=>openSettings(),pageHead);settings.title=`${t('设置')} · ${t('打开设置')}`;settings.className='workspace-utility';settings.setAttribute('aria-label',settings.title)
 const collapseButton=button(t('收起'),()=>collapse(true),pageHead);collapseButton.title=`${t('收起')} · ${t('收起为悬浮球')}`;collapseButton.className='workspace-utility';collapseButton.setAttribute('aria-label',collapseButton.title)
 for(const [node,path]of [[settings,'M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8zM9 3h6l1 3 3 1 2 5-2 5-3 1-1 3H9l-1-3-3-1-2-5 2-5 3-1z'],[collapseButton,'M4 14h6v6M20 10h-6V4M14 10l7-7M3 21l7-7']]){const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');svg.setAttribute('viewBox','0 0 24 24');svg.setAttribute('aria-hidden','true');const stroke=document.createElementNS('http://www.w3.org/2000/svg','path');stroke.setAttribute('d',path);svg.append(stroke);const label=el('span',node.textContent,'utility-label');node.replaceChildren(svg,label)}
 pageHead.prepend(chrome.grip,status,presentation);novaColumn.append(pageHead)
 // Startup progress reads as loading; only a failed start turns into an error with a way into settings.
 const startupNotice=el('p','','page-notice');startupNotice.id='startup-notice';startupNotice.setAttribute('role','status');startupNotice.hidden=true;novaColumn.append(startupNotice)
 const startupText=el('span');startupNotice.append(startupText);const startupSettings=button(t('打开设置'),()=>openSettings(),startupNotice);startupSettings.hidden=true
 const startup=createStartupNotice({render:text=>{startupText.textContent=text;startupNotice.hidden=!text}})
 const stateNotice=el('p','','page-notice');stateNotice.setAttribute('role','status');stateNotice.hidden=true;novaColumn.append(stateNotice)
 const error=el('p','','page-error');error.setAttribute('role','alert');error.hidden=true;novaColumn.append(error)
 const taskNotice=el('p',undefined,'chat-notice');taskNotice.setAttribute('role','status');taskNotice.setAttribute('aria-live','polite');novaColumn.append(taskNotice)
 const waiting=el('div',undefined,'presentation-waiting');workspace.append(waiting)
 const panel=el('div',undefined,'workbench-page');panel.id='workbench-panel';panel.setAttribute('role','tabpanel');panel.tabIndex=0;workspace.append(panel)
 const planPreview=el('section',undefined,'workbench-plan-preview');planPreview.tabIndex=-1;planPreview.setAttribute('aria-label',t('计划预览'))
 const planHead=el('header',undefined,'workbench-plan-preview-head');planPreview.append(planHead);planHead.append(el('h2',t('计划预览')))
 const returnTasks=button('← '+t('返回任务列表'),()=>{previewPlan=false;taskTab='tasks';renderPanel()},planHead)
 /** Opens the published plan; the page's own scroll memory decides where it starts (top on first visit). */
 function openPlan(focus=true){planPending=false;selected='tasks';previewPlan=true;closeTask({restoreFocus:false});tabs.pending('tasks',false);if(focus)planPreview.focus({preventScroll:true})}
 const chat=mountChatPane(novaColumn,{c,el,button,run,api,chips,openTask,openSchedule:id=>{previewPlan=false;selected='tasks';taskTab='schedules';scheduleLocal.selected=id;scheduleLocal.detail=null;renderPanel();void c.command('schedules.get',{id}).then(value=>{if(scheduleLocal.selected===id){scheduleLocal.detail=value;scheduleLocal.history=null;renderPanel()}}).catch(error=>{scheduleLocal.error=error.message;renderPanel()})},speakingLevel,onHome:showHome,planHost:planPreview,onPreviewPlan:()=>openPlan()})
 chat.setOpen(true)
 const executorFloat=mountExecutorFloat(root,{el,button,openTask,taskFor:work=>c.snapshot?.tasks?.find(task=>task.id===work||task.work_ids?.includes(work))?.id??null})
 async function showHome(){if(c.snapshot?.conversations?.items?.some(item=>item.id==='chat:main'))await c.home();chat.reveal()}
 async function discuss(references,text){await showHome();if(text){if(!c.submitText(text,'chat:main',references))throw Error(t('主对话暂时无法发送，原有草稿已保留，请稍后重试。'));chat.reveal()}else await chat.focusReference(references)}
 async function startConversation(request){await c.startConversationWithReference(request);chat.reveal()}
 function syncLayout(){tabs.select(selected);panel.setAttribute('aria-labelledby',`workspace-tab-${selected}`);pageTitle.hidden=!inspector}

 // The orb carries no mode buttons: double-click expands, the context menu switches modes, and sleep is the only voice switch.
 const orbExtras=el('div',undefined,'personal-orb-extras');document.querySelector('#shell').append(orbExtras)
 const orbTask=button('',()=>orbTask.dataset.taskId?openTask(orbTask.dataset.taskId):openPendingDecision(),orbExtras);orbTask.className='personal-orb-task'
 const orbNotice=el('p');orbNotice.setAttribute('role','status');orbNotice.setAttribute('aria-live','polite');orbExtras.append(orbNotice)
 // An orb is a voice conversation; sleep only reroutes its audio to wake detection, so opening it must not wake the orb.
 // A failed attempt holds until the orb is re-entered or reconnects, so a refused microphone reports once;
 // an established session releases the guard, so a session the host ends is reopened.
 let orbVoiceTried=false
 const syncOrbVoice=()=>{
  if(c.presentationMode!=='orb'||!c.connected||c.mode==='voice'){orbVoiceTried=false;return}
  if(orbVoiceTried||!c.presentationReady||c.presentationPending||!c.selectedId||c.mode!=='text'||c.capturePending)return
  orbVoiceTried=true;void run(()=>c.voiceId?c.resumeVoice({wake:false}):c.voice({wake:false}))
 }
 const orbError=el('p','','personal-orb-error');orbError.setAttribute('role','alert');document.querySelector('#shell').append(orbError)
 panel.addEventListener('focusout',()=>setTimeout(()=>{if(!panel.contains?.(document.activeElement))update()},0))
 // A semantic button lets keyboard and screen-reader users expand long bodies.
 const expandedBodies=new Set()
 const bodyMeasures=new WeakMap(),bodyObserver=globalThis.ResizeObserver?new ResizeObserver(entries=>{for(const entry of entries)bodyMeasures.get(entry.target)?.()}):null
 const clampable=(node,id,title)=>{node.type='button';node.dataset.cardBodyId=id;const sync=()=>{const open=expandedBodies.has(id);node.dataset.expanded=String(open);node.setAttribute('aria-expanded',String(open));node.setAttribute('aria-label',`${open?'收起':'展开'}正文：${title}`)};const measure=()=>{if(node.isConnected===false||!node.clientHeight)return;node.disabled=!expandedBodies.has(id)&&node.scrollHeight<=node.clientHeight};sync();node.addEventListener('click',()=>{if(globalThis.getSelection?.()?.toString())return;expandedBodies.has(id)?expandedBodies.delete(id):expandedBodies.add(id);sync();measure()});bodyMeasures.set(node,measure);bodyObserver?.observe(node);globalThis.requestAnimationFrame?.(measure)}

 const continueChat=text=>chat.focusDraft(`关于「${text}」：`)
 let renderedPageKey=null,sourceDetailsOpen=false
 const scrollKey=()=>selected==='tasks'?(previewPlan?'tasks|plan':`tasks|${taskTab}`):selected
 const pageKey=()=>{
  const s=c.snapshot,sourceStates=s?.sources?.map(source=>[source.id,source.state,source.health,source.processing_consent_required])
  if(selected==='tasks'&&previewPlan)return JSON.stringify(['plan',lastPlanRef,c.connected,c.presentationReady])
  if(['ideas','goals'].includes(selected))return JSON.stringify([selected,s?.life,s?.understanding,s?.workbench_context,sourceStates,c.connected])
  if(selected==='timeline')return JSON.stringify([selected,s?.life,s?.timeline,s?.settings?.timezone,s?.derived_understanding,s?.profile_preparation?.status,s?.sources,c.connected,timelineDate(c.snapshot)])
  if(selected==='feeds')return JSON.stringify([selected,s?.news,s?.life,s?.profile_preparation,c.connected])
  if(selected==='tasks')return JSON.stringify([selected,taskTab,s?.conversations,c.selectedId,c.voiceId,s?.pending_approvals,s?.pending_confirmations,(s?.conversations?.items??[]).map(item=>Boolean(c.state(item.id).submission)),s?.schedules,s?.capabilities?.schedules,durableTasks(),tasks(),results(),c.connected])
  return JSON.stringify([selected,s?.life,s?.memory,s?.profile_preparation,s?.derived_understanding,s?.news,s?.capabilities,c.connected])
 }
 function renderPanel(){
  syncLayout();if(inspector)return
  const focused=panel.contains?.(document.activeElement)?document.activeElement:null,focusLabel=focused?.getAttribute?.('aria-label'),focusBodyId=focused?.dataset?.cardBodyId,focusWorkId=focused?.getAttribute?.('data-task-result'),focusText=focused?.tagName==='BUTTON'?focused.textContent:null
  const fields=[...panel.querySelectorAll('input,textarea,select')],focusIndex=focused?fields.indexOf(focused):-1
  const edit=focusIndex>=0?{index:focusIndex,key:focused.getAttribute?.('data-editor-key'),tag:focused.tagName??focused.tag,label:focusLabel,value:focused.value,start:focused.selectionStart,end:focused.selectionEnd,scrollTop:focused.scrollTop}:null
  const panelScroll=panel.scrollTop
 if(renderedScrollKey!==null)pageScroll.set(renderedScrollKey,panel.scrollTop)
  const sourceDetails=panel.querySelector('details.source-status');if(sourceDetails)sourceDetailsOpen=sourceDetails.open

  bodyObserver?.disconnect();disposeSources(panel);scheduleView?.dispose();scheduleView=null;panel.replaceChildren();tabs.select(selected);pageTitle.textContent=t(PAGE_TITLE[selected]??selected)
  const s=c.snapshot;const caps=s?.capabilities??{}
  const candidateKind=({ideas:'idea',goals:'goal',profile:'profile'})[selected]
  const pending=el('section',undefined,'pending-group');pending.setAttribute('aria-label','待确认')
  if(s?.understanding?.error&&candidateKind)pending.append(el('p','这条发言暂时没能记下来，你仍可以手动添加。','hint'))
  const pageLinks=()=>{const links=el('div',undefined,'page-links');panel.append(links);return links}
  for(const item of s?.understanding?.items??[]){if(item.kind!==candidateKind)continue;const a=el('article',undefined,'card pending');a.append(el('h3','可能想记下'),el('p',item.text),el('p',`依据：${item.quote}`,'hint'));if(item.kind==='profile')a.append(el('p','确认后将追加到个人介绍，不会替换已有内容。','hint'));const edit=el('textarea');edit.value=lifeLocal['candidate:'+item.id]??item.text;edit.maxLength=1000;edit.setAttribute('aria-label','候选内容');edit.setAttribute('data-editor-key',`candidate:${item.id}:content`);edit.addEventListener('input',()=>{lifeLocal['candidate:'+item.id]=edit.value});a.append(edit);button('记下来',()=>c.command('understanding.action',{id:item.id,action:'accept',text:edit.value,...(item.kind==='profile'?{expected_profile_version:s.life.profile.version}:{})}),a,`understanding:${item.id}`);button('略过',()=>c.command('understanding.action',{id:item.id,action:'dismiss'}),a,`understanding:${item.id}`);pending.append(a)}
  if(selected==='tasks'&&previewPlan){
   panel.append(planPreview)
  }else if(['ideas','goals'].includes(selected)){
   const suggestions=()=>renderSourceSuggestions(panel,{openArticle:url=>api.personal.openArticle(url),clampable,tab:selected,context:s?.workbench_context,sources:s?.sources??[],button,command:(m,p)=>c.command(m,p),continueChat,delegate:text=>chat.focusDraft(text),openSettings,connected:c.connected,everConnected:c.everConnected,startupFailed:startupNotice.dataset.stage==='failed'})
   renderLife(panel,{kind:({ideas:'idea',goals:'goal'})[selected],state:s?.life,startConversation,clampable,suggested:(s?.workbench_context?.cards??[]).filter(card=>card.tab===selected).length,openArticle:url=>api.personal.openArticle(url),command:(m,p)=>c.command(m,p),button,run,bindPending,local:lifeLocal,rerender:renderPanel})
   if(pending.children?.length||pending.childElementCount)panel.append(pending)
   suggestions()
  }else if(selected==='timeline'){
   renderTimeline(panel,{snapshot:s,el,button,discuss,startConversation,openSettings,openArticle:url=>api.personal.openArticle(url),command:(...args)=>c.command(...args),expanded:timelineExpanded,connected:c.connected})
  }else if(selected==='feeds'){
   renderNews(panel,{news:s?.news,life:s?.life,discuss,warmup:s?.profile_preparation,preferencesLocal,delegate:text=>chat.focusDraft(text),command:(m,p)=>c.command(m,p),button,local:newsLocal,rerender:renderPanel,profile:()=>{selected='profile';renderPanel()},openArticle:url=>api.personal.openArticle(url),openSettings,connected:c.connected})
  }else if(selected==='tasks'){
   if(caps.schedules){const tabs=el('div',undefined,'schedule-tabs');tabs.setAttribute('role','tablist');tabs.setAttribute('aria-label',t('任务类型'));for(const [key,label]of [['tasks','任务'],['schedules','定时任务']]){const tab=button(t(label),()=>{taskTab=key;renderPanel()},tabs);tab.setAttribute('role','tab');tab.setAttribute('aria-selected',String(taskTab===key))}panel.append(tabs)}
   if(caps.schedules&&taskTab==='schedules')scheduleView=renderScheduledTasksPage(panel,{snapshot:s,command:(...args)=>c.command(...args),openTask,openResult:async run_id=>{await c.command('schedules.open_result',{run_id});chat.reveal()},local:scheduleLocal,connected:c.connected,rerender:renderPanel})
   else renderConversationTasks(panel,{c,el,button,openTask})
  }else if(selected==='profile'){
   renderOwnerGateNotice(panel,{gate:s?.owner_gate,command:(m,p)=>c.command(m,p),el,button})
   renderProfile(panel,{soul:{view:s?.soul,openSettings},products:s?.derived_understanding,state:s?.life,news:s?.news,life:s?.life,discuss,warmup:s?.profile_preparation,preferencesLocal,delegate:text=>chat.focusDraft(text),command:(m,p)=>c.command(m,p),button,local:lifeLocal,rerender:renderPanel})
   if(pending.children?.length||pending.childElementCount)panel.append(pending)
   renderMemorySection(panel,{snapshot:s,caps,el,button,chips,command:(m,p)=>c.command(m,p),continueChat,bindPending,connected:c.connected,local:lifeLocal})
  }
  for(const b of panel.querySelectorAll('button'))if(!c.connected)b.disabled=true
  syncPending()
  const nextSourceDetails=panel.querySelector('details.source-status');if(nextSourceDetails)nextSourceDetails.open=sourceDetailsOpen
  if(edit){const next=[...panel.querySelectorAll('input,textarea,select')],target=edit.key?next.find(node=>node.getAttribute?.('data-editor-key')===edit.key):next[edit.index];if(target&&(target.tagName??target.tag)===edit.tag&&target.getAttribute?.('aria-label')===edit.label&&!target.disabled){if(edit.tag!=='SELECT')target.value=edit.value;if(typeof edit.start==='number'&&typeof target.setSelectionRange==='function')target.setSelectionRange(edit.start,edit.end);else{target.selectionStart=edit.start;target.selectionEnd=edit.end}target.scrollTop=edit.scrollTop;target.focus?.({preventScroll:true})}}
  else if(focusBodyId||focusWorkId||focusLabel||focusText){const target=[...panel.querySelectorAll('button,input,textarea,select,summary')].find(node=>focusBodyId?node.dataset?.cardBodyId===focusBodyId:focusWorkId?node.getAttribute('data-task-result')===focusWorkId:focusLabel?node.getAttribute('aria-label')===focusLabel:node.textContent===focusText);if(target&&!target.disabled)target.focus?.({preventScroll:true})}
  const nextScrollKey=scrollKey(),switching=renderedScrollKey!==nextScrollKey
 panel.scrollTop=switching?(pageScroll.get(nextScrollKey)??0):panelScroll
 renderedScrollKey=nextScrollKey;renderedPageKey=pageKey()
 }
 function update(){
  document.body.dataset.personalCollapsed=String(c.collapsed)
  document.body.dataset.presentationMode=c.presentationMode;presentation.value=c.presentationMode;presentation.disabled=c.presentationPending
  const startupFailed=startupNotice.dataset.stage==='failed',active=activeTaskCount(durableTasks(),tasks());status.textContent=startupFailed?t('启动失败'):c.connected?t('运行中 · {0} 个后台任务',active):c.everConnected?t('已断开 · 草稿保留'):t('正在连接');status.dataset.state=startupFailed?'disconnected':c.connected?'connected':c.everConnected?'disconnected':'connecting'
  tabs.badge('tasks',active)
  inspector?.setVisible(c.presentationMode==='workbench')
  for(const node of [taskNotice,orbNotice]){const text=t(c.taskNotice);if(node.textContent!==text)node.textContent=text;node.hidden=!text}
  const aggregate=summarizeTasks(c.snapshot?.tasks??[],[...viewedResults]),decision=(c.snapshot?.pending_approvals??[]).find(item=>item.task_id)
  // The executor approval card is gone from the orb HUD, so a decision without a task still needs an entry point:
  // the pill opens the workbench where the composer dock answers it.
  const untaskedDecision=(c.snapshot?.pending_approvals??[]).find(item=>!item.task_id)
  orbTask.dataset.taskId=decision?.task_id??aggregate.task_id??'';orbTask.hidden=!orbTask.dataset.taskId&&!untaskedDecision;orbTask.disabled=!c.connected
  orbTask.textContent=!orbTask.dataset.taskId&&untaskedDecision?t('处理审批：{0}',untaskedDecision.summary||t('需要你处理')):t('任务：{0} 进行中 · {1} 待处理 · {2} 新结果',aggregate.active,Math.max(aggregate.decisions,decision?1:0),aggregate.results)
  const stateNoticeValue=c.snapshot?.conversations?.state_notice
  if(stateNoticeValue&&c.presentationMode==='workbench'){stateNotice.textContent=t('状态文件无法读取（{0}），已从空状态启动。原文件：{1}；已保留备份：{2}。',stateNoticeValue.code,stateNoticeValue.original_path,stateNoticeValue.backup_path);stateNotice.hidden=false}
  else stateNotice.hidden=true
  error.textContent=c.error;error.hidden=!c.error||c.presentationMode!=='workbench';orbError.textContent=c.error;orbError.hidden=!c.error||c.presentationMode!=='orb'
  syncOrbVoice()
  const pending=[...(c.snapshot?.pending_approvals??[]),...(c.snapshot?.pending_confirmations??[])]
  const nextWaitingKey=JSON.stringify([pending,c.connected]);if(nextWaitingKey!==waitingKey){waitingKey=nextWaitingKey;waiting.replaceChildren();for(const item of pending){const b=button(t('处理审批：{0}',item.summary),async()=>{if(item.task_id){await openTask(item.task_id,true);return}if(item.conversation_id&&item.conversation_id!==c.selectedId)await c.select(item.conversation_id);// The dock lives in the workbench, so an approval must never hand off to the orb.
   await c.setPresentation('workbench');chat.reveal()},waiting);b.disabled=!c.connected}}
  const unreadTotal=(c.snapshot?.conversations?.items??[]).reduce((sum,item)=>sum+(item.unread_count??0),0)
  const unreadDot=document.querySelector('#unread-indicator');if(unreadDot)unreadDot.hidden=!unreadTotal
  if(!initialHome&&c.snapshot?.conversations?.items?.some(item=>item.id==='chat:main')){initialHome=true;void run(()=>c.home())}
  const item=c.selectedConversation,planRef=item?.mode==='plan'&&item.plan?JSON.stringify([item.id,item.plan.id,item.plan.version]):''
  // Never steal the panel: auto-open only the Tasks list, never the schedule sub-tab or a detail view.
  if(planRef!==lastPlanRef){lastPlanRef=planRef;if(planRef){if(selected==='tasks'&&!inspector&&taskTab==='tasks'&&!previewPlan)openPlan(false);else planPending=true}else{previewPlan=false;planPending=false}}
  tabs.pending('tasks',planPending)
  returnTasks.disabled=!c.connected
  syncLayout();chat.update();computerUse?.update()
  if(!c.connected)unreadProjection=null
  const unread=c.connected&&c.snapshot?((c.snapshot.conversations?.unread_count??0)+(c.snapshot.notifications?.local===false?0:pending.reduce((sum,item)=>sum+1+(item.queued??0),0))):undefined
  if(Number.isSafeInteger(unread)&&unread>=0&&unreadProjection!==unread){unreadProjection=unread;void api.personal.setUnread?.(unread)}
  if(renderedPageKey!==pageKey())renderPanel()
  syncPending()
 }
 async function focusAttention(){const target=attentionTarget(c.snapshot);if(!target)return;if(target.taskId){await openTask(target.taskId,true);return}if(target.conversationId!==c.selectedId)await c.select(target.conversationId);chat.reveal()}
 /** A decision without a task has no detail page; open the workbench and select its conversation so the dock shows it. */
 async function openPendingDecision(){
  const pending=[...(c.snapshot?.pending_approvals??[]),...(c.snapshot?.pending_confirmations??[])]
  const item=pending.find(row=>row.task_id)??pending.find(row=>row.conversation_id)??pending[0]
  if(!item)return
  if(item.task_id){await openTask(item.task_id,true);return}
  if(c.presentationMode!=='workbench')await c.setPresentation('workbench')
  if(item.conversation_id&&item.conversation_id!==c.selectedId)await c.select(item.conversation_id)
  chat.reveal()
 }
 async function collapse(value){await c.setPresentation(value?'orb':'workbench');if(!value)await showHome()}
 function receive(frame){chat.receive(frame);if(frame.type==='client.ready')executorFloat.reset();executorFloat.receive(frame);c.receive(frame);computerUse?.receive(frame);inspector?.receive(frame);if(frame.type==='executor.tasks')renderPanel()}
 api.personal.onPresentationRequest?.((mode,options)=>run(async()=>{await c.setPresentation(mode);if(mode==='workbench'&&options?.conversationId==='chat:main')await showHome();else if(options?.attention&&mode==='workbench')await focusAttention()}));
 api.personal.onCollapsed?.(value=>c.collapse(value));api.personal.onMaximized?.(value=>{document.body.dataset.maximized=value?'1':'0'});const dateClock=setInterval(()=>{if(c.presentationMode==='workbench')update()},60000);dateClock.unref?.();update();renderPanel();return {controller:c,receive,identity:value=>chat.identity(value),refresh:update,setOrb:state=>chat.setOrb(state),setOrbLevel:level=>chat.setOrbLevel(level),expand:()=>run(()=>collapse(false)),openTask:id=>run(()=>openTask(id)),startup:value=>{const wasFailed=startupNotice.dataset.stage==='failed',failed=value?.stage==='failed';startupNotice.dataset.stage=value?.stage??'';startupNotice.className=failed?'page-error':'page-notice';startupNotice.setAttribute('role',failed?'alert':'status');startupSettings.hidden=!failed;startup.update(value);if(failed!==wasFailed){update();renderPanel()}}}
}
