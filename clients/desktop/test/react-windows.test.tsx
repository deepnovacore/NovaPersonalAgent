import test,{afterEach,mock} from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'https://nova.local',pretendToBeVisual:true})
const media={matches:false,addEventListener(){},removeEventListener(){}}
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,Event:dom.window.Event,IS_REACT_ACT_ENVIRONMENT:true,matchMedia:()=>media})
Object.defineProperty(globalThis,'navigator',{value:dom.window.navigator,configurable:true})
Object.defineProperty(dom.window,'matchMedia',{value:()=>media,configurable:true})
Object.defineProperty(dom.window,'AnimationEvent',{value:dom.window.Event})
const {render,fireEvent,waitFor,cleanup,act}=await import('@testing-library/react')
const {ComputerBarApp,ComputerEdgeApp,VisorControlsApp,VisorApp,ReleaseCameraApp,MemoryBoardApp}=await import('../src/renderer/react/auxiliary.tsx')
const {WelcomeScreen}=await import('../src/renderer/react/windows/welcome.tsx')
afterEach(()=>cleanup())
const deferred=()=>{let resolve:any,reject:any;const promise=new Promise<any>((a,b)=>{resolve=a;reject=b});return{promise,resolve,reject}}
function hostApi(initial:any) {let listener:any,stopped=0;return{language:'zh-CN',snapshot:async()=>initial,onChanged(fn:any){listener=fn;return()=>{stopped++}},push(next:any){listener?.(next)},get stopped(){return stopped}}}

test('computer stop stays single flight and reports a host failure before retry',async()=>{
 const request=deferred(),api={...hostApi({state:'acting',action:'computer_click',point:{x:10,y:20}}),stop:()=>{calls++;return request.promise}};let calls=0
 const v=render(<ComputerBarApp api={api}/>);await waitFor(()=>assert.equal((v.getByText('停止') as HTMLButtonElement).closest('button')?.disabled,false))
 fireEvent.click(v.getByText('停止'));fireEvent.click(v.getByText('停止'));assert.equal(calls,1);assert.ok(v.getByText('正在停止…'))
 await act(async()=>request.reject(Error('stopped failed')));assert.ok(v.getByText('停止失败，请在工作台点击停止'));assert.equal(v.container.querySelector('button')?.disabled,false)
})

test('host snapshot cannot overwrite a newer pushed overlay frame and unmount unsubscribes',async()=>{
 const request=deferred(),api=hostApi(null);api.snapshot=()=>request.promise
 const v=render(<ComputerBarApp api={api}/>);await act(async()=>api.push({state:'acting',awaiting_approval:true}));await act(async()=>request.resolve({state:'idle',summary:'stale'}));assert.ok(v.getByText('等待你在工作台批准下一步'));v.unmount();assert.equal(api.stopped,1)
})

test('computer point marks deduplicate action and location and keep only four entries',async()=>{
 const api=hostApi(null),v=render(<ComputerEdgeApp api={api}/>),frame={state:'acting',action:'computer_click',point:{x:110,y:220},origin:{x:100,y:200}}
 await act(async()=>api.push(frame));assert.equal(v.container.querySelectorAll('.computer-mark').length,1);assert.equal((v.container.querySelector('.computer-mark') as HTMLElement).style.left,'10px')
 await act(async()=>api.push({...frame}));assert.equal(v.container.querySelectorAll('.computer-mark').length,1)
 for(let i=0;i<5;i++)await act(async()=>api.push({...frame,point:{x:111+i,y:220}}));assert.equal(v.container.querySelectorAll('.computer-mark').length,4)
 const mark=v.container.querySelector('.computer-mark')!;fireEvent.animationEnd(mark);assert.equal(v.container.querySelectorAll('.computer-mark').length,3)
})

