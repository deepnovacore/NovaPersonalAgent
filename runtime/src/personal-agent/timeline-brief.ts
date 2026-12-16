import {selectTimelineInputs} from './timeline-inputs.js'
import {InputSettle} from './input-settle.js'
import {modelTemporalSchema,temporalSchema,resolvedTimeSchema,resolveTimelineTimeDetailed,effectiveTimelineAnchor} from './timeline-time.js'
import {stripInternalIds} from './internal-ids.js'
import {SensitiveContentPolicy} from '../memory/sensitivity.js'
import {createHash} from 'node:crypto'
import {z} from 'zod'
import {BoundedJsonStore} from '../storage/bounded-json.js'
import {abortable} from '../core/camera-session.js'
import {sourceTagSchema,type SourceTag} from '../memory/provenance.js'
import type {TimelineCachePort,TimelineRunOptions} from './timeline-cache.js'
import {clusterCards} from './timeline-cluster.js'
import {FOREGROUND_RETRY_MS,type BackgroundJob,type JobOutcome} from './background-job.js'
const NOT_OWNER_RETRY_MS=10*60_000
import {profileAddedAt,timelineClosingSchema,timelineOpeningSchema,timelineQuestionSchema} from './display-contract.js'

export interface TimelineAccess {scope:string;allowed:boolean;legacy_refs:readonly string[]}
export interface TimelineInput {account_scope?:string;history_only?:boolean;id:string;version:string;kind:string;text:string;observed_at:string;group?:string;evidence_refs?:string[];relation?:'self'|'addressed'|'participant'|'system';/** The provider marked it addressed to the user after processing was allowed (not a backfilled older message). */auto_capture?:true;source?:SourceTag;author?:{key:string;name?:string;kind:'person'|'system'|'unknown';is_user:boolean}}
/** One already-published card, as a bounded index for an incremental synthesis. Never evidence. */
export interface TimelinePriorCard {id:string;title:string;category:string;why_now:string;anchor_date:string|null;evidence_ids?:string[]}
/** Shared by generation and publication so omitted identities cannot bypass revision checks. */
export function timelineRevisionId(priorId:string|undefined,refs:readonly string[],priorCards:readonly {id:string;evidence_ids?:readonly string[]}[],infer:boolean):string|undefined{
 if(priorId&&priorCards.some(card=>card.id===priorId))return priorId
 if(!infer)return undefined
 const candidates=priorCards.filter(card=>card.evidence_ids?.some(id=>refs.includes(id)))
 return candidates.length===1?candidates[0]!.id:undefined
}
/** How long a source recheck may run before the cards are shown as being checked. */
const CHECKING_GRACE_MS=4000
/** Scheduled synthesis is batched by events, not polled. */
const TIMELINE_BATCH_INPUTS=20
/** A 30-day window of a busy account holds a few hundred cards and the versions of several thousand inputs: about 4 MB, past the
 * default store limit, which would fail every save and so every run. */
const TIMELINE_STATE_BYTES=16*1024*1024
const TIMELINE_BATCH_SPACING_MS=10*60_000
/** A backlog the call budget cut short continues almost at once: each run stays bounded, the whole build does not wait hours. */
const TIMELINE_BACKLOG_SPACING_MS=60_000
const TIMELINE_DAY_SPACING_MS=30*60_000
const TIMELINE_IDLE_SPACING_MS=4*3600_000
const MESSAGE_KINDS=new Set(['im','mail','calendar','photo'])
export const TIMELINE_MAX_REFS=16
const ref=z.string().min(1).max(600)
/** An optional field that does not meet its format is dropped on its own: it never fails the card, the batch or a retry. */
const lenient=<T extends z.ZodType>(schema:T)=>z.preprocess(value=>schema.safeParse(value).success?value:undefined,schema.optional())
/**
 * The model must quote every fact (`quoteRequired`); a stored card may have lost a quote the host could not find
 * verbatim, because a mismatched quote only removes the quote, never the fact or the card.
 */
const timelineReply=(quoteRequired:boolean,modelDates=quoteRequired)=>z.object({cards:z.array(z.object({
 temporal:(modelDates?modelTemporalSchema:temporalSchema).default({kind:'unknown',dates:[]}),
 kind:z.enum(['attention','deadline','progress','insight']).default('insight'),status_label:z.string().trim().max(18).default(''),
 people:z.array(z.object({name:z.string().trim().min(1).max(60),quote:z.string().min(1).max(600),ref}).strict()).max(8).default([]),
 category:z.string().trim().min(1).max(40),title:z.string().trim().min(1).max(96),why_now:z.string().trim().min(1).max(160),
 facts:z.array(z.object({label:z.string().trim().max(32).default(''),tone:z.enum(['neutral','risk','warning','positive']).default('neutral'),text:z.string().trim().min(1).max(160),quote:quoteRequired?z.string().min(1).max(600):z.string().min(1).max(600).optional(),ref}).strict()).min(1).max(3),
 next_steps:z.array(z.object({title:z.string().trim().min(1).max(40),detail:z.string().trim().min(1).max(100)}).strict()).max(3).default([]),
 uncertainty:z.string().max(160),
 /** Optional companion fields (display contract); absent from older replies and stored cards. */
 question:lenient(timelineQuestionSchema),closing:lenient(timelineClosingSchema),
 actions:z.array(z.object({label:z.string().trim().min(1).max(40),kind:z.enum(['discuss','draft'])}).strict()).max(2),refs:z.array(ref).min(1).max(TIMELINE_MAX_REFS),
 /** Set only when this output revises an already published card; the host then keeps that stable identity. */
 prior_id:z.string().min(1).max(128).optional(),
}).strict()),
 /** One line on what is most worth seeing today; optional, dropped alone when malformed. */
 opening:lenient(timelineOpeningSchema)}).strict()
/** Display limits of the card's prose fields, as the schema above enforces them. Quotes are never cut: they must stay verbatim. */
const CARD_TEXT_LIMITS:Readonly<Record<string,number>>={category:40,title:96,why_now:160,status_label:18,uncertainty:160}
const PART_TEXT_LIMITS:Readonly<Record<string,Readonly<Record<string,number>>>>={facts:{label:32,text:160},next_steps:{title:40,detail:100},actions:{label:40},people:{name:60}}
const PART_COUNT_LIMITS:Readonly<Record<string,number>>={facts:3,next_steps:3,actions:2,people:8}
const clip=(value:unknown,max:number)=>typeof value==='string'&&value.trim().length>max?value.trim().slice(0,max-1)+'…':value
/**
 * Cuts a drafted card's over-long prose fields and lists to the schema's limits before it is checked, so a sentence a little
 * over its limit costs a few characters, not the card or a re-sent batch. Anything else malformed still fails the check.
 */
