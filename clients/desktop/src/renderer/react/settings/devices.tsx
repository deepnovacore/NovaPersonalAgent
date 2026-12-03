import React,{useCallback,useEffect,useRef,useState} from 'react'
import {Button,Dialog,TextField} from '@radix-ui/themes'
import {ChevronLeft,ChevronRight,Monitor,Smartphone,Tablet} from 'lucide-react'
import {currentLanguage} from '../../locale.mjs'

// Settings › Devices (board C: Solo, Main, AddDevice). Every device keeps the whole Space; the memory worker owns it and
// answers through `space.action` (13 §6). Same flow and wording as the phone's devices_page.dart and sync_pages.dart.

type Space={action(input:Record<string,unknown>):Promise<any>}
type Status={mode:'local'|'synced',device?:string,hub?:string,members?:string[],health?:string,lastSynced?:string|null,owner?:{preference:string,all:string|null},seen?:Record<string,{at:string,kind:string|null}>,names?:Record<string,{name:string,model:string}>,error?:string}

const label=(zh:string,en:string)=>currentLanguage()==='en'?en:zh
/** Polling cadence; tests shorten it. */
export const DEVICE_TIMING={poll:2000,invite:10*60_000,refresh:30_000}

/** "5 分钟前" / "3 天前" from a member's last contact with the hub. */
export function lastOnline(at:string|undefined,now=Date.now()):string{
 const t=at?Date.parse(at):NaN
 if(!Number.isFinite(t))return label('还没联系过','Not seen yet')
 const minutes=Math.max(0,Math.floor((now-t)/60_000))
 if(minutes<1)return label('刚刚','Just now')
 if(minutes<60)return label(`${minutes} 分钟前`,`${minutes} min ago`)
 const hours=Math.floor(minutes/60)
 if(hours<24)return label(`${hours} 小时前`,`${hours} h ago`)
 const days=Math.floor(hours/24)
 return label(`${days} 天前`,days===1?'1 day ago':`${days} days ago`)
}

const nameOf=(status:Status,device:string)=>status.names?.[device]?.name??`${label('设备','Device')} ${device.slice(0,4).toUpperCase()}`
function DeviceIcon({status,device}:{status:Status,device:string}){
 const model=status.names?.[device]?.model??'',kind=device===status.device?'desktop':status.seen?.[device]?.kind
 const Icon=/ipad|tablet/i.test(model)?Tablet:kind==='phone'||/iphone|android|phone/i.test(model)?Smartphone:Monitor
 return <Icon className="device-icon" size={22} aria-hidden="true"/>
}
/** Six digits as "482 913", read aloud as two groups. */
const digits=(code:string)=>code.replace(/^(\d{3})(\d{3})$/u,'$1 $2')
/** The recovery code in groups of four. */
const groups=(code:string)=>code.replace(/[\s-]/gu,'').match(/.{1,4}/gu)?.join('-')??code
const copy=(text:string)=>navigator.clipboard?.writeText(text).catch(()=>undefined)
const failure=(code:string)=>code==='unreachable'?label('连不上同步服务器，联网后再试','Can’t reach the sync server. Try again when online.'):label(`没能完成（${code}）`,`Couldn’t finish (${code})`)

