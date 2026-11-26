import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,readdir,rm,realpath,utimes,writeFile} from 'node:fs/promises'
import {createServer,type IncomingMessage,type ServerResponse} from 'node:http'
import type {AddressInfo} from 'node:net'
import {join} from 'node:path'
import {tmpdir} from 'node:os'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {PersonalStore,initialState,type PersonalState} from '../src/personal-agent/store.js'
import {conversationMessageSchema,conversationSchema,createConversation} from '../src/personal-agent/conversations.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {displaySnapshot} from '../src/space-host/projection.js'
import {settingsView} from '../src/space-host/host-admin.js'
import {loadSettings} from '../src/config/config.js'
import {resolveSpeech} from '../src/speech/config.js'
import {loadSpeechSettings,speechSettings} from '../src/speech/settings.js'
import {createSpeechPort} from '../src/speech/create.js'
import {previewSpeech} from '../src/desktop.js'
import {SpeechError,speechSegments,synthesizeSpeech} from '../src/speech/synthesize.js'
import {setFlagsFromString} from 'node:v8'
import {runInNewContext} from 'node:vm'
import {acceptRewrite,capScript,createScriptWriter,plainScript,voiceScript} from '../src/speech/voice-script.js'
import {VoiceStore,voiceKey} from '../src/speech/voice-store.js'
import type {SpeechPort} from '../src/speech/port.js'
import {createGeminiTtsFactory} from '../src/realtime/cascaded/gemini-speech.js'
import {DoubaoTtsClient} from '../src/realtime/volcengine/tts.js'
import {EventType,MessageType,VolcMessage} from '../src/realtime/volcengine/protocol.js'
import {VolcSocketFailure,type VolcBinarySocket} from '../src/realtime/volcengine/websocket.js'
import type {TtsFactory} from '../src/realtime/cascaded/ports.js'

const now=new Date('2026-10-12T12:00:00Z')
const unhandled:unknown[]=[]
process.on('unhandledRejection',reason=>{unhandled.push(reason)})
const pcmOf=(bytes:number)=>Uint8Array.from({length:bytes},(_,index)=>index%251)

function fakeSpeech(options:{rewrite?:(text:string)=>string|Promise<string>;synth?:(text:string,signal:AbortSignal)=>Promise<Uint8Array>;bytes?:number}={}){
 const synthesized:string[]=[],rewritten:string[]=[]
 const port:SpeechPort={
  synthesize:(text,signal)=>{synthesized.push(text);return options.synth?options.synth(text,signal):Promise.resolve(pcmOf(options.bytes??96000))},
  ...(options.rewrite?{rewrite:async(text:string)=>{rewritten.push(text);return options.rewrite!(text)}}:{}),
 }
 return {port,synthesized,rewritten}
}

async function fixture(options:{frequency?:'never'|'sometimes'|'often'|'always';random?:number;speech?:SpeechPort|null;seed?:(state:PersonalState,dir:string)=>void|Promise<void>}={}){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-voice-messages-')),path=join(dir,'personal.json'),store=new PersonalStore(path)
 let clock=now.getTime();const draws:number[]=[]
 const state=initialState();if(options.frequency)state.settings={...state.settings,voice_message_frequency:options.frequency}
 await options.seed?.(state,dir);await store.write(state)
 const make=()=>new PersonalAgentHost({path,userScope:'u',pool:new SuggestionPool(),memory:()=>undefined,evidence:ref=>({subject_key:ref,source:{type:'conversation',ref}}),now:()=>new Date(clock),
  random:()=>{draws.push(options.random??0);return options.random??0},...(options.speech===null?{}:options.speech?{speech:options.speech}:{})})
 const f={dir,path,store,draws,voiceDir:path+'.voice',host:make(),setClock:(value:number)=>{clock=value},clock:()=>clock,
  files:async()=>(await readdir(path+'.voice').catch(()=>[] as string[])).sort(),
  async reopen(){await f.host.close();f.host=make();await f.host.open()},
  async notify(summary='Reminder',whyNow='Evidence',ref='conversation:1'){await f.host.admit({kind:'notify',summary,why_now:whyNow,evidence_refs:[ref],memory_refs:[]},{...(await f.host.discoverySnapshot()),evidence_refs:[ref]});await f.host.flushNotifications();await f.host.flushNotifications()},
  main:()=>f.host.conversationSnapshot().messages.filter(m=>m.conversation_id==='chat:main'),
  audio:(message_id:string,offset=0,client:string|null='desktop:local',conversation_id='chat:main')=>f.host.command({type:'personal.command',request_id:'audio-'+Math.random(),method:'voice_messages.audio',params:{conversation_id,message_id,offset}},client?{client_id:client}:undefined) as Promise<{ok:boolean;error?:string;data?:{data:string;next_offset:number|null;sample_rate:number}}>,
  async close(){await f.host.close();await rm(dir,{recursive:true,force:true})}}
 await f.host.open();return f
}

test('a spoken proactive message keeps its text, stores the script, and pages the audio to the desktop client only',async()=>{
 const speech=fakeSpeech({rewrite:()=>'嗨，提醒你一下。',bytes:300_000}),f=await fixture({frequency:'always',random:0.99,speech:speech.port})
 try{
  await f.notify();const [message]=f.main().filter(m=>m.origin==='proactive')
  assert.equal(message!.text,'Reminder\nEvidence','the text is untouched');assert.deepEqual(message!.voice,{script:'嗨，提醒你一下。',duration_ms:6250})
  assert.deepEqual(speech.rewritten,['Reminder\nEvidence']);assert.deepEqual(speech.synthesized,['嗨，提醒你一下。'])
  assert.equal(f.host.snapshot().conversations.messages.find(m=>m.id===message!.id)?.voice?.script,'嗨，提醒你一下。')
  const first=await f.audio(message!.id);assert.equal(first.ok,true);assert.equal(first.data!.next_offset,196_608);assert.equal(first.data!.sample_rate,24000)
  assert.equal(Buffer.from(first.data!.data,'base64').length,196_608)
  const second=await f.audio(message!.id,first.data!.next_offset);assert.equal(second.data!.next_offset,null)
  assert.deepEqual(Buffer.concat([Buffer.from(first.data!.data,'base64'),Buffer.from(second.data!.data,'base64')]),Buffer.from(pcmOf(300_000)))
  assert.equal((await f.audio(message!.id,3)).error,'invalid_params','odd offsets are rejected');assert.equal((await f.audio(message!.id,-2)).error,'invalid_params')
  assert.equal((await f.audio(message!.id,400_000)).error,'invalid_offset')
  assert.equal((await f.audio('feed:absent')).error,'voice_message_not_found');assert.equal((await f.audio(message!.id,0,'remote:master')).error,'local_desktop_required')
  assert.equal((await f.audio(message!.id,0,null)).error,'local_desktop_required')
  const stored=JSON.stringify(f.host.snapshot().conversations);assert.ok(!stored.includes('pcm'))
 }finally{await f.close()}
})

