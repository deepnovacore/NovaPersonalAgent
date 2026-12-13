import React,{useEffect,useRef,useState} from 'react'
import {t} from '../../locale.mjs'
import {Action,type Context} from './controls'

/**
 * 15 §P4, board A ①: tasks handed to another device of the Space, as cards in the conversation they came from. A card
 * says where it runs or what it waits for; a finished task is an ordinary result message, so only a result that needs
 * the person (unknown, expired) keeps its card. Only the device that handed it over moves or cancels it; any device may
 * answer "still want it?" after a long wait.
 */
export function SpaceTaskCards({c,run,api}:Context){
 const all:any[]=c.snapshot?.space_tasks??[]
 const [closed,setClosed]=useState<Set<string>>(new Set()),[busy,setBusy]=useState<Set<string>>(new Set()),[errors,setErrors]=useState<Record<string,string>>({}),[menu,setMenu]=useState<string|null>(null),[open,setOpen]=useState<Set<string>>(new Set())
 const lock=useRef(new Set<string>())
 const shown=all.filter(card=>card.conversation===c.selectedId&&['waiting','confirm','running','unknown','expired'].includes(card.state)&&!closed.has(card.task))
 if(!shown.length)return null
 const act=(card:any,input:Record<string,unknown>)=>{
  const id=card.task
  if(lock.current.has(id)||!c.connected)return
  lock.current.add(id);setBusy(new Set(lock.current));setErrors(({[id]:_,...rest})=>rest);setMenu(null)
  void run(async()=>{try{const result=await api?.space?.task?.({task:id,...input});if(result?.error)setErrors(e=>({...e,[id]:t('没有送出，请稍后再试')}))}finally{lock.current.delete(id);setBusy(new Set(lock.current))}})
 }
 return <section className="space-tasks" aria-label={t('交给别的设备的任务')}>{shown.map(card=>{
  const where=card.executor_name??card.executor,others:any[]=card.mine?card.others??[]:[],waiting=busy.has(card.task),disabled=!c.connected||waiting
  const swap=others.length>0&&!card.cancelRequested&&(card.state==='waiting'||card.state==='running')&&<span className="space-task-swap">
   {others.length===1?<Action className="ghost space-task-link" disabled={disabled} onClick={()=>act(card,{action:'reassign',device:others[0].device})}>{t('换一台')}</Action>
    :<><Action className="ghost space-task-link" aria-expanded={menu===card.task} disabled={disabled} onClick={()=>setMenu(menu===card.task?null:card.task)}>{t('换一台')}</Action>
     {menu===card.task&&<span className="space-task-menu" role="menu">{others.map(o=><Action key={o.device} role="menuitem" className="ghost" onClick={()=>act(card,{action:'reassign',device:o.device})}>{o.name}</Action>)}</span>}</>}
  </span>
  // "查看进展": asked of the executor while open (board space-task-progress-1207 A); nothing of it is on the log.
  const expanded=open.has(card.task)
  const view=(card.state==='running'||card.state==='unknown')&&<Action className="ghost space-task-link" aria-expanded={expanded} onClick={()=>setOpen(s=>{const next=new Set(s);if(!next.delete(card.task))next.add(card.task);return next})}>{expanded?t('收起进展'):t('查看进展')}</Action>
  let status:string,note:string|null=null,actions:React.ReactNode=null
  switch(card.state){
   case 'running':{
    const minutes=card.since?Math.max(1,Math.round((Date.now()-Date.parse(card.since))/60000)):null
    status=minutes?t('在 {0} 上做 · {1} 分钟',where,minutes):t('在 {0} 上做',where)
    if(card.cancelRequested)note=t('正在停下…')
    actions=<>{view}{card.mine&&<>{swap}{!card.cancelRequested&&<Action className="ghost space-task-link" disabled={disabled} onClick={()=>act(card,{action:'cancel'})}>{t('取消')}</Action>}</>}</>
    break
   }
   case 'waiting':
    status=t('等 {0} 上线',where);note=t('上线后自动开始 · 24 小时内有效')
    actions=card.mine&&<>{swap}<Action className="ghost space-task-link" disabled={disabled} onClick={()=>act(card,{action:'cancel'})}>{t('取消')}</Action></>
    break
   case 'confirm':{
    const hours=Math.max(1,Math.round((Date.now()-Date.parse(card.created))/3600000))
    status=t('{0} 上线了',where);note=t('这个任务排了 {0} 小时，还要做吗？',hours)
    actions=<><Action className="soft" disabled={disabled} onClick={()=>act(card,{action:'confirm',start:true})}>{t('开始')}</Action><Action className="ghost" disabled={disabled} onClick={()=>act(card,{action:'confirm',start:false})}>{t('不用了')}</Action></>
    break
   }
   case 'unknown':
    status=t('结果未知');note=t('{0} 中途断开，不知道做到哪一步。做过的操作不会重放。',where)
    actions=<>{view}{card.mine&&<Action className="soft" disabled={disabled} onClick={()=>act(card,{action:'redo'})}>{t('重新做')}</Action>}<Action className="ghost" aria-label={t('收起')} onClick={()=>setClosed(s=>new Set(s).add(card.task))}>×</Action></>
    break
   default:
    status=t('已过期');note=t('{0} 24 小时内没有上线',where)
    actions=<>{card.mine&&<Action className="soft" disabled={disabled} onClick={()=>act(card,{action:'redo'})}>{t('重新交代')}</Action>}<Action className="ghost" aria-label={t('收起')} onClick={()=>setClosed(s=>new Set(s).add(card.task))}>×</Action></>
  }
  return <article key={card.task} className="space-task-card" data-task-id={card.task} data-state={card.state} aria-busy={waiting}>
   <h3 className="space-task-title">{card.title}</h3>
   <p className="space-task-status" data-state={card.state}>{status}</p>
   {note&&<p className="space-task-note">{note}</p>}
   {view&&expanded&&<TaskProgress task={card.task} where={where} unknown={card.state==='unknown'} api={api} connected={c.connected}/>}
   {actions&&<div className="space-task-actions">{actions}{errors[card.task]&&<small className="hint" role="alert">{errors[card.task]}</small>}</div>}
  </article>
 })}</section>
}

