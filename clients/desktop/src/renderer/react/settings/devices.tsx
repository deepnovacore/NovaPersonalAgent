import React,{createContext,useCallback,useContext,useEffect,useRef,useState} from 'react'
import {Button,Dialog,TextField} from '@radix-ui/themes'
import {ChevronLeft,ChevronRight,Cloud,Monitor,Smartphone,Tablet} from 'lucide-react'
import {message,shown,t} from '../../locale.mjs'
import {JoinConflicts,type JoinConflict,type JoinSide} from './join-conflicts'

// Settings › Devices (board C: Solo, Main, AddDevice). Every device keeps the whole Space; the memory worker owns it and
// answers through `space.action` (13 §6). Same flow and wording as the phone's devices_page.dart and sync_pages.dart.

type Space={action(input:Record<string,unknown>):Promise<any>}
/** The assistant's own name in every line that mentions it (NearSide by default). */
const NameContext=createContext('NearSide')
type Status={mode:'local'|'synced',device?:string,hub?:string,members?:string[],health?:string,lastSynced?:string|null,owner?:{preference:string,extractionPreference?:string,extraction?:string|null,all:string|null},extractionOff?:string[],extractionReasons?:Record<string,string>,memoryReason?:string|null,seen?:Record<string,{at:string,kind:string|null}>,names?:Record<string,{name:string,model:string}>,syncError?:string|null,hubOutdated?:string[],recoveryCode?:string,error?:string,memoryLearning?:boolean,available?:boolean,unavailable?:string}
/** A message kept as data (locale.mjs): it reads in the language current when shown. */
type Note=any

/**
 * The encrypted server this build syncs through (board official-hub-1205), set by the release build; empty in source
 * builds. A server the user picked under Advanced wins; tests set both.
 */
declare const __NOVA_HUB_URL__:string|undefined
/** One spelling of an address: the worker stores a Space's hub without the trailing slash. */
const bare=(url:string)=>url.trim().replace(/\/+$/u,'')
export const DEVICE_HUB={configured:bare(typeof __NOVA_HUB_URL__==='string'?__NOVA_HUB_URL__:''),key:'nova.sync.hub'}
const pickedHub=()=>{try{return localStorage.getItem(DEVICE_HUB.key)??''}catch{return ''}}
const chosenHub=()=>pickedHub()||DEVICE_HUB.configured
const hubName=(url:string)=>url&&bare(url)===DEVICE_HUB.configured?t('加密服务器'):url
/** Polling cadence; tests shorten it. */
export const DEVICE_TIMING={poll:2000,invite:10*60_000,refresh:30_000,copied:2000}

/** "5 分钟前" / "3 天前" from a member's last contact with the hub. */
export function lastOnline(at:string|undefined,now=Date.now()):string{
 const time=at?Date.parse(at):NaN
 if(!Number.isFinite(time))return t('还没联系过')
 const minutes=Math.max(0,Math.floor((now-time)/60_000))
 if(minutes<1)return t('刚刚')
 if(minutes<60)return t('{0} 分钟前',minutes)
 const hours=Math.floor(minutes/60)
 if(hours<24)return t('{0} 小时前',hours)
 return t('{0} 天前',Math.floor(hours/24))
}

const shortId=(device:string)=>device.slice(0,4).toUpperCase()
const givenName=(status:Status,device:string)=>status.names?.[device]?.name??t('设备 {0}',shortId(device))
/** The shortest upper-cased id prefix, four characters at least, that tells `devices` apart (runtime `distinctNames`). */
function shortIds(devices:string[]):Map<string,string>{
 const longest=Math.max(...devices.map(d=>d.length))
 for(let k=4;k<=longest;k++){const ids=devices.map(d=>d.slice(0,k).toUpperCase());if(new Set(ids).size===ids.length)return new Map(devices.map((d,i)=>[d,ids[i]!]))}
 return new Map(devices.map(d=>[d,d]))
}
/** A member's name; members with one name ("Mac"), this computer among them, each get a short id after it, as "@" and the task cards show them. */
/** Why a device cannot sort memories, from its `device.<id>` entry's reason code (runtime settings-sync.ts). */
const extractionOffLabel=(name:string,reason:string|null|undefined)=>reason==='no_memory_key'?t('{0}（还没配记忆用的模型 key）',name)
  :reason==='memory_off'?t('{0}（记忆已关闭）',name):reason==='memory_remote'?t('{0}（记忆在远程服务上）',name)
  :reason==='memory_config'?t('{0}（记忆设置有误）',name):t('{0}（整理不了记忆）',name)
