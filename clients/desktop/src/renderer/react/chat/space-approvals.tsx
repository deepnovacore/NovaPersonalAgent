import React,{useRef,useState} from 'react'
import {Check,X} from 'lucide-react'
import {t} from '../../locale.mjs'
import {Action,type Context} from './controls'

/**
 * 15 §P5, board A ②: approvals from any device of the Space, on every device at once. The first answer wins; a card
 * answered elsewhere folds into one line. A critical operation (deleting, sudo, rewriting git history) asks every time
 * and is never covered by "allow for this task"; the device that asked never approves its own.
 */
export function SpaceApprovalCards({c,run,api}:Context){
 // A delegated task's "still want it?" is answered on its task card (space-tasks.tsx), not here.
 const cards:any[]=(c.snapshot?.space_approvals??[]).filter((card:any)=>card.ask?.kind!=='start')
 const [busy,setBusy]=useState<Set<string>>(new Set()),[errors,setErrors]=useState<Record<string,string>>({}),[closed,setClosed]=useState<Set<string>>(new Set())
 const lock=useRef(new Set<string>()),seen=useRef(new Set<string>())
 // An answered card folds into one line only where it was seen waiting; older answers stay out of the way.
 for(const card of cards)if(card.state!=='answered')seen.current.add(card.approval)
 const shown=cards.filter(card=>card.state!=='answered'||seen.current.has(card.approval)&&!closed.has(card.approval))
 if(!shown.length)return null
 const answer=(card:any,decision:'approve'|'deny',forTask=false)=>{
  const id=card.approval
  if(lock.current.has(id)||!c.connected)return
  lock.current.add(id);setBusy(new Set(lock.current));setErrors(({[id]:_,...rest})=>rest)
  void run(async()=>{try{const result=await api?.space?.answerApproval?.({approval:id,decision,...(forTask?{forTask:true}:{})});if(result?.error)setErrors(e=>({...e,[id]:refusal(result.error)}))}finally{lock.current.delete(id);setBusy(new Set(lock.current))}})
 }
 // Answers from the same device with the same outcome that follow one another fold into one receipt.
 const items:any[]=[]
 for(const card of shown){
  if(card.state!=='answered'){items.push(card);continue}
  const where=card.answered_here?t('这台电脑'):card.answered_by_name??card.answeredBy,last=items.at(-1)
  if(last?.receipt&&last.where===where&&last.decision===card.decision)last.cards.push(card)
  else items.push({receipt:true,where,decision:card.decision,cards:[card]})
 }
 return <section className="space-approvals" aria-label={t('需要你确认')}>{items.map(card=>{
  if(card.receipt){
   const summaries=[...new Set(card.cards.map((answered:any)=>answered.ask?.summary??'').filter(Boolean))].join(t('、')),count=card.cards.length,allow=card.decision==='approve'
   const text=count===1?(allow?t('已在 {0} 上允许 · {1}',card.where,summaries):t('已在 {0} 上拒绝 · {1}',card.where,summaries)):(allow?t('已在 {0} 上允许 {1} 项 · {2}',card.where,count,summaries):t('已在 {0} 上拒绝 {1} 项 · {2}',card.where,count,summaries))
   return <p key={card.cards[0].approval} className="space-approval-folded" role="status" data-decision={allow?'approve':'deny'} data-approval-id={card.cards.map((answered:any)=>answered.approval).join(' ')} title={text}>{allow?<Check size={13} aria-hidden="true"/>:<X size={13} aria-hidden="true"/>}<span>{text}</span><Action className="ghost" aria-label={t('收起')} onClick={()=>setClosed(s=>{const next=new Set(s);for(const answered of card.cards)next.add(answered.approval);return next})}>×</Action></p>
  }
  const from=card.from_name??card.from,summary=card.ask?.summary??'',title=card.ask?.title,detail=card.ask?.detail,waiting=busy.has(card.approval)||card.standing==='pending'
  const released=card.state==='released',critical=card.critical===true
  // Q16: the device that asked never approves its own critical operation.
  const elsewhere=critical&&!card.answerable
  return <article key={card.approval} className="space-approval-card" role="alert" data-approval-id={card.approval} data-critical={critical} data-state={card.state} aria-busy={waiting}>
   <h3 className="space-approval-title">{t('{0} 想{1}',from,summary)}</h3>
   {title&&<p className="space-approval-task">{title}</p>}
   {released&&<p className="space-approval-note">{t('等了 15 分钟，任务先停下了，{0} 已释放工作区。允许后从头再做。',from)}</p>}
   {detail&&<pre className="space-approval-detail">{detail}</pre>}
   {critical&&!released&&<p className="space-approval-note">{t('会删除文件或改动系统，每次都会问你')}</p>}
   <div className="space-approval-actions">
    {elsewhere?<>
     <p className="space-approval-note">{t('请在另一台设备上确认')}</p>
    </>:<>
     <Action className="soft" disabled={!c.connected||waiting} onClick={()=>answer(card,'approve')}>{released?t('允许并重做'):t('允许')}</Action>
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
  case 'answered':return t('已经有设备答复了')
  default:return t('没有送出，请稍后再试')
 }
}
