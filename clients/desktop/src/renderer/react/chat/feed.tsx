import React,{useEffect,useRef,useState} from 'react'
import {Clock3,Target} from 'lucide-react'
import {t} from '../../locale.mjs'
import {refusalText} from '../../host-refusals.mjs'
import {staleFeed} from '../../chat-transcript.mjs'
import {Markdown} from './markdown'

/**
 * A proactive feed item rendered inside the main conversation. The host mirrors every feed item as
 * a `feed:<id>` assistant message; the card adds the item's own structure and actions on top of that
 * message instead of leaving it as a bare Markdown paragraph.
 */
/** `content` / `actions` split a generic card around a voice bubble: the bubble carries the message, the actions stay below it. */
type FeedCardProps={feed:any,message:any,c:any,openLink?:(url:string)=>unknown,focusReference?:(references:any[],extra?:string)=>Promise<any>,part?:'full'|'content'|'actions'}
type Tag={label:string,tone:'context'|'time'|'waiting'|'progress'|'attention'}
const GOAL_CADENCE_LABEL:Record<string,string>={daily:'每天陪你练一点',progress:'有新进展时再问问你',off:'不主动提醒'}
/** Kind and lifecycle labels mirror the legacy feed card (feed-card.mjs) so both surfaces read the same. */
const FEED_KIND_LABEL:Record<string,string>={question:'待回应'}
const FEED_LIFECYCLE_LABEL:Record<string,string>={resolved:'已有结果'}
export function feedActionLabel(feed:any){
 if(typeof feed?.action_label==='string'&&feed.action_label.trim())return feed.action_label.trim()
 return feed?.kind==='task_result'?'查看任务结果':feed?.task_ref?'查看任务进展':feed?.kind==='question'?'回复这个问题':feed?.kind==='change'?'查看变化':'讨论这个建议'
}
const isDismissed=(feed:any)=>feed?.user_state==='dismissed'||feed?.user_state==='dismiss'
const isSnoozed=(feed:any)=>feed?.user_state==='snoozed'&&Boolean(feed.snooze_until&&Number.isFinite(Date.parse(feed.snooze_until))&&Date.parse(feed.snooze_until)>Date.now())
const lifecycleOf=(feed:any)=>['active','resolved','invalidated'].includes(feed?.lifecycle)?feed.lifecycle:'active'
const anchorId=(feed:any)=>`feed-card-${String(feed?.id??'item').replace(/[^A-Za-z0-9_-]/gu,'-')}`
function goalProposalOf(feed:any){const goal=feed?.goal_proposal;return goal&&typeof goal.title==='string'&&goal.title.trim()?goal:null}
function checkinItemsOf(feed:any){const items=feed?.goal_checkin?.items;return Array.isArray(items)?items.filter((line:any)=>line&&typeof line.text==='string'&&line.text.trim()):null}
/** Goal proposals and check-ins carry their own layout and are never split around a voice bubble. */
export const isStructuredFeed=(feed:any)=>Boolean(goalProposalOf(feed)||checkinItemsOf(feed))
function text(value:any){return typeof value==='string'&&value.trim()?value.trim():''}

function FeedTags({feed}:{feed:any}){
 const lifecycle=lifecycleOf(feed),dismissed=isDismissed(feed),stale=staleFeed(feed),tags:Tag[]=[]
 if(goalProposalOf(feed)){
  if(lifecycle==='resolved')tags.push({label:'已设为目标',tone:'progress'})
  else if(!stale&&!dismissed)tags.push({label:FEED_KIND_LABEL.question,tone:'waiting'})
 }else if(!stale){
  const kind=FEED_KIND_LABEL[feed.kind]
  if(kind)tags.push({label:kind,tone:feed.kind==='question'?'waiting':'context'})
  const lifecycleLabel=FEED_LIFECYCLE_LABEL[lifecycle]
  if(lifecycleLabel)tags.push({label:lifecycleLabel,tone:'progress'})
 }
 if(feed.task_ref)tags.push({label:'关联任务',tone:'context'})
 if(dismissed)tags.push({label:'已忽略',tone:'context'})
 else if(!stale&&isSnoozed(feed))tags.push({label:'稍后提醒',tone:'time'})
 return tags.length?<div className="feed-tags">{tags.map((tag,index)=><span className="feed-tag" data-tone={tag.tone} key={`${tag.label}:${index}`}>{t(tag.label)}</span>)}</div>:null
}
function FeedButton({variant='ghost',disabled=false,busy=false,onClick,title,children}:any){
 return <button type="button" className={variant} disabled={disabled} aria-busy={busy||undefined} title={title} onClick={onClick}>{children}</button>
}

