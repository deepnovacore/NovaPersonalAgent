import type {TimelineInput} from '../personal-agent/timeline-brief.js'

/** A topic's inputs, ordered by source time; ties break on id so anchor choice is deterministic. */
// Code-unit order, as the phone's port compares durable ids (07 step 2).
const byTime=(a:TimelineInput,b:TimelineInput):number=>a.observed_at.localeCompare(b.observed_at)||(a.id<b.id?-1:a.id>b.id?1:0)

/** Old messages that name a state change are the ones a current card still has to explain. */
// English words match whole words only: "restarted" is not "started", "enclosed" is not "closed".
const STATE_WORDS=/(?:取消|完成|已完成|延期|推迟|恢复|撤回|截止|上线|发布|失败|阻塞|结束|关闭|卡住|\b(?:cancelled|completed|postponed|resumed|reopened|blocked|failed|closed|recovered|resolved|restored|degraded|launched|released|started|ended)\b)/iu
/** State-word anchors are mandatory, so a long chatty history is capped to the ones nearest the newest message. */
const MAX_STATE_ANCHORS=8

/** How many messages directly before the newest one are always worth keeping. */
/** Whether a message names a state change the current card must still explain. */
export function namesStateChange(text:string):boolean{return STATE_WORDS.test(text)}

/** Same conversation plus same normalized body: repeated routine alerts, not independent evidence. */
export const repeatedAlertKey=(input:TimelineInput):string=>(input.group??'')+'\u0000'+input.text.normalize('NFKC').replace(/\s+/gu,' ').trim()

export interface FoldedAlerts {
 readonly inputs:TimelineInput[]
 /** Kept message id -> how many copies the alert produced. */
 readonly repeats:ReadonlyMap<string,number>
}

/** Fold identical repeated alerts into their newest copy so one batched notice does not spend the budget twice. */
export function foldRepeatedAlerts(inputs:readonly TimelineInput[]):FoldedAlerts{
 const folded=new Map<string,{keep:TimelineInput;count:number}>()
 for(const input of inputs){
  // Only explicit system notices in the same conversation can share an alert identity.
  const system=input.author?.kind!=='person'&&(input.author?.kind==='system'||input.relation==='system')
  const key=system&&input.group?repeatedAlertKey(input):'id:'+input.id,existing=folded.get(key)
  if(!existing){folded.set(key,{keep:input,count:1});continue}
  existing.count+=1
  if(input.observed_at>existing.keep.observed_at)existing.keep=input
 }
 const repeats=new Map<string,number>()
 for(const row of folded.values())if(row.count>1)repeats.set(row.keep.id,row.count)
 return {inputs:[...folded.values()].map(row=>row.keep),repeats}
}

/** Words that make a notification a state change of its own (a failure, a timeout, a recovery): it folds only with its own kind. */
const NOTIFICATION_STATE=/(?:失败|超时|取消|恢复|告警|故障|错误|异常|中断|驳回|拒绝|通过|\b(?:failed|failure|timeout|cancelled|canceled|error|oom|killed|recovered|resolved|rejected|approved)\b)/giu
/** How much of a notification's masked first line names its template; the rest (job names, people, amounts) varies. */
const NOTIFICATION_TEMPLATE_CHARS=40
/** The first line of an app notification with every number and identifier masked: its template, not its instance. */
export function notificationTemplate(text:string):string{
 const line=text.normalize('NFKC').split(/\r?\n/u).find(part=>part.trim())??''
 return line.replace(/[0-9a-f]{8,}|[a-z]+_[0-9a-z]{6,}|\d+/giu,'#').replace(/\s+/gu,' ').trim().slice(0,NOTIFICATION_TEMPLATE_CHARS)
}
/** The state words of a notification's first line, sorted: a failure never folds into a stream of routine starts. */
const notificationState=(text:string):string=>[...new Set((text.normalize('NFKC').split(/\r?\n/u).find(part=>part.trim())??'').toLowerCase().match(NOTIFICATION_STATE)??[])].sort().join(',')
export interface FoldedNotifications {
 readonly inputs:TimelineInput[]
 /** Kept notification id -> the ids folded into it (excluding itself). */
 readonly members:ReadonlyMap<string,readonly string[]>
 /** Kept notification id -> time of the newest folded copy. Only counts and times travel: a card cites the kept notification
  * alone, so no folded copy's words may reach its prose (a copy withdrawn later could otherwise outlive itself in a card). */
 readonly last_at:ReadonlyMap<string,string>
}
/**
 * Routine app notifications (a scheduler's job mails, a monitor's alerts, an approval bot) are folded per stream and day: same
 * conversation, same app sender, same template and state words, same local day. The first of each stream's day stays as the
 * evidence; later copies only add to its count. Keeping the first (not the newest) keeps the stream's id stable as copies
 * arrive, so its topic, group and cached replies stay valid. A person's message is never folded.
 */
