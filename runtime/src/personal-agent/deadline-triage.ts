import type {DeadlineTodoRef,FeedItem} from './contracts.js'
import {COVERAGE_WINDOW_MS,fitText,type DigestSlot} from './arbitration.js'

// Deadline triage: life todos due today or a few days overdue, gathered into one digest-tier feed item per digest slot.
// Pure: the host reads the life store, conversations, feed and `proactive_said`, calls these, and commits the result.

export type DeadlineState='due_today'|'overdue'
/** One triage names at most this many todos. */
export const DEADLINE_MAX_LINES=5
/** A todo overdue by more than this many days is no longer brought up. */
export const DEADLINE_STALE_DAYS=3
/** An unsent triage expires this long after its slot. */
export const DEADLINE_TTL_MS=12*60*60*1000
/** A todo title shorter than this (after trimming) is not looked for in the user's messages. */
export const DEADLINE_TITLE_MATCH_MIN=4

/** A memory entry reference (`FeedItem['memory_refs']` row). */
export interface DeadlineMemoryRef {entry_id:string;version:number|string}
/** `version` is the todo's version and `memory_ref` the memory entry mirroring it, both as read when the line was chosen. */
export interface DeadlineCandidate {todo_id:string;version:number;title:string;due:string;status:'open'|'doing'|'waiting';state:DeadlineState;days_overdue:number;note:string;memory_ref:DeadlineMemoryRef}
/** The minimal todo shape read; life store snapshot rows satisfy it. */
export interface DeadlineTodo {readonly id:string;readonly version:number;readonly title:string;readonly note:string;readonly status:string;readonly due:string|null;readonly updated_at:string}

/** `proactive_said` key for one line: each todo is brought up at most once per due date and state. */
export const deadlineSaidKey=(todoId:string,due:string,state:DeadlineState)=>`deadline:${todoId}:${due}:${state}`
type Speaks=Pick<FeedItem,'deadline_todos'|'timeline_cards'>
/** The `proactive_said` keys of everything an item speaks of. */
const saidKeysOf=(item:Speaks):string[]=>[...(item.deadline_todos??[]).map(t=>deadlineSaidKey(t.todo_id,t.due,t.state)),...(item.timeline_cards??[]).map(c=>c.said_key)]
/** Keys to add to `said`: of items delivered (`said_at`) and of items the user dismissed, which are not brought up again. Null when there are none. */
export function newlySaid(feed:readonly (Speaks&Pick<FeedItem,'arbitration'|'user_state'|'updated_at'>)[],said:Readonly<Record<string,string>>):Record<string,string>|null {
 const added:Record<string,string>={}
 for(const item of feed){
  const at=item.arbitration?.said_at??(item.user_state==='dismissed'?item.updated_at:undefined)
  if(at!==undefined)for(const key of saidKeysOf(item))if(said[key]===undefined)added[key]=at
 }
 return Object.keys(added).length?added:null
}
/** `said` plus what an item still live (active, not dismissed, not expired) is about to say, so nothing is made twice while it waits. */
export function saidOrWaiting(feed:readonly (Speaks&Pick<FeedItem,'lifecycle'|'user_state'|'expires_at'>)[],said:Readonly<Record<string,string>>,now:Date):Record<string,string> {
 const out:Record<string,string>={},at=now.toISOString()
 for(const item of feed)if(item.lifecycle==='active'&&item.user_state!=='dismissed'&&(item.expires_at===null||Date.parse(item.expires_at)>now.getTime()))for(const key of saidKeysOf(item))out[key]=at
 return {...out,...said}
}

/** Todo ids whose deadline line was said within the last 24 hours; the host uses it to suppress a memory-only proposal about the same todos. */
export function recentlySaidTodoIds(said:Readonly<Record<string,string>>,now:Date):Set<string> {
 const ids=new Set<string>(),at=now.getTime()
 for(const [key,iso] of Object.entries(said)){
  const match=/^deadline:(.+):\d{4}-\d{2}-\d{2}:(?:due_today|overdue)$/u.exec(key),t=Date.parse(iso)
  if(match&&t>at-COVERAGE_WINDOW_MS&&t<=at)ids.add(match[1]!)
 }
 return ids
}