export function DevicesPanel({space}:{space?:Space}){
 const [status,setStatus]=useState<Status|null>(null),[error,setError]=useState(''),[page,setPage]=useState<'main'|'server'>('main'),[dialog,setDialog]=useState<'add'|'join'|null>(null),[removing,setRemoving]=useState<string|null>(null),[busy,setBusy]=useState(false)
 const alive=useRef(true)
 const refresh=useCallback(async()=>{if(!space)return;const next=await space.action({action:'status'}).catch(()=>({error:'space_unavailable'}));if(alive.current)setStatus(next)},[space])
 useEffect(()=>{alive.current=true;void refresh();const timer=setInterval(()=>void refresh(),DEVICE_TIMING.refresh);return()=>{alive.current=false;clearInterval(timer)}},[refresh])
 const act=async(input:Record<string,unknown>)=>{setBusy(true);setError('');try{const next=await space!.action(input);if(!alive.current)return null;if(typeof next?.error==='string'){setError(failure(next.error));return null}if(next.mode)setStatus(next);return next}finally{if(alive.current)setBusy(false)}}
 const closed=()=>{setDialog(null);void refresh()}
 const dialogs=<>
  {dialog==='add'&&<AddDevice space={space!} first={status?.mode!=='synced'} onClose={closed}/>}
  {dialog==='join'&&<JoinSpace space={space!} onClose={closed}/>}
 </>
 const body=(()=>{
 if(!space||status?.error)return <section className="setting-section devices-section" id="devices-section"><h2>{label('设备','Devices')}</h2><p className="hint" role="status">{label('诺诺启动后才能管理设备。','Devices can be managed once Nova has started.')}</p></section>
 if(status===null)return <section className="setting-section devices-section" id="devices-section"><h2>{label('设备','Devices')}</h2><p className="hint" role="status">{label('正在读取…','Loading…')}</p></section>
 if(status.mode!=='synced')return <section className="setting-section devices-section" id="devices-section">
  <h2>{label('设备','Devices')}</h2>
  <div className="devices-solo">
   <span className="devices-solo-icon" aria-hidden="true"><Monitor size={28}/></span>
   <div><strong>{label('诺诺现在只在这台电脑上','Nova is only on this computer for now')}</strong><p>{label('加上手机或另一台电脑后，记忆、对话和设置会在它们之间同步。任何一台关机，其他设备照常用。','Add a phone or another computer and memories, conversations and settings sync between them. If one is switched off, the others keep working.')}</p></div>
  </div>
  <div className="devices-actions"><Button id="devices-add" size="2" variant="soft" className="soft" onClick={()=>setDialog('add')}>{label('添加设备','Add device')}</Button><Button id="devices-join" size="2" variant="outline" color="gray" onClick={()=>setDialog('join')}>{label('加入已有的 Space…','Join an existing Space…')}</Button></div>
</section>
 const members=status.members??[],self=status.device!,others=members.filter(d=>d!==self)
 if(page==='server')return <section className="setting-section devices-section" id="devices-section">
  <button type="button" className="devices-back" onClick={()=>setPage('main')}><ChevronLeft size={16} aria-hidden="true"/>{label('设备','Devices')}</button>
  <h2>{label('恢复码与同步服务器','Recovery code and sync server')}</h2>
  <div className="devices-card devices-detail">
   <div><span>{label('同步服务器','Sync server')}</span><code id="devices-hub">{status.hub}</code></div>
   <div><span>{label('恢复码','Recovery code')}</span><p>{label('开启同步时显示过一次，这台电脑没有留底。所有设备都丢了时，用它找回这个 Space。','Shown once when sync was turned on; this computer keeps no copy. If every device is lost, it recovers the Space.')}</p></div>
  </div>
  <LeaveSpace onLeave={async()=>{if(await act({action:'leave'}))setPage('main')}} busy={busy}/>
  {error&&<p className="devices-error" role="alert">{error}</p>}
 </section>
 const ownerNow=status.owner?.all,preference=status.owner?.preference??'auto'
 const lastSynced=status.lastSynced?Date.parse(status.lastSynced):NaN,offlineHours=status.health==='offline'&&Number.isFinite(lastSynced)?Math.floor((Date.now()-lastSynced)/3_600_000):0
 return <section className="setting-section devices-section" id="devices-section">
  <div className="devices-head"><h2>{label('设备','Devices')}</h2><Button id="devices-add" size="2" variant="soft" className="soft" onClick={()=>setDialog('add')}>{label('添加设备','Add device')}</Button></div>
  {offlineHours>=1&&<p className="devices-warning" role="status">{label(`连不上同步服务器（已 ${offlineHours} 小时）。这台电脑照常可用，联网后自动补上。`,`Can’t reach the sync server (${offlineHours} h). This computer works as usual and catches up once online.`)}</p>}
  <ul className="devices-card devices-list" aria-label={label('这个 Space 的设备','Devices in this Space')}>
   {[self,...others].map(device=><li key={device} className="device-row" data-device={device}>
    <DeviceIcon status={status} device={device}/>
    <span className="device-copy"><strong>{nameOf(status,device)}</strong><small>{device===self?label('这台电脑','This computer'):lastOnline(status.seen?.[device]?.at)}</small></span>
    {device!==self&&<button type="button" className="device-remove destructive" disabled={busy} onClick={()=>setRemoving(device)}>{label('移除','Remove')}</button>}
   </li>)}
  </ul>
  <div className="devices-card devices-rows">
   {others.length>0&&<label className="devices-row" htmlFor="devices-owner">
    <span className="device-copy"><span>{label('后台整理','Background work')}</span><small>{label('整理记忆、写日记、跑定时任务的设备','The device that organises memories, writes the diary and runs scheduled tasks')}</small></span>
    <select id="devices-owner" value={preference} disabled={busy} onChange={event=>void act({action:'owner',preference:event.target.value})}>
     <option value="auto">{ownerNow?`${label('自动','Auto')} · ${nameOf(status,ownerNow)}`:label('自动','Auto')}</option>
     {[self,...others].map(device=><option key={device} value={device}>{nameOf(status,device)}</option>)}
    </select>
   </label>}
   <button type="button" id="devices-server" className="devices-row" onClick={()=>{setError('');setPage('server')}}><span className="device-copy"><span>{label('恢复码与同步服务器','Recovery code and sync server')}</span></span><ChevronRight size={14} aria-hidden="true"/></button>
  </div>
  {error&&<p className="devices-error" role="alert">{error}</p>}
  <Dialog.Root open={removing!==null} onOpenChange={open=>{if(!open)setRemoving(null)}}>
   <Dialog.Content maxWidth="420px" className="devices-dialog">
    <Dialog.Title>{label(`移除 ${removing?nameOf(status,removing):''}？`,`Remove ${removing?nameOf(status,removing):''}?`)}</Dialog.Title>
    <Dialog.Description size="2">{label('移除后它读不到新的内容，不能撤销。它之前拿到过模型密钥和连接器授权，建议之后换掉。','It won’t be able to read anything new, and this can’t be undone. It had your model keys and connector grants before, so consider replacing them.')}</Dialog.Description>
    <div className="devices-dialog-actions"><Dialog.Close><Button variant="soft" color="gray">{label('取消','Cancel')}</Button></Dialog.Close><Button id="devices-remove-confirm" color="red" className="destructive" disabled={busy} onClick={async()=>{const device=removing!;setRemoving(null);await act({action:'remove',device})}}>{label('移除','Remove')}</Button></div>
   </Dialog.Content>
  </Dialog.Root>
</section>
 })()
 // One place for the dialogs whichever state the page shows: syncing starts mid-flow and must not remount them.
 return <>{body}{dialogs}</>
}

