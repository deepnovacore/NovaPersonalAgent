import React, {useEffect, useRef, useState} from 'react'
import {ShieldCheck, Mic, Monitor, Accessibility, ExternalLink} from 'lucide-react'
import {t,message,shown,currentLanguage} from '../../locale.mjs'
import {assistantNameIn,PERSONA_PRESETS,presetName,presetStoredName} from '../../persona-file.mjs'
import {personaPresetChosen} from '../../accent-tint.mjs'
import {startupMessage} from '../../startup-notice.mjs'
import {OrbDragGesture} from '../../drag-gesture.mjs'
import {CLIP_IDLE,CLIP_STAR,PERSONA_PORTRAITS} from '../pet-clips'
import {usePortrait} from '../use-portrait'
import {useHold} from '../use-hold'
import {KeyRound,Ticket,HardDriveDownload} from 'lucide-react'

export function WindowChrome({api}: any) {
 const gesture = useRef(new OrbDragGesture())
 const finish = (cancel = false) => { const result = cancel ? gesture.current.cancel() : gesture.current.finish(); if (result.active) api.windowDrag?.end() }
 return <><div className={`window-grip ${api.windowDrag?.native?'native-window-drag':''}`} aria-hidden="true"
 onPointerDown={e=>{if(e.button!==0||api.windowDrag?.native)return;gesture.current.start(e.clientX,e.clientY);e.currentTarget.setPointerCapture?.(e.pointerId);api.windowDrag?.start()}}
 onPointerMove={e=>{const d=gesture.current.move(e.clientX,e.clientY);if(d)api.windowDrag?.move(d.dx,d.dy)}} onPointerUp={()=>finish()} onPointerCancel={()=>finish(true)} onDoubleClick={()=>api.windowControls?.toggleMaximize?.()}/>
 <div className="window-controls" role="group" aria-label={t('窗口控制')}>{[['close','关闭窗口','关闭（藏到后台）','close'],['minimize','最小化','最小化','minimize'],['toggleMaximize','最大化或还原','最大化或还原','maximize']].map(([action,label,title,cls])=><button key={action} type="button" className={`window-control window-${cls}`} aria-label={t(label)} title={t(title)} onClick={()=>api.windowControls?.[action]?.()}/>)}</div></>
}
const permissions: any[] = [['microphone','麦克风','用于语音对话；不授权也可以打字聊天。',Mic],['screen','屏幕录制','用于查看电脑画面。使用电脑操作时，截图会发送给所用的视觉模型。',Monitor],['accessibility','辅助功能','用于点击、输入和滚动。操作电脑的每一步仍会先问你。',Accessibility]]
/** Statuses the user cannot (or need not) change here; a screen of only these has nothing to ask. */
const SETTLED=['granted','not_required','unsupported','restricted']
export const nothingToGrant=(value:any)=>permissions.every(([kind])=>SETTLED.includes(value?.[kind]))
const labels: any={granted:'已授权',denied:'未授权',restricted:'受系统限制',unknown:'暂时无法确认','not-determined':'尚未设置',unsupported:'当前系统不支持',not_required:'无需此系统授权'}
export function PermissionCards({api, value, onChange}:any) {
 const [busy,setBusy]=useState(''),[error,setError]=useState('')
 const run=async(kind:string)=>{if(busy)return;setBusy(kind);setError('');try{const next=kind==='refresh'?await api.get():await api.permission(kind);onChange(next)}catch{setError(message('无法打开系统设置，请手动前往隐私与安全性。'))}finally{setBusy('')}}
 // Permission rows keep the shared icon tile + copy + status aside shape. The
 // settings window adds page-scoped polish in settings.css; the welcome flow
 // keeps its own welcome.css treatment for the same markup.
 return <>
  {permissions.map(([kind,title,description,Icon])=>{const status=value?.[kind]??'unknown';return <article className="permission-row" key={kind}>
   <span className="permission-icon"><Icon/></span>
   <div className="permission-copy"><h3>{t(title)}</h3><p>{t(description)}</p></div>
   <div className="permission-aside">
    <span className="permission-state" data-status={status}>{t(labels[status]??labels.unknown)}</span>
    <button type="button" className="permission-settings" title={t('打开系统设置')} aria-label={t('设置{0}权限',t(title))} hidden={['granted','not_required','unsupported'].includes(status)} disabled={!!busy} onClick={()=>void run(kind)}><ExternalLink size={16} aria-hidden="true"/></button>
   </div>
  </article>})}
  <div className="permission-actions">
   <p className="permission-note">{t(['granted','not_required'].includes(value?.screen)&&['granted','not_required'].includes(value?.accessibility)?'系统权限已就绪。让助手操作电脑时，每一步仍会先问你。':'授权后助手可以操作这台电脑；每一步仍会先问你。')}</p>
   <button type="button" className="permission-refresh" aria-busy={busy==='refresh'} disabled={!!busy} onClick={()=>void run('refresh')}>{t('重新检查权限')}</button>
  </div>
  <p className="welcome-error" role="alert" hidden={!error}>{shown(error)}</p>
 </>
}
// The chest star lights at ~1.3 s and peaks at ~1.8 s; the screen fades from 1.4 s.
const ARRIVE_MS=1800
const reducedMotion=()=>typeof window==='undefined'?undefined:window.matchMedia?.('(prefers-reduced-motion: reduce)')
function useReducedMotion(){
 const [reduced,setReduced]=useState(()=>!!reducedMotion()?.matches)
 useEffect(()=>{const query=reducedMotion();if(!query)return;const update=()=>setReduced(query.matches);update();query.addEventListener?.('change',update);return()=>query.removeEventListener?.('change',update)},[])
 return reduced
}
/** First screen, as on the phone: meet the assistant, pick one of the four characters, rename it in place. */
function MeetStep({view,onDone}:{view:any,onDone:(patch:any)=>Promise<void>}){
 const language=currentLanguage()==='en'?'en':'zh-CN'
 const [preset,setPreset]=useState<string>(()=>PERSONA_PRESETS.some(p=>p.id===view?.profile?.preset)?view.profile.preset:'nova'),[name,setName]=useState<string>(()=>assistantNameIn(view?.profile?.assistantName,language)),[editing,setEditing]=useState(false),[busy,setBusy]=useState(false),before=useRef('')
 const portrait=usePortrait()
 const choose=(id:string)=>{const item=PERSONA_PRESETS.find(p=>p.id===id)??PERSONA_PRESETS[0];setPreset(id);setName(presetName(item,language))}
 const chosen=PERSONA_PRESETS.find(p=>p.id===preset)??PERSONA_PRESETS[0],shownName=name.trim()||presetName(chosen,language)
 const start=async()=>{if(busy)return;setBusy(true);try{
  // The default name is stored as NearSide so it follows the interface language, like the phone.
  const stored=shownName===presetName(chosen,language)?presetStoredName(chosen,language):shownName
  personaPresetChosen(preset)
  await onDone({assistantName:stored,preset,meetSeen:true})
 }finally{setBusy(false)}}
 return <div className="welcome-meet" data-welcome-meet="">
  <img className="welcome-meet-portrait" src={portrait(PERSONA_PORTRAITS[preset]??PERSONA_PORTRAITS.nova)} alt={t('{0} 的头像',shownName)}/>
  {editing?<input className="welcome-meet-name" aria-label={t('编辑名字')} autoFocus maxLength={40} value={name} onChange={e=>setName(e.target.value)} onBlur={()=>setEditing(false)} onKeyDown={e=>{if(e.key==='Escape')setName(before.current);if(e.key==='Enter'||e.key==='Escape')setEditing(false)}}/>
   :<h1><button type="button" className="welcome-meet-hello" title={t('编辑名字')} onClick={()=>{before.current=name;setEditing(true)}}>{t('你好，我是{0}',shownName)}</button></h1>}
  <div className="welcome-meet-presets" role="radiogroup" aria-label={t('先认识一下')}>{PERSONA_PRESETS.map(item=><button type="button" role="radio" aria-checked={item.id===preset} key={item.id} className="welcome-meet-preset" onClick={()=>choose(item.id)}><img src={portrait(PERSONA_PORTRAITS[item.id])} alt=""/><span>{presetName(item,language)}</span></button>)}</div>
  <button type="button" className="welcome-primary" data-welcome-start="" disabled={busy} onClick={()=>void start()}>{t('开始')}</button>
 </div>
}
/** No model can answer yet: the same four ways in as on the phone. The experience code shows once revealed here,
 * by holding the title for five seconds (codes come from official events, which say so), and then leads. */