/** Texts of user messages in the last 24 hours, outside schedule and build conversations; `ConversationsState` satisfies the input. */
export function recentUserTexts(c:{readonly items:readonly {readonly kind:string;readonly messages:readonly {readonly role:string;readonly text:string;readonly created_at:string}[]}[]},now:Date):string[] {
 const at=now.getTime(),out:string[]=[]
 for(const conversation of c.items){
  if(conversation.kind==='schedule'||conversation.kind==='build')continue
  for(const message of conversation.messages){const t=Date.parse(message.created_at);if(message.role==='user'&&t>at-COVERAGE_WINDOW_MS&&t<=at)out.push(message.text)}
 }
 return out
}

/** Todo ids a feed item from the last 24 hours already points at: not a deadline item, not withdrawn, its `memory_refs` resolved by `lifeId` (a memory entry's `life.id`). */
export function discussedTodoIds(feed:readonly Pick<FeedItem,'source'|'lifecycle'|'created_at'|'memory_refs'>[],now:Date,lifeId:(entryId:string)=>string|undefined):Set<string> {
 const ids=new Set<string>(),at=now.getTime()
 for(const item of feed){
  const t=Date.parse(item.created_at)
  if(item.source.type==='deadline'||item.lifecycle==='invalidated'||!(t>at-COVERAGE_WINDOW_MS&&t<=at))continue
  for(const ref of item.memory_refs){const id=lifeId(ref.entry_id);if(id!==undefined)ids.add(id)}
 }
 return ids
}

const ACTIVE:ReadonlySet<string>=new Set(['open','doing','waiting'])
const dayNumber=(date:string)=>Date.parse(date+'T00:00:00Z')/86400000
const localDate=(iso:string,timezone:string):string|null=>{const t=Date.parse(iso);return Number.isFinite(t)?new Date(t).toLocaleDateString('en-CA',{timeZone:timezone}):null}
const oneLine=(text:string)=>text.replace(/\s+/gu,' ').trim()

/**
 * Todos to bring up at a slot, in order: overdue first (most days first), then due today, at most `DEADLINE_MAX_LINES`.
 * `local_date` is the slot's local date and `timezone` the user's; `said` is `proactive_said`; `user_texts` the user's messages
 * from the last 24 hours (`recentUserTexts`); `discussed_todo_ids` todos a non-deadline feed item from the last 24 hours already points at.
 * Skipped: done, cancelled or undated todos; due later; overdue more than `DEADLINE_STALE_DAYS`; already said for this due date and state;
 * updated on `local_date`; title (at least `DEADLINE_TITLE_MATCH_MIN` characters) found in a user message, case-insensitively; discussed;
 * without an entry in `memory_refs` (the checked memory entry mirroring the todo at its current version), so every line says nothing that cannot be re-checked and purged.
 */
export function deadlineCandidates(input:{todos:readonly DeadlineTodo[];local_date:string;timezone:string;said:Readonly<Record<string,string>>;user_texts:readonly string[];discussed_todo_ids:ReadonlySet<string>;memory_refs:ReadonlyMap<string,DeadlineMemoryRef>}):DeadlineCandidate[] {
 const today=dayNumber(input.local_date),texts=input.user_texts.map(text=>text.toLowerCase()),out:DeadlineCandidate[]=[]
 for(const todo of input.todos){
  if(!ACTIVE.has(todo.status)||!todo.due)continue
  const days=today-dayNumber(todo.due)
  if(!Number.isFinite(days)||days<0||days>DEADLINE_STALE_DAYS)continue
  const state:DeadlineState=days===0?'due_today':'overdue'
  if(input.said[deadlineSaidKey(todo.id,todo.due,state)]!==undefined)continue
  if(localDate(todo.updated_at,input.timezone)===input.local_date)continue
  const title=todo.title.trim(),needle=title.toLowerCase()
  if([...title].length>=DEADLINE_TITLE_MATCH_MIN&&texts.some(text=>text.includes(needle)))continue
  if(input.discussed_todo_ids.has(todo.id))continue
  const memory_ref=input.memory_refs.get(todo.id)
  if(!memory_ref)continue
  out.push({todo_id:todo.id,version:todo.version,memory_ref,title,due:todo.due,status:todo.status as DeadlineCandidate['status'],state,days_overdue:days,note:oneLine(todo.note)})
 }
 return out.map((c,index)=>({c,index})).sort((a,b)=>b.c.days_overdue-a.c.days_overdue||a.index-b.index).slice(0,DEADLINE_MAX_LINES).map(({c})=>c)
}