function LeaveSpace({onLeave,busy}:{onLeave:()=>Promise<void>,busy:boolean}){
 const [open,setOpen]=useState(false)
 return <>
  <div className="devices-actions"><Button id="devices-leave" size="2" variant="outline" color="red" className="destructive" disabled={busy} onClick={()=>setOpen(true)}>{label('离开这个 Space','Leave this Space')}</Button></div>
  <Dialog.Root open={open} onOpenChange={setOpen}>
   <Dialog.Content maxWidth="420px" className="devices-dialog">
    <Dialog.Title>{label('离开这个 Space？','Leave this Space?')}</Dialog.Title>
    <Dialog.Description size="2">{label('这台电脑不再和其他设备同步，已有的内容留在本机。要再加入，需要另一台设备重新邀请。','This computer stops syncing with the other devices and keeps what it has. To join again, another device has to invite it.')}</Dialog.Description>
    <div className="devices-dialog-actions"><Dialog.Close><Button variant="soft" color="gray">{label('取消','Cancel')}</Button></Dialog.Close><Button id="devices-leave-confirm" color="red" className="destructive" onClick={async()=>{setOpen(false);await onLeave()}}>{label('离开','Leave')}</Button></div>
   </Dialog.Content>
  </Dialog.Root>
 </>
}