test('visor controls send mode, hide and orb commands and consume changed preferences',async()=>{
 const calls:any[]=[],api={...hostApi({preferences:{mode:'focus'}}),configure:async(value:any)=>{calls.push(value)},orb:async()=>calls.push('orb')},v=render(<VisorControlsApp api={api}/>);
 await waitFor(()=>assert.equal(v.getByText('专注').getAttribute('aria-pressed'),'true'));fireEvent.click(v.getByText('展示'));fireEvent.click(v.getByText('收起 ↘'));fireEvent.click(v.getByText('◉ NEARSIDE'));assert.deepEqual(calls,[{mode:'showcase'},{enabled:false},'orb']);await act(async()=>api.push({preferences:{mode:'showcase'}}));assert.equal(v.getByText('展示').getAttribute('aria-pressed'),'true')
})

const boardPayload=(extra:any={})=>({backend_generation:1,conversation_epoch:1,channels:[{name:'conversation',item_count:1,retention_revision:1,items:[{seq:1,ts:1,trust:'trusted_user',content:JSON.stringify({role:'user',text:'hello'})}],has_more:false},{name:'watch',item_count:1,items:[{seq:2,ts:2,trust:'untrusted',content:'<script>not executable</script>'}]}],diagnostics:{version:1,records:[{seq:1,ts:1,kind:'audio',payload:{active:true}}]},...extra})

test('memory board uses local channel selection, keyboard tabs, safe text and conversation details',async()=>{
 let requests=0;const api={request:async()=>{requests++;return boardPayload()}},v=render(<MemoryBoardApp api={api}/>);await waitFor(()=>assert.ok(v.getByText('hello')))
 const channelTabs=v.container.querySelectorAll('.channel-tab');fireEvent.click(channelTabs[1]);assert.ok(v.getByText('<script>not executable</script>'));assert.equal(v.container.querySelector('script'),null);assert.equal(requests,1)
 fireEvent.keyDown(channelTabs[1],{key:'Home'});assert.ok(v.getByText('hello'));assert.equal(document.activeElement?.id,'channel-tab-conversation')
 const item=v.getByText('hello').closest('article')!;fireEvent.contextMenu(item);assert.equal(item.getAttribute('aria-expanded'),'true');fireEvent.keyDown(item,{key:'Escape'});assert.equal(item.getAttribute('aria-expanded'),'false')
 fireEvent.keyDown(v.container.querySelector('#memory-tab')!,{key:'End'});assert.equal(v.container.querySelector('#diagnostics-panel')?.hasAttribute('hidden'),false);assert.equal(document.activeElement?.id,'diagnostics-tab');await act(async()=>{})
})

test('memory clear invalidates an in-flight page and copy is disabled until fresh payload',async()=>{
 const page=deferred(),clear=deferred();let count=0,clearCalls=0;const api={request:async(query:any)=>{count++;if(query)return page.promise;return boardPayload({channels:[{...boardPayload().channels[0],has_more:true,next_before_seq:1}]})},clear:()=>{clearCalls++;return clear.promise}},v=render(<MemoryBoardApp api={api}/>);await waitFor(()=>assert.ok(v.getByText('hello')))
 fireEvent.click(v.getByText('向上滚动加载更早记录'));fireEvent.click(v.getByText('清除近期会话记录'));fireEvent.click(v.getByText('清除近期会话记录'));assert.equal(clearCalls,1)
 await act(async()=>clear.resolve({cleared:true}));assert.equal(v.queryByText('hello'),null);assert.equal(v.container.querySelector<HTMLButtonElement>('#copy-json')?.disabled,true)
 await act(async()=>page.resolve(boardPayload()));assert.equal(v.queryByText('hello'),null);assert.equal(count,2)
})

test('personal memory search ignores replies for an edited query and next page carries exact cursor',async()=>{
 const first=deferred(),queries:any[]=[];const api={request:async(query:any)=>{queries.push(query);if(query?.channel==='personal'){if(query.query==='old')return first.promise;return{personal:{entries:[{id:'a',state:'learned',recordedAt:'2026-10-28',memories:[query.query==='new'?'new query note':'learned note'],original:'source'}],next:25}}}return boardPayload()}},v=render(<MemoryBoardApp api={api}/>);await waitFor(()=>assert.ok(v.getByText('hello')));fireEvent.click(v.getByText('本机记忆'));await waitFor(()=>assert.ok(v.getByText('learned note')))
 const search=v.getByLabelText('搜索记忆来源原话');fireEvent.change(search,{target:{value:'old'}});fireEvent.click(v.getByText('搜索',{selector:'button'}));fireEvent.change(search,{target:{value:'new'}});await act(async()=>first.resolve({personal:{entries:[],next:null}}));assert.ok(v.getByText('learned note'))
 fireEvent.click(v.getByText('搜索',{selector:'button'}));await waitFor(()=>assert.ok(v.getByText('new query note')));assert.equal(v.queryByText('learned note'),null);fireEvent.click(v.getByText('下一页'));await waitFor(()=>assert.ok(queries.some(q=>q?.before_seq===25&&q.query==='new')))
})