export function clipTimelineCard(card:unknown):unknown{
 if(!card||typeof card!=='object'||Array.isArray(card))return card
 const out:Record<string,unknown>={...card as Record<string,unknown>}
 for(const [field,max] of Object.entries(CARD_TEXT_LIMITS))if(field in out)out[field]=clip(out[field],max)
 for(const [field,limits] of Object.entries(PART_TEXT_LIMITS)){
  const parts=out[field];if(!Array.isArray(parts))continue
  out[field]=(parts as unknown[]).slice(0,PART_COUNT_LIMITS[field]).map(part=>{if(!part||typeof part!=='object'||Array.isArray(part))return part;const copy:Record<string,unknown>={...part as Record<string,unknown>};for(const [key,max] of Object.entries(limits))if(key in copy)copy[key]=clip(copy[key],max);return copy})
 }
 return out
}
/** What the composing model returns: every fact carries a verbatim quote. */
export const timelineModelReplySchema=timelineReply(true)
/** What the host stores and publishes: a fact whose quote could not be found verbatim keeps its text and loses the quote. */
export const timelineReplySchema=timelineReply(false)
/** What the reviewing model returns: quotes may be missing like a stored card, but dates are only shaped until the host checks them. */
export const timelineReviewReplySchema=timelineReply(false,true)
export type TimelineReplyCard=z.infer<typeof timelineReplySchema>['cards'][number]
interface GroundingInput {id:string;kind:string;text:string;observed_at:string}
export interface GroundedTimelineCard<C extends TimelineReplyCard> {card:C;time:z.infer<typeof resolvedTimeSchema>;quotes_dropped:number;date_claims_dropped:number}
export type TimelineGroundingFailure='reference_limit'|'unknown_reference'|'invalid_time_or_background'
export const timelineCardRefs=(card:Pick<TimelineReplyCard,'refs'|'facts'|'temporal'>)=>[...new Set([...card.refs,...card.facts.map(fact=>fact.ref),...card.temporal.dates.map(date=>date.ref)])]
/** A closing line is a claim that the matter is over, so it stays only when host-verified time shows it ended or its date passed. */
const COMPLETION=/已?完成(?![率度])|已?结束|已?交付|已?上线|已?发布|已?关闭|已?解决|搞定|收尾|\b(?:done|complete[sd]?|finished|closed|shipped|resolved|released|wrapped up)\b/iu
const DATE_PASSED=/(?:截止|期限|日期|时间|计划日|约定日|deadline|due date)[^，。,.]{0,8}(?:已过|过了|已经过|已到)|已过期|逾期|过期|(?:deadline|due date)\s+(?:has\s+)?passed|overdue/iu
/**
 * A closing line says a matter is over. Completion wording needs a cited quote that itself says so; a deadline or appointment
 * that merely passed only supports saying the date passed, never that the work was done.
 */
/** Words that turn a completion word into a negation, plan, expectation or condition when they precede it in the same clause. */
const NOT_DONE_CN=/未|没|不(?![少错久])|无法|尚|还|待|将|(?<![主重])要|会(?![议话面谈场])|计划|准备|打算|预计|争取|希望|如果|若|假如|一旦|等到?|能否|是否|即将|快/u
/** Plans and conditions hold for the whole clause, however far before the completion word they stand (如果下周五前全部完成); 计划中的… only modifies a noun, but 计划中午… is a plan. */
const PLANNED_CN=/如果|若|假如|一旦|计划(?![中内里]?的)|准备|打算|预计|争取|希望|能否|是否|即将/u
const NOT_DONE_EN=/\b(?:not|never|yet|no|will|would|shall|should|could|can|may|might|plan(?:s|ned|ning)?|going|expect(?:s|ed)?|hope[sd]?|aim(?:s|ed)?|if|once|unless|until|pending|almost|nearly|to|be)\b|n't\b/iu
/**
 * Whether a quote affirms that something finished: a completion word counts only in a clause that is not a question and where
 * no negation, plan or condition precedes it (验收尚未完成 / not yet resolved / 如果周五完成 / will be done support nothing).
 */
export function affirmsCompletion(quote:string):boolean{
 return quote.split(/[，。,;；!！\n]|\.(?:\s|$)/u).some(clause=>{
  if(/[?？]|吗\s*$/u.test(clause))return false
  for(const match of clause.matchAll(new RegExp(COMPLETION.source,'giu'))){
   const before=clause.slice(0,match.index)
   const head=/[a-z]/iu.test(match[0])?before:before.slice(-6)
   if(!NOT_DONE_CN.test(head)&&!NOT_DONE_EN.test(head)&&!PLANNED_CN.test(before))return true
  }
  return false
 })
}
const closingSupported=(closing:string,quotes:readonly string[],time:z.infer<typeof resolvedTimeSchema>,localDate:string)=>{
 if(quotes.some(affirmsCompletion))return true
 const passed=!!time.due_on&&time.due_on<localDate||!!time.scheduled_on&&time.scheduled_on<localDate
 return passed&&!COMPLETION.test(closing)&&DATE_PASSED.test(closing)
}
const companionText=(text:string)=>{const clean=stripInternalIds(text);return clean&&!sensitive(clean)?clean:undefined}
/**
 * The one grounding rule shared by composition, review, the fresh-state repair, cached batches and publication.
 * Only references decide a card's fate: too many, or one to an input that is not there. A quote that is not found verbatim
 * only loses the quote; a date claim the host cannot verify is dropped alone and the card falls back to its reported anchor.
 * `refs` are the caller's keys; `lookup` returns the input each key names.
 */
/**
 * The fact-quote rule every reader of a card shares: a fact quote not found verbatim in its input is removed and the fact stays.
 * The caller still checks ref membership; people quotes and date claims stay strict.
 */