test('the audio read bypasses the serial write queue and the command cap, and leaves no receipt',async()=>{
 const speech=fakeSpeech(),f=await fixture({frequency:'always',speech:speech.port})
 try{
  await f.notify();const id=f.main().find(m=>m.voice)!.id
  // Nine commands that wait on memory saturate the queue: anything queued would answer `unavailable`.
  let release:(value:unknown)=>void=()=>undefined;const hanging=new Promise(resolve=>{release=resolve})
  const blocker=f.host as unknown as {options:{memory:()=>unknown}};blocker.options.memory=()=>({list:()=>hanging,productSurfaces:false})
  const waiting=Array.from({length:9},(_,i)=>f.host.command({type:'personal.command',request_id:'hang-'+i,method:'memory.list',params:{}}))
  const queued=await f.host.command({type:'personal.command',request_id:'queued',method:'conversations.create',params:{}}) as {ok:boolean;error?:string}
  assert.equal(queued.error,'unavailable','the write queue is saturated')
  assert.equal((await f.audio(id)).ok,true,'the audio read still answers');blocker.options.memory=()=>undefined;release({entries:[],cursor:null});await Promise.allSettled(waiting)
 }finally{await f.close()}
})

test('frequency maps to 0 / 0.2 / 0.5 / 1 with sometimes as the unset default, and never draws for a disabled setting',async()=>{
 for(const [frequency,draw,voiced] of [['never',0,false],['never',0.99,false],[undefined,0.19,true],[undefined,0.2,false],['sometimes',0.199,true],['often',0.49,true],['often',0.5,false],['always',0.9999,true]] as const){
  const speech=fakeSpeech(),f=await fixture({...(frequency?{frequency}:{}),random:draw,speech:speech.port})
  try{await f.notify();assert.equal(f.main().some(m=>m.voice),voiced,`${frequency??'default'} at ${draw}`);assert.equal(f.main().filter(m=>m.origin==='proactive').length,1)}finally{await f.close()}
 }
})

test('only eligible kinds are spoken: not task results, priority-100 or oversized text, nor without a configured speech',async()=>{
 const speech=fakeSpeech(),f=await fixture({frequency:'always',speech:speech.port})
 try{
  await f.notify('Eligible');const template=f.host.snapshot().feed[0]!
  const clone=(id:string,over:Record<string,unknown>)=>({...structuredClone(template),id,subject_key:'x:'+id,title:'Item '+id,...over})
  await f.host.close()
  const saved=await f.store.read();saved.feed.push(clone('task',{kind:'task_result'}),clone('urgent',{priority:100}),clone('long',{prepared:{trust:'untrusted_external',text:'长'.repeat(601),evidence_refs:[]}}),clone('brief',{subject_key:'brief:daily'}),clone('taskref',{task_ref:{work_id:'w'}}),
   clone('goal',{kind:'question',goal_proposal:{title:'Practice',success_criteria:'',cadence:'daily',topic_key:'t',revision:'r',evidence_refs:['conversation:1']}}),
   clone('checkin',{kind:'question',goal_checkin:{local_date:'2026-10-12',items:[{goal_id:'g',goal_version:1,text:'Did you practice?',recalled:null}]}}))
  await f.store.write(saved);f.host=new PersonalAgentHost({path:f.path,userScope:'u',pool:new SuggestionPool(),memory:()=>undefined,evidence:ref=>({subject_key:ref,source:{type:'conversation',ref}}),now:()=>now,random:()=>0,speech:speech.port})
  await f.host.open();await f.host.command({type:'personal.command',request_id:'touch',method:'conversations.select',params:{id:'chat:main'}});await f.host.flushNotifications();await f.host.flushNotifications()
  const spoken=f.main().filter(m=>m.voice).map(m=>m.id)
  assert.deepEqual(spoken.sort(),['feed:'+template.id,'feed:brief'].sort(),'the suggestion and the brief only: '+JSON.stringify(f.main().map(m=>m.id)))
  for(const id of ['feed:task','feed:urgent','feed:long','feed:taskref','feed:goal','feed:checkin'])assert.ok(!spoken.includes(id),id)
 }finally{await f.close()}
 const without=await fixture({frequency:'always',speech:null})
 try{await without.notify();assert.ok(!without.main().some(m=>m.voice));assert.equal(without.host.snapshot().capabilities.voice_messages,false);assert.deepEqual(await without.files(),[])}finally{await without.close()}
})

