import test from 'node:test'
import assert from 'node:assert/strict'
import React, {act, createRef} from 'react'
import {JSDOM} from 'jsdom'
import {ChatPane} from '../src/renderer/react/chat.tsx'
import {SourceArticle, PageContext} from '../src/renderer/react/pages/shared.tsx'

const PCM=(samples:number)=>{const bytes=new Uint8Array(samples*2),view=new DataView(bytes.buffer);for(let i=0;i<samples;i++)view.setInt16(i*2,Math.round(Math.sin(i/9)*16000),true);return bytes}
const b64=(bytes:Uint8Array)=>Buffer.from(bytes).toString('base64')
// Other windows, as the page sees them: every other channel hears a post, the sender does not.
class FakeChannel{static all=new Set<FakeChannel>();onmessage:any=null;constructor(public name:string){FakeChannel.all.add(this)}
 postMessage(data:any){for(const other of FakeChannel.all)if(other!==this&&other.name===this.name)queueMicrotask(()=>other.onmessage?.({data}))}
 close(){FakeChannel.all.delete(this)}}
(globalThis as any).BroadcastChannel=FakeChannel
const sources:any[]=[],contexts:any[]=[]
class FakeContext{
 state='running';currentTime=0
 resume=async()=>{await FakeContext.gate};suspended=0;suspend=async()=>{this.suspended++;this.state='suspended'}
 constructor(){contexts.push(this)}
 static gate:Promise<void>|undefined
 createBuffer(_c:number,length:number,rate:number){return {duration:length/rate,copyToChannel(){}}}
 createBufferSource(){const source:any={connect(){},disconnect(){},start(){},stop(){},onended:null};sources.push(source);return source}
 destination={}
}
let counter=0
async function mount(overrides:any={},options:{messages?:any[],feed?:any[],pages?:Record<string,any>}={}){
 const dom=new JSDOM('<!doctype html><html><body><div id="root"></div></body></html>',{url:'http://localhost',pretendToBeVisual:true})
 Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,Element:dom.window.Element,Node:dom.window.Node,Event:dom.window.Event,KeyboardEvent:dom.window.KeyboardEvent,AudioContext:FakeContext,IS_REACT_ACT_ENVIRONMENT:true})
 dom.window.HTMLMediaElement.prototype.pause=()=>{};dom.window.HTMLMediaElement.prototype.play=()=>Promise.resolve()
 Object.defineProperty(globalThis,'localStorage',{configurable:true,writable:true,value:dom.window.localStorage})
 const copied:string[]=[];Object.defineProperty(globalThis,'navigator',{configurable:true,value:{userAgent:'node',clipboard:{writeText:async(text:string)=>{copied.push(text)}}}})
 const {createRoot}=await import('react-dom/client')
 const calls:any[]=[],states:any={'chat:main':{draft:'',references:[]}}
 const c:any={ordinarySpace:true,selectedId:'chat:main',connected:true,presentationReady:true,inputInstance:'input',capabilities:['text_input','dictation'],mode:'text',
  snapshot:{conversations:{items:[{id:'chat:main',kind:'chat',mode:'chat'}],messages:options.messages??[]},feed:options.feed??[]},
  state(id='chat:main'){return states[id]??={draft:'',references:[]}},get selectedConversation(){return this.snapshot.conversations.items.find((i:any)=>i.id===this.selectedId)},
  get draft(){return this.state(this.selectedId).draft},set draft(v){this.state(this.selectedId).draft=v},isBuildFinished:()=>false,
  command:async(m:any,p:any)=>{calls.push([m,p]);if(m==='voice_messages.audio'){const page=options.pages?.[`${p.message_id}:${p.offset}`];if(page instanceof Error)throw page;if(page)return page}return{}},
  openFeed:async()=>{},changed:()=>{},home:async()=>{},...overrides}
 const root=createRoot(document.getElementById('root')!),render=()=>root.render(<ChatPane ref={createRef<any>()} c={c} run={(f:any)=>Promise.resolve().then(f).catch(()=>{})} api={{}} onHome={async()=>{}} openTask={()=>{}} openSchedule={()=>{}} onPreviewPlan={()=>{}}/>)
 c.changed=()=>render();await act(async()=>{render()})
 const q=(s:string)=>document.querySelector(s) as HTMLElement
 const key=async(node:Element,init:any)=>act(async()=>{node.dispatchEvent(new dom.window.KeyboardEvent('keydown',{bubbles:true,cancelable:true,...init}))})
 const rightClick=async(node:Element)=>act(async()=>{node.dispatchEvent(new dom.window.MouseEvent('contextmenu',{bubbles:true,cancelable:true,clientX:20,clientY:30}))})
 return {c,calls,copied,dom,render:async()=>act(async()=>{render()}),q,key,rightClick,click:async(node:Element)=>act(async()=>{(node as HTMLElement).click()}),flush:async()=>act(async()=>{await new Promise(r=>setTimeout(r,0))}),
  menuItems:()=>[...document.querySelectorAll('[role="menuitem"]')] as HTMLElement[],close:async()=>{await act(async()=>root.unmount());dom.window.close()}}
}
const voiceMessage=(id:string,extra:any={})=>({id,conversation_id:'chat:main',role:'assistant',origin:'proactive',text:'Original body text',created_at:'2026-11-25T08:00:00Z',voice:{script:'Spoken script',duration_ms:12400},...extra})
const unique=()=>`vm-${++counter}-${Date.now()}`
const page=(bytes:Uint8Array,next:number|null)=>({data:b64(bytes),next_offset:next,sample_rate:24000})