function ModelStep({api,experience,canReveal,onSkip}:{api:any,experience:boolean,canReveal:boolean,onSkip:()=>void}){
 const hold=useHold(canReveal?()=>{void Promise.resolve(api.experience?.reveal?.()).catch(()=>{}).finally(()=>api.orbMenu.openSettings('experience'))}:null)
 const rows:[string,string,string,React.ComponentType<any>,()=>void][]=[
  ...(experience?[['code','输入体验码','免费云端模型 · 推荐',Ticket,()=>api.orbMenu.openSettings('experience')] as [string,string,string,React.ComponentType<any>,()=>void]]:[]),
  ['key','用自己的 API key','DeepSeek、通义千问、豆包都行，语音可以一起配',KeyRound,()=>api.setup?.open?.()],
  ...(api.welcome?.localModels?[['local','下载本地模型','在这台电脑上运行，不联网也能聊',HardDriveDownload,()=>api.orbMenu.openSettings('local-models')] as [string,string,string,React.ComponentType<any>,()=>void]]:[]),
 ]
 return <div className="welcome-model" data-welcome-model="">
  <h1 data-welcome-model-title="" {...hold}>{t('接一个模型')}</h1>
  {experience&&<p className="welcome-lead">{t('没想好就先用体验码')}</p>}
  <div className="welcome-model-choices">{rows.map(([id,title,detail,Icon,open],index)=><button type="button" key={id} className="welcome-model-choice" data-recommended={index===0&&experience?'':undefined} data-choice={id} onClick={open}><span className="welcome-model-icon" aria-hidden="true"><Icon size={18}/></span><span className="welcome-model-text"><strong>{t(title)}</strong><span>{t(detail)}</span></span></button>)}</div>
  <button type="button" className="welcome-quiet" data-welcome-later="" onClick={onSkip}>{t('先跳过')}</button>
 </div>
}
export function WelcomeScreen({api,startup,onProfile,onVisible}:any) {
 const [view,setView]=useState<any>(null),[entered,setEntered]=useState(false),[skip,setSkip]=useState(false),[error,setError]=useState(false),[busy,setBusy]=useState(false)
 const enteredRef=useRef(entered);enteredRef.current=entered
 const alive=useRef(true),profileCallback=useRef(onProfile),visibleCallback=useRef(onVisible);profileCallback.current=onProfile;visibleCallback.current=onVisible
 const accept=(next:any)=>{if(!alive.current)return;setView(next);setError(false);profileCallback.current(next)}
 const load=()=>api.welcome?.get().then(accept).catch(()=>{if(alive.current)setError(true)})
 useEffect(()=>{alive.current=true;void load();const stop=api.welcome?.onChanged(accept);const focus=()=>{if(!enteredRef.current)void load()};window.addEventListener('focus',focus);return()=>{alive.current=false;stop?.();window.removeEventListener('focus',focus)}},[api])
 const stage=skip?'ready':startup?.stage??'configuration'
 // Meeting the assistant needs nothing from the backend, so it shows as soon as the local profile is read; only a
 // fresh profile meets it (someone who already went through the old welcome is not asked again).
 const needsModel=startup?.stage==='failed'&&startup?.code==='configuration_required'
 const [experience,setExperience]=useState(false),[revealed,setRevealed]=useState(false),[inExperience,setInExperience]=useState<boolean|null>(null),[listSettled,setListSettled]=useState(false)
 // An experience Space carries a sample persona: while one is active this screen shows no private name or portrait, and
 // activating one (from the experience-code step) is a model to talk to, so the step is done.
 useEffect(()=>{let live=true
  const take=(value:any,changed:boolean)=>{if(!live)return;setExperience(value?.available===true);if(value&&'revealed' in value)setRevealed(value.revealed===true);const active=Boolean(value?.active);setInExperience(active);if(active&&changed)setSkip(true)}
  // Until the list answers, the screen treats the Space as an experience one: no private name or portrait flashes first.
  if(!api.experience?.list){setInExperience(false);setListSettled(true)}
  // A list that fails keeps the sample-persona view: an experience Space may be active, and its user's names stay hidden.
  else api.experience.list().then((value:any)=>take(value,false)).catch(()=>{}).finally(()=>{if(live)setListSettled(true)})
  const stop=api.experience?.onChanged?.((value:any)=>take(value,true))
  return()=>{live=false;stop?.()}},[api])
 // Whether this profile meets the assistant is decided once, from the profile as first read: a later save (the name
 // mirror marking names as migrated) must not pull the screen away mid-choice. The meeting shows the profile's own
 // name, so it waits for the experience state and is skipped unless this is the ordinary Space.
 const fresh=useRef<boolean|null>(null)
 if(fresh.current===null&&view)fresh.current=!view.profile.meetSeen&&!view.profile.permissionsSeen&&!view.profile.namesMigrated
 const base=entered||!api.welcome?'chat':view&&fresh.current&&!view.profile.meetSeen&&!skip&&!listSettled?'loading':view&&fresh.current&&!view.profile.meetSeen&&!skip&&inExperience===false?'meet':needsModel&&!skip?'model':stage==='failed'?'failed':stage!=='ready'||!view?'loading':view.profile.permissionsSeen||nothingToGrant(view.permissions)?'chat':'permissions'
 // The default NearSide loops its idle portrait while the workbench starts and
 // keeps it as the screen fades into the next step. A custom
 // avatar, reduced motion or a clip that cannot load keeps the still portrait
 // and the progress ring. Only someone who saw the idle clip waits for the star.
 const still=useReducedMotion(),[arrived,setArrived]=useState(false),[waited,setWaited]=useState(false),[broken,setBroken]=useState(false)
 // The idle clip is NearSide's own: another character shows its portrait instead, as it does everywhere else.
 const picked=inExperience===false&&view?.profile.preset&&view.profile.preset!=='nova'&&PERSONA_PORTRAITS[view.profile.preset]?view.profile.preset:null,portraitOf=usePortrait()
 const clip=!!view&&(inExperience!==false||!view.profile.avatar)&&!picked&&!still&&!broken
 useEffect(()=>{if(base==='failed')setWaited(false)},[base])
 const arriving=!entered&&clip&&waited&&!arrived&&(base==='chat'||base==='permissions')
 const phase=arriving?'arriving':base
 useEffect(()=>{if(!arriving)return;const timer=setTimeout(()=>setArrived(true),ARRIVE_MS);return()=>clearTimeout(timer)},[arriving])
 useEffect(()=>{if(clip&&base==='loading')new window.Image().src=CLIP_STAR},[clip,base])
 useEffect(()=>{visibleCallback.current(phase!=='chat');if(phase==='chat')setEntered(true)},[phase])
 const playing=clip&&(phase==='loading'||phase==='arriving')
 const status=phase==='arriving'?t('准备好了'):startupMessage({...startup,stage})
 return <section id="welcome-screen" className="welcome-screen" hidden={phase==='chat'} data-phase={phase} data-next={arriving?base:undefined} aria-label={t('开始使用 NearSide')}><WindowChrome api={api}/><div className="welcome-loading" hidden={phase==='permissions'||phase==='meet'||phase==='model'}><div className="welcome-portrait" data-clip={playing?'':undefined} data-stage={playing?stage:undefined}><span className="welcome-spinner" data-stage={stage} role="progressbar" aria-label={t('正在准备工作台')} hidden={phase==='failed'}/><img data-welcome-avatar="" src={playing?(phase==='arriving'?CLIP_STAR:CLIP_IDLE):(inExperience!==false?undefined:view?.profile.avatar)??(picked?portraitOf(PERSONA_PORTRAITS[picked]):view?.defaultAvatar)} alt={t('助手头像')} onLoad={e=>{if(playing&&phase==='loading'&&e.currentTarget.src===CLIP_IDLE)setWaited(true)}} onError={()=>{if(playing)setBroken(true)}}/></div><h1 data-welcome-name="">{assistantNameIn(inExperience!==false?undefined:view?.profile.assistantName,currentLanguage())}</h1><p data-welcome-status="" role="status" aria-live="polite" data-stage={stage} hidden={!status}>{status}</p><div className="welcome-actions" hidden={phase!=='failed'}><button type="button" className="welcome-primary" data-welcome-settings="" hidden={phase!=='failed'} onClick={()=>api.orbMenu.openSettings()}>{t('打开设置')}</button><button type="button" className="welcome-quiet" data-welcome-skip="" hidden={phase!=='failed'} onClick={()=>setSkip(true)}>{t('先完成欢迎设置')}</button></div></div>{phase==='meet'&&<MeetStep view={view} onDone={async patch=>{try{accept(await api.welcome.save(patch))}catch{setError(true)}}}/>}{phase==='model'&&<ModelStep api={api} experience={experience&&revealed} canReveal={experience&&!revealed} onSkip={()=>setSkip(true)}/>}<div className="welcome-permissions" hidden={phase!=='permissions'}><div className="welcome-hero" aria-hidden="true"><ShieldCheck/></div><p className="welcome-eyebrow">{t('开始之前')}</p><h1>{t('让{0}按你的选择工作',assistantNameIn(inExperience!==false?undefined:view?.profile.assistantName,currentLanguage()))}</h1><p className="welcome-lead">{t('选择要开放的权限。你可以随时在设置中调整，也可以稍后再说。')}</p><div data-permission-cards=""><PermissionCards api={api.welcome} value={view?.permissions} onChange={accept}/></div><p className="welcome-footnote">{t('授权屏幕录制后可能需要重启应用。')}</p><button type="button" className="welcome-primary" data-permission-continue="" disabled={busy} onClick={async()=>{if(busy)return;setBusy(true);try{accept(await api.welcome.save({permissionsSeen:true}))}catch{setError(true)}finally{setBusy(false)}}}>{t('继续')}</button></div><div data-welcome-error="" className="welcome-error" role="alert" hidden={!error}>{t('暂时无法读取或保存设置，请重试。')}</div><button type="button" data-welcome-reload="" className="welcome-reload" hidden={!error} onClick={()=>void load()}>{t('重新读取设置')}</button><button type="button" hidden={!error} onClick={()=>setEntered(true)}>{t('暂时跳过欢迎设置')}</button></section>
}