const nameOf=(status:Status,device:string)=>{
 const name=givenName(status,device),members=status.members??[]
 if(!members.includes(device))return name
 const group=members.filter(other=>givenName(status,other).toLowerCase()===name.toLowerCase())
 return group.length>1?`${name} (${shortIds(group).get(device)})`:name
}
function DeviceIcon({status,device}:{status:Status,device:string}){
 const model=status.names?.[device]?.model??'',kind=device===status.device?'desktop':status.seen?.[device]?.kind
 const Icon=/ipad|tablet/i.test(model)?Tablet:kind==='phone'||/iphone|android|phone/i.test(model)?Smartphone:Monitor
 return <Icon className="device-icon" size={22} aria-hidden="true"/>
}
/** Six digits as "482 913", read aloud as two groups. */
const digits=(code:string)=>code.replace(/^(\d{3})(\d{3})$/u,'$1 $2')
/** The recovery code in groups of four. */
const groups=(code:string)=>code.replace(/[\s-]/gu,'').match(/.{1,4}/gu)?.join('-')??code
const UNAVAILABLE={error:'space_unavailable'}
/** Set while mounted: an answer that lands after the view is gone changes nothing. */
function useAlive(){const alive=useRef(true);useEffect(()=>{alive.current=true;return()=>{alive.current=false}},[]);return alive}
/** A refusal in words. `rate_limited` says how long the hub asked to wait (its Retry-After), else a minute. */
export const failure=({error:code,retryAfter}:{error:string,retryAfter?:unknown}):Note=>{
 if(code==='unreachable')return message('连不上同步服务器，联网后再试')
 if(code==='rate_limited'){
  const wait=typeof retryAfter==='number'&&Number.isFinite(retryAfter)&&retryAfter>0?Math.ceil(retryAfter):60
  return wait<60?message('操作太频繁，请 {0} 秒后再试',String(wait)):message('操作太频繁，请 {0} 分钟后再试',String(Math.ceil(wait/60)))
 }
 return message('没能完成（{0}）',code)
}

/** Copies `text` and says so on the button for a moment. */
function CopyButton({text,id,children}:{text:string,id?:string,children:React.ReactNode}){
 const [done,setDone]=useState<Note|null>(null)
 useEffect(()=>{if(done===null)return;const timer=setTimeout(()=>setDone(null),DEVICE_TIMING.copied);return()=>clearTimeout(timer)},[done])
 const copy=async()=>{try{await navigator.clipboard.writeText(text);setDone(message('已复制'))}catch{setDone(message('复制失败'))}}
 return <Button id={id} variant="outline" color="gray" onClick={()=>void copy()} aria-live="polite">{done===null?children:shown(done)}</Button>
}