function welcomeHarness(profile:any={assistantName:'NearSide',permissionsSeen:true}) {
 const view={profile,defaultAvatar:'data:image/png;base64,still',permissions:{}},apiHost=hostApi(view),visibility:any[]=[],get=deferred();let reads=0
 const api={welcome:{get:async()=>{if(reads++)await get.promise;return view},onChanged:apiHost.onChanged,save:async()=>view},orbMenu:{openSettings(){}},windowControls:{}}
 const screen=(stage:string)=><WelcomeScreen api={api} startup={{stage}} onProfile={()=>{}} onVisible={(value:any)=>visibility.push(value)}/>
 const v=render(screen('backend')),find=(selector:string)=>v.container.querySelector(selector) as HTMLElement
 return {v,visibility,failReads:()=>get.reject(Error('settings unavailable')),stage:(stage:string)=>v.rerender(screen(stage)),root:()=>find('#welcome-screen'),avatar:()=>find('[data-welcome-avatar]') as HTMLImageElement,spinner:()=>find('.welcome-spinner'),portrait:()=>find('.welcome-portrait'),clip:()=>find('.welcome-portrait').hasAttribute('data-clip'),
  // Phases the screen rendered since the last reset, including ones replaced at once by the next render.
  async watch(run:()=>unknown){const phases:string[]=[],observer=new dom.window.MutationObserver(records=>{for(const record of records)phases.push(String(record.oldValue))});observer.observe(this.root(),{attributes:true,attributeOldValue:true,attributeFilter:['data-phase']});await act(async()=>{await run()});observer.disconnect();phases.push(String(this.root().dataset.phase));return phases}}
}

test('the default NearSide loops while starting and keeps looping as it fades into the workbench',async context=>{
 const h=welcomeHarness()
 await waitFor(()=>assert.match(h.avatar().src,/assets\/personas\/nova\.webp$/));assert.equal(h.clip(),true)
 assert.equal(h.portrait().dataset.stage,'backend','the startup paint check finds the clip while the spinner is hidden')
 fireEvent.load(h.avatar())
 context.mock.timers.enable({apis:['setTimeout']})
 h.stage('ready')
 assert.equal(h.root().dataset.phase,'arriving');assert.equal(h.root().dataset.next,'chat');assert.match(h.avatar().src,/assets\/personas\/nova\.webp$/);assert.ok(h.v.getByText('准备好了'));assert.equal(h.root().hidden,false)
 await act(async()=>context.mock.timers.tick(1799));assert.equal(h.root().dataset.phase,'arriving');assert.equal(h.root().hidden,false)
 await act(async()=>context.mock.timers.tick(1));assert.equal(h.root().hidden,true);assert.equal(h.visibility.at(-1),false)
})

test('a workbench ready before the idle clip was seen opens without the star',async()=>{
 const h=welcomeHarness()
 await waitFor(()=>assert.equal(h.clip(),true))
 h.stage('ready');assert.equal(h.root().hidden,true);assert.equal(h.visibility.at(-1),false)
})

