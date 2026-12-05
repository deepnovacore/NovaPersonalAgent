import React,{useEffect,useRef,useState} from 'react'
import {t} from '../../locale.mjs'
import {Action,type Context} from './controls'

/**
 * 15 §P5, board A ②: approvals from any device of the Space, on every device at once. The first answer wins; a card
 * answered elsewhere folds into one line. A critical operation is approved with Touch ID here, or on the phone when
 * this computer has none; the device that asked never approves its own critical operation.
 */
export function SpaceApprovalCards({c,run,api}:Context){
 // A delegated task's "still want it?" is answered on its task card (space-tasks.tsx), not here.
 const cards:any[]=(c.snapshot?.space_approvals??[]).filter((card:any)=>card.ask?.kind!=='start')
 const [touchId,setTouchId]=useState(false),[busy,setBusy]=useState<Set<string>>(new Set()),[errors,setErrors]=useState<Record<string,string>>({}),[closed,setClosed]=useState<Set<string>>(new Set())
 const lock=useRef(new Set<string>()),seen=useRef(new Set<string>())
 useEffect(()=>{let live=true;void Promise.resolve(api?.space?.touchId?.()).then(v=>{if(live)setTouchId(v===true)}).catch(()=>{});return()=>{live=false}},[api])
 // An answered card folds into one line only where it was seen waiting; older answers stay out of the way.
 for(const card of cards)if(card.state!=='answered')seen.current.add(card.approval)
 const shown=cards.filter(card=>card.state!=='answered'||seen.current.has(card.approval)&&!closed.has(card.approval))
 if(!shown.length)return null
 const answer=(card:any,decision:'approve'|'deny',forTask=false)=>{
  const id=card.approval
  if(lock.current.has(id)||!c.connected)return
  lock.current.add(id);setBusy(new Set(lock.current));setErrors(({[id]:_,...rest})=>rest)
  void run(async()=>{try{const result=await api?.space?.answerApproval?.({approval:id,decision,...(forTask?{forTask:true}:{}),summary:card.ask?.summary??''});if(result?.error)setErrors(e=>({...e,[id]:refusal(result.error)}))}finally{lock.current.delete(id);setBusy(new Set(lock.current))}})
 }
 return <section className="space-approvals" aria-label={t('需要你确认')}>{shown.map(card=>{
  const from=card.from_name??card.from,summary=card.ask?.summary??'',title=card.ask?.title,detail=card.ask?.detail,waiting=busy.has(card.approval)||card.standing==='pending'
  if(card.state==='answered'){
   const where=card.answered_here?t('这台电脑'):card.answered_by_name??card.answeredBy
   return <p key={card.approval} className="space-approval-folded" role="status" data-approval-id={card.approval}><span>{card.decision==='approve'?t('已在 {0} 上允许 · {1}',where,summary):t('已在 {0} 上拒绝 · {1}',where,summary)}</span><Action className="ghost" aria-label={t('收起')} onClick={()=>setClosed(s=>new Set(s).add(card.approval))}>×</Action></p>
  }
  const released=card.state==='released',critical=card.critical===true
  // Q16: the device that asked never approves its own critical operation; Q15: no Touch ID here means the phone does it.
  const elsewhere=critical&&(!card.answerable||!touchId)
  return <article key={card.approval} className="space-approval-card" role="alert" data-approval-id={card.approval} data-critical={critical} data-state={card.state} aria-busy={waiting}>
   <h3 className="space-approval-title">{t('{0} 想{1}',from,summary)}</h3>
   {title&&<p className="space-approval-task">{title}</p>}
   {released&&<p className="space-approval-note">{t('等了 15 分钟，任务先停下了，{0} 已释放工作区。允许后从头再做。',from)}</p>}
   {detail&&<pre className="space-approval-detail">{detail}</pre>}
   <div className="space-approval-actions">
    {elsewhere?<>
     <p className="space-approval-note">{card.answerable?t('请在手机上确认'):t('请在另一台设备上确认')}</p>
     {card.answerable&&<Action className="ghost" disabled={!c.connected||waiting} onClick={()=>answer(card,'deny')}>{t('不允许')}</Action>}
    </>:<>
     <Action className="soft" disabled={!c.connected||waiting} onClick={()=>answer(card,'approve')}>{released?t('允许并重做'):critical?t('用触控 ID 允许'):t('允许')}</Action>
     <Action className="ghost" disabled={!c.connected||waiting} onClick={()=>answer(card,'deny')}>{released?t('不做了'):t('不允许')}</Action>
     {!critical&&!released&&card.task&&<Action className="ghost" disabled={!c.connected||waiting} onClick={()=>answer(card,'approve',true)}>{t('这个任务里都允许')}</Action>}
    </>}
    {card.standing==='pending'&&<small className="hint">{t('正在送达…')}</small>}
    {errors[card.approval]&&<small className="hint" role="alert">{errors[card.approval]}</small>}
   </div>
  </article>
 })}</section>
}

function refusal(code:string){
 switch(code){
  case 'local_auth_unavailable':return t('这台电脑没有触控 ID，请在手机上确认')
  case 'local_auth_failed':return t('没有通过触控 ID，未允许')
  case 'answered':return t('已经有设备答复了')
  default:return t('没有送出，请稍后再试')
 }
}
