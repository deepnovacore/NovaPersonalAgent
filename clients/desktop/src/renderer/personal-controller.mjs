import {refusalText} from './host-refusals.mjs'
import {composerMode} from './composer-mode.mjs'

export function hasDraftContent(state){
  return Boolean(state.draft||state.references?.length||state.source_todo)
}

/** Host-owned conversations; drafts and delivery recovery are scoped to each conversation. */
const DICTATION_FAILURES={
  no_audio:'没有录到声音，请检查麦克风后再试 · 原有草稿已保留',
  no_speech:'没有听清，请再说一次 · 原有草稿已保留',
}
const MODEL_FAILURES={
  experience_unavailable:'体验对话未完成，请检查模型配置、额度与网络后重试。',
  model_protocol_tool_arguments_json:'模型返回的工具参数不是有效 JSON，请重试。',
  model_protocol_tool_identity:'模型返回了重复或无效的工具调用标识，请重试。',
  model_protocol_tool_call_limit:'单次回复的工具调用数量超出限制，请重试。',
  model_protocol_output_limit:'模型回复达到输出长度上限，请缩小本次范围后重试。',
  model_output_limit:'模型回复达到输出长度上限，已自动续写；仍失败时请缩小本次范围。',
  model_output_limit_tool_arguments:'工具调用的内容超过模型输出上限，未执行；请拆小后重试。',
  model_timeout:'等待模型回复超时，请重试。',
  model_http:'模型服务返回错误，请重试。',
  model_network:'模型连接中断，请重试。',
  model_http_auth:'模型服务密钥无效或没有权限，请在设置中检查 API Key。',
  model_http_quota:'模型服务账户余额不足或已欠费，请充值或在设置中更换密钥后重试。',
  model_http_rate_limited:'模型服务请求过于频繁，请稍后重试。',
}
/** Failures that only mean a superseded voice start was torn down; nothing for the user to act on. */
const VOICE_CANCELLATIONS=new Set(['realtime_connect_aborted','conversation_runtime_closed','conversation_cleared','conversation_closed','presentation_hidden','voice_not_owned'])
function supersededCancellation(error){return error?.outcome_unknown===true||VOICE_CANCELLATIONS.has(error?.refusal_code)}
function conversationSnapshot(value){
  if(!value||typeof value.selected_id!=='string'||!value.selected_id||!Array.isArray(value.items))return false
  const ids=new Set()
  for(const item of value.items){if(!item||typeof item.id!=='string'||!item.id||ids.has(item.id))return false;ids.add(item.id)}
  return ids.has(value.selected_id)
}
/**
 * Drops a composer's pending mode/workspace intent. The host owns conversation kind and mode, so
 * an intent that outlived its conversation (clear, generation change, purge, host mode change)
 * would otherwise keep showing Build and start a new Build on the next Enter.
 */
