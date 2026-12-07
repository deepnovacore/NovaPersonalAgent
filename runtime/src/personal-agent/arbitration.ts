import type {Arbitration,ArbitrationTier,FeedItem,PersonalSettings} from './contracts.js'
import type {ProactiveEnvelope} from './proactive-envelope.js'
import {feedNotification} from '../notifications/feed.js'
import {dailyBriefSettings,formatter,localParts,quiet} from './daily-brief.js'

// Pure arbitration for gated proactive messages: tiering, digest slots and grouping, conversation avoidance and feedback.
// The host supplies state and host-only checks; nothing here reads or writes host state.

/** The fixed afternoon digest slot; morning and evening follow the brief times. */
export const DIGEST_MIDDAY='13:30'
/** One digest names at most this many matters; the rest wait for a later slot until they expire. */
export const DIGEST_MAX_ITEMS=5
/** A missed digest slot is still claimed and sent within this window. */
export const DIGEST_WINDOW_MS=60*60*1000
/** A slot's digest waits for its rule-based sources (the deadline triage) at most this long after its time; one that settles later leaves its items to the next slot. */
export const SOURCES_HOLD_MS=5*60*1000
/** A user message newer than this means the user is in a text conversation. */
export const CONVERSATION_QUIET_MS=120*1000
/** A `now` message waits for a conversation at most this long after it was created. */
export const NOW_AVOID_MAX_MS=10*60*1000
/** Feedback older than this no longer counts. */
export const FEEDBACK_WINDOW_MS=14*24*60*60*1000
/** An item actually said (its own message, or the message of the group member that covered it, entered the conversation) covers overlapping items for this long after `said_at`. */
export const COVERAGE_WINDOW_MS=24*60*60*1000
/** Consecutive negative signals that lower a class one tier. */
export const DOWNGRADE_STREAK=3

export type DigestSlotName='morning'|'afternoon'|'evening'
const ARBITRATED_KINDS:ReadonlySet<string>=new Set(['brief','suggestion','news'])

/** Feedback statistics key: the envelope's `source.type` and `kind` for messages, the feed source and notification kind for items. */
export const arbitrationClass=(sourceType:string,kind:string):string=>`${sourceType}:${kind}`
export const feedItemClass=(item:FeedItem):string=>arbitrationClass(item.source.type,feedNotification(item).kind)

/** Whether a feed item's notification goes through arbitration at all; a snoozed item notifies directly and is never re-decided. */
export function arbitrates(item:FeedItem):boolean {
 return ARBITRATED_KINDS.has(feedNotification(item).kind)&&!item.schedule_ref&&!item.snooze_until&&item.priority<100
}

const overlaps=(a:FeedItem,b:FeedItem):boolean=>a.subject_key===b.subject_key||a.evidence_refs.some(ref=>b.evidence_refs.includes(ref))
/** Said already: delivered (`said_at`) within the coverage window, and not withdrawn. Waiting, dismissed-before-delivery and expired-unsent items were never said. */
function said(item:FeedItem,now:number):boolean {
 const at=item.arbitration?.said_at
 return at!==undefined&&item.lifecycle!=='invalidated'&&Date.parse(at)>now-COVERAGE_WINDOW_MS
}
const lower=(tier:ArbitrationTier):ArbitrationTier=>tier==='now'?'digest':'feed'

/** Decides an item's tier once; rules apply in order and the first match wins. `feed` is the current feed, which may include the item itself. */
export function decideTier(item:FeedItem,feed:readonly FeedItem[],downgraded:ReadonlyMap<string,unknown>,now:Date):Arbitration {
 const decided_at=now.toISOString(),at=now.getTime()
 const pick=(tier:ArbitrationTier,reason:Arbitration['reason']):Arbitration=>({tier,reason,decided_at})
 if(item.snooze_until)return pick('now','snooze')
 if(item.goal_checkin||item.goal_proposal)return pick('now','user_cadence')
 if(feed.some(other=>other.id!==item.id&&said(other,at)&&overlaps(item,other)))return pick('feed','covered')
 const base:Arbitration=feedNotification(item).kind==='news'?pick('digest','news_default'):item.timing?pick(item.timing,'model'):pick('digest','default')
 return base.tier!=='feed'&&downgraded.has(feedItemClass(item))?pick(lower(base.tier),'feedback_downgrade'):base
}