test('skipping after an error enters the workbench without playing the star',async()=>{
 const h=welcomeHarness()
 await waitFor(()=>assert.equal(h.clip(),true));fireEvent.load(h.avatar())
 window.dispatchEvent(new dom.window.Event('focus'));await act(async()=>h.failReads())
 assert.deepEqual((await h.watch(()=>fireEvent.click(h.v.getByText('暂时跳过欢迎设置')))).filter(phase=>phase==='arriving'),[]);assert.equal(h.root().hidden,true);assert.equal(h.visibility.at(-1),false)
 h.v.unmount()
 const failed=welcomeHarness()
 await waitFor(()=>assert.equal(failed.clip(),true));fireEvent.load(failed.avatar());failed.stage('failed');assert.equal(failed.root().dataset.phase,'failed');assert.equal(failed.clip(),false)
 assert.deepEqual((await failed.watch(()=>fireEvent.click(failed.v.getByText('先完成欢迎设置')))).filter(phase=>phase==='arriving'),[]);assert.equal(failed.root().hidden,true)
})

test('a clip that cannot load falls back to the still portrait and the progress ring',async()=>{
 const h=welcomeHarness()
 await waitFor(()=>assert.equal(h.clip(),true));fireEvent.load(h.avatar())
 fireEvent.error(h.avatar())
 assert.equal(h.avatar().src,'data:image/png;base64,still');assert.equal(h.clip(),false);assert.equal(h.spinner().hidden,false)
 h.stage('ready');assert.equal(h.root().hidden,true)
 h.v.unmount()
 const star=welcomeHarness()
 await waitFor(()=>assert.equal(star.clip(),true));fireEvent.load(star.avatar());star.stage('ready');assert.equal(star.root().dataset.phase,'arriving')
 fireEvent.error(star.avatar());assert.equal(star.root().hidden,true,'a missing star clip never holds the workbench back')
})

test('turning on reduced motion while starting stops the clip',async()=>{
 const listeners=new Set<any>(),query={matches:false,addEventListener:(_name:string,fn:any)=>listeners.add(fn),removeEventListener:(_name:string,fn:any)=>listeners.delete(fn)}
 Object.defineProperty(dom.window,'matchMedia',{value:()=>query,configurable:true})
 try{
  const h=welcomeHarness()
  await waitFor(()=>assert.equal(h.clip(),true))
  query.matches=true;await act(async()=>{for(const listener of listeners)listener()})
  assert.equal(h.clip(),false);assert.equal(h.avatar().src,'data:image/png;base64,still');assert.equal(h.spinner().hidden,false)
  h.v.unmount();assert.equal(listeners.size,0)
 }finally{Object.defineProperty(dom.window,'matchMedia',{value:()=>media,configurable:true})}
})

test('a custom avatar stays still with the progress ring, and an already started app skips the star',async()=>{
 const custom={profile:{assistantName:'NearSide',permissionsSeen:true,avatar:'data:image/png;base64,custom'},defaultAvatar:'data:image/png;base64,',permissions:{}}
 const api=(view:any)=>({welcome:{get:async()=>view,onChanged:hostApi(view).onChanged,save:async()=>view},orbMenu:{openSettings(){}},windowControls:{}})
 const v=render(<WelcomeScreen api={api(custom)} startup={{stage:'backend'}} onProfile={()=>{}} onVisible={()=>{}}/>)
 await waitFor(()=>assert.equal((v.container.querySelector('[data-welcome-avatar]') as HTMLImageElement).src,'data:image/png;base64,custom'))
 assert.equal(v.container.querySelector('.welcome-portrait')?.hasAttribute('data-clip'),false);assert.equal(v.container.querySelector('.welcome-spinner')?.hasAttribute('hidden'),false)
 v.unmount()
 const fresh={...custom,profile:{assistantName:'NearSide',permissionsSeen:false,meetSeen:true}},phases:string[]=[]
 const w=render(<WelcomeScreen api={api(fresh)} startup={{stage:'ready'}} onProfile={()=>{}} onVisible={()=>{}}/>)
 await waitFor(()=>{phases.push((w.container.querySelector('#welcome-screen') as HTMLElement).dataset.phase!);assert.equal(phases.at(-1),'permissions')})
 assert.ok(!phases.includes('arriving'))
})