export function groundTimelineFactQuotes<F extends {ref:string;quote?:string|undefined}>(facts:readonly F[],text:(ref:string)=>string|undefined):{facts:F[];dropped:number}{
 let dropped=0
 const kept=facts.map(fact=>{if(fact.quote===undefined||text(fact.ref)?.includes(fact.quote))return fact;dropped++;const {quote:_,...rest}=fact;return rest as F})
 return {facts:kept,dropped}
}
export function groundTimelineCard<C extends TimelineReplyCard>(card:C,lookup:(ref:string)=>GroundingInput|undefined,context:{local_date:string;timezone:string}):GroundedTimelineCard<C>|{reason:TimelineGroundingFailure}{
 const refs=timelineCardRefs(card)
 if(refs.length>TIMELINE_MAX_REFS)return {reason:'reference_limit'}
 if(refs.some(id=>!lookup(id)))return {reason:'unknown_reference'}
 const {facts,dropped:quotes}=groundTimelineFactQuotes(card.facts,ref=>lookup(ref)?.text)
 const resolved=resolveTimelineTimeDetailed(card.temporal,refs.map(id=>({...lookup(id)!,id})),context)
 if(!resolved)return {reason:'invalid_time_or_background'}
 const grounded={...card,facts,temporal:resolved.temporal} as C
 delete grounded.question;delete grounded.closing
 if(card.question){
  const text=companionText(card.question.text),options=card.question.options.flatMap(option=>{const label=companionText(option.label);return label?[{label}]:[]})
  const question=timelineQuestionSchema.safeParse(text?{text,options}:undefined);if(question.success)grounded.question=question.data
 }
 if(card.closing){const closing=timelineClosingSchema.safeParse(companionText(card.closing));const quotes=[...facts.flatMap(fact=>fact.quote?[fact.quote]:[]),...resolved.temporal.dates.map(claim=>claim.quote)];if(closing.success&&closingSupported(closing.data,quotes,resolved.time,context.local_date))grounded.closing=closing.data}
 return {card:grounded,time:resolved.time,quotes_dropped:quotes,date_claims_dropped:resolved.dropped}
}
/** The newest valid source time among a card's verified references; the card shows this, not the brief's update time. */
export function timelineObservedAt(inputs:readonly {observed_at:string}[]):string|undefined{
 return inputs.flatMap(input=>{const ms=Date.parse(input.observed_at);return Number.isFinite(ms)&&profileAddedAt.safeParse(input.observed_at).success?[{at:input.observed_at,ms}]:[]}).sort((a,b)=>b.ms-a.ms)[0]?.at
}
/** Names are presentation hints, not inferred assignments or authority. */
export function groundedTimelinePeople(card:TimelineReplyCard,inputs:ReadonlyMap<string,TimelineInput>){
 const cited=new Set([...card.refs,...card.facts.map(fact=>fact.ref)]),seen=new Set<string>()
 const prose=[card.title,...card.facts.map(fact=>fact.text)].join('\n')
 return card.people.filter(person=>{
  const input=inputs.get(person.ref),namedAuthor=input?.author?.kind==='person'&&!input.author.is_user&&input.author.name===person.name
  if(!cited.has(person.ref)||!input?.text.includes(person.quote)||!person.quote.includes(person.name)&&!namedAuthor||!prose.includes(person.name)||seen.has(person.name))return false
  seen.add(person.name);return true
 })
}
const count=z.number().int().nonnegative()
export const timelineDiagnosticsSchema=z.object({
 input_count:count,selected_inputs:count,screened_topics:count,composition_batches:count,
 pending_batches:count.default(0),
 failed_batches:z.array(z.object({batch:count,reason:z.string()})).default([]),
 stages:z.array(z.object({batch:count,phase:z.enum(['compose','review']),received:count,accepted:count,dropped:z.record(z.string(),count)})),
 host_received:count.default(0),published:count.default(0),host_dropped:z.record(z.string(),count).default({}),
 // Incremental cache counters are part of the persisted shape; parse would strip them otherwise.
 cache_reused_topics:count.default(0),cache_reused_inputs:count.default(0),cache_screened_inputs:count.default(0),cache_stage_hits:count.default(0),cache_stage_misses:count.default(0),
 /** Topics whose inputs were all already published, so their existing cards stay the answer. */
 cache_skipped_topics:count.default(0),
 /** Repeated routine alerts folded into one batch entry, and revisions that ignored a new state change. */
 duplicates_folded:count.default(0),cards_folded:count.default(0),stale_state_repairs:count.default(0),stale_state_dropped:count.default(0),
 /** Facts kept without a quote the host could not find verbatim, and date claims dropped alone because the host could not verify them. */
 quotes_dropped:count.default(0),date_claims_dropped:count.default(0),
 /** Topic reconciliation fell back to treating every topic as independent. */
 reconcile_degraded:count.default(0),
 /** Incremental grouping (07): groups in the index, groups written this run, topics placed without and with the model. */
 group_count:count.default(0),dirty_groups:count.default(0),attached_topics:count.default(0),pending_topics:count.default(0),
 /** Why a grouping reply was rejected, by reason (fixed codes only). */
 reconcile_invalid:z.record(z.string(),count).default({}),
 /** Rolling grouping calls (07 step 2), and those that saw only their candidate groups. */
 reconcile_chunks:count.default(0),reconcile_candidate_chunks:count.default(0),
 /** Writing parts holding one group that still wrote more than one card (the rule is one card per group). */
 multi_card_groups:count.default(0),
 /** Originals in the largest group (groups stop taking topics at TIMELINE_GROUP_MAX_REFS). */
 largest_group_refs:count.default(0),
 /** Cards removed because their matter left the two-week window. */
 cards_retired:count.default(0),
 /** Routine app notifications folded into the first of their stream's day before screening. */
 notifications_folded:count.default(0),
 /** Groups whose writing failed twice on an unusable reply: set aside until their sources change or a manual refresh. */
 groups_set_aside:count.default(0),
 /** Draft cards dropped alone (schema or evidence) instead of re-sending the whole batch. */
 cards_dropped_unusable:count.default(0),
})
export type TimelineDiagnostics=z.infer<typeof timelineDiagnosticsSchema>
export type TimelineGenerated=z.input<typeof timelineReplySchema>&{diagnostics?:z.input<typeof timelineDiagnosticsSchema>;/** Inputs whose screening and composition completed, including valid empty results. */completed_input_ids?:string[];/** The inputs the opening line was written from (its batch's final cards); the host binds the opening to the cards citing them. */opening_refs?:string[];/** The generator already settled each card's revision (`prior_id`); the host infers none. */revisions_resolved?:boolean}
/** `prior_cards` and `new_input_ids` only describe what is already published and what changed since the last checkpoint; they are never evidence. */
export interface TimelineContext {local_date:string;timezone:string;viewer_names?:string[];prior_cards?:TimelinePriorCard[];new_input_ids?:string[];/** Inputs covered by the last synthesis whose version changed since: edits, never ones left uncovered by a failure. */changed_input_ids?:string[];/** Nothing is published: a stored group index describes cards that are gone and is not trusted. */regroup?:boolean}
export type TimelineGenerator=(inputs:readonly TimelineInput[],context:TimelineContext,signal:AbortSignal,progress?:(result:TimelineGenerated)=>Promise<unknown>,run?:TimelineRunOptions)=>Promise<TimelineGenerated>
const cardSchema=timelineReplySchema.shape.cards.element.omit({prior_id:true}).extend({id:z.string(),version:z.string(),timezone:z.string().optional(),artifact_scope:z.string().optional(),evidence_basis:z.array(z.object({id:ref,version:z.string()})).optional(),policy_revision:z.number().int().optional(),sources:z.array(sourceTagSchema),time:resolvedTimeSchema,
 /** Newest source time among the card's verified references, computed when the card is generated. */
 observed_at:z.string().optional()})
const failureSchema=z.object({name:z.string(),code:z.string(),issues:z.array(z.object({code:z.string(),path:z.array(z.union([z.string(),z.number()])),maximum:z.number().optional()})).optional()})
/** State v2 stores the last successful synthesis as a checkpoint: which inputs it covered and which generation it produced. */
const checkpointSchema=z.object({last_success_at:z.string().nullable(),input_versions:z.array(z.object({id:ref,version:z.string()})),generation:z.string()})
/** v1 states are migrated in place (checkpoint derived from key/basis/updated_at); running the migration again is a no-op. */
const migrateTimelineState=(raw:unknown):unknown=>{
 if(!raw||typeof raw!=='object'||Array.isArray(raw))return raw
 const state=raw as Record<string,unknown>,saved=state.checkpoint
 if(state.version===2&&saved&&typeof saved==='object'&&!Array.isArray(saved))return raw
 if(state.version!==1&&state.version!==2&&state.version!==undefined)return raw
 return {...state,version:2,checkpoint:{last_success_at:typeof state.updated_at==='string'?state.updated_at:null,input_versions:Array.isArray(state.basis)?state.basis:[],generation:typeof state.key==='string'?state.key:''}}
}
const stateSchema=z.preprocess(migrateTimelineState,z.object({diagnostics:timelineDiagnosticsSchema.nullable().default(null),failure:failureSchema.nullable().default(null),version:z.literal(2),checkpoint:checkpointSchema,perspective_revision:z.number().int().default(0),key:z.string(),local_date:z.string(),timezone:z.string().nullable().default(null),basis:z.array(z.object({id:ref,version:z.string()})),cards:z.array(cardSchema),updated_at:z.string().nullable(),last_attempt:z.number(),
 /** Dismissals of cards that still exist; a retired card takes its dismissal with it, so the list is bounded by the cards. */
 dismissed:z.array(z.string()),
 /** One line on what is most worth seeing today, bound to the account scope and the cards it was written for: it is shown only while one of those cards is visible there. */
 opening:lenient(z.object({text:timelineOpeningSchema,scope:z.string().min(1),card_ids:z.array(z.string()).min(1).max(64)}).strict())}))
