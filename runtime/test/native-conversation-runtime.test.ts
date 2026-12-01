import type {PersonalMemoryResource} from '../src/memory/personal-memory.js'
import assert from 'node:assert/strict'
import {mkdtemp,rm,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {test} from 'node:test'
import {SuggestionPool} from '../src/core/suggestions.js'
import {settingsSchema} from '../src/config/config.js'
import {conversationRuntimeFactory} from '../src/personal-agent/conversation-runtime.js'
import {createConversation} from '../src/personal-agent/conversations.js'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {emptyContextDependencies} from '../src/personal-agent/context-dependencies.js'
import {realtimeCapabilities} from '../src/realtime/capabilities.js'
import type {RealtimeProvider,HostContextItem} from '../src/realtime/protocol.js'
import {RealtimeService} from '../src/realtime/service.js'
import {FULL_MEMORY_TOOLS} from '../src/memory/tool-capabilities.js'
import {SlowSim} from '../src/core/sims.js'

for(const boundary of ['idle','playing','disconnect'] as const)test(`native conversation ${boundary}: capabilities, no context injection, and explicit fresh close`,{timeout:5000},async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-native-runtime-'))
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 let closes=0,connects=0,audioFrames=0
 let release!:()=>void
 const active=new Promise<void>(resolve=>{release=resolve})
 const unsupported=()=>Promise.reject(Error('unsupported operation invoked'))
 const provider:RealtimeProvider={capabilities:realtimeCapabilities['sglang-personaplex'],
  connect:({tools})=>{connects++;assert.deepEqual(tools,[]);return Promise.resolve({epoch:connects,provider_session_id:'native'})},
  sendAudio:()=>Promise.resolve(),injectHostItem:unsupported,createResponse:unsupported,cancelResponse:unsupported,
  async *events(signal){await active;if(boundary!=='idle'){yield {kind:'response_started',session_epoch:1,response_id:'r',origin:{kind:'unknown'}};yield {kind:'response_audio_delta',session_epoch:1,response_id:'r',pcm:new Uint8Array(640)}}await new Promise<void>(resolve=>{if(signal.aborted)resolve();else signal.addEventListener('abort',()=>resolve(),{once:true})});yield* []},
  close:()=>{closes++;return Promise.resolve()},
 }
 try{
  await host.open()
  const frames:Record<string,unknown>[]=[]
  const conversation=createConversation('chat','Native');conversation.prepared={trust:'untrusted_external',text:'context',evidence_refs:[]}
  const factory=conversationRuntimeFactory({host,memory:()=>undefined,settings:settingsSchema.parse({executors:[],camera_module_enabled:false,pipeline_mode:'integrated',integrated_provider:'personaplex'}),onAudioFrame:()=>{audioFrames++},createVoiceProvider:()=>provider,searchTransport:{search:unsupported}})
  const runtime=await factory(conversation,frame=>{frames.push(frame)},'voice')
  try{
   assert.deepEqual(runtime.capabilities,provider.capabilities)
   assert.ok(runtime.bridgeService instanceof RealtimeService)
   const suggestion=host.options.pool.add({origin:'surrogate',kind:'notify',content:{summary:'Ready'},salience:40,expires_at:1e15})
   runtime.bridgeService.onSuggestionSelected(suggestion,{kind:'suggestion_selected',priority:40,routing_class:'ambient',origin:null,selected_suggestion:suggestion.id})
   assert.deepEqual(runtime.bridgeService.queuedHostItems(),[],'an active native session never queues unsupported announcements')
   assert.ok(frames.some(frame=>frame.type==='conversation.capabilities'&&frame.conversation_id===conversation.id&&frame.conversation_generation===conversation.generation))
   release()
   if(boundary!=='idle'){
    for(let count=0;count<50&&audioFrames===0;count++)await new Promise(resolve=>setTimeout(resolve,10))
    assert.ok(audioFrames>0,'actual native response reaches playback')
   }
   if(boundary==='disconnect'){
    await assert.rejects(runtime.bridgeService.discardInputAudio(),/native_session_requires_restart/)
    assert.equal(connects,1,'disconnect must not silently open a replacement')
   }else await runtime.parkVoice?.()
   assert.ok(closes>0)
  }finally{await runtime.close()}
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

for(const owned of [false,true])test(`returning to workbench ${owned?'keeps owned':'stops implicit'} non-main orb audio`,{timeout:10000},async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-orb-audio-owner-')),pool=new SuggestionPool()
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool,evidence:()=>null})
 let audio=0,clears=0,request=0
 const command=(method:string,params:Record<string,unknown>)=>host.command({type:'personal.command',request_id:'audio-'+request++,method,params},{client_id:'desktop:local'}) as Promise<{ok:boolean}>
 const provider:RealtimeProvider={capabilities:realtimeCapabilities.cascaded,connect:()=>Promise.resolve({epoch:1,provider_session_id:'orb-audio'}),sendAudio:()=>Promise.resolve(),injectHostItem:()=>Promise.resolve(),createResponse:()=>Promise.resolve(),cancelResponse:()=>Promise.resolve(),close:()=>Promise.resolve(),async *events(signal){if(!signal.aborted)await new Promise<void>(resolve=>signal.addEventListener('abort',()=>resolve(),{once:true}))}}
 try{
  await host.open();await command('conversations.create',{title:'Non-main voice'})
  const source=host.conversationSnapshot().selected_id
  host.setConversationRuntime(conversationRuntimeFactory({host,memory:()=>undefined,settings:settingsSchema.parse({executors:[],camera_module_enabled:false,cascade_llm_provider:'qwen',dashscope_api_key:'test'}),createVoiceProvider:()=>provider,searchTransport:{search:()=>Promise.reject(Error('unused'))},onAudioFrame:()=>{audio++},onAudioClear:()=>{clears++}}),()=>undefined)
  assert.equal((await command('presentation.set',{mode:'orb',conversation_id:source,voice_mode:'chat'})).ok,true)
  if(owned)assert.equal((await command('conversations.voice',{id:source,enabled:true,voice_mode:'chat'})).ok,true)
  else{
   const suggestion=pool.add({origin:'surrogate',kind:'notify',content:{summary:'Ready'},salience:40,expires_at:1e15})
   host.routePersonalSuggestion(suggestion,{kind:'suggestion_selected',priority:40,routing_class:'ambient',origin:null,selected_suggestion:suggestion.id})
   for(let i=0;i<100&&!host.voiceService();i++)await new Promise(resolve=>setTimeout(resolve,10))
  }
  const service=host.voiceService() as RealtimeService;assert.ok(service)
  const speak=async(id:string)=>{await service.handleEvent({kind:'response_started',session_epoch:1,response_id:id,origin:{kind:'unknown'}});await service.handleEvent({kind:'response_audio_delta',session_epoch:1,response_id:id,pcm:new Uint8Array(640)})}
  await speak('before');assert.ok(audio>0)
  const beforeAudio=audio,beforeClears=clears
  assert.equal((await command('presentation.set',{mode:'workbench'})).ok,true)
  assert.equal(clears>beforeClears,!owned,'only implicit playback is disconnected')
  await service.handleEvent({kind:'response_audio_delta',session_epoch:1,response_id:'before',pcm:new Uint8Array(640)})
  assert.equal(audio>beforeAudio,owned,'only the explicit voice owner keeps playing in workbench')
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

for(const provider of ['minicpm-o','personaplex'] as const)test(`${provider} orb reminders do not open a hidden voice session, and the snapshot names the limit without one`,async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-native-announcement-')),pool=new SuggestionPool()
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool,evidence:()=>null})
 let starts=0
 try{
  await host.open()
  host.setConversationRuntime(conversationRuntimeFactory({host,memory:()=>undefined,settings:settingsSchema.parse({executors:[],camera_module_enabled:false,pipeline_mode:'integrated',integrated_provider:provider}),createVoiceProvider:()=>{starts++;throw Error('unexpected_native_announcement')}}),()=>{ /* no renderer */ })
  assert.equal(host.snapshot().capabilities.native_full_duplex,true);assert.equal(host.conversationSnapshot().voice_capabilities,undefined)
  await host.command({type:'personal.command',request_id:'orb',method:'presentation.set',params:{mode:'orb'}})
  const suggestion=pool.add({origin:'surrogate',kind:'notify',content:{summary:'Ready'},salience:40,expires_at:1e15})
  host.routePersonalSuggestion(suggestion,{kind:'suggestion_selected',priority:40,routing_class:'ambient',origin:null,selected_suggestion:suggestion.id})
  for(let tick=0;tick<10;tick++)await new Promise(resolve=>setImmediate(resolve))
  assert.equal(starts,0,'unsupported announcements must not even connect the native provider')
  assert.equal(host.sourceProcessingForegroundBusy(),false)
  assert.equal(host.conversationSnapshot().voice_id,null)
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

for(const mode of ['chat','plan','build'] as const)test(`${mode} voice factory injects bounded handoff context and workbench tools are unavailable`,async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-voice-context-'))
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 const injected:HostContextItem[]=[]
 let schemas:readonly unknown[]=[]
 let release!:()=>void
 const gate=new Promise<void>(resolve=>{release=resolve})
 const provider:RealtimeProvider={
  connect:options=>{schemas=options.tools;return Promise.resolve({epoch:1,provider_session_id:'context-test'})},sendAudio:()=>Promise.resolve(),
  injectHostItem:item=>{injected.push(item);return Promise.resolve()},createResponse:()=>Promise.resolve(),cancelResponse:()=>Promise.resolve(),close:()=>Promise.resolve(),
  async *events(signal){await gate;if(mode!=='chat'){yield {kind:'user_transcript_final',session_epoch:1,item_id:'voice-input',text:'execute work'};yield {kind:'response_started',session_epoch:1,response_id:'forged',origin:{kind:'user_item',item_id:'voice-input'}};yield {kind:'tool_call_ready',session_epoch:1,response_id:'forged',item_id:'forged-item',call_id:'forged-call',name:'task',arguments:{action:'declare',goal:'must not execute'}}}await new Promise<void>(resolve=>{if(signal.aborted)resolve();else signal.addEventListener('abort',()=>resolve(),{once:true})});yield* []},
 }
 try{
  await host.open()
  const conversation=createConversation(mode==='build'?'build':'chat','Context');conversation.mode=mode==='plan'?'plan':'chat'
  if(mode==='plan'){
   conversation.plan={id:'plan',version:3,title:'Current plan'}
   await host.workbench.savePlan({...conversation.plan,content:'Discuss the current plan',conversation_id:conversation.id,generation:conversation.generation,created_at:new Date().toISOString(),context_dependencies:emptyContextDependencies()})
  }
  if(mode==='build')conversation.build={project:dir,status:'paused',approval:null,reason:null,log_revision:0,source_conversation_id:'chat:main'}
  conversation.messages=Array.from({length:20},(_,index)=>({id:'m'+index,conversation_id:conversation.id,role:index%2?'assistant' as const:'user' as const,text:'message '+index+'\n'.repeat(1000),created_at:new Date().toISOString()}))
  const factory=conversationRuntimeFactory({host,memory:()=>undefined,settings:settingsSchema.parse({executors:[],camera_module_enabled:false,cascade_llm_provider:'qwen',dashscope_api_key:'test',deepseek_api_key:'test'}),createVoiceProvider:()=>provider,searchTransport:{search:()=>Promise.reject(Error('unused'))}})
  const runtime=await factory(conversation,()=>{ /* no renderer */ },'voice')
  try{
   const item=injected.find(item=>item.kind==='dialogue_context'&&(JSON.parse(item.content) as {purpose?:string}).purpose==='conversation_handoff')!
   assert.ok(item);assert.ok([...item.content].length<=4000)
   const content=JSON.parse(item.content) as {summary:string;recent_messages:{text:string}[];state:{mode:string;plan?:{title:string;version:number};build?:{project:string;status:string;pending_approval:boolean}}}
   assert.equal(content.recent_messages.length,12);assert.ok(content.summary);assert.equal(content.state.mode,mode)
   if(mode==='plan')assert.deepEqual(content.state.plan,{title:'Current plan',version:3})
   if(mode==='build')assert.deepEqual(content.state.build,{project:dir,status:'paused',pending_approval:false})
   if(mode!=='chat'){
    assert.deepEqual(schemas,[]);release()
    const service=runtime.bridgeService as RealtimeService
    for(let count=0;count<100&&!service.toolCallAcceptances().length;count++)await new Promise(resolve=>setTimeout(resolve,10))
    const refusal=service.toolCallAcceptances().find(item=>item.call_id==='forged-call')
    assert.ok(refusal);assert.equal(refusal.acceptance.accepted,false);assert.equal(refusal.acceptance.code,'workbench_voice_readonly');assert.equal(host.tasks.list().length,0)
   }
  }finally{release();await runtime.close()}
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

for(const mode of ['plan','build'] as const)test(`${mode} voice fails closed when provider cannot accept context`,async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-voice-unsupported-'))
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 let closed=false
 const provider:RealtimeProvider={capabilities:realtimeCapabilities['sglang-personaplex'],connect:()=>Promise.resolve({epoch:1,provider_session_id:'unsupported'}),sendAudio:()=>Promise.resolve(),injectHostItem:()=>Promise.reject(Error('must not inject')),createResponse:()=>Promise.resolve(),cancelResponse:()=>Promise.resolve(),close:()=>{closed=true;return Promise.resolve()},async *events(signal){await new Promise<void>(resolve=>{if(signal.aborted)resolve();else signal.addEventListener('abort',()=>resolve(),{once:true})});yield* []}}
 try{
  await host.open();const conversation=createConversation(mode==='build'?'build':'chat','Unsupported');conversation.mode=mode==='plan'?'plan':'chat'
  const factory=conversationRuntimeFactory({host,memory:()=>undefined,settings:settingsSchema.parse({executors:[],camera_module_enabled:false,pipeline_mode:'integrated',integrated_provider:'personaplex'}),createVoiceProvider:()=>provider,searchTransport:{search:()=>Promise.reject(Error('unused'))}})
  await assert.rejects(factory(conversation,()=>{ /* no renderer */ },'voice'),/voice_context_unavailable/);assert.equal(closed,true)
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

for(const [profile,pipeline_mode,narrowed] of [['local','cascaded',true],['local','integrated',false],['full','cascaded',false]] as const)test(`Delegate voice with the ${profile} profile on the ${pipeline_mode} pipeline ${narrowed?'cannot':'can'} reach computer use`,async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-local-voice-'))
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 const {LOCAL_MODEL_TOOLS}=await import('../src/personal-agent/conversation-tool-policy.js')
 let schemas:readonly unknown[]=[]
 const provider:RealtimeProvider={connect:options=>{schemas=options.tools;return Promise.resolve({epoch:1,provider_session_id:'orb-tools'})},sendAudio:()=>Promise.resolve(),injectHostItem:()=>Promise.resolve(),createResponse:()=>Promise.resolve(),cancelResponse:()=>Promise.resolve(),close:()=>Promise.resolve(),async *events(signal){if(!signal.aborted)await new Promise<void>(resolve=>signal.addEventListener('abort',()=>resolve(),{once:true}))}}
 try{
  await host.open()
  const conversation=createConversation('chat','Local voice',null,'chat:main');conversation.mode='chat'
  const names=['computer','notes'],descriptors=names.map(name=>({name,summary:name+' agent',ownedChannels:[name]}))
  const executors=names.map(name=>{const sim=new SlowSim();return {manifest:{...sim.manifest,name,model_visibility:'hidden' as const},dispatch:sim.dispatch.bind(sim)}})
  const base=settingsSchema.parse({executors:['fast_sim','slow_sim'],camera_module_enabled:false,cascade_llm_provider:'qwen',dashscope_api_key:'test'})
  // The desktop passes settings layered by the assembly, which inherit most of their values.
  const layered=Object.create({...base,executors:names,pipeline_mode,conversation_tool_profile:profile},{watch_model:{value:'vision',enumerable:true}}) as typeof base
  const factory=conversationRuntimeFactory({host,memory:()=>undefined,memoryTools:FULL_MEMORY_TOOLS,executors,agentDescriptors:descriptors,additionalAgentControllers:()=>descriptors.map(descriptor=>({descriptor,dispatch:()=>Promise.resolve({code:'accepted' as const,accepted:true,detail:{}}),cancel:()=>Promise.resolve({code:'accepted' as const,accepted:true,detail:{}})})),settings:layered,createVoiceProvider:()=>provider,searchTransport:{search:()=>Promise.reject(Error('unused'))}})
  const runtime=await factory(conversation,()=>undefined,'voice',undefined,undefined,undefined,{voice_mode:'delegate',chat:false})
  try{
   const tools=schemas.map(schema=>(schema as {function:{name:string;parameters:unknown}}).function)
   const targets=JSON.stringify(tools.find(tool=>tool.name==='dispatch')?.parameters)
   assert.ok(targets.includes('"notes"'));assert.equal(targets.includes('"computer"'),!narrowed)
   assert.equal(tools.every(tool=>LOCAL_MODEL_TOOLS.has(tool.name)),narrowed)
  }finally{await runtime.close()}
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

for(const [source,voiceMode] of [['chat','chat'],['plan','plan'],['chat','build'],['plan','delegate'],['chat','delegate']] as const)test(`orb ${voiceMode} voice from ${source} preserves its schema and invocation policy`,async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-orb-tools-'))
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 let schemas:readonly unknown[]=[]
 const provider:RealtimeProvider={connect:options=>{schemas=options.tools;return Promise.resolve({epoch:1,provider_session_id:'orb-tools'})},sendAudio:()=>Promise.resolve(),injectHostItem:()=>Promise.resolve(),createResponse:()=>Promise.resolve(),cancelResponse:()=>Promise.resolve(),close:()=>Promise.resolve(),async *events(signal){if(!signal.aborted)await new Promise<void>(resolve=>signal.addEventListener('abort',()=>resolve(),{once:true}))}}
 try{
  await host.open()
  await host.command({type:'personal.command',request_id:'orb',method:'presentation.set',params:{mode:'orb'}})
  const conversation=createConversation('chat','Orb',null,'chat:main');conversation.mode=source
  const descriptor={name:'sim',summary:'Simulation worker',ownedChannels:['slow_sim']},sim=new SlowSim()
  const factory=conversationRuntimeFactory({host,memory:()=>undefined,memoryTools:FULL_MEMORY_TOOLS,executors:[{manifest:{...sim.manifest,model_visibility:'hidden'},dispatch:sim.dispatch.bind(sim)}],agentDescriptors:[descriptor],additionalAgentControllers:()=>[{descriptor,dispatch:()=>Promise.resolve({code:'accepted',accepted:true,detail:{}}),cancel:()=>Promise.resolve({code:'accepted',accepted:true,detail:{}})}],settings:settingsSchema.parse({executors:['fast_sim','slow_sim'],camera_module_enabled:false,cascade_llm_provider:'qwen',dashscope_api_key:'test'}),createVoiceProvider:()=>provider,searchTransport:{search:()=>Promise.reject(Error('unused'))}})
  const runtime=await factory(conversation,()=>undefined,'voice',undefined,undefined,undefined,{voice_mode:voiceMode,...(voiceMode==='delegate'?{chat:false}:{})})
  try{
   const names=schemas.map(schema=>(schema as {function:{name:string}}).function.name)
   const service=runtime.bridgeService as RealtimeService,signal=new AbortController().signal
   await service.handleEvent({kind:'user_transcript_final',session_epoch:1,item_id:'orb-user',text:'Do the work'})
   await service.handleEvent({kind:'response_started',session_epoch:1,response_id:'orb-response',origin:{kind:'user_item',item_id:'orb-user'}})
   const invoke=async(name:string)=>{
    await service.handleEvent({kind:'tool_call_ready',session_epoch:1,response_id:'orb-response',item_id:name,call_id:name,name,arguments:{}})
    for(let i=0;i<100&&!service.toolCallAcceptances().some(call=>call.call_id===name);i++)await new Promise(resolve=>setTimeout(resolve,10))
    const call=service.toolCallAcceptances().find(call=>call.call_id===name)
    assert.ok(call,name);return call.acceptance
   }
   if(voiceMode==='delegate'){
    for(const name of ['dispatch','cancel','confirm','task','fast_sim__set_light','memory__recall','memory__remember','memory__lookup'])assert.ok(names.includes(name),name)
    const result=await runtime.toolBridge!.invoke('Set the office light to 50',{id:'light',name:'fast_sim__set_light',arguments:{room:'office',brightness:50}},signal) as {accepted?:boolean}
    assert.equal(result.accepted,true,'executor op reaches the original asynchronous runtime')
   }else if(voiceMode==='chat'){
    for(const name of ['dispatch','task','fast_sim__set_light']){
     assert.equal(names.includes(name),false,name)
     assert.equal((await invoke(name)).code,'chat_tool_forbidden',name)
    }
   }else{
    assert.deepEqual(names,[])
    assert.equal((await invoke('task')).code,'workbench_voice_readonly')
   }
   assert.equal(host.tasks.list().length,0)
  }finally{await runtime.close()}
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})


test('a new readonly Chat preserves the delegated host task port and does not retain its tasks',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-chat-task-port-'))
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 const unsupported=()=>Promise.reject(Error('unexpected provider operation'))
 let runtime:Awaited<ReturnType<ReturnType<typeof conversationRuntimeFactory>>>|undefined
 const provider:RealtimeProvider={capabilities:realtimeCapabilities.cascaded,connect:()=>Promise.resolve({epoch:1,provider_session_id:'fixture'}),sendAudio:unsupported,injectHostItem:()=>Promise.resolve(),createResponse:unsupported,cancelResponse:unsupported,
  async *events(signal){await new Promise<void>(resolve=>{if(signal.aborted)resolve();else signal.addEventListener('abort',()=>resolve(),{once:true})});yield* []},close:()=>Promise.resolve()}
 try{
  await host.open()
  const port={input:()=>Promise.resolve('accepted' as const),cancel:()=>{ /* no active delegate */ },dispatch:()=>Promise.resolve({accepted:true})}
  host.attachTaskRuntime('chat:main',0,port)
  const task=await host.tasks.delegate('host-task',{conversation_id:'chat:main',conversation_generation:0,goal:'Approved plan',acceptance:[],origin_ref:'conversation:1',execution_route:'codex'})
  const factory=conversationRuntimeFactory({host,memory:()=>undefined,settings:settingsSchema.parse({executors:[],camera_module_enabled:false}),gateway:{complete:unsupported,async *stream(){await Promise.resolve();throw Error('unexpected support model')}},createTextProvider:()=>provider,searchTransport:{search:unsupported}})
  runtime=await factory(createConversation('chat','Test',null,'chat:main'),()=>{ /* no renderer */ })
  assert.equal(host.taskRuntime(task.id),port,'ordinary Chat must not take over the delegated task graph')
  assert.equal(runtime.retainTasks?.(),false)
  await runtime.close()
  assert.equal(host.taskRuntime(task.id),port,'closing Chat must leave task control available')
 }finally{await runtime?.close();await host.close();await rm(dir,{recursive:true,force:true})}
})


for(const mode of ['chat','plan','build'] as const)test(`${mode} voice automatic memory capture respects the Workbench explicit-only boundary`,async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-voice-memory-'))
 let remembers=0
 const memory:PersonalMemoryResource={open:()=>Promise.resolve(),close:()=>Promise.resolve(),recall:()=>Promise.resolve({source:'personal',state:'empty',scope:'any',hits:[],degraded:false}),remember:()=>{remembers++;return Promise.resolve({sourceId:'voice',state:'stored'})}}
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null})
 const provider:RealtimeProvider={connect:()=>Promise.resolve({epoch:1,provider_session_id:'voice-memory'}),sendAudio:()=>Promise.resolve(),injectHostItem:()=>Promise.resolve(),createResponse:()=>Promise.resolve(),cancelResponse:()=>Promise.resolve(),close:()=>Promise.resolve(),async *events(signal){if(!signal.aborted)await new Promise<void>(resolve=>signal.addEventListener('abort',()=>resolve(),{once:true}))}}
 try{
  await host.open()
  const conversation=createConversation(mode==='build'?'build':'chat','Voice memory');conversation.mode=mode==='plan'?'plan':'chat'
  if(mode==='build')conversation.build={project:dir,status:'paused',approval:null,reason:null,log_revision:0,source_conversation_id:'chat:main'}
  const factory=conversationRuntimeFactory({host,memory:()=>memory,settings:settingsSchema.parse({executors:[],camera_module_enabled:false,cascade_llm_provider:'qwen',dashscope_api_key:'test',deepseek_api_key:'test'}),createVoiceProvider:()=>provider})
  const runtime=await factory(conversation,()=>{ /* no renderer */ },'voice')
  try{
   const service=runtime.bridgeService as RealtimeService
   await service.handleEvent({kind:'user_speech_started',session_epoch:1,speech_id:'voice',provider_item_id:'voice'})
   await service.handleEvent({kind:'user_speech_ended',session_epoch:1,speech_id:'voice',provider_item_id:'voice'})
   await service.handleEvent({kind:'user_transcript_final',session_epoch:1,item_id:'voice',text:'Use strict TypeScript in this repository'})
   assert.equal(remembers,mode==='chat'?1:0)
  }finally{await runtime.close()}
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})