/** `experienceActive` is null while the experience state is still being read: nothing about devices shows yet. */
export function DevicesPanel({space,experienceActive=false,assistantName='NearSide'}:{space?:Space,experienceActive?:boolean|null,assistantName?:string}){
 return <NameContext.Provider value={assistantName}><DevicesBody space={space} experienceActive={experienceActive}/></NameContext.Provider>
}
function DevicesBody({space,experienceActive=false}:{space?:Space,experienceActive?:boolean|null}){
 const name=useContext(NameContext)
 const [status,setStatus]=useState<Status|null>(null),[error,setError]=useState<Note|null>(null),[page,setPage]=useState<'main'|'server'>('main'),[dialog,setDialog]=useState<'add'|'join'|'recovery'|null>(null),[removing,setRemoving]=useState<string|null>(null),[busy,setBusy]=useState(false)
 const alive=useAlive(),own=experienceActive===false
 const refresh=useCallback(async()=>{if(!space||!own)return;const next=await space.action({action:'status'}).catch(()=>UNAVAILABLE);if(alive.current)setStatus(next)},[space,own,alive])
 useEffect(()=>{void refresh();const timer=setInterval(()=>void refresh(),DEVICE_TIMING.refresh);return()=>clearInterval(timer)},[refresh])
 const act=async(input:Record<string,unknown>)=>{setBusy(true);setError(null);try{const next=await space!.action(input).catch(()=>UNAVAILABLE);if(!alive.current)return null;if(typeof next?.error==='string'){setError(failure(next));return null}if(next.mode)setStatus(next);return next}finally{if(alive.current)setBusy(false)}}
 const closed=()=>{setDialog(null);void refresh()}
 const section=(...children:React.ReactNode[])=><section className="setting-section devices-section" id="devices-section">{children}</section>
 const notice=(text:string)=>section(<h2 key="h">{t('设备')}</h2>,<p key="p" className="hint" role="status">{text}</p>)
 const body=(()=>{
  // An experience persona's Space stays on this computer (体验码); the Space here is the user's own.
  if(experienceActive===null)return notice(t('正在读取…'))
  if(experienceActive)return notice(t('体验空间只在这台电脑上，不能连接其他设备。回到「我的空间」后再来这里添加设备。'))
  // No answer at all: the backend is not running. An answer with an error: it runs, but its ledger could not open.
  if(!space||status?.error===UNAVAILABLE.error)return notice(t('{0}启动后才能管理设备。',name))
  if(status?.error)return notice(t('这台电脑的本地数据没能打开（{0}），暂时不能同步和管理设备。',status.error))
  // A ledger that runs but could not open (a damaged ledger.json answers {mode:'local',available:false}): adding or
  // joining a device would fail, so say why instead of offering it.
  if(status?.mode==='local'&&status.available===false)return notice(t('这台电脑的本地数据没能打开（{0}），暂时不能同步和管理设备。',status.unavailable??'ledger_unavailable'))
  if(status===null)return notice(t('正在读取…'))
  if(status.mode!=='synced'&&page==='server')return <ServerPage space={space} onBack={()=>setPage('main')}/>
  if(status.mode!=='synced')return <section className="setting-section devices-section" id="devices-section">
   <h2>{t('设备')}</h2>
   <div className="devices-solo">
    <span className="devices-solo-icon" aria-hidden="true"><Monitor size={28}/></span>
    <div><strong>{t('{0}现在只在这台电脑上',name)}</strong><p>{t('加上手机或另一台电脑后，记忆、对话和设置会在它们之间同步。任何一台关机，其他设备照常用。')}</p></div>
   </div>
   <div className="devices-actions"><Button id="devices-add" size="2" variant="soft" className="soft" onClick={()=>{if(chosenHub())setDialog('add');else setPage('server')}}>{t('添加设备')}</Button><Button id="devices-join" size="2" variant="outline" color="gray" onClick={()=>setDialog('join')}>{t('加入已有的 Space…')}</Button></div>
   <div className="devices-card devices-rows"><ServerRow hub={chosenHub()} onOpen={()=>setPage('server')}/></div>
  </section>
  const members=status.members??[],self=status.device!,others=members.filter(d=>d!==self)
  if(page==='server')return <section className="setting-section devices-section" id="devices-section">
   <button type="button" className="devices-back" onClick={()=>setPage('main')}><ChevronLeft size={16} aria-hidden="true"/>{t('设备')}</button>
   <h2>{t('同步服务器')}</h2>
   <div className="devices-card devices-rows"><div className="devices-row"><span className="device-copy"><span id="devices-hub">{hubName(status.hub??'')}</span>{status.lastSynced&&<small>{t('上次同步 {0}',lastOnline(status.lastSynced))}</small>}</span></div></div>
   <p className="hint">{t('服务器只存加密后的内容和设备公钥，读不到你的记忆和对话。要换服务器，先离开这个 Space，再用新服务器重新添加设备。')}</p>
   {/* The last member deletes the server's copy as it goes; with others still in the Space it can only leave. */}
   {(status.members?.length??0)<=1
    ?<LeaveSpace erase onLeave={async()=>{if(await act({action:'erase'}))setPage('main')}} busy={busy}/>
    :<><LeaveSpace onLeave={async()=>{if(await act({action:'leave'}))setPage('main')}} busy={busy}/><p className="hint">{t('要删除服务器上的数据，先移除其他设备。')}</p></>}
   {error&&<p className="devices-error" role="alert">{shown(error)}</p>}
  </section>
  const owners=[{work:'extraction' as const,label:t('记忆整理'),hint:t('整理对话里的记忆'),now:status.owner?.extraction,preference:status.owner?.extractionPreference??'auto'},{work:'all' as const,label:t('定时任务'),hint:t('定时任务、日记和新闻'),now:status.owner?.all,preference:status.owner?.preference??'auto'}]
  const lastSynced=status.lastSynced?Date.parse(status.lastSynced):NaN,offlineHours=status.health==='offline'&&Number.isFinite(lastSynced)?Math.floor((Date.now()-lastSynced)/3_600_000):0
  return <section className="setting-section devices-section" id="devices-section">
   <div className="devices-head"><h2>{t('设备')}</h2><Button id="devices-add" size="2" variant="soft" className="soft" onClick={()=>setDialog('add')}>{t('添加设备')}</Button></div>
   {status.recoveryCode&&<div className="devices-card devices-rows devices-recovery-card"><div className="devices-row"><span className="device-copy"><strong>{t('保存恢复码')}</strong><small>{t('所有设备都丢了时，用它找回这个 Space。')}</small></span><Button id="devices-recovery-open" size="2" variant="soft" className="soft" onClick={()=>setDialog('recovery')}>{t('查看并保存')}</Button></div></div>}
   {status.memoryLearning===false&&<p className="hint" role="status">{status.memoryReason==='no_memory_key'?t('这台电脑还没配记忆用的模型 key：记忆照常同步，但新记忆不在这里整理。'):t('这台电脑没有启用本地记忆学习：记忆照常同步，但新记忆不在这里整理。')}</p>}
   {(status.hubOutdated?.length??0)>0&&<p className="hint" role="status">{t('加密服务器版本较旧：手机的原料和电脑整理的朝暮、画像暂时不能在设备之间同步，其余照常。')}</p>}
   {status.available===false&&<p className="devices-warning" role="status">{t('这台电脑的本地数据没能打开（{0}），暂时不能同步。',status.unavailable??'ledger_unavailable')}</p>}
   {offlineHours>=1&&<p className="devices-warning" role="status">{t('连不上同步服务器（已 {0} 小时）。这台电脑照常可用，联网后自动补上。',offlineHours)}</p>}
   <ul className="devices-card devices-list" aria-label={t('这个 Space 的设备')}>
    {[self,...others].map(device=><li key={device} className="device-row" data-device={device}>
     <DeviceIcon status={status} device={device}/>
     <span className="device-copy"><strong>{nameOf(status,device)}</strong><small>{device===self?t('这台电脑'):lastOnline(status.seen?.[device]?.at)}</small></span>
     {device!==self&&<button type="button" className="device-remove destructive" disabled={busy} onClick={()=>setRemoving(device)}>{t('移除')}</button>}
    </li>)}
   </ul>
   <div className="devices-card devices-rows">
    {/* Alone again with a choice of a removed device: still shown, so it can go back to 自动. */}
    {owners.filter(({preference})=>others.length>0||preference!=='auto'&&!members.includes(preference)).map(({work,label,hint,now,preference})=><label key={work} className="devices-row" htmlFor={`devices-owner-${work}`}>
     <span className="device-copy"><span>{label}</span><small>{hint}</small></span>
     <select id={`devices-owner-${work}`} value={preference} disabled={busy} onChange={event=>void act({action:'owner',work,preference:event.target.value})}>
      <option value="auto">{preference==='auto'&&now?t('自动 · {0}',nameOf(status,now)):t('自动')}</option>
      {[self,...others].map(device=>{const off=work==='extraction'&&((status.extractionOff??[]).includes(device)||device===self&&status.memoryLearning===false);return <option key={device} value={device} disabled={off}>{off?extractionOffLabel(nameOf(status,device),device===self&&status.memoryLearning===false?status.memoryReason:status.extractionReasons?.[device]):nameOf(status,device)}</option>})}
      {/* A choice of a device removed since: shown as such, so picking 自动 or another device is a change. */}
      {preference!=='auto'&&!members.includes(preference)&&<option value={preference} disabled>{t('{0}（已移除）',nameOf(status,preference))}</option>}
     </select>
    </label>)}
    <ServerRow hub={status.hub??''} onOpen={()=>{setError(null);setPage('server')}}/>
   </div>
   {error&&<p className="devices-error" role="alert">{shown(error)}</p>}
   <Dialog.Root open={removing!==null} onOpenChange={open=>{if(!open)setRemoving(null)}}>
    <Dialog.Content maxWidth="420px" className="devices-dialog">
     <Dialog.Title>{t('移除 {0}？',removing?nameOf(status,removing):'')}</Dialog.Title>
     <Dialog.Description size="2">{t('移除后它读不到新的内容，不能撤销。它之前拿到过模型密钥和连接器授权，建议之后换掉。')}</Dialog.Description>
     <div className="devices-dialog-actions"><Dialog.Close><Button variant="soft" color="gray">{t('取消')}</Button></Dialog.Close><Button id="devices-remove-confirm" color="red" className="destructive" disabled={busy} onClick={async()=>{const device=removing!;setRemoving(null);await act({action:'remove',device})}}>{t('移除')}</Button></div>
    </Dialog.Content>
   </Dialog.Root>
  </section>
 })()
 // One place for the dialogs whichever state the page shows: syncing starts mid-flow and must not remount them.
 return <>{body}{own&&space&&dialog==='add'&&<AddDevice space={space} first={status?.mode!=='synced'} onCreated={refresh} onClose={closed}/>}{own&&space&&dialog==='recovery'&&status?.recoveryCode&&<RecoveryDialog space={space} code={status.recoveryCode} onClose={closed}/>}{own&&space&&dialog==='join'&&<JoinSpace space={space} onClose={closed}/>}</>
}