type State=z.infer<typeof stateSchema>
const empty=():State=>({diagnostics:null,failure:null,version:2,checkpoint:{last_success_at:null,input_versions:[],generation:''},perspective_revision:1,key:'',local_date:'',timezone:null,basis:[],cards:[],updated_at:null,last_attempt:0,dismissed:[]})
/** A card belongs to the recent window while any of its dates (anchor, last report, deadline, appointment) is within two weeks of the briefing day. */
const RECENT_WINDOW_DAYS=14
/** The host reads messages of the last two weeks; one older than that, give or take a read in flight, has only aged out. */
const AGED_OUT_MARGIN_MS=15*60_000
/**
 * A message that was inside the two-week window when it was read (not `history_only`) and is past it now: it left by age, not
 * by deletion. One read as retained history was already past the window, so its disappearance can only be a deletion.
 */
export function timelineAgedOut(input:Pick<TimelineInput,'kind'|'observed_at'|'history_only'>,now=Date.now()):boolean{
 const at=Date.parse(input.observed_at)
 return input.history_only!==true&&MESSAGE_KINDS.has(input.kind)&&Number.isFinite(at)&&at<now-RECENT_WINDOW_DAYS*86400000+AGED_OUT_MARGIN_MS
}
function outsideWindow(time:z.infer<typeof resolvedTimeSchema>,localDate:string){
 const at=Date.parse(localDate+'T00:00:00Z');if(!Number.isFinite(at))return false
 const since=new Date(at-RECENT_WINDOW_DAYS*86400000).toISOString().slice(0,10)
 // A card without any date (a file or a saved note) has nothing to age by and stays until its sources go.
 const dates=[time.anchor_date,time.last_reported_on,time.due_on,time.scheduled_on].filter((day):day is string=>!!day)
 return dates.length>0&&dates.every(day=>day<since)
}
const hash=(value:unknown)=>createHash('sha256').update(JSON.stringify(value)).digest('hex')
const scrubber=new SensitiveContentPolicy()
const sensitive=(text:string)=>scrubber.scrub('timeline',text).kind!=='clean'