test('welcome saves consent once, keeps failed state retryable and releases listener',async()=>{
 const save=deferred(),view={profile:{assistantName:'NearSide',permissionsSeen:false,meetSeen:true},defaultAvatar:'data:image/png;base64,',permissions:{microphone:'denied',screen:'granted',accessibility:'not_required'}},apiHost=hostApi(view),profiles:any[]=[],visibility:any[]=[];let saves=0
 const api={welcome:{get:async()=>view,onChanged:apiHost.onChanged,save:(value:any)=>{assert.deepEqual(value,{permissionsSeen:true});saves++;return save.promise}},orbMenu:{openSettings(){}},windowControls:{}}
 const v=render(<WelcomeScreen api={api} startup={{stage:'ready'}} onProfile={(p:any)=>profiles.push(p)} onVisible={(value:any)=>visibility.push(value)}/>);await waitFor(()=>assert.equal(v.container.querySelector('.welcome-permissions')?.hasAttribute('hidden'),false));fireEvent.click(v.getByText('继续'));fireEvent.click(v.getByText('继续'));assert.equal(saves,1)
 await act(async()=>save.reject(Error('settings unavailable')));assert.ok(v.getByRole('alert').textContent?.includes('暂时无法读取'));assert.equal((v.getByText('继续') as HTMLButtonElement).disabled,false);v.unmount();assert.equal(apiHost.stopped,1);assert.equal(profiles.length,1);assert.equal(visibility.at(-1),true)
})


test('a fresh profile meets the assistant first: four characters, rename in place, one save with the pick',async()=>{
 const view:any={profile:{assistantName:'NearSide',permissionsSeen:false,namesMigrated:false},defaultAvatar:'data:image/png;base64,',permissions:{}},apiHost=hostApi(view),saved:any[]=[]
 const api={welcome:{get:async()=>view,onChanged:apiHost.onChanged,save:async(value:any)=>{saved.push(value);return {...view,profile:{...view.profile,...value}}}},orbMenu:{openSettings(){}},windowControls:{}}
 const v=render(<WelcomeScreen api={api} startup={{stage:'configuration'}} onProfile={()=>{}} onVisible={()=>{}}/>)
 await waitFor(()=>assert.ok(v.container.querySelector('[data-welcome-meet]')))
 assert.deepEqual([...v.container.querySelectorAll('.welcome-meet-preset span')].map(n=>n.textContent),['诺诺','芽芽','棉棉','啾啾'])
 assert.ok(v.getByText('你好，我是诺诺'))
 fireEvent.click(v.getByText('芽芽'));assert.ok(v.getByText('你好，我是芽芽'))
 fireEvent.click(v.getByText('你好，我是芽芽'));fireEvent.change(v.getByLabelText('编辑名字'),{target:{value:'小芽'}});fireEvent.blur(v.getByLabelText('编辑名字'))
 // Escape puts back the name from before this edit.
 fireEvent.click(v.getByText('你好，我是小芽'));fireEvent.change(v.getByLabelText('编辑名字'),{target:{value:'不要这个'}});fireEvent.keyDown(v.getByLabelText('编辑名字'),{key:'Escape'});assert.ok(v.getByText('你好，我是小芽'))
 await act(async()=>{fireEvent.click(v.getByText('开始'))})
 assert.deepEqual(saved,[{assistantName:'小芽',preset:'sprig',meetSeen:true}])
 // Someone who went through the earlier welcome is not asked again.
 const old=render(<WelcomeScreen api={{...api,welcome:{...api.welcome,get:async()=>({...view,profile:{assistantName:'NearSide',permissionsSeen:true}})}}} startup={{stage:'ready'}} onProfile={()=>{}} onVisible={()=>{}}/>)
 await waitFor(()=>assert.equal(old.container.querySelector('#welcome-screen')?.hasAttribute('hidden'),true))
 assert.equal(old.container.querySelector('[data-welcome-meet]'),null)
 v.unmount();old.unmount()
})