function ServerRow({hub,onOpen}:{hub:string,onOpen:()=>void}){
 return <button type="button" id="devices-server" className="devices-row" onClick={onOpen}><span className="device-copy"><span>{t('同步服务器')}</span></span><span className="devices-value">{hubName(hub)}</span><ChevronRight size={14} aria-hidden="true"/></button>
}

/** Board official-hub-1205 A⑥ before sync is on: the encrypted server, or one the user runs, kept once it answers. */
export function ServerPage({space,onBack}:{space:Space,onBack:()=>void}){
 const name=useContext(NameContext)
 const [own,setOwn]=useState(Boolean(pickedHub())||!DEVICE_HUB.configured),[url,setUrl]=useState(pickedHub()),[check,setCheck]=useState<'idle'|'checking'|'ok'|'failed'>('idle')
 const alive=useAlive(),ticket=useRef(0)
 const pick=(value:string|null)=>{try{if(value===null)localStorage.removeItem(DEVICE_HUB.key);else localStorage.setItem(DEVICE_HUB.key,value)}catch{/* Not kept: the default stands. */}}
 const save=async()=>{
  const value=bare(url),mine=++ticket.current
  // An emptied field forgets the address kept before.
  if(!value){setCheck('idle');pick(null);return}
  setCheck('checking')
  // The worker asks: this page's CSP allows no network.
  const r=await space.action({action:'probe',hubUrl:value}).catch(()=>null)
  // Switched back to the default, or checked again, while this one was out: it changes nothing.
  if(mine!==ticket.current)return
  const ok=r?.reachable===true
  if(ok)pick(value)
  if(alive.current)setCheck(ok?'ok':'failed')
 }
 // Going back with the field still focused: the typed address is checked and kept before the list reads it, so
 // "Add device" right after uses it.
 const back=async()=>{if(own)await save();onBack()}
 return <section className="setting-section devices-section" id="devices-section">
  <button type="button" className="devices-back" onClick={()=>void back()}><ChevronLeft size={16} aria-hidden="true"/>{t('设备')}</button>
  <h2>{t('同步服务器')}</h2>
  <div className="devices-card devices-rows">
   <label className="devices-row"><input type="radio" id="devices-server-default" name="devices-server" checked={!own} disabled={!DEVICE_HUB.configured} onChange={()=>{ticket.current++;setOwn(false);setCheck('idle');pick(null)}}/><span className="device-copy"><span>{t('加密服务器')}</span><small>{DEVICE_HUB.configured?t('默认 · 支持后台同步和通知'):t('这个版本没有内置')}</small></span></label>
   <label className="devices-row"><input type="radio" id="devices-server-own" name="devices-server" checked={own} onChange={()=>setOwn(true)}/><span className="device-copy"><span>{t('自己的服务器')}</span><small>{t('部署 relay 后填地址')}</small></span></label>
   {own&&<div className="devices-row devices-server-field"><TextField.Root id="devices-hub-url" size="2" placeholder="https://" value={url} onChange={event=>{setUrl(event.target.value);setCheck('idle')}} onBlur={()=>void save()} onKeyDown={event=>{if(event.key==='Enter')void save()}}/>
    {check==='checking'&&<small role="status">{t('正在检查…')}</small>}
    {check==='ok'&&<small className="devices-ok" role="status">{t('✓ 可以连接')}{DEVICE_HUB.configured&&<><br/>{t('后台同步和通知只在加密服务器上可用')}</>}</small>}
    {check==='failed'&&<small className="devices-error" role="alert">{t('连不上，或者这不是{0}的同步服务器',name)}</small>}
   </div>}
  </div>
  <p className="hint">{t('服务器只存加密后的内容和设备公钥，读不到你的记忆和对话。')}</p>
 </section>
}