function GoalProposalBody({feed,goal,busy,locked,c,run,focusReference}:any){
 const success=text(goal.success_criteria),cadence=text(goal.cadence)?t(GOAL_CADENCE_LABEL[goal.cadence]??goal.cadence):''
 const open=lifecycleOf(feed)==='active'&&!staleFeed(feed)&&!isDismissed(feed)
 return <>
  <p className="feed-overline"><Target size={13} aria-hidden="true"/>{t('新目标建议')}</p>
  <h3 id={anchorId(feed)}>{text(feed.title)||goal.title}</h3>
  <dl className="feed-rows">
   <div className="feed-row"><dt>{t('目标')}</dt><dd>{goal.title}</dd></div>
   {success&&<div className="feed-row"><dt>{t('怎样算达成')}</dt><dd>{success}</dd></div>}
   {cadence&&<div className="feed-row"><dt>{t('建议节奏')}</dt><dd>{cadence}</dd></div>}
  </dl>
  <FeedTags feed={feed}/>
  {open&&<div className="feed-actions">
   <FeedButton variant="soft" busy={busy==='adopt'} disabled={locked('adopt')} onClick={()=>run('adopt',()=>c.command('feed.action',{id:feed.id,action:'adopt_goal',goal_revision:goal.revision}),()=>focusReference?.([],t('把这个定为目标：{0}',goal.title)))}>{t('设为目标')}</FeedButton>
   <FeedButton busy={busy==='decline'} disabled={locked('decline')} onClick={()=>run('decline',()=>c.command('feed.action',{id:feed.id,action:'decline_goal'}))}>{t('不用了')}</FeedButton>
  </div>}
 </>
}

function GoalCheckinBody({feed,items,busy,locked,c,run,focusReference}:any){
 const dismissed=isDismissed(feed),goals=c.snapshot?.life?.goals
 const reply=(line:any,goal:any)=>run(`reply:${line.goal_id}`,()=>focusReference?.([{kind:'goal',id:line.goal_id,version:goal?.version??line.goal_version}]))
 return <>
  <p className="feed-overline"><Clock3 size={13} aria-hidden="true"/>{t('目标问候')}</p>
  <h3 id={anchorId(feed)}>{text(feed.title)||t('问问你的目标')}</h3>
  {text(feed.why_now)&&<p className="feed-why">{text(feed.why_now)}</p>}
  {items.map((line:any,index:number)=>{
   const goal=Array.isArray(goals)?goals.find((item:any)=>item.id===line.goal_id):undefined,deleted=Array.isArray(goals)&&!goal
   return <div className="feed-checkin" key={`${line.goal_id}:${index}`} data-goal-id={line.goal_id}>
    <p className="feed-checkin-text">{line.text}</p>
    {text(line.recalled)&&<p className="feed-recalled">{t('上次：{0}',text(line.recalled))}</p>}
    {dismissed?null:deleted?<p className="feed-hint">{t('这个目标已删除。')}</p>:<div className="feed-actions">
     <FeedButton variant="soft" busy={busy===`reply:${line.goal_id}`} disabled={locked(`reply:${line.goal_id}`)||!focusReference} title={t('在主对话输入框引用这个目标；发送后 NearSide 据此更新进展')} onClick={()=>reply(line,goal)}>{t('回复进展')}</FeedButton>
     {goal?.cadence==='off'?<small className="feed-hint">{t('已不再提醒')}</small>:<FeedButton busy={busy===`mute:${line.goal_id}`} disabled={locked(`mute:${line.goal_id}`)} title={t('这个目标以后不再主动问候；可在目标卡片里改回提醒节奏')} onClick={()=>run(`mute:${line.goal_id}`,()=>c.command('feed.action',{id:feed.id,action:'goal_checkin_mute',goal_id:line.goal_id}))}>{t('不再提醒')}</FeedButton>}
    </div>}
   </div>
  })}
 </>
}