/** Read-only derived attention cards. This owns no task execution or Life mutation authority. */
export class TimelineBrief {
 #persisted:State=empty()
 #loadFailed=false
 /** Whether the inputs were read for the current access since open: false after open, a change of scope or access, `invalidate` and a failed read (`unavailable`). */
 #loaded=false
 get loadFailed(){return this.#loadFailed}
 #access:TimelineAccess|undefined;#cache:TimelineCachePort|undefined;#pendingValidation=false;#epoch=0;#suspendedAt=0;#tail:Promise<void>=Promise.resolve();#defer=true;#store:BoundedJsonStore<State>;#state=empty();#inputs:TimelineInput[]=[];#date='';#timezone='UTC';#status='idle';#error:string|null=null;#opened=false;#timer:ReturnType<typeof setTimeout>|undefined;#abort=new AbortController();#run:Promise<void>|undefined
 /** The host's job for this synthesis: its run record and the backoff after failed runs. Without one, runs are neither recorded nor held back. */
 #job:BackgroundJob|undefined;#foregroundBusy:(()=>boolean)|undefined
 /** D14: false while another device of the synced Space owns this work and the user has not chosen to update here too. */
 #allowed:(()=>boolean)|undefined
 /** Whether an input that is no longer offered only aged out of the window (see #compatible). */
 #agedOut:((input:TimelineInput)=>boolean)|undefined
 constructor(path:string,readonly generate:TimelineGenerator|undefined,readonly changed:()=>void,options?:{readonly cache?:TimelineCachePort;readonly job?:()=>BackgroundJob;readonly foregroundBusy?:()=>boolean;readonly allowed?:()=>boolean;readonly agedOut?:(input:TimelineInput)=>boolean}){this.#store=new BoundedJsonStore(path,stateSchema,TIMELINE_STATE_BYTES);this.#cache=options?.cache;this.#jobOf=options?.job;this.#foregroundBusy=options?.foregroundBusy;this.#allowed=options?.allowed;this.#agedOut=options?.agedOut}
 #jobOf:(()=>BackgroundJob)|undefined
 async open(){this.#loadFailed=false;try{this.#state=await this.#store.read(empty());if(this.#state.timezone)for(const card of this.#state.cards)card.timezone??=this.#state.timezone}catch(error){if(!(error instanceof z.ZodError)&&!(error instanceof SyntaxError))throw error;this.#loadFailed=true;this.#state=empty()}
  if(this.#dropDuplicates())await this.#save()
  // Older progress writes claimed the whole pool even when a batch failed or never finished.
  if(this.#state.checkpoint.generation&&this.#state.checkpoint.generation===this.#state.key&&(this.#state.failure||this.#state.diagnostics?.failed_batches.length||this.#state.diagnostics?.pending_batches))this.#state.checkpoint={last_success_at:null,input_versions:[],generation:''}
  this.#persisted=structuredClone(this.#state);this.#access=undefined;this.#inputs=[];this.#loaded=false;this.#date='';this.#status='idle';this.#defer=true;this.#opened=true;this.#abort=new AbortController()
  // A run an earlier process left unfinished says nothing about the work.
  this.#job=this.#jobOf?.();await this.#job?.cancelActive()}
 startGeneration(){this.#defer=false;this.#schedule()}
 #save(){const state=structuredClone(this.#state);const run=this.#tail.then(async()=>{await this.#store.write(state);this.#persisted=state});this.#tail=run.catch(()=>undefined);return run}
 /** IDs only: each cached citation must be re-read under current source permissions. */
 /** Cards' sources, and while a synthesis runs its inputs: a message that only ages out of the two-week window
  * mid-run is not a withdrawal (12-16: each minute one aged out and stopped the run). Deleted or unauthorized ones still drop. */
 retainedEvidenceIds(){return [...new Set([...this.#state.cards.filter(card=>!this.#dismissed(card)).flatMap(card=>card.refs),...this.#pinned])]}
 #pinned:readonly string[]=[]
 basis(id?:string){return structuredClone([...new Map(this.#visibleCards().filter(card=>(!id||card.id===id)&&this.#sourcesAvailable(card)).flatMap(card=>(card.evidence_basis??this.#state.basis).filter(input=>card.refs.includes(input.id))).map(input=>[input.id,input])).values()])}
 async clear(){this.#epoch++;this.#abort.abort();await this.#run;this.#abort=new AbortController();this.#state=empty();this.#inputs=[];await this.#save();this.#loadFailed=false;this.changed()}
 /** Counts every event after which previously read inputs may no longer be authorized; a cached read is reusable only within one epoch. */
 get epoch():number{return this.#epoch}
 suspend(){this.#epoch++;if(!this.#pendingValidation)this.#suspendedAt=Date.now();this.#pendingValidation=true;this.changed()}
 /** A recheck that finishes within the grace window is invisible; only a slow one shows the checking state, so source events do not make cards and their buttons blink. */
 #checking(){return this.#pendingValidation&&Date.now()-this.#suspendedAt>CHECKING_GRACE_MS}
 /** Drops the inputs read so far: until the next read the timeline cannot tell which cards are current (`snapshotFor` is null). */
 invalidate(){this.#epoch++;this.update([],this.#date,this.#timezone,this.#access?{...this.#access,legacy_refs:[]}:{scope:'local',allowed:true,legacy_refs:[]});this.#loaded=false}
 unavailable(){this.invalidate();this.#status='failed';this.#error='timeline_sources_unavailable';this.changed()}
 #key(){return hash(['timeline-scope-v15',this.#date,this.#timezone,this.#inputs.map(({id,version})=>({id,version}))])}
 /**
  * Whether inputs read earlier still hold: each is present at the same version, or is a message that only aged out of the
  * two-week window. Messages leave that window every minute; that withdraws nothing, so it neither stops a run nor
  * refuses its publication. The host says which inputs only aged out (`agedOut`); without it every missing input counts as gone.
  */
 #compatible(basis:readonly TimelineInput[],date:string,timezone:string|null){
  if(date!==this.#date||timezone!==this.#timezone)return false
  const versions=new Map(this.#inputs.map(input=>[input.id,input.version]))
  return basis.every(input=>{const version=versions.get(input.id);return version===undefined?this.#agedOut?.(input)===true:version===input.version})
 }
 setAccess(access:TimelineAccess){
  if(this.#access?.scope!==access.scope||!access.allowed){this.#epoch++;this.#abort.abort();this.#abort=new AbortController();this.#inputs=[];this.#loaded=false}
  this.#access={...access,legacy_refs:[...access.legacy_refs]}
 }
 #dismissed(card:State['cards'][number],state=this.#state){return state.dismissed.includes(`${card.artifact_scope??''}:${card.id}`)||!card.artifact_scope&&state.dismissed.includes(card.id)}
 #sourcesAvailable(card:State['cards'][number],state=this.#state,duringRecheck=false){
  if(this.#pendingValidation&&!duringRecheck)return false
  const inputs=new Map(this.#inputs.map(input=>[input.id,input])),basis=new Map((card.evidence_basis??state.basis).map(input=>[input.id,input.version]))
  // A message's version also covers permission bookkeeping (source fence, grant revision), which changes on pause, resume and rescan
  // without the message changing; presence is the proof for messages. Files and memories keep the exact-version check.
  return card.refs.every(ref=>{const input=inputs.get(ref);return !!input&&(MESSAGE_KINDS.has(input.kind)||input.version===basis.get(ref))})
 }
 /** Cited message ids that are absent from the current inputs; the host asks the ledger which of them were really deleted. */
 missingMessageRefs():string[]{
  const present=new Set(this.#inputs.map(input=>input.id))
  return [...new Set(this.#state.cards.flatMap(card=>card.refs).filter(id=>!present.has(id)&&!id.startsWith('source:')&&!id.startsWith('memory:')))]
 }
 /** Removes cards that cite a message that no longer exists. Cards whose source is merely paused or unauthorized stay. */
 async retire(ids:ReadonlySet<string>):Promise<number>{
  if(!ids.size)return 0
  const before=this.#state.cards.length
  this.#state.cards=this.#state.cards.filter(card=>!card.refs.some(ref=>ids.has(ref)))
  const removed=before-this.#state.cards.length;this.#pruneDismissed()
  if(removed){await this.#save();this.changed()}
  return removed
 }
 /** Keeps only dismissals of cards that still exist: a removed card never comes back, and bounding the list by the cards means no old dismissal is cut off and resurrected. */
 #pruneDismissed(){const live=new Set(this.#state.cards.flatMap(card=>[`${card.artifact_scope??''}:${card.id}`,...(card.artifact_scope?[]:[card.id])]));this.#state.dismissed=this.#state.dismissed.filter(entry=>live.has(entry))}
 /** Deletes cards that repeat a stronger card (same cited message, same matter). Cards that revise a published card are kept. */
 #dropDuplicates():number{
  const byScope=new Map<string|undefined,State['cards']>()
  for(const card of this.#state.cards)byScope.set(card.artifact_scope,[...(byScope.get(card.artifact_scope)??[]),card])
  const drop=new Set<State['cards'][number]>()
  for(const group of byScope.values())for(const cluster of clusterCards(group))for(const member of cluster.members)drop.add(member)
  if(!drop.size)return 0
  const dropped=new Set([...drop].map(card=>card.id))
  this.#state.cards=this.#state.cards.filter(card=>!drop.has(card))
  this.#state.dismissed=this.#state.dismissed.filter(entry=>![...dropped].some(id=>entry===id||entry.endsWith(':'+id)))
  return drop.size
 }
 #visibleCards(state=this.#state){
  if(!this.#access?.allowed)return []
  return state.cards.filter(card=>card.artifact_scope===this.#access!.scope&&!this.#dismissed(card,state))
 }
 #current(state=this.#state){return this.#visibleCards(state).length>0||state.perspective_revision===1&&!this.#pendingValidation&&state.key===this.#key()}
 /**
  * The snapshot as `scope` may see it, or null while it says nothing reliable about which cards are current: set to another scope or no access,
  * inputs not read since open or a change of access, the last read failed, or a recheck pending. Never changes the access, so it cannot abort a run or drop inputs.
  */
 snapshotFor(scope:string){return this.#access?.scope===scope&&this.#access.allowed&&this.#loaded&&!this.#pendingValidation?this.snapshot():null}
 snapshot(persisted=false){
  const state=persisted?this.#persisted:this.#state,counts={messages:0,files:0,memories:0},dates:string[]=[];for(const input of this.#inputs){if(input.kind==='file')counts.files++;else if(input.kind==='memory')counts.memories++;else{counts.messages++;if(Number.isFinite(Date.parse(input.observed_at)))dates.push(new Date(input.observed_at).toLocaleDateString('en-CA',{timeZone:this.#timezone}))}}dates.sort()
  // Persisted cards predate the effective-anchor rule; re-derive placement here so cached
  // deadline/scheduled cards are not grouped after today without a regeneration.
  const placed=<T extends {time?:z.infer<typeof resolvedTimeSchema>}>(card:T):T=>card.time?{...card,time:{...card.time,...effectiveTimelineAnchor(card.time)}}:card
  const cards=structuredClone(this.#visibleCards(state).map(raw=>placed(raw)).map(card=>({...card,sources_available:this.#sourcesAvailable(card,state,!this.#checking()),sources_checking:this.#checking(),historical:card.policy_revision!==1||!this.#sourcesAvailable(card,state,!this.#checking())})))
  const activeCount=cards.filter(card=>card.sources_available).length
  return {generation_id:this.#current(state)?state.key:null,diagnostics:this.#current(state)?structuredClone(state.diagnostics):null,available:!!this.generate,status:this.#status,error:this.#error,updated_at:this.#current(state)?state.updated_at:null,...(this.#current(state)&&state.opening?.scope===(this.#access?.scope??'local')&&state.opening.card_ids.every(id=>cards.some(card=>card.id===id&&card.sources_available))?{opening:state.opening.text}:{}),input_count:this.#inputs.length,coverage:`本轮资料：${counts.messages} 条消息 · ${counts.files} 份文档 · ${counts.memories} 条个人记录${dates.length?'；消息记录 '+dates[0]+'—'+dates.at(-1):''}`,cards,
   /** Active cards still have their original evidence; archived cards are retained history whose sources moved or were withdrawn. */
   active_count:activeCount,archived_count:cards.length-activeCount,
   /** Stable across batch-progress publishes, so an expanded page stays expanded while the same generation runs. */
   pagination_key:state.key||this.#key(),checkpoint:{last_success_at:state.checkpoint.last_success_at,generation:state.checkpoint.generation}}
 }
 update(inputs:readonly TimelineInput[],date:string,timezone:string,access:TimelineAccess={scope:'local',allowed:true,legacy_refs:inputs.map(input=>input.id)}){
  this.setAccess(access);this.#loaded=true
  const old=this.#key(),previous=this.#inputs,previousDate=this.#date,previousZone=this.#timezone,pending=this.#pendingValidation;this.#pendingValidation=false;const eligible=inputs.filter(input=>input.text.trim()&&!sensitive(input.text)),selected=selectTimelineInputs(eligible.filter(input=>!input.history_only)),selectedIds=new Set(selected.map(input=>input.id)),retained=new Set(this.retainedEvidenceIds());this.#inputs=[...selected,...eligible.filter(input=>retained.has(input.id)&&!selectedIds.has(input.id))];this.#date=date;this.#timezone=timezone
  if(old!==this.#key()){const additionsOnly=previous.length>0&&this.#compatible(previous,previousDate,previousZone);if(!additionsOnly){this.#settle.withdrawn();this.#abort.abort();this.#abort=new AbortController()}this.#error=null;this.#status=this.#run&&additionsOnly?'working':this.#current()?'ready':this.#inputs.length?'queued':'idle';this.changed()}
  else if(pending){if(this.#current())this.#status=this.#run?'working':'ready';this.changed()}
  // Bind legacy output only while every original reference can still prove its scope.
  const safe=new Set(access.legacy_refs);let migrated=false
  for(const card of this.#state.cards)if(!card.artifact_scope&&card.refs.every(id=>safe.has(id))&&this.#sourcesAvailable(card)){
   if(this.#state.dismissed.includes(card.id))this.#state.dismissed=this.#state.dismissed.map(id=>id===card.id?`${access.scope}:${id}`:id)
   card.artifact_scope=access.scope;card.evidence_basis=this.#state.basis.filter(input=>card.refs.includes(input.id));card.policy_revision=this.#state.perspective_revision;migrated=true
  }
  if(migrated){if(this.#visibleCards().length&&!this.#run)this.#status='ready';void this.#save().catch(()=>undefined);this.changed()}
  this.#schedule()
 }
 #schedule(){
  const stop=()=>{clearTimeout(this.#timer);this.#timer=undefined}
  if(!this.#access?.allowed||this.#pendingValidation||this.#defer||!this.#opened||!this.generate||this.#run||!this.#inputs.some(input=>!input.history_only)||this.#key()===this.#state.checkpoint.generation&&this.#state.perspective_revision===1)return stop()
  const due=this.#scheduleDelay();if(due===undefined)return stop()
  this.#arm(Math.max(due,this.#job?.retryIn()??0,this.#lastCancelled+TIMELINE_BACKLOG_SPACING_MS-Date.now(),this.#settle.wait()))
 }
 // A timer already due sooner stands: a stream of updates must not keep pushing a pending run back.
 #arm(delay:number){const at=Date.now()+delay;if(this.#timer!==undefined&&this.#timerAt<=at)return;clearTimeout(this.#timer);this.#timerAt=at;this.#timer=setTimeout(()=>{this.#timer=undefined;void this.refresh({force:false})},delay);this.#timer.unref()}
 #timerAt=0
 /**
  * Event-batched, not polled. A first synthesis (or one from an older recipe) runs promptly; afterwards a batch of new messages runs
  * at most every ten minutes, a new day or an edited file/memory within half an hour, and a trickle of fewer new messages only after
  * hours. Version drift on a message that is already covered (pause, resume, rescan) teaches nothing, so it never triggers a run.
  */
 /** When the last run ended, in this process: the backlog pause counts from it. */
 #lastFinished=0
 /** When a run was last stopped by changed inputs: the next one waits a minute instead of starting at once. */
 #lastCancelled=0
 /** After a stop, the next automatic run waits for withdrawals to settle (see InputSettle). */
 #settle=new InputSettle()
 /** Pending batches after the last two runs: a backlog that did not shrink falls back to the ordinary spacing. */
 #pendingAfter:[number|undefined,number|undefined]=[undefined,undefined]
 #scheduleDelay():number|undefined{
  const state=this.#state,now=Date.now()
  const covered=new Map(state.checkpoint.input_versions.map(input=>[input.id,input.version]))
  const live=this.#inputs.filter(input=>!input.history_only)
  const added=live.filter(input=>!covered.has(input.id)).length
  const wait=(spacing:number)=>Math.max(1000,state.last_attempt+spacing-now)
  // The call budget ended the last run early: its remaining batches continue a minute later, run after run until none are left,
  // however few messages they hold, and also during a first synthesis that has no successful checkpoint yet.
  // Counted from the end of the last run, so a long run is still followed by a full minute's pause. A run that left as much
  // pending as the one before it made no progress: the rest waits the ordinary batch spacing instead of retrying every minute.
  // Failed batches do not hold the rest back: the writer retries each failed group alone and then sets it aside.
  if(state.perspective_revision===1&&added>0&&state.diagnostics?.pending_batches){
   const [before,after]=this.#pendingAfter,stalled=!!before&&after!==undefined&&after>=before
   return Math.max(1000,Math.max(state.last_attempt,this.#lastFinished)+(stalled?TIMELINE_BATCH_SPACING_MS:TIMELINE_BACKLOG_SPACING_MS)-now)
  }
  if(state.perspective_revision!==1||!state.checkpoint.generation||!state.checkpoint.last_success_at)return 1000
  const editedStatic=live.some(input=>covered.has(input.id)&&covered.get(input.id)!==input.version&&!MESSAGE_KINDS.has(input.kind))
  const dayChanged=!!state.local_date&&state.local_date!==this.#date
  if(added>=TIMELINE_BATCH_INPUTS)return wait(TIMELINE_BATCH_SPACING_MS)
  // The inputs are exactly what was synthesized, yet the key moved: a new day, time zone or recipe.
  const sameInputs=live.every(input=>covered.get(input.id)===input.version)
  if(dayChanged||editedStatic||sameInputs)return wait(TIMELINE_DAY_SPACING_MS)
  if(added>0)return wait(TIMELINE_IDLE_SPACING_MS)
  return undefined
 }
 /** A manual refresh may force a new synthesis even when the checkpoint already covers the same inputs; the scheduled path never does. */
 async refresh(options:{force?:boolean}={}){
  if(this.#run)return this.#run
  if(!this.#access?.allowed||this.#pendingValidation||!this.#opened||!this.generate||!this.#inputs.some(input=>!input.history_only))return
  clearTimeout(this.#timer);this.#timer=undefined
  const key=this.#key(),force=options.force!==false
  // Nothing has changed since the last successful synthesis: the stored cards are already the answer, so no model call is spent.
  if(!force&&this.#state.perspective_revision===1&&this.#state.checkpoint.generation===key){if(this.#current())this.#status='ready';return}
  // A scheduled synthesis waits out the backoff after failed runs and never starts while the user is in a conversation;
  // one the user asked for does neither.
  if(!force&&this.#job&&!this.#job.ready()){this.#schedule();return}
  // A timer armed before the latest withdrawal still fires: it re-arms for the settled time instead of starting.
  if(!force&&this.#settle.wait()>0){this.#schedule();return}
  if(!force&&this.#foregroundBusy?.()){this.#arm(FOREGROUND_RETRY_MS);return}
  // A paused device checks again later: ownership moves after two days, or the user turns on updating here.
  if(!force&&this.#allowed?.()===false){this.#arm(NOT_OWNER_RETRY_MS);return}
  const checkpointVersions=new Map(this.#state.checkpoint.input_versions.map(({id,version})=>[id,version]))
  const inputs=structuredClone(selectTimelineInputs(this.#inputs.filter(input=>!input.history_only)).map(source=>{const input={...source};delete input.account_scope;return input}))
  const newInputIds=inputs.filter(input=>checkpointVersions.get(input.id)!==input.version).map(input=>input.id)
  // Nothing was ever published here (a first synthesis, or state that was reset while the stage cache survived): the writer
  // regroups instead of trusting a group index whose cards are gone (07).
  // A run that covered inputs without writing any card is not one: its groups stand.
  const fresh=this.#state.checkpoint.last_success_at===null&&this.#state.cards.length===0&&this.#state.checkpoint.input_versions.length===0
  const changedInputIds=inputs.filter(input=>checkpointVersions.has(input.id)&&checkpointVersions.get(input.id)!==input.version).map(input=>input.id)
  // A card's title and reason were written from its sources. Only a card whose every source is an input of this run, at the
  // version the card was written from, counts as published for this run: its text goes to the model, the generator's check of
  // the inputs covers it, and the host matches revisions against the same list the model saw.
  const inputIds=new Set(inputs.map(input=>input.id))
  const priorCards=this.#visibleCards().filter(card=>card.refs.every(id=>inputIds.has(id))&&this.#sourcesAvailable(card)).map(card=>({id:card.id,title:card.title,category:card.category,why_now:card.why_now.slice(0,120),anchor_date:card.time.anchor_date,evidence_ids:[...new Set(card.refs)].slice(0,TIMELINE_MAX_REFS)}))
  const context:TimelineContext={local_date:this.#date,timezone:this.#timezone,...(priorCards.length?{prior_cards:priorCards}:{}),new_input_ids:newInputIds,...(fresh?{regroup:true}:{}),...(changedInputIds.length?{changed_input_ids:changedInputIds}:{})},cancel=this.#abort.signal,timeout=AbortSignal.timeout(600000),signal=AbortSignal.any([cancel,timeout])
  this.#status='working';this.#error=null;this.changed()
  // The id a generated card is published under, or why it is dropped. Shared by publication and the writer's group index.
  const byId=new Map(inputs.map(input=>[input.id,input]))
  const identity=(raw:TimelineReplyCard,infer:boolean)=>{
   const grounded=groundTimelineCard(raw,id=>byId.get(id),context)
   if('reason' in grounded)return {reason:grounded.reason}
   const card={...grounded.card,people:groundedTimelinePeople(grounded.card,byId)},time=grounded.time
   const priorId=card.prior_id;delete card.prior_id
   const refs=timelineCardRefs(card)
   if(sensitive(JSON.stringify(card)))return {reason:'sensitive_content'}
   if(outsideWindow(time,context.local_date))return {reason:'outside_window'}
   const newInputs=context.new_input_ids??[]
   const stable=timelineRevisionId(priorId,refs,priorCards,infer&&newInputs.length>0)
   // A revision has to be grounded in at least one new original: unchanged sources alone cannot
   // justify rewriting a published conclusion, so the previous card is kept instead.
   // A run with no new input at all (a manual refresh, or a first group index) rewrites groups as they are: its revisions stand.
   if(stable&&newInputs.length>0&&!refs.some(id=>newInputs.includes(id)))return {reason:'unsupported_revision'}
   // Hidden cards of this scope are matched on their own (never in the prompt, never as the sole sharer of one source): only a card
   // most of whose refs are a hidden card's evidence is that hidden matter rewritten, keeps its id and stays hidden.
   const hiddenCards=this.#access?.allowed?this.#state.cards.filter(card=>card.artifact_scope===this.#access!.scope&&this.#dismissed(card)).map(card=>({id:card.id,evidence_ids:[...new Set(card.refs)]})):[]
   const hidden=stable?undefined:hiddenCards.find(prior=>2*refs.filter(id=>prior.evidence_ids.includes(id)).length>refs.length)
   return {card,time,refs,grounded,id:stable??hidden?.id??hash([card.title,refs.sort()])}
  }
  const identify=(cards:readonly TimelineReplyCard[])=>{const seen=new Set<string>();return cards.map(raw=>{try{const result=identity(timelineReplySchema.shape.cards.element.parse(raw),false);if('reason' in result||seen.has(result.id))return undefined;seen.add(result.id);return result.id}catch{return undefined}})}
  const publish=async(generated:TimelineGenerated,done:boolean)=>{
   if(signal.aborted||!this.#compatible(inputs,context.local_date,context.timezone)||!this.#opened)return false
   const result=timelineReplySchema.parse({cards:generated.cards,...(generated.opening!==undefined?{opening:generated.opening}:{})});
   const diagnostics=timelineDiagnosticsSchema.parse(generated.diagnostics??{input_count:inputs.length,selected_inputs:inputs.length,screened_topics:0,composition_batches:1,stages:[]})
   diagnostics.host_received=result.cards.length;diagnostics.host_dropped={}
   const drop=(reason:string)=>{diagnostics.host_dropped[reason]=(diagnostics.host_dropped[reason]??0)+1;return []}
   const seen=new Set<string>()
   // A delta synthesis may revise an already published card; prior_id keeps that card's stable identity and history.
   const cards=result.cards.flatMap(raw=>{
    const identified=identity(raw,generated.revisions_resolved!==true)
    if('reason' in identified)return drop(identified.reason)
    const {card,time,refs,grounded,id}=identified
    diagnostics.quotes_dropped+=grounded.quotes_dropped;diagnostics.date_claims_dropped+=grounded.date_claims_dropped
    if(seen.has(id))return drop('duplicate');seen.add(id)
    const sources=refs.flatMap(id=>{const source=byId.get(id)!.source;return source?[{...source,summary:card.facts.filter(fact=>fact.ref===id&&fact.quote).map(fact=>fact.quote).join('\n').slice(0,700)||source.summary}]:[]})
    const observedAt=timelineObservedAt(refs.map(id=>byId.get(id)!))
    return [{...card,time,timezone:context.timezone,artifact_scope:this.#access!.scope,evidence_basis:refs.map(id=>({id,version:byId.get(id)!.version})),policy_revision:1,refs,id,version:hash([card,refs.map(id=>byId.get(id)!.version)]),sources,...(observedAt?{observed_at:observedAt}:{})}]
   })
   // A new synthesis updates matching cards; omission is not a withdrawal.
   const merged=new Map(this.#state.cards.map(card=>[`${card.artifact_scope??''}:${card.id}`,card]))
   for(const card of cards)merged.set(`${card.artifact_scope}:${card.id}`,card)
   // Cards whose matter left the two-week window retire, and their dismissals go with them.
   const kept=[...merged.values()].filter(card=>!outsideWindow(card.time,context.local_date))
   diagnostics.cards_retired=merged.size-kept.length
   const retainedCards=kept,changed=hash(retainedCards)!==hash(this.#state.cards)
   const basis=inputs.map(({id,version})=>({id,version})),now=new Date().toISOString()
   const completed=new Set(generated.completed_input_ids??(done&&!diagnostics.failed_batches.length&&!diagnostics.pending_batches?inputs.map(input=>input.id):[]))
   const previous=new Map(this.#state.checkpoint.input_versions.map(input=>[input.id,input.version]))
   const covered=basis.filter(input=>completed.has(input.id)||previous.get(input.id)===input.version)
   const complete=done&&!diagnostics.failed_batches.length&&!diagnostics.pending_batches&&covered.length===basis.length
   diagnostics.published=cards.length
   // updated_at only moves when a card actually changed; a no-op or empty refresh keeps the earlier briefing timestamp.
   // The opening belongs to this scope and to the published cards it was written for (those citing its inputs). It cannot be
   // attributed to one card, so it shows only while every one of them is visible with its sources. A final publish
   // without a valid opening clears the old one; a progress publish keeps it until the synthesis finishes.
   const openingText=result.opening&&!sensitive(result.opening)?timelineOpeningSchema.safeParse(stripInternalIds(result.opening)).data:undefined
   const openingRefs=generated.opening_refs
   const openingCards=cards.filter(card=>!openingRefs||card.refs.some(id=>openingRefs.includes(id))).map(card=>card.id).slice(0,64)
   const opening=openingText&&openingCards.length?{text:openingText,scope:this.#access?.scope??'local',card_ids:openingCards}:done?undefined:this.#state.opening
   const {opening:_previousOpening,...rest}=this.#state
   this.#state={...rest,...(opening?{opening}:{}),perspective_revision:1,diagnostics,failure:null,key,local_date:context.local_date,timezone:context.timezone,basis,cards:retainedCards,updated_at:changed?now:this.#state.updated_at,checkpoint:{last_success_at:complete?now:this.#state.checkpoint.last_success_at,input_versions:covered,generation:complete?key:this.#state.checkpoint.generation}};this.#pruneDismissed();this.#dropDuplicates();await this.#save();this.#loadFailed=false;if(done)this.#status='ready';this.changed()
   return true
  }
  let end:Awaited<ReturnType<BackgroundJob['begin']>>|undefined,modelCalls=0,outcome:JobOutcome='cancelled'
  this.#pinned=inputs.map(input=>input.id)
  const work=(async()=>{try{
   this.#state.last_attempt=Date.now();this.#state.failure=null;await this.#save();signal.throwIfAborted()
   end=await this.#job?.begin(key)
   // Every refresh is cache-first, manual ones included; the generator re-authorizes through the host wrapper and only pays for changed input.
   const generated=await abortable(this.generate!(inputs,context,signal,async result=>publish(result,false),{...(this.#cache?{cache:this.#cache}:{}),scope:this.#access?.scope??'local',force,onModelCall:()=>{modelCalls++},identify}),signal)
   signal.throwIfAborted()
   // Batches that failed leave their inputs uncovered: the run counts as failed, so the retry backs off instead of repeating at once.
   // Only a provider failure backs the job off; a batch whose reply was unusable is the writer's to retry or set aside.
   if(await publish(generated,true))outcome=this.#state.diagnostics?.failed_batches.some(failed=>failed.reason==='generation_failed')?'failed':'completed'
  }catch(error){if(!cancel.aborted){if(error instanceof Error&&'diagnostics' in error){const parsed=timelineDiagnosticsSchema.safeParse(error.diagnostics);if(parsed.success)this.#state.diagnostics=parsed.data}this.#state.failure={name:error instanceof Error?error.name:'unknown',code:error instanceof Error&&['invalid_timeline_evidence','invalid_timeline_selection','timeline_batches_failed','processing_consent_required'].includes(error.message)?error.message:error instanceof Error&&'classification' in error&&typeof error.classification==='string'?error.classification:'unavailable',...(error instanceof z.ZodError?{issues:error.issues.map(issue=>({code:issue.code,path:issue.path.map(part=>typeof part==='number'?part:String(part)),...('maximum' in issue&&typeof issue.maximum==='number'?{maximum:issue.maximum}:{})}))}:{})};await this.#save().catch(()=>undefined)}if(cancel.aborted){this.#status=this.#inputs.length?'queued':'idle';this.#error=null;this.#state.last_attempt=0;this.#lastCancelled=Date.now();this.#settle.stopped()}else{outcome='failed';this.#status='failed';this.#error=timeout.aborted?'timeline_generation_timeout':'timeline_generation_failed'}}finally{await end?.(outcome,modelCalls);this.#lastFinished=Date.now();if(!cancel.aborted){this.#settle.finished();this.#pendingAfter=[this.#pendingAfter[1],this.#state.diagnostics?.pending_batches]}this.#pinned=[];this.#run=undefined;this.changed();this.#schedule()}})()
  this.#run=work;await work
 }
 async dismiss(id:string){if(!this.snapshot().cards.some(card=>card.id===id))throw Error('stale_reference');this.#state.dismissed=[...new Set([...this.#state.dismissed,`${this.#access!.scope}:${id}`])];await this.#save();this.#loadFailed=false;this.changed()}
 /** Looks the card up directly: a full snapshot() would also format a date for every input, which is the slow part with thousands of messages. */
 discussion(id:string,version:string){const card=this.#visibleCards().find(card=>card.id===id&&card.version===version);if(!card||!this.#sourcesAvailable(card)||card.policy_revision!==1)throw Error('stale_reference');return {card:structuredClone({...card,sources_available:true,sources_checking:this.#checking(),historical:false}),evidence_refs:[...new Set(card.refs.flatMap(ref=>{const input=this.#inputs.find(input=>input.id===ref)!;return input.kind==='file'?[]:input.evidence_refs??[ref]}))],originals:card.refs.map(ref=>{const input=this.#inputs.find(input=>input.id===ref)!;return {text:input.text,observed_at:input.observed_at,relation:input.relation,author:input.author}})}}
 async close(){this.#opened=false;clearTimeout(this.#timer);this.#timer=undefined;this.#abort.abort();await this.#run;await this.#tail}
}