/** Board official-hub-1205 A⑤: the recovery code from the card; saving removes this device's copy. */
function RecoveryDialog({space,code,onClose}:{space:Space,code:string,onClose:()=>void}){
 // The dialog closes only once this computer's copy is really gone; otherwise it says so and stays for a retry.
 const [busy,setBusy]=useState(false),[failed,setFailed]=useState(false)
 const saved=async()=>{if(busy)return;setBusy(true);setFailed(false);const r=await space.action({action:'recovery_saved'}).catch(()=>null);setBusy(false);if(!r||typeof r.error==='string'){setFailed(true);return}onClose()}
 return <Dialog.Root open onOpenChange={open=>{if(!open)onClose()}}>
  <Dialog.Content maxWidth="400px" className="devices-dialog devices-add" aria-describedby={undefined}>
   <Dialog.Title>{t('恢复码')}</Dialog.Title>
   <p className="devices-lead">{t('存进密码管理器，或抄在纸上。保存后这台电脑不再留底。')}</p>
   <div className="devices-recovery" id="devices-recovery">{groups(code).split('-').reduce((lines:string[][],group,index)=>{if(index%3===0)lines.push([]);lines.at(-1)!.push(group);return lines},[]).map(line=><span key={line.join('-')}>{line.join('-')}</span>)}</div>
   <div className="devices-dialog-actions devices-even"><CopyButton id="devices-recovery-copy" text={groups(code)}>{t('复制')}</CopyButton><Button id="devices-recovery-saved" variant="soft" className="soft" disabled={busy} onClick={()=>void saved()}>{t('已保存')}</Button></div>
   {failed&&<p className="devices-error" role="alert">{t('这台电脑上的副本还没清除，请再点一次')}</p>}
  </Dialog.Content>
 </Dialog.Root>
}

/** Leaving, or, as the Space's last member, deleting its data from the server and leaving (board official-hub-1205). */
function LeaveSpace({onLeave,busy,erase=false}:{onLeave:()=>Promise<void>,busy:boolean,erase?:boolean}){
 const [open,setOpen]=useState(false)
 return <>
  <div className="devices-actions"><Button id={erase?'devices-erase':'devices-leave'} size="2" variant="outline" color="red" className="destructive" disabled={busy} onClick={()=>setOpen(true)}>{erase?t('删除服务器上的数据'):t('离开这个 Space')}</Button></div>
  <Dialog.Root open={open} onOpenChange={setOpen}>
   <Dialog.Content maxWidth="420px" className="devices-dialog">
    <Dialog.Title>{erase?t('删除服务器上的数据？'):t('离开这个 Space？')}</Dialog.Title>
    <Dialog.Description size="2">{erase?t('服务器上这个 Space 的加密内容会被删掉，不能撤销。这台电脑上的内容不受影响，同步随之关闭。'):t('这台电脑不再和其他设备同步，已有的内容留在本机。要再加入，需要另一台设备重新邀请。')}</Dialog.Description>
    <div className="devices-dialog-actions"><Dialog.Close><Button variant="soft" color="gray">{t('取消')}</Button></Dialog.Close><Button id={erase?'devices-erase-confirm':'devices-leave-confirm'} color="red" className="destructive" onClick={async()=>{setOpen(false);await onLeave()}}>{erase?t('删除'):t('离开')}</Button></div>
   </Dialog.Content>
  </Dialog.Root>
 </>
}