test('with no model the welcome offers the experience code first once revealed, the own-key window, local models and later',async()=>{
 const view:any={profile:{assistantName:'NearSide',permissionsSeen:true,meetSeen:true},defaultAvatar:'data:image/png;base64,',permissions:{}},apiHost=hostApi(view),opened:any[]=[]
 const api={welcome:{localModels:true,get:async()=>view,onChanged:apiHost.onChanged,save:async()=>view},experience:{list:async()=>({available:true,revealed:true})},setup:{open:()=>opened.push('setup')},orbMenu:{openSettings:(category:string)=>opened.push(category)},windowControls:{}}
 const v=render(<WelcomeScreen api={api} startup={{stage:'failed',code:'configuration_required'}} onProfile={()=>{}} onVisible={()=>{}}/>)
 await waitFor(()=>assert.ok(v.container.querySelector('[data-choice="code"]')))
 assert.deepEqual([...v.container.querySelectorAll('.welcome-model-choice')].map(n=>n.getAttribute('data-choice')),['code','key','local'])
 assert.ok(v.container.querySelector('[data-choice="code"]')!.hasAttribute('data-recommended'))
 for(const id of ['code','key','local'])fireEvent.click(v.container.querySelector(`[data-choice="${id}"]`)!)
 assert.deepEqual(opened,['experience','setup','local-models'],'the local choice lands on the local models page')
 fireEvent.click(v.getByText('先跳过'))
 await waitFor(()=>assert.equal(v.container.querySelector('#welcome-screen')?.hasAttribute('hidden'),true))
 v.unmount()
 const w=render(<WelcomeScreen api={{...api,welcome:{...api.welcome,localModels:false}}} startup={{stage:'failed',code:'configuration_required'}} onProfile={()=>{}} onVisible={()=>{}}/>)
 await waitFor(()=>assert.ok(w.container.querySelector('[data-choice="code"]')))
 assert.deepEqual([...w.container.querySelectorAll('.welcome-model-choice')].map(n=>n.getAttribute('data-choice')),['code','key'],'no local choice where local models cannot run')
 w.unmount()
})

test('the experience code stays hidden until the model title is held for five seconds',async()=>{
 const view:any={profile:{assistantName:'NearSide',permissionsSeen:true,meetSeen:true},defaultAvatar:'data:image/png;base64,',permissions:{}},apiHost=hostApi(view),opened:any[]=[]
 let revealed=0
 const api={welcome:{get:async()=>view,onChanged:apiHost.onChanged,save:async()=>view},experience:{list:async()=>({available:true,revealed:false}),reveal:async()=>{revealed++;return {available:true,revealed:true}}},setup:{open(){}},orbMenu:{openSettings:(category:string)=>opened.push(category)},windowControls:{}}
 const v=render(<WelcomeScreen api={api} startup={{stage:'failed',code:'configuration_required'}} onProfile={()=>{}} onVisible={()=>{}}/>)
 await waitFor(()=>assert.ok(v.container.querySelector('[data-welcome-model-title]')))
 assert.equal(v.container.querySelector('[data-choice="code"]'),null)
 assert.equal(v.container.textContent?.includes('没想好就先用体验码'),false)
 const title=v.container.querySelector('[data-welcome-model-title]')!
 mock.timers.enable({apis:['setTimeout']})
 try{
  fireEvent.pointerDown(title,{button:0});mock.timers.tick(4900);fireEvent.pointerUp(title)
  mock.timers.tick(1000);assert.equal(revealed,0,'a shorter hold does nothing')
  fireEvent.pointerDown(title,{button:0});mock.timers.tick(5000)
 }finally{mock.timers.reset()}
 assert.equal(revealed,1)
 await waitFor(()=>assert.deepEqual(opened,['experience']))
 v.unmount()
})

test('inside an experience Space the startup screen shows no private name or portrait, and activating one leaves the model step',async()=>{
 const view:any={profile:{assistantName:'PRIVATE',avatar:'data:image/png;base64,PRIVATE',permissionsSeen:true,meetSeen:true},defaultAvatar:'data:image/png;base64,DEFAULT',permissions:{}},apiHost=hostApi(view)
 let changed:any=()=>{}
 const api:any={welcome:{get:async()=>view,onChanged:apiHost.onChanged,save:async()=>view},experience:{list:async()=>({available:true,active:null}),onChanged:(fn:any)=>{changed=fn;return()=>{}}},setup:{open(){}},orbMenu:{openSettings(){}},windowControls:{}}
 const v=render(<WelcomeScreen api={api} startup={{stage:'failed',code:'configuration_required'}} onProfile={()=>{}} onVisible={()=>{}}/>)
 await waitFor(()=>assert.ok(v.container.querySelector('[data-welcome-model]')))
 await act(async()=>changed({available:true,active:'sample'}))
 await waitFor(()=>assert.equal(v.container.querySelector('[data-welcome-model]'),null))
 assert.equal(v.container.innerHTML.includes('PRIVATE'),false,'no private name or portrait while an experience is active')
 v.unmount()
})