/** Minimal conversation shape the pure checks read; `ConversationsState` satisfies it. `feedback` is read as `like | dislike`, anything else is ignored. */
export interface ArbitrationConversations {
 readonly voice_id:string|null
 readonly items:readonly {readonly id:string;readonly kind:string;readonly messages:readonly {readonly role:string;readonly created_at:string;readonly feedback_at?:string|undefined;readonly generation_status?:string|undefined;readonly proactive?:Pick<ProactiveEnvelope,'kind'|'source'|'admission'>|undefined;readonly feedback?:unknown}[]}[]
}

/** True while the user is talking: voice is on, a reply to them is still pending, or they wrote within the quiet window. Schedule and build conversations do not count; a timestamp in the future (a phone clock running fast) is not "just now". */
export function conversing(c:ArbitrationConversations,now:number):boolean {
 if(c.voice_id!==null)return true
 for(const conversation of c.items){
  if(conversation.kind==='schedule'||conversation.kind==='build')continue
  for(const message of conversation.messages){
   if(message.role!=='user')continue
   const at=Date.parse(message.created_at)
   if(message.generation_status==='pending'||at>now-CONVERSATION_QUIET_MS&&at<=now)return true
  }
 }
 return false
}

/** Whether a gated message should wait for the conversation to end. A `now` message stops waiting `NOW_AVOID_MAX_MS` after it was created. */
export function avoidsConversation(tier:ArbitrationTier,createdAt:number,now:number,isConversing:boolean):boolean {
 return isConversing&&!(tier==='now'&&now-createdAt>NOW_AVOID_MAX_MS)
}

export interface FeedbackSignal {readonly at:number;readonly positive:boolean}

/** Feedback per class, newest first, inside the window and after the class's last reset. Snoozes do not count. A like or dislike is timed by when it was given (`feedback_at`, else the message's creation), a dismissal by its own `dismissed_at` (a later withdrawal or other update does not make an old dismissal new). */
export function feedbackSignals(state:{readonly feed:readonly FeedItem[];readonly conversations:ArbitrationConversations;readonly arbitration_resets:Readonly<Record<string,string>>},now:number):Map<string,FeedbackSignal[]> {
 const signals=new Map<string,FeedbackSignal[]>()
 const add=(cls:string,at:number,positive:boolean)=>{
  const reset=state.arbitration_resets[cls]
  if(!Number.isFinite(at)||at<=now-FEEDBACK_WINDOW_MS||at>now||(reset!==undefined&&at<=Date.parse(reset)))return
  signals.set(cls,[...signals.get(cls)??[],{at,positive}])
 }
 for(const message of state.conversations.items.find(item=>item.id==='chat:main')?.messages??[]){
  const p=message.proactive
  if(message.role!=='assistant'||p?.admission!=='gated')continue
  if(message.feedback==='like'||message.feedback==='dislike')add(arbitrationClass(p.source.type,p.kind),Date.parse(message.feedback_at??message.created_at),message.feedback==='like')
 }
 for(const item of state.feed)if(item.arbitration?.dismissed_at&&item.user_state==='dismissed')add(feedItemClass(item),Date.parse(item.arbitration.dismissed_at),false)
 for(const list of signals.values())list.sort((a,b)=>b.at-a.at)
 return signals
}

