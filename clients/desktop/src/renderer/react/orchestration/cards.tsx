import React,{useRef,useState} from 'react'
import {Button,Tooltip} from '@radix-ui/themes'
import {ExternalLink,Eye,Loader2,CheckCircle2,Bot,MessageSquare,GitPullRequest,FolderGit2,ChevronRight,Send} from 'lucide-react'
import {t,currentLanguage,message,shown} from '../../locale.mjs'
import {safeURL} from '../pages/shared'
import {useOrch} from './context'
import {COPY,FEISHU_MODES,TIER,type CardAction,type OrchCard} from './types'
import {Tag,StatusDot,STATE_LABEL,ago,errorText} from './ui'

export const httpsURL=(value:any)=>{const url=safeURL(value);return url&&url.startsWith('https:')?url:null}
const DISPOSITION:Record<string,{label:string;tone:string}>={running:{label:'执行中',tone:'progress'},done:{label:'已处理',tone:'ok'},failed:{label:'执行失败',tone:'danger'},cancelled:{label:'已取消',tone:'muted'},suggest:{label:'待处理',tone:'accent'}}

const FEISHU_ERROR:Record<string,string>={
 workspace_chat_unbound:'此会话已取消关注或绑定已变化，请刷新后重试。',
 workspace_chat_already_bound:'此会话绑定了多个工作区，请先解决绑定冲突。',
 workspace_worktree_unavailable:'无法创建独立 Git worktree，请检查工作区配置。',
 orch_context_model_unavailable:'请先在设置中配置 Nova 模型。',
 feishu_card_account_mismatch:'此卡片不属于当前已授权的飞书账号。',
 feishu_user_authorization_required:'请先在连接器设置里授权飞书账号。',
 feishu_user_verification_failed:'暂时无法验证飞书账号，请稍后重试。',
 project_busy:'该工作区已有智能体运行，结束后可重试。',
 orch_scope_empty:'请先在飞书设置中启用允许的操作。',
 orch_worker_capacity:'智能体数量已达上限，稍后可重试。',
}
const exactTime=(iso:string)=>new Date(iso).toLocaleString(currentLanguage(),{dateStyle:'medium',timeStyle:'short'})

