import React,{useCallback,useEffect,useLayoutEffect,useRef,useState} from 'react'
import {Button,Tooltip} from '@radix-ui/themes'
import {ArrowLeft,ArrowDown,Send,User,Bot,Square,RotateCcw} from 'lucide-react'
import {t,message,shown} from '../../locale.mjs'
import {useOrch} from './context'
import {ThreadTimeline} from './worker-thread'
import type {WorkerDetail,WorkerThreadItem,WorkerView} from './types'
import {ErrorBox,Skeleton,StatusDot,duration,errorText} from './ui'
import {BackendInfo} from './backend-info'

const POLL_MS=1500,NEAR_BOTTOM=48
export function WorkerPage({workerId,onBack,backLabel='返回智能体'}:{workerId:string;onBack:()=>void;backLabel?:string}){
 const {command,connected,orch,run}=useOrch()
 const [worker,setWorker]=useState<WorkerView|null>(null),[items,setItems]=useState<WorkerThreadItem[]>([]),[error,setError]=useState(''),[sendError,setSendError]=useState(''),[permissionError,setPermissionError]=useState(''),[text,setText]=useState(''),[busy,setBusy]=useState(false),[unseen,setUnseen]=useState(0)
 const cursor=useRef(0),scroller=useRef<HTMLDivElement>(null),stick=useRef(true),alive=useRef(true),inflight=useRef(false),workerRevision=useRef(0)
 const applyWorker=(value:WorkerView)=>{workerRevision.current++;setWorker(value)}
 const poll=useCallback(async()=>{
  if(inflight.current)return;inflight.current=true
  const revision=workerRevision.current
  try{
   const d:WorkerDetail=await command('orch.worker.get',{worker_id:workerId,after:cursor.current})
   if(!alive.current)return
   if(revision===workerRevision.current)setWorker(d.worker)
   setError('')
    if(d.thread.length){cursor.current=d.next;setItems(prev=>{const next=[...prev];for(const item of d.thread){const at=item.kind==='permission'?next.findIndex(old=>old.kind==='permission'&&old.request_id===item.request_id):-1;if(at>=0)next[at]=item;else next.push(item)}return next});if(!stick.current)setUnseen(n=>n+d.thread.length)}
  }catch(e){if(alive.current)setError(errorText(e))}finally{inflight.current=false}
 },[command,workerId])
 useEffect(()=>{alive.current=true;cursor.current=0;setItems([]);setWorker(null);void poll();const timer=setInterval(()=>void poll(),POLL_MS);return()=>{alive.current=false;clearInterval(timer)}},[poll])
 useEffect(()=>{if(orch?.revision!==undefined)void poll()},[orch?.revision])
 useLayoutEffect(()=>{const node=scroller.current;if(node&&stick.current)node.scrollTop=node.scrollHeight},[items])
 const onScroll=()=>{const n=scroller.current;if(!n)return;stick.current=n.scrollHeight-n.scrollTop-n.clientHeight<NEAR_BOTTOM;if(stick.current)setUnseen(0)}
 const jump=()=>{const n=scroller.current;if(n){stick.current=true;n.scrollTop=n.scrollHeight;setUnseen(0)}}
 const act=(method:string,params:object={})=>run(async()=>{setBusy(true);try{const reply:WorkerView=await command(method,{worker_id:workerId,...params});applyWorker(reply);await poll()}finally{setBusy(false)}})
 /** A stale or already-settled request is refused with `accepted:false`; the list refresh will show the real state. */
 const decide=(requestId:string,allow:boolean)=>void run(async()=>{
  setBusy(true);setPermissionError('')
  try{
   const reply:any=await command('orch.worker.permission',{worker_id:workerId,request_id:requestId,allow})
   if(reply?.accepted===false)setPermissionError(message('审批请求已失效，请刷新后重试。'))
   await poll()
  }finally{setBusy(false)}
 })
 const send=()=>{const body=text.trim();if(!body||busy||!connected||!worker||!['working','waiting'].includes(worker.state))return;void run(async()=>{setBusy(true);setSendError('');try{const reply:{worker:WorkerView}=await command('orch.worker.input',{worker_id:workerId,text:body});applyWorker(reply.worker);setText(value=>value.trim()===body?'':value);stick.current=true;await poll()}catch{setSendError(message('本次输入未送达；请保留内容并稍后重试。'))}finally{setBusy(false)}})}
 if(!worker)return <section className="orch-page">{error?<><BackBar onBack={onBack} label={backLabel}/><ErrorBox message={error} onRetry={()=>void poll()}/></>:<Skeleton rows={2}/>}</section>
 const over=!['queued','working','waiting'].includes(worker.state),mine=worker.controller==='user',pending=items.some(i=>i.kind==='permission'&&i.decision==='pending')
 const inactive=!connected?'连接已断开':worker.state==='unknown'?'执行状态待核实':over?'本次执行已结束':''
 const busyReason=busy?'正在处理上一项操作':''
 const inputReason=inactive||(worker.state==='queued'?'智能体正在启动':'')
 const sendReason=inputReason||busyReason||(!text.trim()?'先输入一条消息':'')
 const handbackReason=inputReason||busyReason||(!mine?'当前由 NearSide 控制':'')

 return <section className="orch-page orch-worker-page" aria-label={worker.title}>
  <BackBar onBack={onBack} label={backLabel}/>
  <header className="orch-worker-head"><h2>{worker.title}</h2>
    <div className="orch-worker-meta"><StatusDot state={worker.state}/>{worker.workspace_id?<><span className="orch-tag" data-tone="muted">{worker.workspace_name}</span><span className="orch-tag" data-tone="muted">{worker.backend}</span><BackendInfo backend={worker.backend}/></>:<span className="orch-tag" data-tone="muted">{t('通用智能体')}</span>}<span className="orch-time">{duration(worker.started_at,over?worker.updated_at:Date.now())}</span>
    <span className="orch-controller" data-who={worker.controller}>{mine?<User size={13} aria-hidden="true"/>:<Bot size={13} aria-hidden="true"/>}{t('控制者')}：{mine?t('你'):'NearSide'}</span></div></header>
  {error&&<ErrorBox message={error}/>}
  {permissionError&&<ErrorBox message={shown(permissionError)}/>}
  {worker.state==='unknown'&&<div className="orch-banner"><p>{t(worker.workspace_id?'请先人工检查工作区改动与执行结果。释放前会再次核验执行进程已不存在；不会重跑。':'通用智能体的执行已中断，可以结束本次执行。')}</p><Button disabled={!connected||busy} onClick={()=>void act('orch.worker.resolve',{outcome:'release'})}>{t(worker.workspace_id?'我已核对，释放':'结束本次执行')}</Button></div>}
  <div className="orch-thread-wrap"><div className="orch-thread" ref={scroller} onScroll={onScroll} role="log" aria-live="off" aria-label={t('消息流')} tabIndex={0}>
   {items.length===0?<p className="orch-sub" role="status">{t('还没有消息。')}</p>:<ThreadTimeline items={items} disabled={!connected||busy} decide={decide}/>}
  </div>{unseen>0&&<button type="button" className="orch-jump" onClick={jump}><ArrowDown size={13}/>{t('{0} 条新消息',unseen)}</button>}</div>
  <div className="orch-compose">
   {sendError&&<ErrorBox message={shown(sendError)}/>}
   <p className="orch-compose-hint">{t(inputReason||(mine?'你正在控制该智能体。':'发送消息将接管该智能体。'))}</p>
   <div className="orch-compose-row">
    <DisabledHint reason={inputReason} className="orch-compose-editor">
     <textarea value={text} rows={2} maxLength={4000} disabled={Boolean(inputReason)} placeholder={t('给智能体发消息…')} aria-label={t('给智能体发消息')} onChange={e=>setText(e.target.value)} onKeyDown={e=>{if(e.key==='Enter'&&!e.shiftKey&&!e.nativeEvent.isComposing&&e.nativeEvent.keyCode!==229){e.preventDefault();send()}}}/>
    </DisabledHint>
    <DisabledHint reason={sendReason}><Button disabled={Boolean(sendReason)} onClick={send}><Send size={14} aria-hidden="true"/>{t('发送')}</Button></DisabledHint>
   </div>
   <div className="orch-compose-actions">
    <DisabledHint reason={inactive||busyReason}><Button size="1" variant="ghost" color="gray" disabled={Boolean(inactive||busyReason)} onClick={()=>void act('orch.worker.cancel')}><Square size={12} aria-hidden="true"/>{t('停止执行')}</Button></DisabledHint>
    <DisabledHint reason={handbackReason}><Button size="1" variant="ghost" color="gray" disabled={Boolean(handbackReason)} onClick={()=>void act('orch.worker.handback')}><RotateCcw size={12} aria-hidden="true"/>{t('交还 NearSide')}</Button></DisabledHint>
    {pending&&<span className="orch-sub">{t('有待处理的许可请求。')}</span>}
   </div>
  </div>
 </section>
}
function DisabledHint({reason,className,children}:{reason:string;className?:string;children:React.ReactNode}){
 const trigger=<span className={['orch-control-hint',className].filter(Boolean).join(' ')} data-disabled={Boolean(reason)} tabIndex={reason?0:undefined} aria-label={reason?t(reason):undefined}>{children}</span>
 return <Tooltip open={reason?undefined:false} content={reason?t(reason):''}>{trigger}</Tooltip>
}
function BackBar({onBack,label}:{onBack:()=>void;label:string}){return <button type="button" className="orch-back" onClick={onBack}><ArrowLeft size={14} aria-hidden="true"/>{t(label)}</button>}