/** Classes whose newest `DOWNGRADE_STREAK` signals are all negative; one positive signal as the newest restores the class. `since` is when the streak completed. */
export function downgradedClasses(signals:ReadonlyMap<string,readonly FeedbackSignal[]>,now:number):Map<string,{since:number}> {
 const out=new Map<string,{since:number}>()
 for(const [cls,list] of signals){
  const recent=list.filter(signal=>signal.at>now-FEEDBACK_WINDOW_MS&&signal.at<=now).sort((a,b)=>b.at-a.at).slice(0,DOWNGRADE_STREAK)
  if(recent.length===DOWNGRADE_STREAK&&recent.every(signal=>!signal.positive))out.set(cls,{since:recent[0]!.at})
 }
 return out
}

export interface DigestSlot {
 readonly slot:DigestSlotName
 readonly local_date:string
 readonly timezone:string
 readonly scheduled_at:string
 /** Claim key for `state.dedupe`; claimed whether or not the digest has content. */
 readonly dedupe_key:string
}

/** Digest slots due now: every day, skipping slots inside quiet hours, each reported until its key is claimed or the window passes (also across local midnight; the key keeps the slot's own date). */
/** Whether a slot's digest no longer waits for its sources at `now` (`SOURCES_HOLD_MS` after its time). */
export const sourcesHoldOver=(slot:Pick<DigestSlot,'scheduled_at'>,now:Date):boolean=>now.getTime()-Date.parse(slot.scheduled_at)>=SOURCES_HOLD_MS
export function dueDigestSlots(input:PersonalSettings,now:Date,claimed:Iterable<string>):DigestSlot[] {
 const settings=dailyBriefSettings(input),format=formatter(settings.timezone),current=localParts(format,now)
 if(quiet(current.time,settings.quiet_start,settings.quiet_end))return []
 const seen=new Set(claimed),due:DigestSlot[]=[]
 const slots:[DigestSlotName,string][]=[['morning',settings.briefing_outlook_time],['afternoon',DIGEST_MIDDAY],['evening',settings.briefing_review_time]]
 for(const [slot,time] of slots){
  if(quiet(time,settings.quiet_start,settings.quiet_end))continue
  for(let instant=Math.floor(now.getTime()/60000)*60000;instant>=now.getTime()-DIGEST_WINDOW_MS;instant-=60000){
   const scheduled=localParts(format,new Date(instant))
   if(scheduled.time!==time)continue
   const dedupe_key=`digest:${settings.timezone}:${scheduled.date}:${slot}`
   if(!seen.has(dedupe_key))due.push({slot,local_date:scheduled.date,timezone:settings.timezone,scheduled_at:new Date(instant).toISOString(),dedupe_key})
   break
  }
 }
 return due
}

/** Items waiting for a digest slot before host checks and grouping: `digest` tier, not yet in a group, active, not dismissed, never snoozed (a snoozed item comes back on its own), not expired, and not overlapping something already said. */
export function digestWaiting(feed:readonly FeedItem[],now:number):FeedItem[] {
 const spoken=feed.filter(item=>said(item,now))
 return feed.filter(item=>item.arbitration?.tier==='digest'&&item.arbitration.group===undefined&&item.lifecycle==='active'&&item.user_state!=='dismissed'&&item.snooze_until===null&&(item.expires_at===null||Date.parse(item.expires_at)>now)&&!spoken.some(other=>overlaps(item,other)))
}

/**
 * Groups the next slot releases: waiting `digest` items that pass `eligible` (the host's validity and news push eligibility),
 * minus those overlapping something already said, grouped by equal subject or shared evidence (transitively), each group newest first,
 * groups by their newest item, at most `max`. Each group's newest item goes out as its own message and covers the rest of its group.
 */