test('visor resizes its declarative armor and suspends canvas frames on reduced motion and unmount',async()=>{
 let change:any,scheduled=0,cancelled=0,raf=0
 const query={matches:false,addEventListener(_name:string,fn:any){change=fn},removeEventListener(){change=null}}
 const original=dom.window.HTMLCanvasElement.prototype.getContext
 dom.window.HTMLCanvasElement.prototype.getContext=(()=>({clearRect(){},beginPath(){},arc(){},stroke(){},fill(){},fillRect(){},createRadialGradient(){return{addColorStop(){}}}})) as any
 Object.assign(globalThis,{innerWidth:1200,innerHeight:900,getComputedStyle:dom.window.getComputedStyle.bind(dom.window),requestAnimationFrame:()=>{scheduled++;return ++raf},cancelAnimationFrame:()=>{cancelled++},matchMedia:()=>query})
 const api=hostApi({preferences:{enabled:true,motion:true,mode:'focus',hardware:true,ai:true,opacity:.8},hardware:{cpu:25,memoryUsed:2**30,memoryTotal:8*2**30,disk:30,updatedAt:Date.now()},ai:{backend:'connected',state:'idle',activated:true}})
 const v=render(<VisorApp api={api}/>);await waitFor(()=>assert.equal(v.container.querySelector('#cpu')?.textContent,'25%'));await waitFor(()=>assert.ok(scheduled>0))
 assert.equal(v.container.querySelector('#frame-right g')?.getAttribute('transform'),'translate(1200 0) scale(-1 1)')
 await act(async()=>{(globalThis as any).innerWidth=900;window.dispatchEvent(new dom.window.Event('resize'))});assert.equal(v.container.querySelector('#frame-right g')?.getAttribute('transform'),'translate(900 0) scale(-1 1)')
 await act(async()=>{query.matches=true;change()});assert.ok(v.container.querySelector('#visor')?.classList.contains('no-motion'));assert.ok(cancelled>0)
 const before=scheduled;await act(async()=>window.dispatchEvent(new dom.window.Event('visibilitychange')));assert.equal(scheduled,before)
 v.unmount();assert.equal(api.stopped,1);assert.equal(change,null);dom.window.HTMLCanvasElement.prototype.getContext=original;(globalThis as any).matchMedia=()=>media
})

test('release camera reports unavailable codecs once and tears down the React probe video',async()=>{
 const reports:any[]=[],pause=dom.window.HTMLMediaElement.prototype.pause,load=dom.window.HTMLMediaElement.prototype.load
 dom.window.HTMLMediaElement.prototype.pause=()=>{};dom.window.HTMLMediaElement.prototype.load=()=>{}
 const v=render(<ReleaseCameraApp api={{report:(value:any)=>reports.push(value)}}/>);await waitFor(()=>assert.deepEqual(reports,['chromium_codec_unavailable']));assert.equal(v.container.querySelector('video')?.getAttribute('src'),null);v.unmount();assert.deepEqual(reports,['chromium_codec_unavailable']);dom.window.HTMLMediaElement.prototype.pause=pause;dom.window.HTMLMediaElement.prototype.load=load
})

test('orb unread indicator follows host-owned conversation unread projection',async()=>{
 const {DesktopShell}=await import('../src/renderer/react/shell.tsx'),{createShellStore}=await import('../src/renderer/react/windows/store.ts')
 dom.window.HTMLMediaElement.prototype.pause=function(){}
 const store=createShellStore({unread:true} as any)
 const v=render(<DesktopShell store={store} api={{}} refs={{orb:React.createRef(),canvas:React.createRef(),video:React.createRef()}}/> )
 assert.equal((v.container.querySelector('#unread-indicator') as HTMLElement).hidden,false)
 await act(async()=>store.set({unread:false} as any))
 assert.equal((v.container.querySelector('#unread-indicator') as HTMLElement).hidden,true)
})