function QrCode({qr,text}:{qr:{size:number,cells:string},text:string}){
 const margin=4,size=qr.size+margin*2,cells:React.ReactNode[]=[]
 for(let y=0;y<qr.size;y++)for(let x=0;x<qr.size;x++)if(qr.cells[y*qr.size+x]==='1')cells.push(<rect key={y*qr.size+x} x={x+margin} y={y+margin} width="1.02" height="1.02"/>)
 return <svg className="devices-qr" role="img" aria-label={label('加入二维码','Join QR code')} data-invitation={text} width="200" height="200" viewBox={`0 0 ${size} ${size}`} shapeRendering="crispEdges"><rect width={size} height={size} fill="#fff"/><g fill="#000">{cells}</g></svg>
}

type AddStep={step:'hub'}|{step:'recovery',code:string}|{step:'invite',invitation?:string,qr?:{size:number,cells:string},expired?:boolean}|{step:'confirm',device:string,code:string,invitation:string,qr:{size:number,cells:string}}

/** Board C ②: scan, compare the six digits, and on the first time the recovery code (the phone shows it first too). */
function AddDevice({space,first:opening,onClose}:{space:Space,first:boolean,onClose:()=>void}){
 // Fixed when the dialog opens: the page's own refresh turns the Space synced right after `create`, mid-flow.
 const [first]=useState(opening)
 const [state,setState]=useState<AddStep>(first?{step:'hub'}:{step:'invite'}),[hub,setHub]=useState(''),[error,setError]=useState(''),[busy,setBusy]=useState(false)
 const seen=useRef(new Set<string>()),asking=useRef(false)
 const invite=useCallback(async()=>{setError('');setState({step:'invite'});const r=await space.action({action:'invite'}).catch(()=>({error:'space_unavailable'}));if(typeof r?.error==='string'){setError(failure(r.error));setState({step:'invite',expired:true});return}setState({step:'invite',invitation:r.invitation,qr:r.qr})},[space])
 useEffect(()=>{if(!first)void invite()},[first,invite])
 const invitation=state.step==='invite'?state.invitation:undefined
 // While an invitation is open: look for a join request every two seconds; it lasts ten minutes (13 §6).
 useEffect(()=>{
  if(state.step!=='invite'||!state.invitation||state.expired)return
  const {invitation:current,qr}=state
  const expire=setTimeout(()=>setState({step:'invite',expired:true}),DEVICE_TIMING.invite)
  const poll=setInterval(async()=>{
   if(asking.current)return;asking.current=true
   try{const r=await space.action({action:'requests'});const request=(r?.requests??[]).find((q:any)=>typeof q.code==='string'&&!seen.current.has(q.device));if(request){seen.current.add(request.device);setState({step:'confirm',device:request.device,code:request.code,invitation:current,qr:qr!})}}
   catch{/* Offline for a moment: the next tick asks again. */}finally{asking.current=false}
  },DEVICE_TIMING.poll)
  return()=>{clearTimeout(expire);clearInterval(poll)}
 },[invitation,state.step,space])
 const create=async()=>{
  if(!hub.trim()||busy)return;setBusy(true);setError('')
  try{const r=await space.action({action:'create',hubUrl:hub.trim()});if(typeof r?.error==='string'){setError(r.error==='invalid_action'?label('这不是有效的服务器地址','That isn’t a valid server address'):failure(r.error));return}setState({step:'recovery',code:r.recoveryCode})}
  finally{setBusy(false)}
 }
 const admit=async(device:string)=>{
  setBusy(true);setError('')
  try{const r=await space.action({action:'admit',device});if(typeof r?.error==='string'){seen.current.delete(device);setError(label('加入没有完成，请重试','Joining didn’t finish. Try again.'));return}onClose()}
  finally{setBusy(false)}
 }
 return <Dialog.Root open onOpenChange={open=>{if(!open&&state.step!=='recovery')onClose()}}>
  <Dialog.Content maxWidth="400px" className="devices-dialog devices-add" aria-describedby={undefined}>
   {state.step==='hub'&&<form onSubmit={event=>{event.preventDefault();void create()}}>
    <Dialog.Title>{label('同步服务器地址','Sync server address')}</Dialog.Title>
    <p className="devices-lead">{label('设备之间经你的同步服务器传递加密后的内容，服务器读不到。','Devices pass end-to-end encrypted content through your sync server; the server can’t read it.')}</p>
    <TextField.Root id="devices-hub-url" size="3" placeholder="https://" value={hub} autoFocus onChange={event=>setHub(event.target.value)} disabled={busy}/>
    <div className="devices-dialog-actions"><Dialog.Close><Button type="button" variant="soft" color="gray">{label('取消','Cancel')}</Button></Dialog.Close><Button id="devices-create" type="submit" variant="soft" className="soft" disabled={busy||!hub.trim()}>{busy?label('正在准备…','Preparing…'):label('继续','Continue')}</Button></div>
   </form>}
   {state.step==='recovery'&&<>
    <Dialog.Title>{label('保存恢复码','Save your recovery code')}</Dialog.Title>
    <p className="devices-lead">{label('所有设备都丢了时，用它找回这个 Space。只显示这一次。','If every device is lost, this recovers the Space. Shown only this once.')}</p>
    <div className="devices-recovery" id="devices-recovery">{groups(state.code).split('-').reduce((lines:string[][],group,index)=>{if(index%3===0)lines.push([]);lines.at(-1)!.push(group);return lines},[]).map(line=><span key={line.join('-')}>{line.join('-')}</span>)}</div>
    <div className="devices-dialog-actions devices-even"><Button variant="outline" color="gray" onClick={()=>void copy(groups(state.code))}>{label('复制','Copy')}</Button><Button id="devices-recovery-saved" variant="soft" className="soft" onClick={()=>void invite()}>{label('已保存','Saved')}</Button></div>
   </>}
   {state.step==='invite'&&<div className="devices-center">
    <Dialog.Title>{label('用另一台设备上的诺诺扫码','Scan with Nova on your other device')}</Dialog.Title>
    {state.invitation&&state.qr&&!state.expired?<>
     <QrCode qr={state.qr} text={state.invitation}/>
     <p className="devices-lead">{label('手机：诺诺 › 扫码加入','Phone: Nova › Scan to join')}<br/>{label('10 分钟内有效','Valid for 10 minutes')}</p>
     <Button id="devices-copy-invitation" variant="outline" color="gray" onClick={()=>void copy(state.invitation!)}>{label('复制邀请链接','Copy invitation link')}</Button>
    </>:state.expired?<Button id="devices-reinvite" variant="outline" color="gray" onClick={()=>void invite()}>{label('重新生成','Try again')}</Button>:<p className="devices-lead" role="status">{label('正在准备…','Preparing…')}</p>}
   </div>}
   {state.step==='confirm'&&<div className="devices-center">
    <Dialog.Title>{label('有设备想加入','A device wants to join')}</Dialog.Title>
    <p className="devices-lead">{label('那台设备上显示的数字一样吗？','Does the other device show the same number?')}</p>
    <div className="devices-digits" id="devices-digits" aria-label={state.code.split('').join(' ')}>{digits(state.code)}</div>
    <div className="devices-stack">
     <Button id="devices-admit" size="3" variant="soft" className="soft" disabled={busy} onClick={()=>void admit(state.device)}>{label('一样，加入','Same, let it join')}</Button>
     <Button id="devices-reject" size="3" variant="ghost" color="gray" className="ghost" disabled={busy} onClick={()=>{setState({step:'invite',expired:true});setError(label('可能扫到了别人的码，请重新添加','Someone else may have scanned it. Add the device again.'))}}>{label('不一样','Not the same')}</Button>
    </div>
   </div>}
   {error&&<p className="devices-error" role="alert">{error}</p>}
  </Dialog.Content>
 </Dialog.Root>
}