/** The invitation as a picture only: its secret stays out of the DOM's text and attributes. */
function QrCode({qr}:{qr:{size:number,cells:string}}){
 const margin=4,size=qr.size+margin*2,cells:React.ReactNode[]=[]
 for(let y=0;y<qr.size;y++)for(let x=0;x<qr.size;x++)if(qr.cells[y*qr.size+x]==='1')cells.push(<rect key={y*qr.size+x} x={x+margin} y={y+margin} width="1.02" height="1.02"/>)
 return <svg className="devices-qr" role="img" aria-label={t('加入二维码')} width="200" height="200" viewBox={`0 0 ${size} ${size}`} shapeRendering="crispEdges"><rect width={size} height={size} fill="#fff"/><g fill="#000">{cells}</g></svg>
}

type AddStep={step:'creating'}|{step:'invite',invitation?:string,qr?:{size:number,cells:string},expired?:boolean}|{step:'confirm',device:string,code:string,invitation:string,qr:{size:number,cells:string}}

/**
 * Board official-hub-1205 B①: the QR straight away. The first time, the Space is created on the chosen server while
 * the dialog says "正在准备…"; its recovery code waits on the page's card (A④), not here.
 */
function AddDevice({space,first:opening,onCreated,onClose}:{space:Space,first:boolean,onCreated:()=>void,onClose:()=>void}){
 const name=useContext(NameContext)
 // Fixed when the dialog opens: the page's own refresh turns the Space synced right after `create`, mid-flow.
 const [first]=useState(opening)
 const [state,setState]=useState<AddStep>(first?{step:'creating'}:{step:'invite'}),[error,setError]=useState<Note|null>(null),[busy,setBusy]=useState(false)
 const seen=useRef(new Set<string>()),asking=useRef(false),alive=useAlive()
 const invite=useCallback(async()=>{setError(null);setState({step:'invite'});const r=await space.action({action:'invite'}).catch(()=>UNAVAILABLE);if(!alive.current)return;if(typeof r?.error==='string'){setError(failure(r));setState({step:'invite',expired:true});return}setState({step:'invite',invitation:r.invitation,qr:r.qr})},[space,alive])
 const created=useRef(false)
 const create=useCallback(async()=>{
  setBusy(true);setError(null)
  try{
   const r=await space.action({action:'create',hubUrl:chosenHub()}).catch(()=>UNAVAILABLE)
   if(!alive.current)return
   if(typeof r?.error==='string'){setError(failure(r));return}
   // The page behind turns synced now, so closing the dialog lands on the same page it will show.
   onCreated()
   void invite()
  }finally{if(alive.current)setBusy(false)}
 },[space,alive,onCreated,invite])
 useEffect(()=>{
  if(!first){void invite();return}
  if(created.current)return
  created.current=true
  void create()
 },[first,invite,create])
 const invitation=state.step==='invite'?state.invitation:undefined
 // While an invitation is open: look for a join request every two seconds; it lasts ten minutes (13 §6).
 useEffect(()=>{
  if(state.step!=='invite'||!state.invitation||state.expired)return
  const {invitation:current,qr}=state
  let live=true
  const expire=setTimeout(()=>setState({step:'invite',expired:true}),DEVICE_TIMING.invite)
  const poll=setInterval(async()=>{
   if(asking.current)return;asking.current=true
   try{
    const r=await space.action({action:'requests'})
    // An answer to an invitation already spent, rejected or closed changes nothing.
    if(!live)return
    const request=(r?.requests??[]).find((q:any)=>typeof q.code==='string'&&!seen.current.has(q.device))
    if(request){seen.current.add(request.device);setState({step:'confirm',device:request.device,code:request.code,invitation:current,qr:qr!})}
   }
   catch{/* Offline for a moment: the next tick asks again. */}finally{asking.current=false}
  },DEVICE_TIMING.poll)
  return()=>{live=false;clearTimeout(expire);clearInterval(poll)}
 },[invitation,state.step,space])
 const admit=async(device:string)=>{
  setBusy(true);setError(null)
  try{const r=await space.action({action:'admit',device}).catch(()=>UNAVAILABLE);if(!alive.current)return;if(typeof r?.error==='string'){seen.current.delete(device);setError(message('加入没有完成，请重试'));return}onClose()}
  finally{if(alive.current)setBusy(false)}
 }
 // Nothing closes it while the Space is being created.
 const locked=state.step==='creating'&&busy
 return <Dialog.Root open onOpenChange={open=>{if(!open&&!locked)onClose()}}>
  <Dialog.Content maxWidth="400px" className="devices-dialog devices-add" aria-describedby={undefined}>
   {state.step==='creating'&&<div className="devices-center">
    <Dialog.Title>{t('用手机上的{0}扫码',name)}</Dialog.Title>
    {error?<div className="devices-dialog-actions"><Dialog.Close><Button type="button" variant="soft" color="gray">{t('取消')}</Button></Dialog.Close><Button id="devices-create-retry" variant="soft" className="soft" onClick={()=>void create()}>{t('重试')}</Button></div>:<p className="devices-lead" role="status">{t('正在准备…')}</p>}
   </div>}
   {state.step==='invite'&&<div className="devices-center">
    <Dialog.Title>{t('用手机上的{0}扫码',name)}</Dialog.Title>
    {state.invitation&&state.qr&&!state.expired?<>
     <QrCode qr={state.qr}/>
     <p className="devices-lead">{t('手机：{0} › 扫码加入',name)}<br/>{t('10 分钟内有效')}</p>
     <CopyButton id="devices-copy-invitation" text={state.invitation}>{t('复制邀请链接')}</CopyButton>
     <p className="devices-foot">{t('内容在设备上加密，服务器读不到')}</p>
    </>:state.expired?<Button id="devices-reinvite" variant="outline" color="gray" onClick={()=>void invite()}>{t('重新生成')}</Button>:<p className="devices-lead" role="status">{t('正在准备…')}</p>}
   </div>}
   {state.step==='confirm'&&<div className="devices-center">
    <Dialog.Title>{t('有设备想加入')}</Dialog.Title>
    <p className="devices-lead">{t('那台设备上显示的数字一样吗？')}</p>
    <div className="devices-digits" id="devices-digits" aria-label={state.code.split('').join(' ')}>{digits(state.code)}</div>
    <div className="devices-dialog-actions">
     <Button id="devices-reject" variant="soft" color="gray" disabled={busy} onClick={()=>{setState({step:'invite',expired:true});setError(message('可能扫到了别人的码，请重新添加'))}}>{t('不一样')}</Button>
     <Button id="devices-admit" variant="soft" className="soft" disabled={busy} onClick={()=>void admit(state.device)}>{t('一样，加入')}</Button>
    </div>
   </div>}
   {error&&<p className="devices-error" role="alert">{shown(error)}</p>}
  </Dialog.Content>
 </Dialog.Root>
}