/** Card text comes from external sources and is rendered as React text nodes. */
export function OrchCardView({card}:{card:OrchCard}){
 const {command,connected,openWorker,openWorkspace,openTask,orch}=useOrch()
 const [busy,setBusy]=useState<CardAction|null>(null),[error,setError]=useState('')
 const inFlight=useRef(false)
 const s=card.source,feishu=s.source_kind==='feishu',Icon=s.source_kind==='github'?GitPullRequest:s.source_kind==='feishu'?MessageSquare:Bot
 const taskId=orch?.workers.find(worker=>worker.worker_id===card.worker_id)?.task_id
 const act=async(action:CardAction)=>{
  if(inFlight.current||!connected)return
  inFlight.current=true;setBusy(action);setError('')
  try{const result=await command('orch.card.act',{card_id:card.id,revision:s.revision,action})
   if(action==='run'&&feishu&&result?.worker_id)openWorker(result.worker_id)
   else if(action==='run'&&result?.task_id)await openTask?.(result.task_id,result.worker_id)}
  catch(e){
   const message=errorText(e),code=Object.keys(FEISHU_ERROR).find(code=>message.includes(code))
   setError(/revision/i.test(message)?message('卡片已更新，请查看最新内容后再操作。'):feishu&&code?message(FEISHU_ERROR[code]):message)
  }
  finally{inFlight.current=false;setBusy(null)}
 }
  const labels:Record<CardAction,string>={run:s.disposition==='failed'?'重试':COPY.run,steps:COPY.steps,dismiss:'隐藏'}
 const disp=DISPOSITION[s.disposition]
 const workspace=feishu?orch?.workspaces.find(item=>s.chat_id&&item.feishu_chat_ids?.includes(s.chat_id)):undefined
 const linkedWorker=s.latest_worker??orch?.workers.find(worker=>worker.worker_id===card.worker_id)
 const mode=orch?.policies.find(policy=>policy.source==='feishu')?.mode
 const feishuActions:CardAction[]=['suggest','would_auto_run','failed'].includes(s.disposition)?['run','dismiss']:s.disposition==='running'?[]:['dismiss']
 const actions=feishu?feishuActions:s.actions.filter(action=>s.disposition!=='running'&&(action!=='run'||['suggest','would_auto_run','failed'].includes(s.disposition)))
 const clean=(text:string)=>feishu?text.replace(/^飞书[：:]\s*/u,'').replace(/@_user_\d+\b/gu,'').trim():text
 const headline=clean(card.title),summary=clean(card.why_now)
 const title=feishu&&headline&&summary.startsWith(headline)?summary:headline||summary||t('飞书消息')
 const facts=feishu?[...new Set(card.facts.map(clean).filter(fact=>fact&&fact!==title&&fact!==summary))]:card.facts
 return <article className="orch-card" data-source={s.source_kind} data-disposition={s.disposition} aria-label={title}>
  <header className="orch-card-head">
   <span className="orch-card-source"><Icon size={13} aria-hidden="true"/>{s.source_kind==='github'?'GitHub':s.source_kind==='feishu'?t('飞书'):t('智能体')}</span>
    {s.chat_name&&<Tag>{s.chat_name}</Tag>}
   {feishu&&s.sender_name&&<span className="orch-card-source">{s.sender_name}</span>}
   {workspace&&openWorkspace&&<Button size="1" type="button" variant="soft" color="gray" className="orch-card-link" onClick={()=>openWorkspace(workspace.workspace_id)}><FolderGit2 size={13} aria-hidden="true"/>{workspace.name}<ChevronRight size={12} aria-hidden="true"/></Button>}
   {feishu&&mode!=='off'&&<Tag tone={mode==='auto'?'accent':'muted'}>{t(mode==='auto'?FEISHU_MODES.auto:FEISHU_MODES.ask)}</Tag>}
   {feishu&&linkedWorker&&<Tooltip content={<span className="orch-worker-tip"><strong>{t(STATE_LABEL[linkedWorker.state])}</strong><span>{t('开始时间')} · {exactTime(linkedWorker.started_at)}</span><span>{t('最后更新')} · {exactTime(linkedWorker.updated_at)}</span></span>}>
    <Button size="1" type="button" variant="soft" color="gray" className="orch-card-link" aria-label={t('已派遣智能体')+' · '+t(STATE_LABEL[linkedWorker.state])} onClick={()=>openWorker(linkedWorker.worker_id)}><StatusDot state={linkedWorker.state} dotOnly/>{t('已派遣智能体')}<ChevronRight size={12} aria-hidden="true"/></Button>
   </Tooltip>}
   {!feishu&&(s.disposition==='would_auto_run'?<Tag tone="observe" hint={TIER.badgeHint}>{t(TIER.badge)}</Tag>:disp&&<Tag tone={disp.tone}>{t(disp.label)}</Tag>)}
   <time className="orch-card-time" dateTime={card.updated_at}>{ago(card.updated_at)}</time>
  </header>
  <h3 className="orch-card-title">{title}</h3>
  {summary&&(!feishu||summary!==title)&&<p className="orch-card-why">{summary}</p>}
  {facts.length>0&&<ul className="orch-facts">{facts.map((fact,i)=><li key={i}>{fact}</li>)}</ul>}
  {!feishu&&card.next_steps.length>0&&<ul className="orch-facts orch-next">{card.next_steps.map((step,i)=><li key={i}>{step}</li>)}</ul>}
  {!feishu&&s.observe_note&&<p className="orch-observe-note"><Eye size={14} aria-hidden="true"/>{s.observe_note}</p>}
  {!feishu&&card.steps_text&&<div className="orch-steps" role="region" aria-label={t(COPY.steps)}><pre>{card.steps_text}</pre></div>}
  {error&&<p className="orch-inline-error" role="alert">{shown(error)}</p>}
  <footer className="orch-card-actions">
   {!feishu&&s.disposition==='running'&&card.worker_id&&<Button variant="soft" size="2" onClick={()=>taskId&&openTask?void openTask(taskId,card.worker_id!):openWorker(card.worker_id!)}><Loader2 size={14} className="orch-spin" aria-hidden="true"/>{t(taskId?'正在执行 · 查看任务':'正在执行 · 查看智能体')}</Button>}
   {!feishu&&s.disposition==='done'&&<span className="orch-done"><CheckCircle2 size={14} aria-hidden="true"/>{t('已处理')}</span>}
   {!feishu&&s.disposition==='done'&&taskId&&openTask&&<Button variant="ghost" size="2" onClick={()=>void openTask(taskId,card.worker_id!)}>{t('查看任务')}</Button>}
   {actions.map(action=><Button key={action} size="2" variant={action==='run'?'solid':action==='steps'?'soft':'ghost'} color={action==='dismiss'?'gray':undefined} disabled={!connected||Boolean(busy)} aria-busy={busy===action} onClick={()=>void act(action)}>
    {feishu&&action==='run'&&(busy==='run'?<Loader2 size={14} className="orch-spin" aria-hidden="true"/>:<Send size={14} aria-hidden="true"/>)}
    {t(feishu&&action==='run'?(error||s.disposition==='failed'?'重试派遣':'派遣智能体'):labels[action])}
   </Button>)}
   {card.links.map((link,i)=>{const href=httpsURL(link.url);return href?<a key={i} className="orch-link" href={href} target="_blank" rel="noopener noreferrer" onClick={event=>{event.preventDefault();void (window as any).novaPersonalAgentDesktop?.personal?.openArticle?.(href)}}>{link.label}<ExternalLink size={12} aria-hidden="true"/></a>:null})}
  </footer>
 </article>
}
export function CardFeed({cards}:{cards:OrchCard[]}){
 const sorted=[...cards].sort((a,b)=>Date.parse(b.updated_at)-Date.parse(a.updated_at))
 return <div className="orch-feed">{sorted.map(card=><OrchCardView key={card.id} card={card}/>)}</div>
}