/** ⓪'s second way in: paste an invitation from a device already in a Space, then wait for it to compare the digits. */
function JoinSpace({space,onClose}:{space:Space,onClose:()=>void}){
 const close=useRef(onClose);close.current=onClose
 const [text,setText]=useState(''),[code,setCode]=useState<string|null>(null),[error,setError]=useState(''),[busy,setBusy]=useState(false)
 useEffect(()=>{
  if(code===null)return
  let asking=false
  const since=Date.now()
  const poll=setInterval(async()=>{
   if(asking)return;asking=true
   try{const r=await space.action({action:'join_poll'});if(r?.admitted===true){clearInterval(poll);close.current()}else if(Date.now()-since>DEVICE_TIMING.invite){clearInterval(poll);setCode(null);setError(label('对方没有批准','The other device didn’t approve'))}}
   catch{/* Offline for a moment: the next tick asks again. */}finally{asking=false}
  },DEVICE_TIMING.poll)
  return()=>clearInterval(poll)
 },[code,space])
 const join=async()=>{
  if(!text.trim()||busy)return;setBusy(true);setError('')
  try{const r=await space.action({action:'join',invitation:text.trim()});if(typeof r?.error==='string'){setError(r.error==='invalid_invitation'||r.error==='invalid_action'?label('这不是诺诺的邀请链接，或已过期，请在那台设备上重新添加','That isn’t a Nova invitation, or it expired. Add the device again on the other device.'):r.error==='unreachable'?label('连不上，联网后再试','Can’t connect. Try again when online.'):label(`没能加入（${r.error}）`,`Couldn’t join (${r.error})`));return}setCode(r.code)}
  finally{setBusy(false)}
 }
 return <Dialog.Root open onOpenChange={open=>{if(!open)onClose()}}>
  <Dialog.Content maxWidth="420px" className="devices-dialog" aria-describedby={undefined}>
   {code===null?<form onSubmit={event=>{event.preventDefault();void join()}}>
    <Dialog.Title>{label('加入已有的 Space','Join an existing Space')}</Dialog.Title>
    <p className="devices-lead">{label('在已有诺诺的设备上打开 设置 › 设备 › 添加设备，复制邀请链接粘贴到这里。','On a device that already has Nova, open Settings › Devices › Add device, copy the invitation link and paste it here.')}</p>
    <TextField.Root id="devices-invitation" size="3" placeholder={label('粘贴邀请链接','Paste the invitation link')} value={text} autoFocus onChange={event=>setText(event.target.value)} disabled={busy}/>
    <p className="devices-lead">{label('加入后，你的对话、日记、待办和明确让我记住的事都会带过去；我自己推断的记忆会在那边重新整理一遍。','Your conversations, diary, to-dos and things you asked me to remember come along; memories I inferred myself are worked out again there.')}</p>
    <div className="devices-dialog-actions"><Dialog.Close><Button type="button" variant="soft" color="gray">{label('取消','Cancel')}</Button></Dialog.Close><Button id="devices-join-submit" type="submit" variant="soft" className="soft" disabled={busy||!text.trim()}>{label('加入','Join')}</Button></div>
   </form>:<div className="devices-center">
    <Dialog.Title>{label('在另一台设备上确认','Confirm on the other device')}</Dialog.Title>
    <div className="devices-digits" id="devices-join-digits">{digits(code)}</div>
    <p className="devices-lead">{label('核对那台设备显示的数字和这里一样，然后在那台设备上点「一样，加入」。','Check the other device shows the same number, then tap “Same, let it join” there.')}</p>
    <p className="devices-lead" role="status">{label('等待中…','Waiting…')}</p>
    <Dialog.Close><Button variant="soft" color="gray">{label('取消','Cancel')}</Button></Dialog.Close>
   </div>}
   {error&&<p className="devices-error" role="alert">{error}</p>}
  </Dialog.Content>
 </Dialog.Root>
}