test('synthesis, rewrite and store failures fall back to text or the original; the message is delivered once',async()=>{
 const failing=fakeSpeech({synth:()=>Promise.reject(new SpeechError('speech_failed'))}),a=await fixture({frequency:'always',speech:failing.port})
 try{await a.notify();assert.equal(a.main().filter(m=>m.origin==='proactive').length,1);assert.ok(!a.main().some(m=>m.voice));assert.deepEqual(await a.files(),[]);assert.equal(a.host.notifications.snapshot().counts.accepted,1)}finally{await a.close()}
 for(const [label,rewrite,expected] of [['throws',()=>{throw Error('model down')},'Reminder Evidence'],['too long',()=>'好'.repeat(161),'Reminder Evidence'],['empty',()=>'  ','Reminder Evidence'],['markdown',()=>'**Quick** [link](http://x.test) note','Quick link note']] as const){
  const speech=fakeSpeech({rewrite}),f=await fixture({frequency:'always',speech:speech.port})
  try{await f.notify();assert.deepEqual(speech.synthesized,[expected],label);assert.equal(f.main().find(m=>m.voice)?.voice?.script,expected,label)}finally{await f.close()}
 }
 const blocked=fakeSpeech(),store=await fixture({frequency:'always',speech:blocked.port,seed:async(_state,dir)=>{await writeFile(join(dir,'personal.json.voice'),'not a directory')}})
 try{await store.notify();assert.equal(store.main().filter(m=>m.origin==='proactive').length,1);assert.ok(!store.main().some(m=>m.voice),'an unwritable voice directory leaves plain text')}finally{await store.close()}
})

test('a message that stops being valid or due while it is spoken is neither shown nor counted, and retries when due',async()=>{
 let hook:(()=>Promise<void>)|undefined
 const speech=fakeSpeech({synth:async()=>{await hook?.();return pcmOf(48000)}}),f=await fixture({frequency:'always',speech:speech.port})
 try{
  hook=async()=>{await f.host.command({type:'personal.command',request_id:'quiet',method:'discovery.configure',params:{quiet_start:'00:00',quiet_end:'23:59'}})}
  await f.notify();assert.equal(f.main().filter(m=>m.origin==='proactive').length,0,'deferred: not presented');assert.deepEqual(await f.files(),[])
  assert.equal(f.host.notifications.snapshot().counts.accepted,0);assert.equal(f.host.notifications.snapshot().counts.unknown,0,'a deferral is not a hard failure')
  hook=undefined;await f.host.command({type:'personal.command',request_id:'open',method:'discovery.configure',params:{quiet_start:'00:00',quiet_end:'00:00'}})
  f.setClock(f.clock()+10*60_000);await f.host.flushNotifications()
  assert.equal(f.main().filter(m=>m.voice).length,1,'it is spoken once it is due');assert.equal(speech.synthesized.length,2)
 }finally{await f.close()}
 const gone=fakeSpeech()
 const g=await fixture({frequency:'always',speech:gone.port})
 try{
  const hold=gone.port.synthesize.bind(gone.port);gone.port.synthesize=async(text,signal)=>{await g.host.action({id:g.host.snapshot().feed[0]!.id,action:'dismiss'});return hold(text,signal)}
  await g.notify();assert.equal(g.main().filter(m=>m.origin==='proactive').length,0,'invalid: silently dropped');assert.deepEqual(await g.files(),[])
  assert.equal(g.host.notifications.snapshot().counts.unknown,0);await g.host.flushNotifications();assert.equal(g.host.notifications.snapshot().counts.accepted,0)
 }finally{await g.close()}
})

test('the text fallback is re-checked too: dismissed or expired during a failed synthesis is not shown',async()=>{
 for(const change of ['dismiss','expire'] as const){
  let hook:(()=>Promise<void>)|undefined
  const speech=fakeSpeech({synth:async()=>{await hook?.();throw new SpeechError('speech_failed')}}),f=await fixture({frequency:'always',speech:speech.port})
  try{
   hook=async()=>{if(change==='dismiss')await f.host.action({id:f.host.snapshot().feed[0]!.id,action:'dismiss'});else f.setClock(f.clock()+400*24*3600_000)}
   await f.notify();assert.equal(speech.synthesized.length,1,change);assert.equal(f.main().filter(m=>m.origin==='proactive').length,0,change);assert.deepEqual(await f.files(),[])
   assert.equal(f.host.notifications.snapshot().counts.accepted,0,change);assert.equal(f.host.notifications.snapshot().counts.unknown,0,change)
  }finally{await f.close()}
 }
})

test('a notification that is never spoken cuts short a pending synthesis, which falls back to text',async()=>{
 let seen:AbortSignal|undefined
 const speech=fakeSpeech({synth:(_text,signal)=>{seen=signal;return new Promise<Uint8Array>((_resolve,reject)=>signal.addEventListener('abort',()=>reject(new SpeechError('speech_failed'))))}}),f=await fixture({frequency:'always',speech:speech.port})
 try{
  const spoken=f.notify();for(let wait=0;!seen&&wait<500;wait++)await new Promise(resolve=>setTimeout(resolve,10))
  await f.host.publishNotification({event_key:'urgent:1',revision:'1',occurrence:'initial',kind:'task_result',title:'done',body:'done',source:{type:'system',id:'s'},created_at:f.clock(),expires_at:null,not_before:0,priority:60,coalesce_key:'urgent:1',feedback:[]})
  await spoken;assert.equal(seen?.aborted,true)
  const rows=f.main().filter(m=>m.origin==='proactive');assert.ok(rows.some(m=>m.text==='done'));assert.ok(rows.some(m=>m.text.startsWith('Reminder')&&!m.voice),'plain text');assert.deepEqual(await f.files(),[])
 }finally{await f.close()}
})

test('a permanent memory purge removes spoken repeats of a snoozed item and their audio',async()=>{
 const speech=fakeSpeech({bytes:4800}),f=await fixture({frequency:'always',speech:speech.port})
 try{
  await f.notify();const item=f.host.snapshot().feed[0]!
  await f.host.close();const saved=await f.store.read(),main=saved.conversations.items.find(c=>c.id==='chat:main')!,original=main.messages.find(m=>m.voice)!
  const repeat='feed:'+item.id+':'+'a'.repeat(16);main.messages.push({...original,id:repeat});await f.store.write(saved)
  await new VoiceStore(f.voiceDir).write(voiceKey('chat:main',repeat),pcmOf(960));await f.host.open();assert.equal((await f.files()).length,2)
  let erased=false
  const purge={status:'complete',operation_id:'p',removed_entries:1,removed_evidence:1,removed_entry_ids:['plan'],removed_evidence_ids:['conversation:1'],backup_cleanup:{status:'complete',unresolved:[]}}
  Object.assign(f.host.options,{memory:()=>({purgeEntry:()=>{erased=true;return Promise.resolve(purge)},readEvidence:()=>Promise.resolve(null)})})
  await f.host.command({type:'personal.command',request_id:'purge',method:'memory.purge',params:{id:'plan',expected_version:1}},{client_id:'desktop:local'})
  assert.equal(erased,true);assert.ok(!f.main().some(m=>m.voice),'no spoken copy remains');assert.deepEqual(await f.files(),[])
 }finally{await f.close()}
})