/** ⓪'s second way in: paste an invitation from a device already in a Space, then wait for it to compare the digits. */
function JoinSpace({space,onClose}:{space:Space,onClose:()=>void}){
 const name=useContext(NameContext)
 const close=useRef(onClose);close.current=onClose
 const [text,setText]=useState(''),[code,setCode]=useState<string|null>(null),[error,setError]=useState<Note|null>(null),[busy,setBusy]=useState(false)
 // 11 §10.1: after the approval the Space is read once ('reading'), then every difference is asked ('conflicts');
 // a failed read waits for a retry ('unread'). Nothing is merged until the user has chosen.
 const [stage,setStage]=useState<{kind:'reading'|'unread'|'empty'|'too_large'}|{kind:'conflicts',conflicts:JoinConflict[],changed?:boolean}|null>(null)
 // While a request is out: closing the dialog, or giving up, withdraws it, so a later approval binds nothing.
 const waiting=useRef(false),alive=useAlive()
 const withdraw=useCallback(()=>{if(!waiting.current)return;waiting.current=false;void space.action({action:'join_cancel'}).catch(()=>undefined)},[space])
 useEffect(()=>withdraw,[withdraw])
 const settle=useCallback((r:any)=>{
  if(!alive.current)return
  if(Array.isArray(r?.conflicts)){setStage({kind:'conflicts',conflicts:r.conflicts,changed:r.changed===true});return}
  // A Space whose content was deleted from the server can take nothing of this computer's: only leaving is left.
  if(r?.reason==='space_without_genesis'){setStage({kind:'empty'});return}
  // Resolved at once (nothing differed) but the merge cannot be carried: reading again cannot help.
  if(r?.error==='payload_too_large'){setStage({kind:'too_large'});return}
  if(r?.unread===true||typeof r?.error==='string'){setStage({kind:'unread'});return}
  waiting.current=false;close.current()
 },[alive])
 const peek=useCallback(async()=>{setStage({kind:'reading'});settle(await space.action({action:'join_peek'}).catch(()=>UNAVAILABLE))},[space,settle])
 useEffect(()=>{
  if(code===null||stage!==null)return
  let asking=false,live=true
  const since=Date.now()
  const poll=setInterval(async()=>{
   if(asking)return;asking=true
   try{
    const r=await space.action({action:'join_poll'})
    if(!live)return
    if(r?.admitted===true){clearInterval(poll);void peek()}
    else if(Date.now()-since>DEVICE_TIMING.invite){clearInterval(poll);withdraw();setCode(null);setError(message('对方没有批准'))}
   }
   catch{/* Offline for a moment: the next tick asks again. */}finally{asking=false}
  },DEVICE_TIMING.poll)
  return()=>{live=false;clearInterval(poll)}
 },[code,stage,space,withdraw,peek])
 const resolve=async(choices:Record<string,JoinSide>)=>{
  setBusy(true)
  try{
   const r=await space.action({action:'join_resolve',choices}).catch(()=>UNAVAILABLE)
   if(!alive.current)return
   // Too much of this computer's side: keeping the Space's copy for some lets the merge fit, so the choices stay open.
   if(r?.error==='payload_too_large'){setError(message('要带的内容太多，放不进一次合并。把一些改成保留 Space 的再试，或取消加入'));return}
   if(typeof r?.error==='string'){setError(failure(r));return}
   setError(null)
   // This computer changed since the Space was read: the new list is asked, the choices still valid are kept.
   if(Array.isArray(r?.conflicts)){setStage({kind:'conflicts',conflicts:r.conflicts,changed:true});return}
   // Nothing was merged: an emptied Space, or a read that failed, is said as after the first read, never as joined.
   if(r?.reason==='space_without_genesis'){setStage({kind:'empty'});return}
   if(r?.unread===true){setStage({kind:'unread'});return}
   waiting.current=false;close.current()
  }finally{if(alive.current)setBusy(false)}
 }
 const join=async()=>{
  if(!text.trim()||busy)return;setBusy(true);setError(null)
  try{
   const r=await space.action({action:'join',invitation:text.trim()}).catch(()=>UNAVAILABLE)
   // Closed while the request was out: withdraw it now that the worker has it.
   if(!alive.current){if(typeof r?.error!=='string')void space.action({action:'join_cancel'}).catch(()=>undefined);return}
   if(typeof r?.error==='string'){setError(r.error==='invalid_invitation'||r.error==='invalid_action'?message('这不是{0}的邀请链接，或已过期，请在那台设备上重新添加',name):r.error==='unreachable'?message('连不上，联网后再试'):message('没能加入（{0}）',r.error));return}
   waiting.current=true
   setCode(r.code)
  }finally{if(alive.current)setBusy(false)}
 }
 if(stage?.kind==='conflicts')return <JoinConflicts conflicts={stage.conflicts} changed={stage.changed} busy={busy} error={error&&shown(error)} onResolve={choices=>void resolve(choices)} onCancel={onClose}/>
 return <Dialog.Root open onOpenChange={open=>{if(!open)onClose()}}>
  <Dialog.Content maxWidth="420px" className="devices-dialog" aria-describedby={undefined}>
   {stage?.kind==='reading'?<div className="devices-center" role="status">
    <div className="devices-orb reading"><Cloud size={26} aria-hidden="true"/></div>
    <Dialog.Title>{t('正在对比两边的内容')}</Dialog.Title>
    <p className="devices-lead">{t('这台电脑上的东西还没动')}</p>
   </div>:stage?.kind==='empty'?<div className="devices-center">
    <div className="devices-orb"><Cloud size={26} aria-hidden="true"/></div>
    <Dialog.Title>{t('这个 Space 的内容已从服务器删除')}</Dialog.Title>
    <p className="devices-lead">{t('这台电脑上的东西没法并进去。取消后一切照旧；可以新建一个 Space，或在还有内容的设备上重新邀请。')}</p>
    <div className="devices-dialog-actions"><Dialog.Close><Button id="devices-join-cancel" variant="soft" color="gray">{t('取消加入')}</Button></Dialog.Close></div>
   </div>:stage?.kind==='too_large'?<div className="devices-center">
    <div className="devices-orb"><Cloud size={26} aria-hidden="true"/></div>
    <Dialog.Title>{t('要带的内容太多，放不进一次合并')}</Dialog.Title>
    <p className="devices-lead">{t('这台电脑上的东西都还在，也没有动那边。取消后一切照旧。')}</p>
    <div className="devices-dialog-actions"><Dialog.Close><Button id="devices-join-cancel" variant="soft" color="gray">{t('取消加入')}</Button></Dialog.Close></div>
   </div>:stage?.kind==='unread'?<div className="devices-center">
    <div className="devices-orb"><Cloud size={26} aria-hidden="true"/></div>
    <Dialog.Title>{t('没能读到那边的内容')}</Dialog.Title>
    <p className="devices-lead">{t('已经加入，但还没合并。联网后再试，这台电脑上的东西都还在。')}</p>
    <div className="devices-dialog-actions"><Dialog.Close><Button id="devices-join-cancel" variant="soft" color="gray">{t('取消加入')}</Button></Dialog.Close><Button id="devices-join-retry" variant="soft" className="soft" onClick={()=>void peek()}>{t('重试')}</Button></div>
   </div>:code===null?<form onSubmit={event=>{event.preventDefault();void join()}}>
    <Dialog.Title>{t('加入已有的 Space')}</Dialog.Title>
    <p className="devices-lead">{t('在已有{0}的设备上打开 设置 › 设备 › 添加设备，复制邀请链接粘贴到这里。',name)}</p>
    <TextField.Root id="devices-invitation" size="3" placeholder={t('粘贴邀请链接')} value={text} autoFocus onChange={event=>setText(event.target.value)} disabled={busy}/>
    <p className="devices-lead">{t('加入后，两边不一样的地方会逐处问你留哪边；我自己推断的记忆会在那边重新整理一遍。')}</p>
    <div className="devices-dialog-actions"><Dialog.Close><Button type="button" variant="soft" color="gray">{t('取消')}</Button></Dialog.Close><Button id="devices-join-submit" type="submit" variant="soft" className="soft" disabled={busy||!text.trim()}>{t('加入')}</Button></div>
   </form>:<div className="devices-center">
    <Dialog.Title>{t('在另一台设备上确认')}</Dialog.Title>
    <div className="devices-digits" id="devices-join-digits">{digits(code)}</div>
    <p className="devices-lead">{t('核对那台设备显示的数字和这里一样，然后在那台设备上点「一样，加入」。')}</p>
    <p className="devices-lead" role="status">{t('等待中…')}</p>
    <Dialog.Close><Button id="devices-join-cancel" variant="soft" color="gray">{t('取消')}</Button></Dialog.Close>
   </div>}
   {error&&<p className="devices-error" role="alert">{shown(error)}</p>}
  </Dialog.Content>
 </Dialog.Root>
}
