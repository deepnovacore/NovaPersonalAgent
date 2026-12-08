import {bindExperienceController} from '../experience-controller.mjs'
import {withRuntimeNames,createNameMirror} from '../identity-names.mjs'
import {createAvatarMirror} from '../persona-avatar.mjs'
import {PERSONA_PORTRAITS} from './pet-clips'
import {onStillReady} from '../persona-stills.mjs'
import React,{createRef} from 'react'
import {createRoot} from 'react-dom/client'
import {flushSync} from 'react-dom'
import {PersonalController} from '../personal-controller.mjs'
import {DesktopTheme,ErrorBoundary} from './theme'
import {Workbench} from './workbench'

export type DesktopBridge=Record<string,any>
export type WorkbenchOptions={send:(frame:any)=>any;start:(options?:any)=>any;stop:()=>any;tasks:()=>any;taskAction?:(...args:any[])=>any;results:()=>any;api:DesktopBridge;applyPresentation?:(...args:any[])=>any;speakingLevel?:()=>number;onUnreadChange?:(count:number)=>void;onChange?:()=>void}
export class WorkbenchRuntime{
 controller:any
 experience:any
 revision=0
 listeners=new Set<()=>void>()
 chat=createRef<any>()
 detail=createRef<any>()
 executorFloat=createRef<any>()
 /** The desktop profile as stored; `identity` is what the UI shows. */
 private storedIdentity:any=null
 private shownIdentity:any=null
 private names:any
 private avatar:any
 companionForm:'pet'|'orb'='pet'
 startupValue:any=null
 executorFrame:any=null
 confirmation:{resolve:(answer:boolean)=>void}|null=null
 disposed=false
 constructor(public options:WorkbenchOptions){
  // Written synchronously, not from a React effect: main resizes the window as soon as the presentation IPC lands.
  this.controller=new PersonalController({...options,applyPresentation:options.applyPresentation,changed:()=>this.refresh(),presentationChanged:(mode:string,collapsed:boolean)=>{document.body.dataset.presentationMode=mode;document.body.dataset.personalCollapsed=String(collapsed)},confirmBuildSwitch:()=>new Promise<boolean>(resolve=>{this.confirmation={resolve};this.refresh()})})
  this.names=createNameMirror({controller:this.controller,save:options.api.welcome?.save})
  this.avatar=createAvatarMirror({controller:this.controller,adopt:options.api.welcome?.adoptAvatar?(image:string|null)=>options.api.welcome.adoptAvatar(image):undefined})
  this.experience=bindExperienceController(this.controller,options.api.experience,()=>this.refresh())
  // A portrait's first frame (Reduce Motion) arrives after the first draw; draw again when it does.
  onStillReady(()=>this.refresh())
 }
 subscribe=(listener:()=>void)=>{this.listeners.add(listener);return()=>{this.listeners.delete(listener)}}
 snapshot=()=>this.revision
 /** Keeps its reference while nothing visible changed, so effects may depend on it. */
 get identityValue(){
  const next=withRuntimeNames(this.storedIdentity,this.controller,PERSONA_PORTRAITS),shown=this.shownIdentity
  if(shown?.source===this.storedIdentity&&shown.value?.profile?.assistantName===next?.profile?.assistantName&&shown.value?.profile?.userName===next?.profile?.userName&&shown.value?.defaultAvatar===next?.defaultAvatar)return shown.value
  this.shownIdentity={source:this.storedIdentity,value:next}
  return next
 }
 set identityValue(value:any){this.storedIdentity=value}
 receiving=false
 frame:number|null=null
 timer:ReturnType<typeof setTimeout>|null=null
 flush=()=>{if(this.frame!==null)cancelAnimationFrame(this.frame);if(this.timer!==null)clearTimeout(this.timer);this.frame=this.timer=null;this.notify()}
 notify(){if(this.disposed)return;this.revision++;void this.names?.sync(this.storedIdentity);void this.avatar?.sync(this.storedIdentity);for(const listener of this.listeners)listener();this.options.onChange?.()}
 // Reply text and tool progress arrive faster than the display refreshes; their state lands at once and the render
 // follows once per frame. Every other frame renders immediately: a conversation switch, a first snapshot or an
 // executor revision must be on screen before the next input or frame is judged against it.
 // The timer covers a window whose animation frames are paused.
 refresh=()=>{if(this.disposed)return;if(!this.receiving)return this.flush();if(this.frame!==null||this.timer!==null)return;if(typeof requestAnimationFrame==='function')this.frame=requestAnimationFrame(this.flush);this.timer=setTimeout(this.flush,50)}
 confirm=(answer:boolean)=>{const pending=this.confirmation;this.confirmation=null;pending?.resolve(answer);this.refresh()}
 run=async(action:()=>any)=>{
  const c=this.controller
  try{c.error='';return await action()}
  catch(error:any){
   c.error=error.message==='version_conflict'?'内容已在其他操作中更新，请核对最新状态后重试。':error.message
   if(c.presentationMode==='background')void this.options.api.personal?.showPresentationError?.(c.error)
   if((error.refusal_code==='version_conflict'||error.refusal_code?.endsWith('_conflict')||/conflict|version/i.test(error.message))&&c.connected)void c.command('state').catch(()=>{})
   return undefined
  }finally{this.refresh()}
 }
 receive=(frame:any)=>{
  if(!this.experience.acceptBackend(frame))return
  this.receiving=frame.type==='caption'||frame.type==='conversation.tool'
  try{
   this.chat.current?.receive(frame,false)
   if(frame.type==='client.ready'){this.names.reconnected();this.avatar.reconnected();this.executorFrame=null;this.executorFloat.current?.reset()}
   if(frame.type==='executor.tasks')this.executorFrame=frame
   this.controller.receive(frame)
   if(frame.type==='computer_use')document.getElementById('personal-root')?.dispatchEvent(new CustomEvent('nova-computer-frame',{detail:frame}))
   this.detail.current?.receive(frame)
   this.refresh()
  }finally{this.receiving=false}
 }
}