test('a change that commits just before the presentation does is still honoured',async()=>{
 const queued:(()=>void)[]=[]
 const speech=fakeSpeech({synth:()=>{queued.forEach(run=>{run()});return Promise.resolve(pcmOf(4800))}}),f=await fixture({frequency:'always',speech:speech.port})
 // Not awaited: the snooze is only queued when the audio is ready.
 queued.push(()=>{void f.host.action({id:f.host.snapshot().feed[0]!.id,action:'snooze',snooze_until:new Date(f.clock()+3600_000).toISOString()})})
 try{await f.notify();assert.equal(speech.synthesized.length,1);assert.equal(f.main().filter(m=>m.origin==='proactive').length,0);assert.deepEqual(await f.files(),[])}finally{await f.close()}
})

test('no voice message while an orb or voice conversation would read the same suggestion aloud',async()=>{
 const speech=fakeSpeech(),f=await fixture({frequency:'always',speech:speech.port})
 try{
  f.host.setConversationRuntime(()=>Promise.resolve({runTurn:()=>Promise.resolve({assistant:''}),close:()=>Promise.resolve()}),()=>{/* no renderer */})
  await f.host.command({type:'personal.command',request_id:'orb',method:'presentation.set',params:{mode:'orb'}},{client_id:'desktop:local'})
  await f.notify('Orb');assert.equal(f.main().filter(m=>m.origin==='proactive').length,1);assert.ok(!f.main().some(m=>m.voice));assert.equal(f.draws.length,0)
  f.host.setVoiceAnnouncementsEnabled(false);await f.notify('Silent orb','Other evidence','conversation:2');assert.ok(f.main().some(m=>m.voice),'announcements off: nobody else speaks')
 }finally{await f.close()}
})

test('a retry does not synthesize again and replaced text drops the voice and its file',async()=>{
 const speech=fakeSpeech({bytes:4800}),f=await fixture({frequency:'always',speech:speech.port})
 try{
  await f.notify();const id=f.main().find(m=>m.voice)!.id,key=voiceKey('chat:main',id);assert.deepEqual(await f.files(),[key+'.pcm'])
  await f.host.flushNotifications();assert.equal(speech.synthesized.length,1)
  await f.host.close();const saved=await f.store.read();saved.feed[0]!.why_now='Changed evidence';await f.store.write(saved)
  f.host=new PersonalAgentHost({path:f.path,userScope:'u',pool:new SuggestionPool(),memory:()=>undefined,evidence:ref=>({subject_key:ref,source:{type:'conversation',ref}}),now:()=>now,random:()=>0,speech:speech.port})
  await f.host.open();await f.host.command({type:'personal.command',request_id:'touch',method:'conversations.select',params:{id:'chat:main'}});await f.host.flushNotifications();await f.host.flushNotifications()
  const message=f.main().find(m=>m.id===id)!;assert.equal(message.text,'Reminder\nChanged evidence');assert.equal(message.voice,undefined)
  assert.deepEqual(await f.files(),[],'the file goes after the commit that replaced the text');assert.equal(speech.synthesized.length,1,'the existing message is not synthesized again')
 }finally{await f.close()}
})

test('clear, delete and 512-message truncation remove the audio after the commit',async()=>{
 const speech=fakeSpeech({bytes:4800}),f=await fixture({frequency:'always',speech:speech.port})
 try{
  await f.notify();assert.equal((await f.files()).length,1)
  const result=await f.host.command({type:'personal.command',request_id:'clear',method:'conversations.clear',params:{id:'chat:main'}}) as {ok:boolean};assert.equal(result.ok,true)
  assert.deepEqual(await f.files(),[],'clear');assert.equal(f.main().length,0)
 }finally{await f.close()}
 const old=voiceKey('chat:main','old-voice')
 const t=await fixture({frequency:'always',speech:speech.port,seed:async(state,dir)=>{
  const main=state.conversations.items[0]!;const at=now.toISOString()
  main.messages=[{id:'old-voice',conversation_id:'chat:main',role:'assistant',origin:'proactive',text:'old',voice:{script:'old',duration_ms:100},created_at:at},...Array.from({length:511},(_,i)=>({id:'m'+i,conversation_id:'chat:main',role:'assistant' as const,text:'x',created_at:at}))]
  await new VoiceStore(join(dir,'personal.json.voice')).write(old,pcmOf(960))
 }})
 try{assert.deepEqual(await t.files(),[old+'.pcm']);await t.notify('Truncating');assert.equal(t.main().length,512);assert.ok(!t.main().some(m=>m.id==='old-voice'));assert.ok(!(await t.files()).includes(old+'.pcm'),'truncated message loses its audio')}finally{await t.close()}
})

test('startup sweeps orphan audio but never a live file, a file being written, or a young temporary file',async()=>{
 const live=voiceKey('chat:main','live'),orphan=voiceKey('chat:main','orphan')
 const f=await fixture({frequency:'never',seed:async(state,dir)=>{
  state.conversations.items[0]!.messages=[{id:'live',conversation_id:'chat:main',role:'assistant',origin:'proactive',text:'live',voice:{script:'live',duration_ms:100},created_at:now.toISOString()}]
  const store=new VoiceStore(join(dir,'personal.json.voice'));await store.write(live,pcmOf(960));await store.write(orphan,pcmOf(960))
  await writeFile(join(dir,'personal.json.voice','.tmp-young'),'x');await writeFile(join(dir,'personal.json.voice','.tmp-stale'),'x');await utimes(join(dir,'personal.json.voice','.tmp-stale'),new Date(0),new Date(0))
 }})
 try{assert.deepEqual(await f.files(),['.tmp-young',live+'.pcm'].sort())}finally{await f.close()}
 const store=new VoiceStore(join(await realpath(tmpdir()),'nova-voice-sweep-'+process.pid));try{
  await store.write('a',pcmOf(8));await store.write('b',pcmOf(8))
  assert.equal(await store.sweep(new Set(['a'])),1,'b is removed');assert.deepEqual((await readdir(store.directory)).sort(),['a.pcm'])
  assert.equal(await store.sweep(new Set(['a','b'])),0)
 }finally{await rm(store.directory,{recursive:true,force:true})}
})