test('personal memory page labels only the reported engine and defaults to generic local memory', async()=>{
 for(const [engine,label] of [[undefined,'本机记忆'],['ledger','ledger'],['voicemem','voicemem'],['mem0','mem0'],['https://private.invalid?token=secret','本机记忆']]) {
  const api={request:async(query:any)=>query?.channel==='personal'?{personal:{engine,entries:[{state:'learned',recordedAt:'2026-10-28',memories:['note'],original:'source'}],next:null}}:boardPayload()}
  const v=render(<MemoryBoardApp api={api}/>);await waitFor(()=>assert.ok(v.getByText('hello')))
  fireEvent.click(v.getByText('本机记忆'));await waitFor(()=>assert.ok(v.getByText(`${label} · 本页 1 条`)))
  assert.doesNotMatch(v.container.textContent??'',/private\.invalid|secret/u)
  v.unmount()
 }
})

test('a task error already on the orb card switches language with the interface',async()=>{
 const {DesktopShell}=await import('../src/renderer/react/shell.tsx'),{createShellStore}=await import('../src/renderer/react/windows/store.ts')
 const {DesktopTheme}=await import('../src/renderer/react/theme.tsx'),{createTaskBannerController}=await import('../src/renderer/task-banner.mjs'),{setLanguage}=await import('../src/renderer/locale.mjs')
 dom.window.HTMLMediaElement.prototype.pause=function(){}
 let fire:any=null
 const banner=createTaskBannerController({send:()=>true,now:()=>0,schedule:(fn:any)=>{fire=fn;return 1},cancel:()=>{}})
 banner.connect()
 banner.receive({type:'executor.tasks',revision:1,active_project:'NearSide',tasks:[{work_id:'a',executor:'codex',project:'NearSide',title:'任务 a',phase:'working',summary:'正在验证',ts:1}]})
 banner.action('open');fire()
 const store=createShellStore({tasks:banner.state(),taskLayout:{taskHeightCss:120}} as any)
 const v=render(<DesktopTheme transparent><DesktopShell store={store} api={{}} refs={{orb:React.createRef(),canvas:React.createRef(),video:React.createRef()}}/></DesktopTheme>)
 try{
  const error=()=>v.container.querySelector('#task-banner [data-error]')?.textContent
  assert.equal(error(),'操作响应超时，请核对任务状态后重试。')
  await act(async()=>setLanguage('en'))
  assert.equal(error(),'The action timed out. Check the task status and try again.')
 }finally{setLanguage('zh-CN');v.unmount()}
})

test('a computer with nothing to grant skips the permissions step',async()=>{
 const view:any={profile:{assistantName:'NearSide',permissionsSeen:false,meetSeen:true,namesMigrated:true},defaultAvatar:'data:image/png;base64,',permissions:{microphone:'granted',screen:'not_required',accessibility:'not_required'}},apiHost=hostApi(view)
 const api={welcome:{get:async()=>view,onChanged:apiHost.onChanged,save:async()=>view},orbMenu:{openSettings(){}},windowControls:{}}
 const v=render(<WelcomeScreen api={api} startup={{stage:'ready'}} onProfile={()=>{}} onVisible={()=>{}}/>)
 await waitFor(()=>assert.equal(v.container.querySelector('#welcome-screen')?.hasAttribute('hidden'),true))
 v.unmount()
 const asks=render(<WelcomeScreen api={{...api,welcome:{...api.welcome,get:async()=>({...view,permissions:{...view.permissions,screen:'denied'}})}}} startup={{stage:'ready'}} onProfile={()=>{}} onVisible={()=>{}}/>)
 await waitFor(()=>assert.equal(asks.container.querySelector('.welcome-permissions')?.hasAttribute('hidden'),false))
 asks.unmount()
})