const monthDay=(date:string)=>{const [,m,d]=date.split('-');return `${Number(m)}月${Number(d)}日`}
// Only the todo's own status and note: anything else (its goal's title, say) has its own source and is not covered by the todo's memory entry.
const stuck=(c:DeadlineCandidate):string=>[c.status==='waiting'?'在等别人':c.status==='doing'?'进行中':'',c.note?fitText(c.note,30):''].filter(Boolean).join('，')
const nextStep=(c:DeadlineCandidate):string=>c.state==='overdue'?(c.status==='waiting'?'跟进一下，或改期':'今天处理掉，或改期/取消'):(c.status==='waiting'?'今天催一下':'今天收尾，或改到明天')
/** One line: `· 「标题」已逾期 n 天（截止 M月D日）· 卡在：… → 建议：…`; the `卡在` part is left out when there is nothing to say. */
export function deadlineLine(c:DeadlineCandidate):string {
 const where=stuck(c)
 return `· 「${c.title}」${c.state==='overdue'?`已逾期 ${c.days_overdue} 天（截止 ${monthDay(c.due)}）`:'今天到期'}${where?` · 卡在：${where}`:''} → 建议：${nextStep(c)}`
}

/** Title, `why_now` (at most 200) and body of a triage. A zero count is left out of `why_now`. */
export function composeTriage(c:readonly DeadlineCandidate[]):{title:string;why_now:string;text:string} {
 const overdue=c.filter(line=>line.state==='overdue').length,today=c.length-overdue
 const counts=[overdue?`逾期 ${overdue} 件`:'',today?`今天到期 ${today} 件`:''].filter(Boolean).join('、')
 return {title:fitText(today===0?`有 ${c.length} 件事逾期了`:`有 ${c.length} 件事到期`,120),why_now:fitText(`${counts}：${c.map(line=>`「${line.title}」`).join('')}`,200),text:c.map(deadlineLine).join('\n')}
}

/** Whether every todo a triage names is still as it was: present, same status (open, doing or waiting) and same due date. */
export function deadlineTodosCurrent(refs:readonly DeadlineTodoRef[],todos:readonly Pick<DeadlineTodo,'id'|'status'|'due'>[]):boolean {
 return refs.every(ref=>{const todo=todos.find(row=>row.id===ref.todo_id);return !!todo&&ACTIVE.has(todo.status)&&todo.status===ref.status&&todo.due===ref.due})
}

/** The single feed item for a slot's triage, or null when there is nothing to say. It cites the memory entry of every todo it names and records each todo's state, so it can be re-checked and purged. No `timing`: arbitration places it in a digest. */
export function deadlineFeedItem(c:readonly DeadlineCandidate[],slot:DigestSlot,now:Date,id:string):FeedItem|null {
 if(c.length===0)return null
 const {title,why_now,text}=composeTriage(c),at=now.toISOString()
 return {id,kind:'notify',title,why_now,evidence_refs:[],memory_refs:c.map(line=>({entry_id:line.memory_ref.entry_id,version:line.memory_ref.version})),deadline_todos:c.map(line=>({todo_id:line.todo_id,version:line.version,due:line.due,status:line.status,state:line.state})),source:{type:'deadline',ref:slot.dedupe_key},suggestion_id:null,task_ref:null,subject_key:'deadline:'+slot.dedupe_key,priority:40,created_at:at,updated_at:at,expires_at:new Date(Date.parse(slot.scheduled_at)+DEADLINE_TTL_MS).toISOString(),user_state:'new',snooze_until:null,lifecycle:'active',delivery:{presented_at:null,notified_at:null,spoken_at:null},prepared:{trust:'untrusted_external',text,evidence_refs:[]}}
}