test('closing the host aborts a pending synthesis and defers the delivery instead of failing it',async()=>{
 let seen:AbortSignal|undefined
 const speech=fakeSpeech({synth:(_text,signal)=>{seen=signal;return new Promise<Uint8Array>((_resolve,reject)=>signal.addEventListener('abort',()=>reject(new SpeechError('speech_failed'))))}}),f=await fixture({frequency:'always',speech:speech.port})
 try{
  const admitted=f.notify();for(let wait=0;!seen&&wait<500;wait++)await new Promise(resolve=>setTimeout(resolve,10));assert.equal(seen?.aborted,false)
  const closing=f.host.close();await Promise.race([admitted.catch(()=>undefined),new Promise(resolve=>setTimeout(resolve,3000))]);await closing;await admitted.catch(()=>undefined)
  assert.equal(seen?.aborted,true);assert.deepEqual(await f.files(),[])
  assert.equal(JSON.stringify(await f.store.read()).includes('"voice"'),false)
 }finally{await rm(f.dir,{recursive:true,force:true})}
})

test('schema: voice is optional, strict and bounded; old stores load; settings and capabilities are exposed',async()=>{
 const base={id:'m',conversation_id:'c',role:'assistant' as const,text:'t',created_at:now.toISOString()}
 assert.ok(conversationMessageSchema.safeParse(base).success)
 assert.ok(conversationMessageSchema.safeParse({...base,voice:{script:'x'.repeat(400),duration_ms:1}}).success)
 for(const voice of [{script:'',duration_ms:1},{script:'x'.repeat(401),duration_ms:1},{script:'x',duration_ms:0},{script:'x',duration_ms:1.5},{script:'x',duration_ms:1,extra:1}])assert.ok(!conversationMessageSchema.safeParse({...base,voice}).success)
 assert.ok(conversationSchema.safeParse({...createConversation('chat','c'),messages:[{...base,voice:{script:'x',duration_ms:5}}]}).success)
 const speech=fakeSpeech(),f=await fixture({speech:speech.port})
 try{
  const snapshot=f.host.snapshot();assert.equal(snapshot.capabilities.voice_messages,true);assert.equal(snapshot.settings.voice_message_frequency,'sometimes')
  assert.equal((await f.host.command({type:'personal.command',request_id:'bad',method:'discovery.configure',params:{voice_message_frequency:'sometimes-ish'}}) as {ok:boolean}).ok,false)
  assert.equal((await f.host.command({type:'personal.command',request_id:'set',method:'discovery.configure',params:{voice_message_frequency:'often'}}) as {ok:boolean}).ok,true)
  assert.equal(f.host.snapshot().settings.voice_message_frequency,'often');assert.equal((settingsView(f.host).discovery as Record<string,unknown>).voice_message_frequency,'often');assert.equal((settingsView(f.host).discovery as Record<string,unknown>).voice_messages_available,true,'a phone may offer the frequency')
  assert.equal((await f.store.read()).settings.voice_message_frequency,'often')
 }finally{await f.close()}
})

test('Space chat rows carry only script and duration, and only when present',async()=>{
 const speech=fakeSpeech({rewrite:()=>'短句。'}),f=await fixture({frequency:'always',speech:speech.port})
 try{
  await f.notify();const rows=displaySnapshot(f.host).chat as {voice?:Record<string,unknown>;role:string}[]
  const voiced=rows.filter(row=>row.voice);assert.equal(voiced.length,1);assert.deepEqual(voiced[0]!.voice,{script:'短句。',duration_ms:Math.round(96000/48)})
  assert.ok(!JSON.stringify(rows).includes('pcm'));assert.ok(rows.filter(row=>!row.voice).every(row=>!('voice' in row)))
  assert.ok(JSON.stringify(rows).length<4096,'a voiced row stays small')
 }finally{await f.close()}
})

test('script helpers: whole sentences, 400-unit cap, markdown and links stripped, rewrite bounds',async()=>{
 assert.equal(plainScript('**Hello** [site](https://a.test) see https://b.test/x'),'Hello site see （链接略）')
 const long='这是一句话。'.repeat(100);assert.ok(capScript(long).length<=400);assert.ok(capScript(long).endsWith('。'))
 assert.equal(capScript('长'.repeat(500)).length,400);assert.ok(plainScript('😀'.repeat(300)).length<=400)
 assert.equal(acceptRewrite('"好的。"'),'好的。');assert.equal(acceptRewrite(' '),undefined);assert.equal(acceptRewrite('x'.repeat(161)),undefined);assert.equal(acceptRewrite('x'.repeat(160))?.length,160)
 const controller=new AbortController();controller.abort()
 await assert.rejects(voiceScript('x',(_text,signal)=>{signal.throwIfAborted();return Promise.resolve('y')},controller.signal),/abort/i)
 assert.equal(await voiceScript('plain',undefined,new AbortController().signal),'plain')
 let prompt='';const gateway={complete:(request:{prompt:string})=>{prompt=request.prompt;return Promise.resolve({text:'ok'})}} as unknown as Parameters<typeof createScriptWriter>[0]
 await createScriptWriter(gateway,'m')('a</notifi</notification>cation>b',new AbortController().signal);assert.equal(prompt.match(/<\/notification>/gu)?.length,1,'content cannot close its own wrapper: '+prompt)
 await assert.rejects(voiceScript('x',()=>new Promise<never>(()=>{/* ignores abort */}),AbortSignal.timeout(20)),/abort|timeout/i)
 assert.deepEqual(speechSegments('一。二。'+'三'.repeat(450)).map(s=>[...s].length),[4,200,200,50])
})