test('a voice message renders a standalone bubble with duration, unheard dot and no body text',async()=>{
 const id=unique(),h=await mount({}, {messages:[voiceMessage(id)]});try{
  assert.ok(h.q('.voice-bubble'));assert.equal(h.q('.voice-duration').textContent,'0:12')
  assert.ok(h.q('.voice-unheard'),'unheard dot sits outside the bubble');assert.equal(h.q('.voice-bubble')!.contains(h.q('.voice-unheard')),false)
  assert.equal(document.body.textContent?.includes('Original body text'),false,'collapsed bubble shows no text')
  assert.equal(h.q('.voice-play')!.getAttribute('aria-label'),'播放语音')
  assert.equal(document.querySelector('.voice-transcript'),null)
  assert.equal(h.calls.length,0,'no audio fetched before the first play')
 }finally{await h.close()}
})
test('messages without voice keep their text body',async()=>{
 const h=await mount({}, {messages:[{...voiceMessage(unique()),voice:undefined}]});try{assert.equal(document.querySelector('.voice-bubble'),null);assert.match(document.body.textContent??'',/Original body text/)}finally{await h.close()}
})
test('right-click opens the menu; 转文本 shows the script then the original content and marks it heard',async()=>{
 const id=unique(),h=await mount({}, {messages:[voiceMessage(id)]});try{
  await h.rightClick(h.q('.voice-bubble'))
  assert.deepEqual(h.menuItems().map(i=>i.textContent),['转文本','复制文本','重新播放'])
  assert.equal(document.activeElement,h.menuItems()[0])
  await h.click(h.menuItems()[0]!)
  const text=h.q('.voice-transcript').textContent??''
  assert.ok(text.indexOf('Spoken script')>=0&&text.indexOf('Original body text')>text.indexOf('Spoken script'))
  assert.equal(document.querySelector('.voice-unheard'),null)
  assert.ok(JSON.parse(localStorage.getItem('nova:heard-voice-messages')!).includes(id))
  await h.rightClick(h.q('.voice-bubble'));assert.equal(h.menuItems()[0]!.textContent,'收起文本')
  await h.click(h.menuItems()[0]!);assert.equal(document.querySelector('.voice-transcript'),null)
 }finally{await h.close()}
})
test('the keyboard opens the menu with ContextMenu and Shift+F10, Escape closes it and returns focus',async()=>{
 const h=await mount({}, {messages:[voiceMessage(unique())]});try{
  const bubble=h.q('.voice-bubble');bubble.focus()
  await h.key(bubble,{key:'ContextMenu'});assert.equal(h.menuItems().length,3)
  await h.key(document.activeElement!,{key:'Escape'});assert.equal(h.menuItems().length,0);assert.equal(document.activeElement,bubble)
  await h.key(bubble,{key:'F10',shiftKey:true});assert.equal(h.menuItems().length,3)
  await h.key(document.activeElement!,{key:'ArrowDown'});assert.equal(document.activeElement,h.menuItems()[1])
  await act(async()=>{document.body.dispatchEvent(new h.dom.window.Event('pointerdown',{bubbles:true}))});assert.equal(h.menuItems().length,0,'outside click closes')
 }finally{await h.close()}
})
test('复制文本 copies the spoken script',async()=>{
 const h=await mount({}, {messages:[voiceMessage(unique())]});try{await h.rightClick(h.q('.voice-bubble'));await h.click(h.menuItems()[1]!);await h.flush();assert.deepEqual(h.copied,['Spoken script'])}finally{await h.close()}
})
test('first play pages the audio into one clip, caches it, and a second play does not refetch',async()=>{
 const id=unique(),a=PCM(2000),b=PCM(1000),h=await mount({}, {messages:[voiceMessage(id)],pages:{[`${id}:0`]:page(a,a.length),[`${id}:${a.length}`]:page(b,null)}});try{
  const before=sources.length
  await h.click(h.q('.voice-play'));await h.flush()
  assert.deepEqual(h.calls.map(c=>[c[0],c[1].conversation_id,c[1].message_id,c[1].offset]),[['voice_messages.audio','chat:main',id,0],['voice_messages.audio','chat:main',id,a.length]])
  assert.equal(sources.length,before+1);assert.equal(h.q('.voice-play')!.getAttribute('aria-label'),'停止播放');assert.equal(h.q('.voice-message')!.dataset.state,'playing')
  assert.equal(h.q('.voice-wave').children.length,28);assert.equal(document.querySelector('.voice-unheard'),null,'starting playback marks it heard')
  await act(async()=>{sources.at(-1).onended()});assert.equal(h.q('.voice-message')!.dataset.state,'idle')
  await h.click(h.q('.voice-play'));await h.flush();assert.equal(h.calls.length,2,'second play uses the cached clip')
 }finally{await h.close()}
})
test('only one clip plays at a time and switching stops the first',async()=>{
 const one=unique(),two=unique(),pcm=PCM(800),h=await mount({}, {messages:[voiceMessage(one),voiceMessage(two,{created_at:'2026-11-25T08:01:00Z'})],pages:{[`${one}:0`]:page(pcm,null),[`${two}:0`]:page(pcm,null)}});try{
  const [first,second]=[...document.querySelectorAll('.voice-play')] as HTMLElement[]
  await h.click(first!);await h.flush();await h.click(second!);await h.flush()
  const states=[...document.querySelectorAll('.voice-message')].map(n=>(n as HTMLElement).dataset.state)
  assert.deepEqual(states,['idle','playing'])
 }finally{await h.close()}
})
test('a slower clip that was asked for first does not take over from the newer one',async()=>{
 const a=unique(),b=unique(),release:Record<string,(value:any)=>void>={},h=await mount({command:(m:string,p:any)=>m==='voice_messages.audio'?new Promise(resolve=>{release[p.message_id]=resolve}):Promise.resolve({})},{messages:[voiceMessage(a),voiceMessage(b)]});try{
  const states=()=>[...document.querySelectorAll('.voice-message')].map(node=>node.getAttribute('data-state')),buttons=[...document.querySelectorAll('.voice-play')]
  await h.click(buttons[0]!);await h.click(buttons[1]!);assert.deepEqual(states(),['idle','loading'])
  await act(async()=>{release[b]!(page(PCM(2400),null))});await h.flush();assert.deepEqual(states(),['idle','playing'])
  await act(async()=>{release[a]!({data:null})});await h.flush();assert.deepEqual(states(),['idle','playing']);assert.equal(document.querySelector('.voice-error'),null,'a superseded load fails silently')
 }finally{await h.close()}
})
test('a clip superseded while the audio device is still resuming never sounds',async()=>{
 const a=unique(),b=unique(),pcm=PCM(800),started:string[]=[],h=await mount({command:(m:string,p:any)=>m==='voice_messages.audio'?p.message_id===a?Promise.resolve(page(pcm,null)):new Promise(()=>{}):Promise.resolve({})},{messages:[voiceMessage(a),voiceMessage(b)]});let open!:()=>void
 try{
  FakeContext.gate=new Promise(resolve=>{open=resolve})
  const buttons=[...document.querySelectorAll('.voice-play')];await h.click(buttons[0]!);await h.flush();sources.at(-1).start=()=>{started.push('a')}
  await h.click(buttons[1]!);open();await h.flush();assert.deepEqual(started,[])
 }finally{FakeContext.gate=undefined;await h.close()}
})
test('double click while loading cancels instead of starting twice, and unmount stops playback',async()=>{
 const id=unique(),pcm=PCM(800);let release!:()=>void;const gate=new Promise<void>(r=>{release=r})
 const h=await mount({}, {messages:[voiceMessage(id)]});try{
  h.c.command=async(m:any,p:any)=>{h.calls.push([m,p]);await gate;return page(pcm,null)}
  const before=sources.length
  await h.click(h.q('.voice-play'));assert.equal(h.q('.voice-message')!.dataset.state,'loading')
  await h.click(h.q('.voice-play'));assert.equal(h.q('.voice-message')!.dataset.state,'idle');release();await h.flush()
  assert.equal(sources.length,before,'a cancelled load never starts audio');assert.equal(h.calls.length,1)
  await h.click(h.q('.voice-play'));await h.flush();assert.equal(sources.length,before+1,'the clip is cached after the cancelled load')
  let stopped=false;sources.at(-1).stop=()=>{stopped=true};await h.close();assert.ok(stopped,'unmount stops the source')
 }finally{}
})
test('a cancelled load asks for no further page, while another play of the same clip keeps it going',async()=>{
 for(const again of [false,true]){
  const id=unique(),pcm=PCM(800),releases:((value:any)=>void)[]=[],h=await mount({command:()=>new Promise(resolve=>{releases.push(resolve)})},{messages:[voiceMessage(id)]});try{
   await h.click(h.q('.voice-play'));await h.click(h.q('.voice-play'));if(again)await h.click(h.q('.voice-play'))
   await act(async()=>{releases[0]!(page(pcm,pcm.length))});await h.flush()
   assert.equal(releases.length,again?2:1);assert.equal(document.querySelector('.voice-error'),null);assert.equal(h.q('.voice-message')!.dataset.state,again?'loading':'idle')
   if(again){await act(async()=>{releases[1]!(page(pcm,null))});await h.flush();assert.equal(h.q('.voice-message')!.dataset.state,'playing')}
  }finally{await h.close()}
 }
})
test('a clip started in another window stops this one, and the audio device is released once nothing plays',async()=>{
 const id=unique(),pcm=PCM(800),h=await mount({}, {messages:[voiceMessage(id)],pages:{[`${id}:0`]:page(pcm,null)}}),other=new FakeChannel('nova:pcm-player');try{
  const announced=new Promise(resolve=>{other.onmessage=resolve})
  await h.click(h.q('.voice-play'));await h.flush();await announced;assert.equal(h.q('.voice-message')!.dataset.state,'playing')
  await act(async()=>{other.postMessage({at:Date.now()-5000,id:1});await new Promise(r=>setTimeout(r,20))});assert.equal(h.q('.voice-message')!.dataset.state,'playing','an earlier start elsewhere loses')
  await act(async()=>{other.postMessage({at:Date.now()+1,id:0});await new Promise(r=>setTimeout(r,50))});assert.equal(h.q('.voice-message')!.dataset.state,'idle')
  const context=contexts.at(-1);assert.equal(context.suspended,0,'a quick replay keeps the device')
  await new Promise(r=>setTimeout(r,1700));assert.equal(context.suspended,1)
 }finally{other.close();await h.close()}
})
test('a load failure shows a readable error and expands the text',async()=>{
 const id=unique(),h=await mount({}, {messages:[voiceMessage(id)],pages:{[`${id}:0`]:Object.assign(Error('voice_message_not_found'),{refusal_code:'voice_message_not_found'})}});try{
  await h.click(h.q('.voice-play'));await h.flush()
  assert.match(h.q('.voice-error')!.textContent??'',/这条语音已不可用/)
  assert.ok(h.q('.voice-transcript').textContent?.includes('Spoken script'));assert.equal(h.q('.voice-message')!.dataset.state,'idle')
 }finally{await h.close()}
})
test('live voice or dictation disables playback with a hint and stops a running clip',async()=>{
 const id=unique(),pcm=PCM(800),h=await mount({}, {messages:[voiceMessage(id)],pages:{[`${id}:0`]:page(pcm,null)}});try{
  await h.click(h.q('.voice-play'));await h.flush();assert.equal(h.q('.voice-message')!.dataset.state,'playing')
  let stopped=false;sources.at(-1).stop=()=>{stopped=true}
  h.c.dictationId='d';await h.render();await h.flush()
  // Stays focusable and says why only when tapped, not as a standing note.
  assert.ok(stopped);assert.equal(h.q('.voice-message')!.dataset.state,'idle');assert.equal(h.q('.voice-play')!.getAttribute('aria-disabled'),'true');assert.equal(h.q('.voice-hint'),null)
  const calls=h.calls.length;await h.click(h.q('.voice-play'));assert.equal(h.calls.length,calls);assert.match(h.q('.voice-hint')!.textContent??'',/暂时无法播放/)
  h.c.dictationId=null;h.c.voiceId='chat:main';await h.render();assert.equal(h.q('.voice-play')!.getAttribute('aria-disabled'),'true')
 }finally{await h.close()}
})
test('the heard list is capped at 512 and survives unavailable storage',async()=>{
 const id=unique(),h=await mount({}, {messages:[voiceMessage(id)]});try{
  localStorage.setItem('nova:heard-voice-messages',JSON.stringify(Array.from({length:600},(_,i)=>`old-${i}`)))
  await h.rightClick(h.q('.voice-bubble'));await h.click(h.menuItems()[0]!)
  const rows=JSON.parse(localStorage.getItem('nova:heard-voice-messages')!);assert.equal(rows.length,512);assert.equal(rows.at(-1),id);assert.equal(rows[0],'old-89')
 }finally{await h.close()}
 const other=unique(),broken=await mount({}, {messages:[voiceMessage(other)]});try{
  Object.defineProperty(globalThis,'localStorage',{configurable:true,get(){throw Error('denied')}})
  await broken.rightClick(broken.q('.voice-bubble'));await broken.click(broken.menuItems()[0]!);assert.ok(broken.q('.voice-transcript'))
 }finally{Object.defineProperty(globalThis,'localStorage',{configurable:true,value:undefined});await broken.close()}
})
test('a feed voice message keeps its action buttons under the bubble and its card content in the transcript',async()=>{
 const feedId='f9',id='feed:f9',feed={id:feedId,kind:'suggestion',title:'Card title',why_now:'Because',lifecycle:'active',user_state:'new',delivery:{}}
 const h=await mount({}, {messages:[voiceMessage(id)],feed:[feed]});try{
  const labels=()=>[...document.querySelectorAll('.feed-actions button')].map(b=>b.textContent)
  assert.deepEqual(labels(),['讨论这个建议','稍后','忽略']);assert.equal(document.querySelectorAll('.feed-card').length,1)
  assert.equal(h.q('.voice-message')!.lastElementChild!.className.includes('feed-card'),true,'actions sit below the bubble')
  assert.equal(document.body.textContent?.includes('Card title'),false)
  await h.rightClick(h.q('.voice-bubble'));await h.click(h.menuItems()[0]!)
  assert.ok(h.q('.voice-transcript').textContent?.includes('Card title'));assert.deepEqual(labels(),['讨论这个建议','稍后','忽略'],'actions are not duplicated')
  await h.click(document.querySelectorAll('.feed-actions button')[2]!);assert.deepEqual(h.calls.at(-1),['feed.action',{id:'f9',action:'dismiss'}])
 }finally{await h.close()}
})
test('SourceArticle keeps its context menu: right click, keyboard, Escape and outside click',async()=>{
 const dom=new JSDOM('<!doctype html><html><body><div id="root"></div></body></html>',{url:'http://localhost'})
 Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,Element:dom.window.Element,Node:dom.window.Node,Event:dom.window.Event,IS_REACT_ACT_ENVIRONMENT:true})
 const {createRoot}=await import('react-dom/client'),{Sources}=await import('../src/renderer/react/pages/shared.tsx'),root=createRoot(document.getElementById('root')!)
 await act(async()=>root.render(<PageContext.Provider value={{api:{}}}><SourceArticle tabIndex={0}><p>card</p><Sources sources={[{type:'mail',label:'Inbox'}]}/></SourceArticle></PageContext.Provider>))
 const article=document.querySelector('article')!,items=()=>[...document.querySelectorAll('[role="menuitem"]')]
 await act(async()=>{article.dispatchEvent(new dom.window.MouseEvent('contextmenu',{bubbles:true,cancelable:true,clientX:5,clientY:6}))})
 assert.deepEqual(items().map(i=>i.textContent),['查看依据']);assert.equal(document.activeElement,items()[0])
 await act(async()=>{document.dispatchEvent(new dom.window.KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true}))});assert.equal(items().length,0)
 await act(async()=>{article.dispatchEvent(new dom.window.KeyboardEvent('keydown',{key:'F10',shiftKey:true,bubbles:true,cancelable:true}))});assert.equal(items().length,1)
 await act(async()=>{(items()[0] as HTMLElement).click()});assert.equal(items().length,0);assert.equal(document.querySelector('.source-info')!.getAttribute('aria-expanded'),'true','选择后打开依据')
 await act(async()=>root.unmount());dom.window.close()
})
