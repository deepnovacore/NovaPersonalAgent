import React,{useCallback,useEffect,useRef,useState} from 'react'
import {Button,Dialog,TextField} from '@radix-ui/themes'
import {ChevronLeft,ChevronRight,Monitor,Smartphone,Tablet} from 'lucide-react'
import {message,shown,t} from '../../locale.mjs'

// Settings › Devices (board C: Solo, Main, AddDevice). Every device keeps the whole Space; the memory worker owns it and
// answers through `space.action` (13 §6). Same flow and wording as the phone's devices_page.dart and sync_pages.dart.

type Space={action(input:Record<string,unknown>):Promise<any>}
type Status={mode:'local'|'synced',device?:string,hub?:string,members?:string[],health?:string,lastSynced?:string|null,owner?:{preference:string,all:string|null},seen?:Record<string,{at:string,kind:string|null}>,names?:Record<string,{name:string,model:string}>,syncError?:string|null,recoveryCode?:string,error?:string,memoryLearning?:boolean,available?:boolean,unavailable?:string}
/** A message kept as data (locale.mjs): it reads in the language current when shown. */
type Note=any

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

const nameOf=(status:Status,device:string)=>status.names?.[device]?.name??t('设备 {0}',device.slice(0,4).toUpperCase())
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
const failure=(code:string):Note=>code==='unreachable'?message('连不上同步服务器，联网后再试'):message('没能完成（{0}）',code)

/** Copies `text` and says so on the button for a moment. */
function CopyButton({text,id,children}:{text:string,id?:string,children:React.ReactNode}){
 const [done,setDone]=useState<Note|null>(null)
 useEffect(()=>{if(done===null)return;const timer=setTimeout(()=>setDone(null),DEVICE_TIMING.copied);return()=>clearTimeout(timer)},[done])
 const copy=async()=>{try{await navigator.clipboard.writeText(text);setDone(message('已复制'))}catch{setDone(message('复制失败'))}}
 return <Button id={id} variant="outline" color="gray" onClick={()=>void copy()} aria-live="polite">{done===null?children:shown(done)}</Button>
}