function GenericFeedBody({feed,busy,locked,c,run,openLink,message,focusReference,part='full'}:any){
 const dismissed=isDismissed(feed),open=lifecycleOf(feed)==='active'&&!staleFeed(feed),label=feedActionLabel(feed),why=text(feed.why_now)
 const prepared=text(feed.prepared?.text)&&text(feed.prepared.text)!==why?text(feed.prepared.text):''
 return <>
  {part!=='actions'&&<>
   {text(feed.title)?<h3 id={anchorId(feed)}>{text(feed.title)}</h3>:null}
   {why&&<p className="feed-why">{why}</p>}
   {prepared&&<div className="feed-body-text"><Markdown text={prepared} openLink={openLink}/></div>}
   {!prepared&&<div className="feed-body-text"><Markdown text={text(message?.text)||why} openLink={openLink}/></div>}
   <FeedTags feed={feed}/>
  </>}
  {part!=='content'&&!dismissed&&(open||feed.task_ref)&&<div className="feed-actions">
   <FeedButton variant="soft" busy={busy==='open'} disabled={locked('open')} onClick={()=>run('open',()=>c.openFeed?.(feed.id,label),()=>focusReference?.([],text(feed.title)))}>{t(label)}</FeedButton>
   {open&&<>
    <FeedButton busy={busy==='snooze'} disabled={locked('snooze')} onClick={()=>run('snooze',()=>c.command('feed.action',{id:feed.id,action:'snooze',snooze_until:new Date(Date.now()+3600000).toISOString()}))}>{t('稍后')}</FeedButton>
    <FeedButton busy={busy==='dismiss'} disabled={locked('dismiss')} onClick={()=>run('dismiss',()=>c.command('feed.action',{id:feed.id,action:'dismiss'}))}>{t('忽略')}</FeedButton>
   </>}
  </div>}
 </>
}

const STALE_CODES=new Set(['stale','stale_goal_proposal','feed_not_found','not_found'])
export function FeedCard({feed,message,c,openLink,focusReference,part='full'}:FeedCardProps){
 const [busy,setBusy]=useState<string|null>(null),[waiting,setWaiting]=useState<{key:string,action:()=>any,instead?:()=>any}|null>(null),[error,setError]=useState(''),lock=useRef(false)
 const goal=goalProposalOf(feed),items=checkinItemsOf(feed),kind=goal?'goal_proposal':items?`goal_checkin`:'generic'
 // `instead` does what the user meant when the suggestion went stale under the click; without one there is nothing left to do.
 const run=async(key:string,action:()=>any,instead?:()=>any)=>{
  if(lock.current)return
  if(!c.connected){setWaiting(waiting?.key===key?null:{key,action,instead});return}
  lock.current=true;setBusy(key);setError('')
  try{
   try{await action?.()}catch(cause:any){if(!STALE_CODES.has(cause?.refusal_code??cause?.message))throw cause;await instead?.()}
  }catch(cause:any){setError(refusalText(cause?.message??cause))}finally{lock.current=false;setBusy(null)}
 }
 // A press while disconnected is kept and runs on reconnect; pressing the same button again takes it back.
 useEffect(()=>{if(!c.connected||!waiting)return;setWaiting(null);void run(waiting.key,waiting.action,waiting.instead)},[c.connected,waiting])
 const shown=busy??waiting?.key??null,locked=(key:string)=>Boolean(busy)||Boolean(waiting&&waiting.key!==key)
 const labelled=goal||items||(part!=='actions'&&text(feed.title))
 return <section className="feed-card" data-part={part==='full'?undefined:part} data-feed-id={feed.id} data-kind={kind} data-dismissed={isDismissed(feed)?'true':undefined} aria-busy={shown?'true':undefined} aria-labelledby={labelled?anchorId(feed):undefined}>
  {goal?<GoalProposalBody feed={feed} goal={goal} busy={shown} locked={locked} c={c} run={run} focusReference={focusReference}/>:items?<GoalCheckinBody feed={feed} items={items} busy={shown} locked={locked} c={c} run={run} focusReference={focusReference}/>:<GenericFeedBody feed={feed} busy={shown} locked={locked} c={c} run={run} openLink={openLink} message={message} focusReference={focusReference} part={part}/>}
  {error&&<p className="feed-error" role="alert">{error}</p>}
 </section>
}