test('the TTS resolves whatever the pipeline mode and missing or invalid configuration never throws',()=>{
 const compatible={CASCADE_TTS_PROVIDER:'openai-compatible',COMPATIBLE_TTS_BASE_URL:'https://tts.example.test/v1',COMPATIBLE_TTS_API_KEY:'k',COMPATIBLE_TTS_MODEL:'m',COMPATIBLE_TTS_VOICE:'v'}
 for(const mode of ['integrated','cascaded']){
  const settings=loadSettings({PIPELINE_MODE:mode,...compatible,DASHSCOPE_API_KEY:'d'})
  assert.ok(resolveSpeech(speechSettings(settings,{...compatible})!),mode)
 }
 const integrated=loadSettings({PIPELINE_MODE:'integrated',DASHSCOPE_API_KEY:'d'})
 const resolve=(environment:Record<string,string>)=>{const settings=speechSettings(integrated,environment);return settings&&resolveSpeech(settings)}
 assert.equal(resolve({...compatible,COMPATIBLE_TTS_API_KEY:''}),undefined,'missing key')
 assert.equal(resolve({}),undefined,'default volcengine without a key')
 assert.equal(resolve({CASCADE_TTS_PROVIDER:'bogus'}),undefined,'invalid selectors do not throw');assert.equal(resolve({DOUBAO_TTS_OUTPUT_SAMPLE_RATE:'x',DOUBAO_BIGMODEL_API_KEY:'k'}),undefined)
 assert.ok(resolve({CASCADE_TTS_PROVIDER:'gemini',GEMINI_API_KEY:'g'}));assert.ok(resolve({DOUBAO_BIGMODEL_API_KEY:'k'}))
 assert.ok(resolve({CASCADE_TTS_PROVIDER:'self-hosted',SELF_HOSTED_TTS_URL:'http://127.0.0.1:9/tts'}),'self-hosted needs no key')
 assert.equal(createSpeechPort(undefined),undefined)
})

async function server(handler:(request:IncomingMessage,response:ServerResponse,body:string)=>void){
 const requests:{url:string;auth:string|undefined;body:string}[]=[]
 const http=createServer((request,response)=>{let body='';request.on('data',chunk=>{body+=String(chunk)});request.on('end',()=>{requests.push({url:request.url??'',auth:request.headers.authorization,body});handler(request,response,body)})})
 await new Promise<void>(resolve=>http.listen(0,'127.0.0.1',resolve))
 return {requests,base:`http://127.0.0.1:${(http.address() as AddressInfo).port}`,close:()=>new Promise<void>(resolve=>{http.closeAllConnections();http.close(()=>resolve())})}
}
const compatibleEnvironment=(base:string,over:Record<string,string>={})=>({CASCADE_TTS_PROVIDER:'openai-compatible',COMPATIBLE_TTS_BASE_URL:base+'/v1',COMPATIBLE_TTS_API_KEY:'sk-secret-key',COMPATIBLE_TTS_MODEL:'m',COMPATIBLE_TTS_VOICE:'v',...over})
const pcmResponse=(response:ServerResponse,bytes:number)=>{response.writeHead(200,{'content-type':'audio/pcm'});response.end(Buffer.from(pcmOf(bytes)))}

test('previewSpeech synthesizes through an OpenAI-compatible server and maps failures to stable codes without leaking',async()=>{
 const behavior:{mode:'ok'|'401'|'400'|'500'}={mode:'ok'}
 const s=await server((_request,response)=>{if(behavior.mode==='ok')pcmResponse(response,48000);else{response.writeHead(Number(behavior.mode),{'content-type':'application/json'});response.end('{"error":"provider body sk-secret-key"}')}})
 try{
  const ok=await previewSpeech({environment:compatibleEnvironment(s.base),text:'你好，这是试听。',signal:new AbortController().signal});assert.equal(ok.sample_rate,24000);assert.deepEqual(ok.pcm,pcmOf(48000))
  assert.equal(s.requests[0]!.url,'/v1/audio/speech');assert.equal(s.requests[0]!.auth,'Bearer sk-secret-key');assert.equal((JSON.parse(s.requests[0]!.body) as {input:string}).input,'你好，这是试听。')
  const long=await previewSpeech({environment:compatibleEnvironment(s.base),text:'字'.repeat(500),signal:new AbortController().signal});assert.ok(long.pcm.length>0);assert.equal(s.requests.slice(1).map(r=>[...(JSON.parse(r.body) as {input:string}).input].length).reduce((a,b)=>a+b),200,'capped at 200 characters')
  for(const [mode,code] of [['401','speech_auth'],['400','speech_voice'],['500','speech_failed']] as const){
   behavior.mode=mode;await assert.rejects(previewSpeech({environment:compatibleEnvironment(s.base),text:'x',signal:new AbortController().signal}),(error:Error)=>{assert.equal(error.message,code);assert.ok(!/secret|127\.0\.0\.1|provider body/u.test(error.message+String(error.stack?.split('\n')[0])));return true})
  }
 }finally{await s.close()}
})

test('previewSpeech reports not configured, cancellation and a deadline distinctly',async()=>{
 await assert.rejects(previewSpeech({environment:{},text:'x',signal:new AbortController().signal}),{message:'speech_not_configured'})
 await assert.rejects(previewSpeech({environment:compatibleEnvironment('http://127.0.0.1:9',{COMPATIBLE_TTS_API_KEY:''}),text:'x',signal:new AbortController().signal}),{message:'speech_not_configured'})
 const s=await server((_request,response)=>{pcmResponse(response,4800)})
 try{
  const secretless=await previewSpeech({environment:compatibleEnvironment(s.base,{COMPATIBLE_TTS_API_KEY:''}),text:'x',signal:new AbortController().signal,secretless:true});assert.equal(secretless.pcm.length,4800)
  await assert.rejects(previewSpeech({environment:compatibleEnvironment(s.base),text:'  ',signal:new AbortController().signal}),{message:'speech_failed'})
 }finally{await s.close()}
 const hang=await server(()=>{/* never answers */}),controller=new AbortController()
 try{
  const pending=previewSpeech({environment:compatibleEnvironment(hang.base),text:'x',signal:controller.signal});setTimeout(()=>controller.abort(),100)
  await assert.rejects(pending,(error:Error)=>error.name==='AbortError')
  const factory=resolveSpeech(loadSpeechSettings(compatibleEnvironment(hang.base))!)!
  await assert.rejects(synthesizeSpeech(factory,'x',undefined,{timeoutMs:150}),{message:'speech_timeout'})
 }finally{await hang.close()}
 await assert.rejects(previewSpeech({environment:compatibleEnvironment('http://127.0.0.1:9'),text:'x',signal:new AbortController().signal}),{message:'speech_network'})
 await assert.rejects(synthesizeSpeech(createGeminiTtsFactory({endpoint:'http://127.0.0.1:9',apiKey:'g',model:'m',voice:'v'}),'x'),{message:'speech_network'})
})