/** While the card is open it asks again this often; closing it stops (board space-task-progress-1207 A ③). */
export const PROGRESS_REFRESH_MS=15_000

/**
 * The executor's latest steps, asked of it now (board A ②③). An executor that cannot be reached says so without an
 * error or a retry button, and the next ask fills it in once it is back (board B ④⑤); one too old to answer says that
 * instead, with any steps the log still holds from it. Cut off from the runtime there is nobody to ask: it says so at
 * once, stops asking, and keeps the steps it last got with the time it got them, never "just now".
 */
function TaskProgress({task,where,unknown,api,connected}:{task:string,where:string,unknown:boolean,api:any,connected:boolean}){
 const [state,setState]=useState<{steps:any[],at:number,unsupported?:boolean}|'loading'|'unreachable'>('loading')
 useEffect(()=>{
  if(!connected)return
  let live=true
  const ask=async()=>{
   try{
    const result=await api?.space?.task?.({task,action:'progress'})
    if(!live)return
    setState(result?.error==='unsupported'?{steps:Array.isArray(result.steps)?result.steps:[],at:Date.now(),unsupported:true}
     :Array.isArray(result?.steps)?{steps:result.steps,at:Date.now()}:'unreachable')
   }catch{if(live)setState('unreachable')}
  }
  void ask()
  const timer=setInterval(()=>{void ask()},PROGRESS_REFRESH_MS)
  return()=>{live=false;clearInterval(timer)}
 },[task,api,connected])
 const steps=(list:any[])=><ol className="space-task-steps" aria-label={t('最近几步')}>{list.map((step:any,i:number)=><li key={i}>{step.at&&<time dateTime={step.at}>{clock(step.at)}</time>}<span>{typeof step.narration==='string'&&step.narration.trim()&&<span className="space-task-said">{step.narration.trim()}</span>}{step.text}</span></li>)}</ol>
 if(!connected){
  const kept=typeof state==='object'&&state.steps.length?state:null
  return <div className="space-task-progress"><p className="space-task-note">{t('和本机服务断开了，暂时看不到进展。连上后自动刷新。')}</p>
   {kept&&<>{steps(kept.steps)}<p className="space-task-meta">{kept.unsupported?t('{0} 早先报告的步骤',where):t('来自 {0} · {1} 更新',where,clock(new Date(kept.at).toISOString()))}</p></>}</div>
 }
 if(state==='loading')return <div className="space-task-progress" aria-busy="true"><p className="space-task-note"><span className="space-task-spinner" aria-hidden="true"/>{t('正在问 {0}…',where)}</p></div>
 if(state==='unreachable')return <div className="space-task-progress"><p className="space-task-note">{unknown?t('{0} 上线后可以在这里看它做到了哪一步。',where):t('{0} 暂时连不上，看不到进展。任务还在它那里继续做，做完结果会发回这里。',where)}</p>{!unknown&&<p className="space-task-meta">{t('{0} 上线后自动刷新',where)}</p>}</div>
 if(state.unsupported)return <div className="space-task-progress">
  <p className="space-task-note">{unknown?t('{0} 的版本较旧，看不到它做到了哪一步。',where):t('{0} 的版本较旧，看不到实时进展。任务还在它那里继续做，做完结果会发回这里。',where)}</p>
  {state.steps.length>0&&<>{steps(state.steps)}<p className="space-task-meta">{t('{0} 早先报告的步骤',where)}</p></>}
 </div>
 return <div className="space-task-progress">
  {state.steps.length?steps(state.steps):<p className="space-task-note">{t('还没有可以看的步骤')}</p>}
  {/* Back from a disconnect, the kept steps show until the next answer: "just now" only for a recent one. */}
  {Date.now()-state.at<2*PROGRESS_REFRESH_MS?<p className="space-task-meta"><span className="space-task-live" aria-hidden="true"/>{t('来自 {0} · 刚刚',where)}</p>
   :<p className="space-task-meta">{t('来自 {0} · {1} 更新',where,clock(new Date(state.at).toISOString()))}</p>}
 </div>
}

/** A step's time as the clock shows it (local, hours and minutes). */
function clock(at:string):string{const d=new Date(at);return Number.isNaN(d.getTime())?'':`${String(d.getHours()).padStart(2,'0')}:${String(d.getMinutes()).padStart(2,'0')}`}