/** `experienceActive` is null while the experience state is still being read: nothing about devices shows yet. */
export function DevicesPanel({space,experienceActive=false}:{space?:Space,experienceActive?:boolean|null}){
 const [status,setStatus]=useState<Status|null>(null),[error,setError]=useState<Note|null>(null),[page,setPage]=useState<'main'|'server'>('main'),[dialog,setDialog]=useState<'add'|'join'|null>(null),[removing,setRemoving]=useState<string|null>(null),[busy,setBusy]=useState(false)
 const alive=useAlive(),own=experienceActive===false
 const refresh=useCallback(async()=>{if(!space||!own)return;const next=await space.action({action:'status'}).catch(()=>UNAVAILABLE);if(alive.current)setStatus(next)},[space,own,alive])
 useEffect(()=>{void refresh();const timer=setInterval(()=>void refresh(),DEVICE_TIMING.refresh);return()=>clearInterval(timer)},[refresh])
 // A recovery code the worker still holds (the window closed while `create` was out) is shown before anything else.
 useEffect(()=>{if(status?.recoveryCode)setDialog('add')},[status?.recoveryCode])
 const act=async(input:Record<string,unknown>)=>{setBusy(true);setError(null);try{const next=await space!.action(input).catch(()=>UNAVAILABLE);if(!alive.current)return null;if(typeof next?.error==='string'){setError(failure(next.error));return null}if(next.mode)setStatus(next);return next}finally{if(alive.current)setBusy(false)}}
 const closed=()=>{setDialog(null);void refresh()}
 const section=(...children:React.ReactNode[])=><section className="setting-section devices-section" id="devices-section">{children}</section>
 const notice=(text:string)=>section(<h2 key="h">{t('设备')}</h2>,<p key="p" className="hint" role="status">{text}</p>)
 const body=(()=>{
  // An experience persona's Space stays on this computer (体验码); the Space here is the user's own.
  if(experienceActive===null)return notice(t('正在读取…'))
  if(experienceActive)return notice(t('体验空间只在这台电脑上，不能连接其他设备。回到「我的空间」后再来这里添加设备。'))
  // No answer at all: the backend is not running. An answer with an error: it runs, but its ledger could not open.
  if(!space||status?.error===UNAVAILABLE.error)return notice(t('诺诺启动后才能管理设备。'))
  if(status?.error)return notice(t('这台电脑的本地数据没能打开（{0}），暂时不能同步和管理设备。',status.error))
  // A ledger that runs but could not open (a damaged ledger.json answers {mode:'local',available:false}): adding or
  // joining a device would fail, so say why instead of offering it.
  if(status?.mode==='local'&&status.available===false)return notice(t('这台电脑的本地数据没能打开（{0}），暂时不能同步和管理设备。',status.unavailable??'ledger_unavailable'))
  if(status===null)return notice(t('正在读取…'))
  if(status.mode!=='synced')return <section className="setting-section devices-section" id="devices-section">
   <h2>{t('设备')}</h2>
   <div className="devices-solo">
    <span className="devices-solo-icon" aria-hidden="true"><Monitor size={28}/></span>
    <div><strong>{t('诺诺现在只在这台电脑上')}</strong><p>{t('加上手机或另一台电脑后，记忆、对话和设置会在它们之间同步。任何一台关机，其他设备照常用。')}</p></div>
   </div>
   <div className="devices-actions"><Button id="devices-add" size="2" variant="soft" className="soft" onClick={()=>setDialog('add')}>{t('添加设备')}</Button><Button id="devices-join" size="2" variant="outline" color="gray" onClick={()=>setDialog('join')}>{t('加入已有的 Space…')}</Button></div>
  </section>
  const members=status.members??[],self=status.device!,others=members.filter(d=>d!==self)
  if(page==='server')return <section className="setting-section devices-section" id="devices-section">
   <button type="button" className="devices-back" onClick={()=>setPage('main')}><ChevronLeft size={16} aria-hidden="true"/>{t('设备')}</button>
   <h2>{t('恢复码与同步服务器')}</h2>
   <div className="devices-card devices-detail">
    <div><span>{t('同步服务器')}</span><code id="devices-hub">{status.hub}</code></div>
    <div><span>{t('恢复码')}</span><p>{t('开启同步时显示过一次，这台电脑没有留底。所有设备都丢了时，用它找回这个 Space。')}</p></div>
   </div>
   <LeaveSpace onLeave={async()=>{if(await act({action:'leave'}))setPage('main')}} busy={busy}/>
   {error&&<p className="devices-error" role="alert">{shown(error)}</p>}
  </section>
  const ownerNow=status.owner?.all,preference=status.owner?.preference??'auto'
  const lastSynced=status.lastSynced?Date.parse(status.lastSynced):NaN,offlineHours=status.health==='offline'&&Number.isFinite(lastSynced)?Math.floor((Date.now()-lastSynced)/3_600_000):0
  return <section className="setting-section devices-section" id="devices-section">
   <div className="devices-head"><h2>{t('设备')}</h2><Button id="devices-add" size="2" variant="soft" className="soft" onClick={()=>setDialog('add')}>{t('添加设备')}</Button></div>
   {status.memoryLearning===false&&<p className="hint" role="status">{t('这台电脑没有启用本地记忆学习：记忆照常同步，但新记忆不在这里整理。')}</p>}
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
    {others.length>0&&<label className="devices-row" htmlFor="devices-owner">
     <span className="device-copy"><span>{t('后台整理')}</span><small>{t('整理记忆、写日记、跑定时任务的设备')}</small></span>
     <select id="devices-owner" value={preference} disabled={busy} onChange={event=>void act({action:'owner',preference:event.target.value})}>
      <option value="auto">{preference==='auto'&&ownerNow?t('自动 · {0}',nameOf(status,ownerNow)):t('自动')}</option>
      {[self,...others].map(device=><option key={device} value={device}>{nameOf(status,device)}</option>)}
     </select>
    </label>}
    <button type="button" id="devices-server" className="devices-row" onClick={()=>{setError(null);setPage('server')}}><span className="device-copy"><span>{t('恢复码与同步服务器')}</span></span><ChevronRight size={14} aria-hidden="true"/></button>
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
 return <>{body}{own&&space&&dialog==='add'&&<AddDevice space={space} first={status?.mode!=='synced'} recovery={status?.recoveryCode} onClose={closed}/>}{own&&space&&dialog==='join'&&<JoinSpace space={space} onClose={closed}/>}</>
}

function LeaveSpace({onLeave,busy}:{onLeave:()=>Promise<void>,busy:boolean}){
 const [open,setOpen]=useState(false)
 return <>
  <div className="devices-actions"><Button id="devices-leave" size="2" variant="outline" color="red" className="destructive" disabled={busy} onClick={()=>setOpen(true)}>{t('离开这个 Space')}</Button></div>
  <Dialog.Root open={open} onOpenChange={setOpen}>
   <Dialog.Content maxWidth="420px" className="devices-dialog">
    <Dialog.Title>{t('离开这个 Space？')}</Dialog.Title>
    <Dialog.Description size="2">{t('这台电脑不再和其他设备同步，已有的内容留在本机。要再加入，需要另一台设备重新邀请。')}</Dialog.Description>
    <div className="devices-dialog-actions"><Dialog.Close><Button variant="soft" color="gray">{t('取消')}</Button></Dialog.Close><Button id="devices-leave-confirm" color="red" className="destructive" onClick={async()=>{setOpen(false);await onLeave()}}>{t('离开')}</Button></div>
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

type AddStep={step:'hub'}|{step:'recovery',code:string}|{step:'invite',invitation?:string,qr?:{size:number,cells:string},expired?:boolean}|{step:'confirm',device:string,code:string,invitation:string,qr:{size:number,cells:string}}

/** Board C ②: scan, compare the six digits, and on the first time the recovery code (the phone shows it first too). */
function AddDevice({space,first:opening,recovery:held,onClose}:{space:Space,first:boolean,recovery?:string,onClose:()=>void}){
 // Fixed when the dialog opens: the page's own refresh turns the Space synced right after `create`, mid-flow.
 const [first]=useState(opening),[recovery]=useState(held)
 const [state,setState]=useState<AddStep>(recovery!==undefined?{step:'recovery',code:recovery}:first?{step:'hub'}:{step:'invite'}),[hub,setHub]=useState(''),[error,setError]=useState<Note|null>(null),[busy,setBusy]=useState(false)
 const seen=useRef(new Set<string>()),asking=useRef(false),alive=useAlive()
 const invite=useCallback(async()=>{setError(null);setState({step:'invite'});const r=await space.action({action:'invite'}).catch(()=>UNAVAILABLE);if(!alive.current)return;if(typeof r?.error==='string'){setError(failure(r.error));setState({step:'invite',expired:true});return}setState({step:'invite',invitation:r.invitation,qr:r.qr})},[space,alive])
 useEffect(()=>{if(!first&&recovery===undefined)void invite()},[first,recovery,invite])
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
 const create=async()=>{
  if(!hub.trim()||busy)return;setBusy(true);setError(null)
  try{
   // The worker holds the recovery code until `recovery_saved`: a page opened later shows it if this one is gone.
   const r=await space.action({action:'create',hubUrl:hub.trim()}).catch(()=>UNAVAILABLE)
   if(!alive.current)return
   if(typeof r?.error==='string'){setError(r.error==='invalid_action'?message('这不是有效的服务器地址'):failure(r.error));return}
   setState({step:'recovery',code:r.recoveryCode})
  }finally{if(alive.current)setBusy(false)}
 }
 const saved=async()=>{await space.action({action:'recovery_saved'}).catch(()=>undefined);if(alive.current)void invite()}
 const admit=async(device:string)=>{
  setBusy(true);setError(null)
  try{const r=await space.action({action:'admit',device}).catch(()=>UNAVAILABLE);if(!alive.current)return;if(typeof r?.error==='string'){seen.current.delete(device);setError(message('加入没有完成，请重试'));return}onClose()}
  finally{if(alive.current)setBusy(false)}
 }
 // Nothing closes it while the Space is being created or its recovery code is on screen.
 const locked=state.step==='recovery'||(state.step==='hub'&&busy)
 return <Dialog.Root open onOpenChange={open=>{if(!open&&!locked)onClose()}}>
  <Dialog.Content maxWidth="400px" className="devices-dialog devices-add" aria-describedby={undefined}>
   {state.step==='hub'&&<form onSubmit={event=>{event.preventDefault();void create()}}>
    <Dialog.Title>{t('同步服务器地址')}</Dialog.Title>
    <p className="devices-lead">{t('设备之间经你的同步服务器传递加密后的内容，服务器读不到。')}</p>
    <TextField.Root id="devices-hub-url" size="3" placeholder="https://" value={hub} autoFocus onChange={event=>setHub(event.target.value)} disabled={busy}/>
    <div className="devices-dialog-actions"><Dialog.Close><Button type="button" variant="soft" color="gray" disabled={busy}>{t('取消')}</Button></Dialog.Close><Button id="devices-create" type="submit" variant="soft" className="soft" disabled={busy||!hub.trim()}>{busy?t('正在准备…'):t('继续')}</Button></div>
   </form>}
   {state.step==='recovery'&&<>
    <Dialog.Title>{t('保存恢复码')}</Dialog.Title>
    <p className="devices-lead">{t('所有设备都丢了时，用它找回这个 Space。只显示这一次。')}</p>
    <div className="devices-recovery" id="devices-recovery">{groups(state.code).split('-').reduce((lines:string[][],group,index)=>{if(index%3===0)lines.push([]);lines.at(-1)!.push(group);return lines},[]).map(line=><span key={line.join('-')}>{line.join('-')}</span>)}</div>
    <div className="devices-dialog-actions devices-even"><CopyButton id="devices-recovery-copy" text={groups(state.code)}>{t('复制')}</CopyButton><Button id="devices-recovery-saved" variant="soft" className="soft" onClick={()=>void saved()}>{t('已保存')}</Button></div>
   </>}
   {state.step==='invite'&&<div className="devices-center">
    <Dialog.Title>{t('用另一台设备上的诺诺扫码')}</Dialog.Title>
    {state.invitation&&state.qr&&!state.expired?<>
     <QrCode qr={state.qr}/>
     <p className="devices-lead">{t('手机：诺诺 › 扫码加入')}<br/>{t('10 分钟内有效')}</p>
     <CopyButton id="devices-copy-invitation" text={state.invitation}>{t('复制邀请链接')}</CopyButton>
    </>:state.expired?<Button id="devices-reinvite" variant="outline" color="gray" onClick={()=>void invite()}>{t('重新生成')}</Button>:<p className="devices-lead" role="status">{t('正在准备…')}</p>}
   </div>}
   {state.step==='confirm'&&<div className="devices-center">
    <Dialog.Title>{t('有设备想加入')}</Dialog.Title>
    <p className="devices-lead">{t('那台设备上显示的数字一样吗？')}</p>
    <div className="devices-digits" id="devices-digits" aria-label={state.code.split('').join(' ')}>{digits(state.code)}</div>
    <div className="devices-stack">
     <Button id="devices-admit" size="3" variant="soft" className="soft" disabled={busy} onClick={()=>void admit(state.device)}>{t('一样，加入')}</Button>
     <Button id="devices-reject" size="3" variant="ghost" color="gray" className="ghost" disabled={busy} onClick={()=>{setState({step:'invite',expired:true});setError(message('可能扫到了别人的码，请重新添加'))}}>{t('不一样')}</Button>
    </div>
   </div>}
   {error&&<p className="devices-error" role="alert">{shown(error)}</p>}
  </Dialog.Content>
 </Dialog.Root>
}

/** ⓪'s second way in: paste an invitation from a device already in a Space, then wait for it to compare the digits. */
function JoinSpace({space,onClose}:{space:Space,onClose:()=>void}){
 const close=useRef(onClose);close.current=onClose
 const [text,setText]=useState(''),[code,setCode]=useState<string|null>(null),[error,setError]=useState<Note|null>(null),[busy,setBusy]=useState(false)
 // While a request is out: closing the dialog, or giving up, withdraws it, so a later approval binds nothing.
 const waiting=useRef(false),alive=useAlive()
 const withdraw=useCallback(()=>{if(!waiting.current)return;waiting.current=false;void space.action({action:'join_cancel'}).catch(()=>undefined)},[space])
 useEffect(()=>withdraw,[withdraw])
 useEffect(()=>{
  if(code===null)return
  let asking=false,live=true
  const since=Date.now()
  const poll=setInterval(async()=>{
   if(asking)return;asking=true
   try{
    const r=await space.action({action:'join_poll'})
    if(!live)return
    if(r?.admitted===true){waiting.current=false;clearInterval(poll);close.current()}
    else if(Date.now()-since>DEVICE_TIMING.invite){clearInterval(poll);withdraw();setCode(null);setError(message('对方没有批准'))}
   }
   catch{/* Offline for a moment: the next tick asks again. */}finally{asking=false}
  },DEVICE_TIMING.poll)
  return()=>{live=false;clearInterval(poll)}
 },[code,space,withdraw])
 const join=async()=>{
  if(!text.trim()||busy)return;setBusy(true);setError(null)
  try{
   const r=await space.action({action:'join',invitation:text.trim()}).catch(()=>UNAVAILABLE)
   // Closed while the request was out: withdraw it now that the worker has it.
   if(!alive.current){if(typeof r?.error!=='string')void space.action({action:'join_cancel'}).catch(()=>undefined);return}
   if(typeof r?.error==='string'){setError(r.error==='invalid_invitation'||r.error==='invalid_action'?message('这不是诺诺的邀请链接，或已过期，请在那台设备上重新添加'):r.error==='unreachable'?message('连不上，联网后再试'):message('没能加入（{0}）',r.error));return}
   waiting.current=true
   setCode(r.code)
  }finally{if(alive.current)setBusy(false)}
 }
 return <Dialog.Root open onOpenChange={open=>{if(!open)onClose()}}>
  <Dialog.Content maxWidth="420px" className="devices-dialog" aria-describedby={undefined}>
   {code===null?<form onSubmit={event=>{event.preventDefault();void join()}}>
    <Dialog.Title>{t('加入已有的 Space')}</Dialog.Title>
    <p className="devices-lead">{t('在已有诺诺的设备上打开 设置 › 设备 › 添加设备，复制邀请链接粘贴到这里。')}</p>
    <TextField.Root id="devices-invitation" size="3" placeholder={t('粘贴邀请链接')} value={text} autoFocus onChange={event=>setText(event.target.value)} disabled={busy}/>
    <p className="devices-lead">{t('加入后，你的对话、日记、待办和明确让我记住的事都会带过去；我自己推断的记忆会在那边重新整理一遍。')}</p>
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