/** The existing device engine sees the same lifecycle; React owns every workbench node. */
export function mountPersonalView(options:WorkbenchOptions){
 const host=document.getElementById('personal-root')
 if(!host)throw new Error('React personal-root host is missing')
 const runtime=new WorkbenchRuntime(options),root=createRoot(host)
 flushSync(()=>root.render(<DesktopTheme transparent><ErrorBoundary><Workbench runtime={runtime}/></ErrorBoundary></DesktopTheme>))
 const invoke=(type:string,value?:any)=>host.dispatchEvent(new CustomEvent(`nova-workbench-${type}`,{detail:value}))
 return {
  controller:runtime.controller,receive:runtime.receive,refresh:runtime.refresh,
  identity:(value:any)=>{runtime.identityValue=value;runtime.refresh()},
  setCompanionForm:(value:any)=>{runtime.companionForm=value==='orb'?'orb':'pet';runtime.refresh()},
  setOrb:(value:any)=>runtime.chat.current?.setOrb(value),
  setOrbLevel:(value:number)=>runtime.chat.current?.setOrbLevel(value),
  expand:()=>runtime.run(async()=>{await runtime.controller.setPresentation('workbench');if(runtime.controller.snapshot?.conversations?.items?.some((item:any)=>item.id==='chat:main'))await runtime.controller.home();runtime.chat.current?.reveal()}),
  openTask:(id:string)=>invoke('open-task',id),
  startup:(value:any)=>{runtime.startupValue=value;runtime.refresh()},
  dispose:()=>{if(runtime.frame!==null)cancelAnimationFrame(runtime.frame);if(runtime.timer!==null)clearTimeout(runtime.timer);runtime.disposed=true;runtime.experience.dispose();runtime.confirm(false);root.unmount();runtime.controller.disconnect();runtime.listeners.clear()},
 }
}