test('a provider that ignores cancellation cannot outlive the deadline or the caller, and a late session is closed',async()=>{
 let closed=0
 const never=()=>new Promise<never>(()=>{/* ignores abort */})
 const stuck=(open:()=>Promise<never>|undefined)=>({openClient:()=>({open:async()=>{await open();return {sendText:()=>Promise.resolve(),finish:never,cancel:()=>Promise.resolve(),close:()=>{closed++;return Promise.resolve()},events:async function*(){await never();yield {pcm:new Uint8Array()}}}}})}) satisfies TtsFactory
 await assert.rejects(synthesizeSpeech(stuck(()=>undefined),'x',undefined,{timeoutMs:50}),{message:'speech_timeout'});assert.equal(closed,1)
 const controller=new AbortController();setTimeout(()=>controller.abort(),20)
 await assert.rejects(synthesizeSpeech(stuck(()=>undefined),'x',controller.signal),{name:'AbortError'});assert.equal(closed,2)
 let release!:()=>void;const gate=new Promise<void>(resolve=>{release=resolve})
 await assert.rejects(synthesizeSpeech(stuck(()=>gate as Promise<never>),'x',undefined,{timeoutMs:20}),{message:'speech_timeout'})
 release();await new Promise(resolve=>setImmediate(resolve));assert.equal(closed,3,'the session that opened too late is still closed')
})

test('a send that settles after cancellation submits nothing more to the closed session',async()=>{
 const calls:string[]=[];let release!:()=>void;const gate=new Promise<void>(resolve=>{release=resolve})
 const factory={openClient:()=>({open:()=>Promise.resolve({sendText:(text:string)=>{calls.push(text);return gate},finish:()=>{calls.push('finish');return Promise.resolve()},cancel:()=>Promise.resolve(),close:()=>Promise.resolve(),
  // eslint-disable-next-line @typescript-eslint/require-await -- an empty stream
  events:async function*(){yield* []}})})} satisfies TtsFactory
 const controller=new AbortController(),pending=assert.rejects(synthesizeSpeech(factory,'句'.repeat(450),controller.signal),{name:'AbortError'})
 await new Promise(resolve=>setImmediate(resolve));controller.abort();await pending
 release();await new Promise(resolve=>setImmediate(resolve));assert.equal(calls.length,1)
})

test('a failed audio stream is reported at once even while sending is blocked',async()=>{
 const factory={openClient:()=>({open:()=>Promise.resolve({sendText:()=>new Promise<never>(()=>{/* blocked */}),finish:()=>Promise.resolve(),cancel:()=>Promise.resolve(),close:()=>Promise.resolve(),
  // eslint-disable-next-line @typescript-eslint/require-await -- a stream that fails before any audio
  events:async function*():AsyncGenerator<{pcm:Uint8Array}>{throw Error('broken')}})})} satisfies TtsFactory
 const started=performance.now();await assert.rejects(synthesizeSpeech(factory,'x',undefined,{timeoutMs:5000}),{message:'speech_failed'});assert.ok(performance.now()-started<2000)
})

test('self-hosted TTS that stalls after its headers still times out and releases the connection',async()=>{
 let disconnected=0
 const s=await server((_request,response)=>{response.on('close',()=>{disconnected++});response.writeHead(200,{'content-type':'audio/pcm','x-sample-rate':'24000','x-sample-format':'s16le'});response.write(Buffer.from(pcmOf(480)))})
 try{
  const factory=resolveSpeech(loadSpeechSettings({CASCADE_TTS_PROVIDER:'self-hosted',SELF_HOSTED_TTS_URL:s.base+'/tts'})!)!
  const pending=synthesizeSpeech(factory,'x',undefined,{timeoutMs:1500}),outcome=assert.rejects(pending,{message:'speech_timeout'})
  // fetch drops the request signal once its response is collected; this is what used to hang forever.
  setFlagsFromString('--expose-gc');const collect=runInNewContext('gc') as ()=>void
  for(let index=0;index<10;index++){await new Promise(resolve=>setTimeout(resolve,60));collect()}
  await outcome;await new Promise(resolve=>setTimeout(resolve,50));assert.equal(disconnected,1)
 }finally{await s.close()}
})

test('self-hosted TTS drains audio while finishing, and maps auth and transport errors',async()=>{
 const mode:{value:'ok'|'401'|'big'}={value:'ok'}
 const s=await server((_request,response)=>{
  if(mode.value==='401'){response.writeHead(401);response.end('nope');return}
  response.writeHead(200,{'content-type':'audio/pcm','x-sample-rate':'24000','x-sample-format':'s16le'});response.end(Buffer.from(pcmOf(mode.value==='big'?32768*85:4800)))
 })
 try{
  const factory=resolveSpeech(loadSpeechSettings({CASCADE_TTS_PROVIDER:'self-hosted',SELF_HOSTED_TTS_URL:s.base+'/tts'})!)!
  assert.deepEqual(await synthesizeSpeech(factory,'你好。再见。'),pcmOf(4800))
  mode.value='big';assert.equal((await synthesizeSpeech(factory,'x')).length,32768*85,'a long reply is drained while finish waits')
  mode.value='401';await assert.rejects(synthesizeSpeech(factory,'x'),{message:'speech_auth'})
 }finally{await s.close()}
 const dead=resolveSpeech(loadSpeechSettings({CASCADE_TTS_PROVIDER:'self-hosted',SELF_HOSTED_TTS_URL:'http://127.0.0.1:1/tts'})!)!
 await assert.rejects(synthesizeSpeech(dead,'x'),{message:'speech_network'})
})