export function digestGroups(feed:readonly FeedItem[],now:number,eligible:(item:FeedItem)=>boolean=()=>true,max=DIGEST_MAX_ITEMS):FeedItem[][] {
 const waiting=digestWaiting(feed,now).filter(eligible)
 const parent=waiting.map((_,index)=>index)
 const root=(index:number):number=>parent[index]===index?index:(parent[index]=root(parent[index]!))
 for(let i=0;i<waiting.length;i++)for(let j=i+1;j<waiting.length;j++)if(overlaps(waiting[i]!,waiting[j]!))parent[root(j)]=root(i)
 const groups=new Map<number,FeedItem[]>()
 const time=(item:FeedItem)=>Date.parse(item.created_at)
 const newer=(a:FeedItem,b:FeedItem)=>time(b)-time(a)||(b.updated_at>a.updated_at?1:b.updated_at<a.updated_at?-1:0)
 waiting.forEach((item,index)=>{const group=root(index);groups.set(group,[...groups.get(group)??[],item])})
 return [...groups.values()].map(group=>group.sort(newer)).sort((a,b)=>newer(a[0]!,b[0]!)).slice(0,max)
}
/**
 * Items a digest slot released (`group`) and not yet said follow the message that says them, their own or, with `covered_by`, their group's newest item's:
 * said with it once it is said, and back to waiting (no `group`, no `covered_by`) once `pending` says it can no longer be said (gone, withdrawn, dismissed,
 * snoozed, expired, or its notification dropped), so a later slot may take them. Mutates `feed`.
 */
export function releaseCovered(feed:FeedItem[],pending:(representative:FeedItem)=>boolean):void {
 for(const item of feed){
  const a=item.arbitration;if(a?.group===undefined||a.said_at)continue
  const representative=a.covered_by===undefined?item:feed.find(other=>other.id===a.covered_by),at=representative?.arbitration?.said_at
  if(at)a.said_at=at
  else if(!representative||!pending(representative)){delete a.group;delete a.covered_by}
 }
}

/** A message of a digest slot's group not sent this long after its slot is given up: its item waits again, a model brief is over. */
export const GROUP_TTL_MS=3*60*60*1000
/** `proactive_said` keeps keys this long; older keys are dropped on write. */
export const PROACTIVE_SAID_TTL_MS=30*24*60*60*1000
/** Most `proactive_said` keys kept; the newest win when a write would exceed it. */
export const PROACTIVE_SAID_MAX=1000
/** `proactive_said` without keys older than 30 days (or unreadable, or more than a day in the future), at most `PROACTIVE_SAID_MAX` newest. Returns a new record. */
export function pruneProactiveSaid(said:Readonly<Record<string,string>>,now:Date):Record<string,string> {
 const at=now.getTime()
 const kept=Object.entries(said).filter(([,iso])=>{const t=Date.parse(iso);return Number.isFinite(t)&&t>at-PROACTIVE_SAID_TTL_MS&&t<=at+COVERAGE_WINDOW_MS})
 return Object.fromEntries(kept.sort((a,b)=>Date.parse(b[1])-Date.parse(a[1])).slice(0,PROACTIVE_SAID_MAX))
}
/** `dedupe` without digest slot claims (`digest:<zone>:<date>:<slot>`) whose date is more than `PROACTIVE_SAID_TTL_MS` before `now`; other keys are kept. Returns a new array. */
export function pruneDigestClaims(dedupe:readonly string[],now:Date):string[] {
 const oldest=now.getTime()-PROACTIVE_SAID_TTL_MS
 return dedupe.filter(key=>{const match=/^digest:.+:(\d{4}-\d{2}-\d{2}):(?:morning|afternoon|evening)$/u.exec(key);return !match||!(Date.parse(match[1]+'T00:00:00Z')<oldest)})
}
/** Trims and fits `text` into `max` UTF-16 units (what zod's `max` counts), ending a cut text with `…` and never splitting a character. */
export function fitText(text:string,max:number):string {
 const trimmed=text.trim()
 if(trimmed.length<=max)return trimmed
 let out=''
 for(const char of trimmed){if(out.length+char.length+1>max)break;out+=char}
 return out+'…'
}