function dropDraftIntent(state){
 if(!state||typeof state!=='object')return false
 const had=state.execution!==undefined||state.workspace!==undefined
 delete state.execution
 delete state.workspace
 return had
}
export class PersonalController {
  constructor({send,start,stop,applyPresentation,confirmBuildSwitch=async()=>false,changed=()=>{},presentationChanged=(_mode,_collapsed)=>{}}) {
    this.confirmBuildSwitch=confirmBuildSwitch
    // Synchronous layout hook: the renderer must leave (or enter) the workbench layout before the native window changes size.
    this.presentationChanged=presentationChanged
    this.workbenchPresented=false
    this.orbVoiceBinding={conversation_id:'chat:main',voice_mode:'delegate'}
    Object.assign(this,{startRequests:new Map(),send,start,stop,applyPresentation,changed,presentationMode:'workbench',desiredPresentation:'workbench',presentationReady:!applyPresentation,presentationPending:false,presentationSequence:0,taskNotice:'',presentationRequests:new Map(),presentationInFlight:new Map(),connected:false,everConnected:false,capabilities:[],mode:'text',collapsed:false,snapshot:null,dictationId:null,dictationConversationId:null,pending:new Map(),drafts:new Map(),generation:0,inputInstance:null,captureConversationId:null,capturePending:false,voiceState:null,voiceNotice:''})
  }
  get selectedId(){return this.snapshot?.conversations?.selected_id??null}
  get selectedConversation(){return this.snapshot?.conversations?.items?.find(item=>item.id===this.selectedId)??null}
  get activeBuild(){return this.snapshot?.conversations?.items?.find(item=>item.kind==='build'&&['running','awaiting_approval'].includes(item.build?.status))??null}
  isBuildFinished(id){return this.snapshot?.conversations?.items?.some(item=>item.id===id&&item.kind==='build'&&item.build?.status==='finished')===true}
  get buildWaitingApproval(){return this.selectedConversation?.kind==='build'&&this.selectedConversation.build?.status==='awaiting_approval'}
  async guardBuildSwitch(){const active=this.activeBuild;if(!active)return true;if(!await this.confirmBuildSwitch())return false;await this.command('build.stop',{id:active.id});return true}
  get voiceCapabilities(){return this.connected&&this.voiceId?this.state(this.voiceId).voiceCapabilities?.capabilities??null:null}
  get voiceId(){return this.snapshot?.conversations?.voice_id??null}
  state(id=this.selectedId){if(!this.drafts.has(id))this.drafts.set(id,{draft:'',error:'',notice:'',submission:null});return this.drafts.get(id)}
  /** The voice transport is a distinct axis from text mode: the ChatPane and the orb read it for copy, never for input gating. */
  get voicePhase(){return this.voiceState ?? (this.mode==='starting'?'starting':null)}
  clearVoiceNotice(){this.voiceState=null;this.voiceNotice='';for(const state of this.drafts.values())state.notice=''}
  setVoiceNotice(notice){this.voiceNotice=notice;const id=this.voiceId??this.selectedId;if(id!=null)this.state(id).notice=notice}
  /** The host just cleared or replaced this conversation's generation: its composer intent is stale. */
  resetDraftIntent(id){if(id!=null)dropDraftIntent(this.drafts.get(id))}
  /** A host snapshot is the sole owner of kind/mode; drop intents that contradict it or outlived it. */
  reconcileDraftIntents(previous,next){
    const priorItems=previous?.conversations?.items??[],items=next?.conversations?.items??[]
    for(const [id,state]of this.drafts){
      if(id==null||(state.execution===undefined&&state.workspace===undefined))continue
      const item=items.find(row=>row.id===id)
      if(!item){dropDraftIntent(state);continue}
      const prior=priorItems.find(row=>row.id===id)
      if(prior&&prior.generation!==item.generation){dropDraftIntent(state);continue}
      if(state.execution==='build'&&(item.kind==='build'||item.mode==='plan'||!['chat','topic'].includes(item.kind))){dropDraftIntent(state);continue}
      if(state.execution==='delegate'&&item.mode!=='plan'){dropDraftIntent(state);continue}
    }
  }
  get draft(){return this.state().draft} set draft(value){this.state().draft=value;if(!value.trim())this.state().source_todo=null}
  get error(){return this.state().error} set error(value){this.state().error=value}
  get submittedRequestId(){return this.state().submission?.request_id??null}
  get submittedDraft(){return this.state().submission?.text??null}
  get isVoiceConversation(){return Boolean(this.selectedId&&(this.voiceId===this.selectedId||(!this.dictationId&&['starting','voice'].includes(this.mode)&&this.captureConversationId===this.selectedId)))}
  async connect(){
    for(const state of this.drafts.values())delete state.voiceCapabilities
    this.connected=true;this.everConnected=true;this.error='';this.capabilities=[];this.snapshot=null
    if(this.applyPresentation){
      this.presentationReady=false
      for(let attempt=0;attempt<2&&!this.presentationReady&&this.connected;attempt++){
        try{const desired=this.desiredPresentation;for(const request of [...this.presentationRequests.values()])await this.setPresentation(request.mode,{activate:false,request,reconcileOnly:request.mode!==desired});if(this.presentationMode!==desired||!this.presentationReady)await this.setPresentation(desired,{activate:false})}
        catch(error){this.error=error.message}
      }
      if(!this.presentationReady&&this.connected)await this.applyMode('background',{activate:false})
    }
    if(this.presentationReady)this.error=''
    if(this.presentationReady)for(const [id,state]of this.drafts)if(state.submission)this.sendSubmission(id,state.submission)
    this.changed()
  }
  sendSubmission(id,value){
    if(value.references?.length){
      if(id!=='chat:main')return false
      const generation=this.generation
      void this.command('conversations.discuss',{text:value.text,references:value.references},{request_id:value.request_id}).then(()=>{if(generation===this.generation)this.receive({type:'input.text_result',request_id:value.request_id,conversation_id:id,ok:true})},error=>{if(generation===this.generation)this.receive({type:'input.text_result',request_id:value.request_id,conversation_id:id,ok:false,error:error.message})});return true
    }
    return this.send({type:'input.text',text:value.text,request_id:value.request_id,input_instance_id:value.instance,conversation_id:id,...(value.source_todo?{source_todo:value.source_todo}:{})})}
  restoreSubmission(state,request){
    if(request.independent&&hasDraftContent(state))state.failed_card={...request}
    else{state.draft=[request.text,state.draft].filter(Boolean).join('\n');state.source_todo=request.source_todo??null;state.references=request.references??[];request.restored_into_draft=true}
    request.restored=true
  }
  disconnect(){
    const wasConnected=this.everConnected
    for(const state of this.drafts.values())if(state.submission&&!state.submission.restored){this.restoreSubmission(state,state.submission)}
    this.connected=false;this.capabilities=[];this.generation++;this.dictationId=null;this.dictationConversationId=null;this.captureConversationId=null;this.mode='text'
    for(const {reject,timer}of this.pending.values()){clearTimeout(timer);reject(Object.assign(new Error('连接已断开，操作状态请刷新确认'),{outcome_unknown:true}))}
    // Only a real exit after a connection ever succeeded is alarming; a cold-start
    // "never connected" disconnect() call must stay quiet.
    this.pending.clear();void this.stop();if(wasConnected)this.error='连接已断开，草稿已保留';this.changed()
  }
  setPresentation(mode,options={}){
    if(this.presentationInFlight.has(mode))return this.presentationInFlight.get(mode)
    const pending=this.changePresentation(mode,options).finally(()=>{if(this.presentationInFlight.get(mode)===pending)this.presentationInFlight.delete(mode)})
    this.presentationInFlight.set(mode,pending);return pending
  }
  freezeOrbVoiceBinding(){
    if(this.workbenchPresented&&this.presentationMode==='workbench'&&this.selectedId)this.orbVoiceBinding={conversation_id:this.selectedId,voice_mode:composerMode(this.selectedConversation,this.state())}
  }
  async changePresentation(mode,{activate=true,request,reconcileOnly=false}={}){
    if(!['background','workbench','orb'].includes(mode))throw new Error('无效的显示模式')
    if(this.presentationPending&&mode!=='background')throw new Error('正在切换模式，请稍候')
    // A fresh return to the workbench retires the last handback notice; reconciling an earlier exit may post a new one.
    if(!request&&mode==='workbench'&&!this.presentationPending)this.taskNotice=''
    if(!request&&!this.presentationPending&&mode!=='background'){const outstanding=[...this.presentationRequests.values()];for(const prior of outstanding)if(prior.mode!==mode)await this.setPresentation(prior.mode,{activate:false,request:prior})}
    if(mode!=='workbench')this.freezeOrbVoiceBinding()
    request??=[...this.presentationRequests.values()].findLast(value=>value.mode===mode)??{mode,request_id:crypto.randomUUID(),...(mode!=='workbench'?{voice_binding:{...this.orbVoiceBinding}}:{})}
    if(request.voice_binding)this.orbVoiceBinding={...request.voice_binding}
    this.presentationRequests.set(request.request_id,request)
    const sequence=++this.presentationSequence
    if(!reconcileOnly)this.desiredPresentation=mode;this.presentationPending=true;// Only a client that may hold a task has anything to hand back.
    if(mode!=='workbench'&&this.snapshot?.tasks?.some(task=>task.controller?.kind==='user'))this.taskNotice='交还状态待确认，草稿已保留';this.presentationReady=false;this.changed()
    try{
      const local=mode==='background'?this.applyMode(mode,{activate:false}):null
      if(!this.connected){if(local)await local;else await this.applyMode(mode,{activate});this.presentationReady=false;return}
      const [,result]=await Promise.all([local,this.command('presentation.set',{mode,...(mode==='orb'?request.voice_binding:{})},{request_id:request.request_id})])
      if(result?.mode!==mode)throw new Error('显示模式未确认，请重试')
      this.presentationRequests.delete(request.request_id)
      if(result.returned_task_ids?.length&&result.returned_task_ids.every(id=>Number.isSafeInteger(result.task_control_revisions?.[id])))this.taskNotice='已交还 NearSide，未发送的草稿已保留'
      else if(mode!=='workbench')this.taskNotice=''
      if(sequence!==this.presentationSequence)return
      if(reconcileOnly)return
      if(mode!=='background')await this.applyMode(mode,{activate})
      this.presentationReady=true
    }catch(error){if(sequence===this.presentationSequence)this.error=error.message;throw error}
    finally{if(sequence===this.presentationSequence)this.presentationPending=false;this.changed()}
  }
  async applyMode(mode,{activate=false}={}){
    if(!this.presentationPending&&mode!=='workbench')this.freezeOrbVoiceBinding()
    if(mode==='workbench')this.workbenchPresented=true
    this.presentationMode=mode;this.collapsed=mode!=='workbench'
    // Publish before awaiting: main resizes the window as soon as the presentation IPC arrives, and that call may
    // stall or fail afterwards. The window keeps its new size on failure, so the collapsed state is not rolled back.
    if(mode==='background'){
      this.generation++;if(this.dictationId)this.send({type:'input.dictation',id:this.dictationId,action:'cancel',conversation_id:this.dictationConversationId})
      this.dictationId=null;this.dictationConversationId=null;this.captureConversationId=null;this.mode='text'
    }
    this.presentationChanged(mode,this.collapsed);this.changed()
    try{
      if(mode==='background')await Promise.all([this.stop(),this.applyPresentation?.(mode,{activate:false})])
      else await this.applyPresentation?.(mode,{activate})
    }finally{this.changed()}
  }
  async resumeVoice({wake=true}={}){
    this.clearVoiceNotice()
    const id=this.voiceId
    if(!id||!this.connected||!this.presentationReady||this.presentationMode==='background'||this.capturePending||this.mode!=='text')return
    const generation=++this.generation;this.mode='starting';this.captureConversationId=id;this.changed()
    try{await this.startCapture({wake});if(generation!==this.generation){await this.stop();return}if(!this.send({type:'input.audio',conversation_id:id}))throw new Error('连接已断开');this.mode='voice'}
    catch(error){this.captureConversationId=null;this.mode='text';await this.stop();throw error}
    finally{this.changed()}
  }
  collapse(value){this.collapsed=value;this.presentationChanged(this.presentationMode,value);if(value&&this.dictationId)void this.text();this.changed()}
  receive(frame){
    if(frame.type==='conversation.capabilities'&&frame.mode==='voice'&&typeof frame.conversation_id==='string'&&Number.isSafeInteger(frame.conversation_generation)&&frame.conversation_generation>=0){
      const caps=frame.capabilities
      const valid=caps&&['functionCalling','audioInput','textInput','audioOutput','textOutput','nativeFullDuplex'].every(key=>typeof caps.model?.[key]==='boolean')&&['conversationItems','clientResponses','mutableSession','restoreConversationContext','cancelResponse','inputTranscription'].every(key=>typeof caps.protocol?.[key]==='boolean')&&['turn','session'].includes(caps.protocol.responseBoundary)
      const state=this.state(frame.conversation_id)
      if(valid&&frame.conversation_generation>=(state.voiceCapabilities?.generation??-1))state.voiceCapabilities={generation:frame.conversation_generation,capabilities:caps}
    }
    // Voice transport notices carry their own lifecycle copy (reconnecting / recovered /
    // failed) so a provider reconnect is never mistaken for an idle "listening" session.
    if(frame.type==='conversation.notice'&&typeof frame.conversation_id==='string'&&typeof frame.code==='string'&&frame.code.startsWith('voice_provider_')){
      const message=typeof frame.message==='string'?frame.message.trim():''
      const state=this.state(frame.conversation_id)
      if(frame.code==='voice_provider_reconnecting'){this.voiceState='reconnecting';if(message)this.setVoiceNotice(message)}
      else if(frame.code==='voice_provider_recovered'){this.voiceState='recovered';this.setVoiceNotice(message||'语音连接已恢复，请再说一次')}
      else if(frame.code==='voice_provider_failed'){
        this.voiceState='failed';this.setVoiceNotice(message||'语音连接已断开，请重新开启语音；若仍失败，请在设置中检查语音服务配置')
        state.error=this.voiceNotice
        // A late failure from a replaced voice session must not cancel the dictation or
        // transcription the user has already started: keep that capture and only show the copy.
        const dictating=this.dictationId!=null||this.mode==='dictation'||this.mode==='transcribing'
        if(!dictating){this.generation++;this.mode='text';this.captureConversationId=null;const id=frame.conversation_id;void this.stop();if(this.connected)void this.command('conversations.voice',{id,enabled:false}).catch(()=>{})}
      }
      this.changed()
    }
    // A fresh user utterance consumes a reconnect/recovery hint instead of leaving stale copy on screen.
    if(frame.type==='caption'&&frame.role==='user'&&frame.final===true&&typeof frame.text==='string'&&frame.text.trim()){if(this.voiceState==='recovered'||this.voiceState==='reconnecting'){const id=this.voiceId??this.selectedId;if(id!=null)this.state(id).notice='';this.voiceNotice='';this.voiceState=null}}
    if(frame.type==='conversation.notice'&&typeof frame.conversation_id==='string'&&typeof frame.message==='string'&&!(typeof frame.code==='string'&&frame.code.startsWith('voice_provider_')))this.state(frame.conversation_id).error=frame.message
    if(frame.type==='conversation.error'&&typeof frame.conversation_id==='string')this.state(frame.conversation_id).error=typeof frame.reason==='string'&&Object.hasOwn(MODEL_FAILURES,frame.reason)?MODEL_FAILURES[frame.reason]:typeof frame.reason==='string'&&/^model_protocol(?:_[a-z_]{1,64})?$/u.test(frame.reason)?'模型回复格式异常，请重试。':'回复失败，请重试。'
    if(frame.type==='input.text_result')for(const [id,state]of this.drafts){
      const request=state.submission
      if(!request||request.request_id!==frame.request_id||(frame.conversation_id&&frame.conversation_id!==id))continue
      if(!frame.ok){if(!request.restored)this.restoreSubmission(state,request);state.error=refusalText(frame.error)}
      else if(request.restored_into_draft&&state.draft===request.text){state.draft='';state.source_todo=null;state.references=[]}
      if(frame.ok&&state.failed_card?.request_id===request.request_id)state.failed_card=null
      state.submission=null
    }
    if(['client.ready','desktop.capabilities'].includes(frame.type)){this.capabilities=frame.capabilities??[];this.inputInstance=frame.input_instance_id??null}
    if(frame.type==='personal.state'&&Number.isSafeInteger(frame.revision)&&(!this.snapshot||frame.revision>this.snapshot.revision)){
      const previous=this.selectedId,previousSnapshot=this.snapshot;this.snapshot=frame
      this.reconcileDraftIntents(previousSnapshot,frame)
      const voice=frame.conversations?.items?.find(item=>item.id===frame.conversations.voice_id)
      if(voice&&frame.conversations.voice_capabilities)this.receive({type:'conversation.capabilities',mode:'voice',conversation_id:voice.id,conversation_generation:voice.generation,capabilities:frame.conversations.voice_capabilities})
      if(this.applyPresentation&&this.presentationReady&&!this.presentationPending&&['background','workbench','orb'].includes(frame.presentation_mode)&&frame.presentation_mode!==this.presentationMode){this.desiredPresentation=frame.presentation_mode;void this.applyMode(frame.presentation_mode).catch(error=>{this.error=error.message;this.changed()})}
      if(this.mode==='voice'&&this.voiceId!==this.captureConversationId){this.generation++;this.mode='text';this.captureConversationId=null;void this.stop()}
      if(this.voiceId&&this.dictationId)void this.text()
      if(!previous&&this.selectedId&&this.drafts.has(null)){const scratch=this.drafts.get(null);if(scratch.draft&&!this.state().draft)this.state().draft=scratch.draft;this.drafts.delete(null)}
    }
    if(['personal.error','personal.result'].includes(frame.type)&&frame.error==='personal_frame_too_large'){
      frame={...frame,error:'个人状态或任务详情过大，暂时无法显示。操作可能已完成，请先刷新状态核对，再决定是否重试。'}
      this.error=frame.error
    }
    if(frame.type==='personal.result'){
      const entry=this.pending.get(frame.request_id)
      // Opening task progress returns its owner for draft preparation. Selection remains owned by
      // the revisioned state broadcast; an old or malformed receipt cannot replace that snapshot.
      if(entry&&entry.method!=='conversations.open_work'&&frame.ok&&conversationSnapshot(frame.data)&&this.snapshot)this.snapshot={...this.snapshot,conversations:frame.data}
      if(entry){clearTimeout(entry.timer);this.pending.delete(frame.request_id);if(frame.ok){if(entry.method==='conversations.clear')this.resetDraftIntent(entry.params?.id);entry.resolve(frame.data)}else entry.reject(Object.assign(new Error(refusalText(frame.error)),{input_status:frame.input_status,refusal_code:frame.error}));if(frame.reload_required)void this.command('state').catch(error=>{this.error=error.message;this.changed()})}
    }
    if(frame.type==='input.transcription'&&frame.id===this.dictationId&&(!frame.conversation_id||frame.conversation_id===this.dictationConversationId)){
      const state=this.state(this.dictationConversationId)
      if(typeof frame.text==='string'&&frame.text.trim()&&[state.draft,frame.text].filter(Boolean).join('\n').length<=4000)state.draft=[state.draft,frame.text].filter(Boolean).join('\n');else state.error=DICTATION_FAILURES[frame.error]||'recognition_failed · 原有草稿已保留'
      this.dictationId=null;this.dictationConversationId=null;this.captureConversationId=null;this.mode='text'
    }
    this.changed()
  }
  async command(method,params={},options={}){
    const notSent=message=>Object.assign(new Error(message),method==='tasks.input'?{input_status:'failed'}:{})
    if(!this.connected)throw notSent('尚未连接')
    if(this.applyPresentation&&!this.presentationReady&&!['presentation.set','state','tasks.get','tasks.list','conversations.approve'].includes(method))throw notSent('正在恢复显示模式，请稍候')
    if(this.pending.size>=32)throw notSent('请等待当前操作完成')
    const request_id=options.request_id??crypto.randomUUID()
    return new Promise((resolve,reject)=>{
      const timer=setTimeout(()=>{this.pending.delete(request_id);reject(Object.assign(new Error('操作超时，请刷新状态后重试'),{outcome_unknown:true}))},30000)
      this.pending.set(request_id,{resolve,reject,timer,method,params})
      if(!this.send({type:'personal.command',request_id,method,params})){clearTimeout(timer);this.pending.delete(request_id);reject(notSent('发送失败'))}
    })
  }
  async select(id){const result=await this.command('conversations.select',{id});if(this.snapshot&&result?.selected_id===id&&conversationSnapshot(result)){this.snapshot={...this.snapshot,conversations:result};this.changed()}return result}
  async home(){if(this.selectedId!=='chat:main')await this.select('chat:main');if(this.selectedId!=='chat:main')throw Error('主对话尚未就绪，请稍后重试')}
  async create(){return this.command('conversations.create',{})}
  /** One click opens a new conversation carrying the card reference. A retry of the same request reuses its request id so the host never creates a second conversation. */
  async startConversationWithReference({title,text,references}){
    const key=JSON.stringify([title,text,references]),request_id=this.startRequests.get(key)??crypto.randomUUID()
    this.startRequests.set(key,request_id)
    try{const result=await this.command('conversations.start',{title,text,references},{request_id});this.startRequests.delete(key);return result}
    catch(error){if(!error.outcome_unknown)this.startRequests.delete(key);throw error} // A host-reported failure is final; only an unknown outcome is retried under the same id.
  }
  async openFeed(id,label){return this.command('conversations.open_feed',{feed_id:id,label})}
  async text(){
    if(this.mode==='voice')return
    this.generation++;if(this.dictationId)this.send({type:'input.dictation',id:this.dictationId,action:'cancel',conversation_id:this.dictationConversationId})
    this.dictationId=null;this.dictationConversationId=null;this.captureConversationId=null;this.mode='text';await this.stop();this.changed()
  }
  async stopVoice(){
    this.clearVoiceNotice()
    const id=this.voiceId??this.captureConversationId
    this.generation++;await this.stop();this.captureConversationId=null;this.mode='text'
    if(id&&this.connected)await this.command('conversations.voice',{id,enabled:false})
    this.changed()
  }
  // `wake:false` opens the microphone without leaving sleep, so a sleeping orb keeps listening for its wake word.
  async startCapture(options){this.capturePending=true;try{await this.start(options)}finally{this.capturePending=false}}
  async voice({wake=true}={}){
    this.clearVoiceNotice()
    const {conversation_id:id,voice_mode}=this.presentationMode==='orb'?this.orbVoiceBinding:{conversation_id:this.selectedId,voice_mode:composerMode(this.selectedConversation,this.state())}
    if(!this.presentationReady||this.presentationMode==='background')throw new Error('请先切换到工作台或悬浮球')
    if(!id||!this.connected)throw new Error('尚未选择会话')
    if(this.capturePending||this.voiceId||this.mode!=='text')throw new Error('请先结束当前语音或录音')
    const generation=++this.generation;this.mode='starting';this.captureConversationId=id;this.changed()
    let hostStarted=false
    try{
      await this.command('conversations.voice',{id,enabled:true,voice_mode})
      hostStarted=true
      if(generation!==this.generation)return
      await this.startCapture({wake})
      if(generation!==this.generation){await this.stop();return}
      if(!this.send({type:'input.audio',conversation_id:id}))throw new Error('连接已断开')
      this.mode='voice'
    }catch(error){
      // A newer action owns the voice state now. A host/provider start failure is still real and is reported;
      // a stale local capture or the cancellation itself is not.
      if(generation!==this.generation){if(hostStarted||supersededCancellation(error))return;throw error}
      this.mode='text';this.captureConversationId=null;await this.stop();if(this.connected)await this.command('conversations.voice',{id,enabled:false}).catch(()=>{});throw error}
    finally{this.changed()}
  }
  async dictate(){
    const id=this.selectedId
    if(!this.presentationReady||this.presentationMode==='background'||!id||!this.connected||!this.capabilities.includes('dictation'))return
    if(this.capturePending||this.voiceId||this.mode!=='text')throw new Error('请先结束持续对话，再使用录音')
    this.clearVoiceNotice()
    const generation=++this.generation;this.mode='starting';this.captureConversationId=id;this.dictationConversationId=id;this.dictationId=crypto.randomUUID();this.changed()
    if(!this.send({type:'input.dictation',id:this.dictationId,action:'start',conversation_id:id})){await this.text();throw new Error('发送失败')}
    try{await this.startCapture();if(generation!==this.generation){await this.stop();return}this.mode='dictation'}
    catch(error){await this.text();throw error}finally{this.changed()}
  }
  async finish(){
    if(this.mode==='starting'&&this.dictationId)return this.text()
    if(this.mode!=='dictation')return
    const id=this.dictationId,conversationId=this.dictationConversationId;this.mode='transcribing';await this.stop();if(this.dictationId!==id)return;if(!this.send({type:'input.dictation',id,action:'finish',conversation_id:conversationId})){await this.text();this.state(conversationId).error='发送失败，草稿已保留'}this.changed()
  }
  async submit(){
    const id=this.selectedId,state=this.state(id)
    if(!this.presentationReady||!id||state.submission||this.isBuildFinished(id)||(this.buildWaitingApproval&&this.selectedId===id)||this.isVoiceConversation||this.dictationConversationId===id||!this.inputInstance||!this.connected||!this.capabilities.includes('text_input')||!state.draft.trim()||state.draft.length>4000)return false
    const request={request_id:crypto.randomUUID(),text:state.draft,instance:this.inputInstance,restored:false,created_at:new Date().toISOString(),...(state.references?.length?{references:structuredClone(state.references)}:{}),...(state.source_todo?{source_todo:{...state.source_todo}}:{})}
    if(!this.sendSubmission(id,request)){state.error='发送失败，草稿已保留';this.changed();return false}
    state.submission=request;state.draft='';state.source_todo=null;state.references=[];state.error='';this.changed();return true
  }
  /**
   * The message a reference-carrying request is still waiting on, shown at once so the click feels instant. It exists only while
   * the request is unconfirmed (the host persists the real message under the same request_id) and only for the main conversation.
   */
  pendingUserMessage(id=this.selectedId){
    const request=this.drafts.get(id)?.submission
    if(id!=='chat:main'||!request?.references?.length||request.restored)return null
    const rows=[...(this.snapshot?.conversations?.messages??[]),...(this.snapshot?.conversations?.home_messages??[])]
    if(rows.some(message=>message.request_id===request.request_id))return null
    // Relies on the host broadcasting the committed message (personal.state) before it answers the command, so the stored row exists
    // by the time state.submission is cleared; carrying the references keeps the confirmed bubble from changing height on the swap.
    return {id:'pending:'+request.request_id,conversation_id:id,role:'user',text:request.text,request_id:request.request_id,created_at:request.created_at??'',references:structuredClone(request.references),pending:true}
  }
  /** Sends a host-composed user message (e.g. a changed execution place) without touching the draft. */
  /** Sends text to conversation `id` without touching its draft; text that cannot be sent is left in that draft instead. */
  submitText(text,id=this.selectedId,references=[]){
    const state=this.state(id),keep=()=>{if(!hasDraftContent(state)){state.draft=text;state.references=references;}this.changed();return false}
    if(!id||!text.trim()||text.length>4000)return false
    if(!this.presentationReady||state.submission||this.isBuildFinished(id)||(this.buildWaitingApproval&&this.selectedId===id)||(id===this.selectedId?this.isVoiceConversation:this.voiceId===id)||!this.inputInstance||!this.connected||!this.capabilities.includes('text_input'))return keep()
    const request={request_id:crypto.randomUUID(),text,instance:this.inputInstance,restored:false,independent:true,created_at:new Date().toISOString(),...(references.length?{references:structuredClone(references)}:{})}
    if(!this.sendSubmission(id,request)){state.error='发送失败，草稿已保留';return keep()}
    state.submission=request;state.error='';this.changed();return true
  }
}