export function foldNotificationStreams(inputs:readonly TimelineInput[],timezone:string):FoldedNotifications{
 const day=(at:string)=>{const ms=Date.parse(at);if(!Number.isFinite(ms))return '';try{return new Date(ms).toLocaleDateString('en-CA',{timeZone:timezone})}catch{return new Date(ms).toISOString().slice(0,10)}}
 const streams=new Map<string,TimelineInput[]>(),order:(string|TimelineInput)[]=[]
 for(const input of inputs){
  const system=input.author?.kind!=='person'&&(input.author?.kind==='system'||input.relation==='system')
  if(!system||!input.group){order.push(input);continue}
  const key=[input.group,input.author?.key??'',notificationTemplate(input.text),notificationState(input.text),day(input.observed_at)].join('\u0000')
  const rows=streams.get(key)
  if(rows)rows.push(input);else{streams.set(key,[input]);order.push(key)}
 }
 const members=new Map<string,string[]>(),lastAt=new Map<string,string>()
 const kept=order.map(entry=>{
  if(typeof entry!=='string')return entry
  const rows=[...streams.get(entry)!].sort(byTime),first=rows[0]!
  if(rows.length>1){
   members.set(first.id,rows.slice(1).map(row=>row.id))
   lastAt.set(first.id,rows.at(-1)!.observed_at)
  }
  return first
 })
 return {inputs:kept,members,last_at:lastAt}
}

const NEIGHBOUR_WINDOW=6
/** Old evidence may not exceed half of the new evidence, and never drops below this floor. */
const MIN_BUDGET_CHARS=8000

export interface TimelineAnchorOptions {
 readonly budgetChars?:number
 readonly neighbourWindow?:number
}

/**
 * Trim the old half of a dirty topic to anchors while keeping every new message whole.
 *
 * Anchors, in priority order: originals the previous card was built from, the topic's first
 * message, old messages that name a state change, and the messages just before the newest one.
 * Trimming never splits a message; when anything is dropped the topic reports `history_complete:false`.
 */
export function withTimelineAnchors(
 topic:{readonly title:string;readonly inputs:readonly TimelineInput[];readonly history_complete?:boolean},
 newIds:ReadonlySet<string>,
 anchorIds:ReadonlySet<string>,
 options:TimelineAnchorOptions={},
):{title:string;inputs:TimelineInput[];history_complete?:boolean}{
 const inputs=[...topic.inputs].sort(byTime),fresh=inputs.filter(input=>newIds.has(input.id))
 if(!fresh.length)return {...{title:topic.title,inputs},...(topic.history_complete===undefined?{}:{history_complete:topic.history_complete})}
 const stale=inputs.filter(input=>!newIds.has(input.id))
 const firstIndex=inputs.findIndex(input=>newIds.has(input.id))
 const window=options.neighbourWindow??NEIGHBOUR_WINDOW
 const neighbours:TimelineInput[]=[]
 for(let index=Math.max(0,firstIndex-window);index<firstIndex;index+=1){const input=inputs[index]!;if(!newIds.has(input.id))neighbours.push(input)}
 const budget=options.budgetChars??Math.max(MIN_BUDGET_CHARS,Math.ceil(fresh.reduce((sum,input)=>sum+input.text.length,0)*0.5))
 const kept:TimelineInput[]=[],seen=new Set<string>()
 let used=0
 const keep=(input:TimelineInput,mandatory:boolean):void=>{
  if(seen.has(input.id))return
  if(!mandatory&&used+input.text.length>budget)return
  seen.add(input.id);kept.push(input);used+=input.text.length
 }
 const stateAnchors=new Set(stale.filter(input=>!anchorIds.has(input.id)&&input!==stale[0]&&STATE_WORDS.test(input.text)).slice(-MAX_STATE_ANCHORS))
 for(const input of stale)if(anchorIds.has(input.id)||input===stale[0]||stateAnchors.has(input))keep(input,true)
 for(const input of neighbours)keep(input,false)
 const ordered=[...kept,...fresh].sort(byTime)
 const omitted=inputs.length-ordered.length
 return omitted>0
  ?{title:topic.title,inputs:ordered,history_complete:false}
  :{title:topic.title,inputs:ordered,...(topic.history_complete===undefined?{}:{history_complete:topic.history_complete})}
}