test('Gemini TTS: many segments exceed the 8-job backlog unless events drain concurrently, and 403 is auth',async()=>{
 let status=200;const calls:string[]=[]
 const fetchImpl:typeof fetch=(_url,init)=>{
  calls.push(typeof init?.body==='string'?init.body:'');if(status!==200)return Promise.resolve(new Response('{"error":"gemini body"}',{status}))
  const data=Buffer.from(pcmOf(480)).toString('base64')
  return Promise.resolve(new Response(JSON.stringify({candidates:[{finishReason:'STOP',content:{parts:[{inlineData:{mimeType:'audio/L16;rate=24000',data}}]}}]}),{status:200}))
 }
 const factory=createGeminiTtsFactory({endpoint:'https://gemini.example.test/v1beta',apiKey:'g',model:'m',voice:'Kore',fetchImpl})
 const pcm=await synthesizeSpeech(factory,'句子。'.repeat(1300));assert.equal(pcm.length,480*calls.length);assert.ok(calls.length>8)
 status=403;await assert.rejects(synthesizeSpeech(factory,'x'),{message:'speech_auth'})
 status=400;await assert.rejects(synthesizeSpeech(factory,'x'),{message:'speech_failed'})
})

class Socket implements VolcBinarySocket {
 closed=0;readonly sent:Uint8Array[]=[]
 constructor(readonly incoming:(Uint8Array|Error)[]){}
 send(frame:Uint8Array):Promise<void>{this.sent.push(frame);return Promise.resolve()}
 receive(signal?:AbortSignal):Promise<Uint8Array>{
  const next=this.incoming.shift();if(next instanceof Uint8Array)return Promise.resolve(next);if(next instanceof Error)return Promise.reject(next)
  return new Promise((_resolve,reject)=>{signal?.addEventListener('abort',()=>reject(new VolcSocketFailure('aborted')),{once:true});if(signal?.aborted)reject(new VolcSocketFailure('aborted'))})
 }
 close():Promise<void>{this.closed++;return Promise.resolve()}
}
const volc=(event:EventType,sessionId?:string,payload?:Uint8Array,messageType:MessageType=MessageType.FULL_SERVER_RESPONSE)=>new VolcMessage({messageType,event,...(sessionId?{sessionId}:{}),...(payload?{payload}:{})}).marshal()

test('Doubao TTS: events run from the start, close always runs, and failures map to connect and handshake codes',async()=>{
 const ids=(...values:string[])=>{const pending=[...values];return ()=>pending.shift()??'extra-id'}
 const factoryFor=(socket:Socket|undefined)=>({openClient:()=>new DoubaoTtsClient({endpoint:'wss://speech.example/tts',apiKey:'doubao-secret',resourceId:'r',voice:'v',idFactory:ids('c','s','u'),connector:()=>socket?Promise.resolve(socket):Promise.reject(new VolcSocketFailure('closed'))})}) satisfies TtsFactory
 const audio=(bytes:number)=>volc(EventType.TTS_RESPONSE,'s',pcmOf(bytes),MessageType.AUDIO_ONLY_SERVER)
 const handshake=[volc(EventType.CONNECTION_STARTED),volc(EventType.SESSION_STARTED,'s')]
 const ok=new Socket([...handshake,audio(960),audio(960),volc(EventType.SESSION_FINISHED,'s')])
 assert.equal((await synthesizeSpeech(factoryFor(ok),'你好。世界。')).length,1920);assert.equal(ok.closed,1)
 const refused=await synthesizeSpeech(factoryFor(undefined),'x').catch(error=>error as Error);assert.equal((refused as Error).message,'speech_network')
 const rejected=new Socket([volc(EventType.CONNECTION_STARTED),volc(EventType.CONNECTION_FAILED)])
 await assert.rejects(synthesizeSpeech(factoryFor(rejected),'x'),{message:'speech_voice'});assert.equal(rejected.closed,1,'a failed open still closes the socket')
 const broken=new Socket([...handshake,audio(960),volc(EventType.SESSION_FAILED,'s')])
 await assert.rejects(synthesizeSpeech(factoryFor(broken),'x'),{message:'speech_failed'});assert.equal(broken.closed,1)
 const silent=new Socket([...handshake,volc(EventType.SESSION_FINISHED,'s')])
 await assert.rejects(synthesizeSpeech(factoryFor(silent),'x'),{message:'speech_failed'},'no audio is a failure')
 const stalled=new Socket([...handshake]);await assert.rejects(synthesizeSpeech(factoryFor(stalled),'x',undefined,{timeoutMs:200}),{message:'speech_timeout'});assert.equal(stalled.closed,1)
})

test('no promise rejection escaped during the suite',async()=>{
 await new Promise(resolve=>setImmediate(resolve));assert.deepEqual(unhandled,[])
})

test('the voice store stays within its byte bound, oldest clips first', async()=>{
 const store=new VoiceStore(join(await realpath(tmpdir()),'nova-voice-bound-'+process.pid),20)
 try{
  await store.write('a',pcmOf(8));await utimes(join(store.directory,'a.pcm'),new Date(1000),new Date(1000))
  await store.write('b',pcmOf(8));await utimes(join(store.directory,'b.pcm'),new Date(2000),new Date(2000))
  await store.write('c',pcmOf(8))
  assert.deepEqual((await readdir(store.directory)).sort(),['b.pcm','c.pcm'],'the oldest clip goes, never the new one')
  await store.write('d',pcmOf(40))
  assert.deepEqual(await readdir(store.directory),['d.pcm'],'a clip larger than the bound still is kept')
 }finally{await rm(store.directory,{recursive:true,force:true})}
})
