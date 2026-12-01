import {effectiveTimelineAnchor,resolvedTimeSchema} from '../personal-agent/timeline-time.js'
import type {PersonalAgentHost} from '../personal-agent/host.js';
import type {MemoryEntry} from '../memory/entry.js';
import {SCHEDULE_SNAPSHOT_ITEMS,SCHEDULE_SNAPSHOT_RUNS,type DisplayApproval,type DisplayCard,type DisplaySchedules,type DisplaySnapshot} from './contracts.js';
import {scheduleRunView} from '../personal-agent/schedule-api.js';
import {schedulePresets} from '../personal-agent/schedule-presets.js';
import {calendarDate,interestDisplayText,legacyInterestParts,PROFILE_INTEREST_DETAIL_MAX,PROFILE_INTEREST_LABEL_MAX,profileAddedAt,profileEntryIds,TIMELINE_CARD_KINDS,timelineClosingSchema,timelineOpeningSchema,timelineQuestionSchema,type TimelineCardContract} from '../personal-agent/display-contract.js';
export function displayText(value:unknown,fallback=''):string{return typeof value==='string'?value:typeof value==='number'||typeof value==='boolean'?String(value):fallback}
const fields=['id','kind','title','note','status','importance','version','created_at','updated_at','due','goal_id','idea_id','success_criteria','progress'];
const pick=(row:Record<string,unknown>,keys:string[])=>Object.fromEntries(keys.filter(key=>row[key]!==undefined).map(key=>[key,row[key]]));
function timelineTime(value:unknown):Record<string,unknown>{
 const raw=value&&typeof value==='object'?value as Record<string,unknown>:{},parsed=resolvedTimeSchema.safeParse(value)
 return {...pick(raw,['kind','anchor_date','anchor_basis','occurred_on','started_on','due_on','scheduled_on','last_reported_on','evidence_from','evidence_to','as_of']),...(parsed.success?effectiveTimelineAnchor(parsed.data):{})}
}
const offsetTime=(value:unknown):string|undefined=>typeof value==='string'&&profileAddedAt.safeParse(value).success?value:undefined
/** The newest valid source time of one card; cards no longer share the brief's update time. */
function latestSourceObservedAt(sources:unknown):string|undefined{
 const times=(Array.isArray(sources)?sources:[]).flatMap(source=>{const at=offsetTime(source&&typeof source==='object'?(source as Record<string,unknown>).observed_at:undefined);return at?[{at,ms:Date.parse(at)}]:[]})
 return times.sort((a,b)=>b.ms-a.ms)[0]?.at
}
/**
 * A card's observed_at: the time stored at generation from all its verified references, then its newest source, then the brief's
 * update or checkpoint time, then a date-only anchor as midnight UTC. Each candidate is validated on its own, so one malformed
 * value never hides a valid later fallback.
 */
function cardObservedAt(row:Record<string,unknown>,time:Record<string,unknown>,brief:{updated_at?:unknown;checkpoint?:{last_success_at?:unknown}}):string|undefined{
 const dateOnly=(value:unknown)=>typeof value==='string'&&calendarDate.safeParse(value).success?value+'T00:00:00Z':undefined
 return offsetTime(row.observed_at)??latestSourceObservedAt(row.sources)??offsetTime(brief.updated_at)??offsetTime(brief.checkpoint?.last_success_at)??dateOnly(time.as_of)??dateOnly(time.anchor_date)
}
/** A stored id as the display contract accepts it: trimmed, never blank, at most 128 characters. */
const storedId=(item:unknown)=>{const raw=item&&typeof item==='object'?(item as Record<string,unknown>).id:undefined,id=typeof raw==='string'?raw.trim():'';return id&&id.length<=128?id:undefined}
/** Optional companion fields pass through only when they already satisfy the display contract. */
function companion(row:Record<string,unknown>):{question?:TimelineCardContract['question'];closing?:string}{
 const question=timelineQuestionSchema.safeParse(row.question),closing=timelineClosingSchema.safeParse(row.closing)
 return {...(question.success?{question:question.data}:{}),...(closing.success?{closing:closing.data}:{})}
}
/** Per-card state, so a shared client knows an archived card or one whose sources were withdrawn without reading sources itself. */
function cardState(row:Record<string,unknown>):{historical?:boolean;sources_available?:boolean}{
 return {...(typeof row.historical==='boolean'?{historical:row.historical}:{}),...(typeof row.sources_available==='boolean'?{sources_available:row.sources_available}:{})}
}
const addedAt=(item:unknown)=>{const at=item&&typeof item==='object'?(item as Record<string,unknown>).added_at:undefined;return typeof at==='string'&&profileAddedAt.safeParse(at).success?{added_at:at}:{}}
function card(row:Record<string,unknown>):DisplayCard{const time=timelineTime(row.time);return {id:displayText(row.id),kind:displayText(row.kind,'text'),title:displayText(row.title),body:displayText(row.body??row.why_now).slice(0,6000),version:typeof row.version==='number'||typeof row.version==='string'?row.version:displayText(row.updated_at),...(typeof row.created_at==='string'?{created_at:row.created_at}:{}),...(typeof time.anchor_date==='string'?{date:time.anchor_date}:{}),dismissed:row.user_state==='dismissed'}}
/** Only the spoken script and its length travel to Space clients; audio never does. */
function chatVoice(row:{voice?:{script:string;duration_ms:number}|undefined}):{voice?:{script:string;duration_ms:number}}{return row.voice?{voice:{script:row.voice.script.slice(0,400),duration_ms:row.voice.duration_ms}}:{}}
/** The chat rows a snapshot shows, each with the request id of the user turn it belongs to. */
function chatWindow(host:PersonalAgentHost){const rows=host.spaceChatMessages();return rows.slice(-128).map(row=>({row,request:(row.request_id?row:rows.find(user=>user.id===row.reply_to))?.request_id}))}
/** Request ids whose turn ids the snapshot chat window can still show; the Space journal keeps their chat receipts. */
export function visibleChatRequests(host:PersonalAgentHost):Set<string>{return new Set(chatWindow(host).flatMap(({request})=>request?[request]:[]))}
/** The executor approvals a Space client can resolve: owned by a conversation, not yet past their wall-clock deadline. */
export function pendingApprovals(host:PersonalAgentHost,deadline:(id:string,raw:number|null)=>number|null,now:number):DisplayApproval[]{
 const rows=(host.snapshot().pending_approvals??[]) as {approval_id:string;conversation_id:string|null;summary:string;kind?:string|null;allowed_decisions?:readonly string[];expires_at?:number|null}[];
 return rows.flatMap(row=>{if(!row.conversation_id)return [];const expires=deadline(row.approval_id,typeof row.expires_at==='number'&&Number.isFinite(row.expires_at)?row.expires_at:null);if(expires!==null&&expires<=now)return [];return [{id:row.approval_id,conversation_id:row.conversation_id,summary:displayText(row.summary).slice(0,500),kind:row.kind??null,allowed_decisions:[...(row.allowed_decisions??['accept','decline'])],expires_at:expires}]}).slice(0,32);
}
const DIARY_LIMIT=14,DIARY_TEXT_MAX=4000
/** Private prose: the service adds it to the owner's own devices only. */
export function displayDiaries(host:PersonalAgentHost):NonNullable<DisplaySnapshot['diaries']>{return host.diaries().slice(0,DIARY_LIMIT).map(({id,version,day,text})=>({id,version,day,text:text.slice(0,DIARY_TEXT_MAX)}))}
const jsonBytes=(value:unknown)=>Buffer.byteLength(JSON.stringify(value));
/** A rule larger than this is carried as a `partial` excerpt; ordinary rules (the presets are about 2 KiB) fit whole. */
const SCHEDULE_ITEM_BYTES=6*1024;
/** A run summary keeps what "save as an item" can use (its note holds 4,000 characters). */
const SCHEDULE_RUN_TEXT=4000;
/** Bytes of summary text across all projected runs, newest first; past it a run keeps a short excerpt. */
const SCHEDULE_RUN_TEXT_BUDGET=128*1024,SCHEDULE_RUN_EXCERPT=280;
/**
 * The owner's scheduled tasks for a snapshot: an explicit allowlist of rule fields (never `authority` or `cursor`), never the
 * built-in processing rule, and bounded in size so no stored rule or report can push the snapshot past its capacity.
 */
export function scheduleProjection(host:PersonalAgentHost,timezone=host.snapshot().settings.timezone??'UTC'):DisplaySchedules{
 const all=host.schedules.list(),kept=all.slice(-SCHEDULE_SNAPSHOT_ITEMS);
 const items=kept.map(item=>{
  const full={id:item.id,title:item.title,goal:item.goal,acceptance:item.acceptance,rule:item.rule,context:item.context,revision:item.revision,enabled:item.enabled,next_slot:item.next_slot,...(item.spent?{spent:true as const}:{}),missed_count:item.missed_count,dst_gap_count:item.dst_gap_count};
  return jsonBytes(full)<=SCHEDULE_ITEM_BYTES?full:{...full,goal:item.goal.slice(0,300),acceptance:item.acceptance.slice(0,3).map(text=>text.slice(0,120)),partial:true as const};
 });
 const runs=Object.fromEntries(kept.map(item=>[item.id,host.schedules.history(item.id,null,SCHEDULE_SNAPSHOT_RUNS).items.map(scheduleRunView)]));
 let budget=SCHEDULE_RUN_TEXT_BUDGET;
 for(const run of Object.values(runs).flat().sort((a,b)=>b.claimed_at.localeCompare(a.claimed_at))){
  const summary:{outcome:string;text:string;published:boolean;truncated?:true}|null=run.summary;if(!summary)continue;
  // A completed report is stored before the Host re-checks its sources and may still be withheld: it leaves the Host only once published.
  if(summary.outcome==='completed'&&!summary.published){summary.text='';continue}
  const whole=summary.text,capped=whole.slice(0,SCHEDULE_RUN_TEXT),text=Buffer.byteLength(capped)<=budget?capped:whole.slice(0,SCHEDULE_RUN_EXCERPT);
  budget-=Buffer.byteLength(text);summary.text=text;if(text.length<whole.length)summary.truncated=true;
 }
 return {timezone,items,...(all.length>kept.length?{truncated:true as const}:{}),presets:schedulePresets(timezone),runs};
}
const PROFILE_MEMORY_LIMIT=200,PROFILE_MEMORY_TEXT=280
export const PROFILE_PRIVATE_BYTES=256*1024
/** Every active memory, newest first, for the profile's "Nova 记得的事". */
function profileMemory(entries:readonly MemoryEntry[]):NonNullable<DisplaySnapshot['profile_memory']>{
 return entries.filter(entry=>entry.status==='active'&&entry.version!==null&&entry.content.trim()).sort((a,b)=>b.observed_at.localeCompare(a.observed_at)).slice(0,PROFILE_MEMORY_LIMIT).map(entry=>({id:entry.id,version:entry.version!,kind:entry.kind,text:entry.content.trim().slice(0,PROFILE_MEMORY_TEXT),created_at:entry.observed_at,editable:entry.editable!==false}))
}
/** Memory and the owner's sources stay within 256 KiB together: sources are cut first (last entries first), then the oldest memories. */
function profileExtras(memory:NonNullable<DisplaySnapshot['profile_memory']>,sources:DisplaySnapshot['profile_sources']):Pick<DisplaySnapshot,'profile_memory'|'profile_sources'|'profile_truncated'>{
 let total=jsonBytes(memory)+(sources?jsonBytes(sources):0);if(total<=PROFILE_PRIVATE_BYTES)return {profile_memory:memory,...(sources?{profile_sources:sources}:{})}
 const kept=Object.entries(sources??{}),rows=[...memory]
 while(total>PROFILE_PRIVATE_BYTES&&kept.length){const [id,cut]=kept.pop()!;total-=jsonBytes(id)+jsonBytes(cut)+2}
 while(total>PROFILE_PRIVATE_BYTES&&rows.length)total-=jsonBytes(rows.pop())+1
 return {profile_memory:rows,...(sources?{profile_sources:Object.fromEntries(kept)}:{}),profile_truncated:true}
}
/** `schedules` (rules, their goals and run history) is set only for the Space owner. A published result still reaches every paired device through the shared feed and main chat, as before. */
export function displaySnapshot(host:PersonalAgentHost,turns=new Map<string,string>(),approvals?:DisplayApproval[],schedules=false):DisplaySnapshot {
 const llm=host.options.memory()?.sourceProcessingLlm?.();const state=host.snapshot(),life=host.life.snapshot(),timeline=state.timeline as unknown as {cards?:Record<string,unknown>[];updated_at?:string|null;opening?:unknown;checkpoint?:{last_success_at?:string|null}};
 const preparation=state.profile_preparation,rawStatus:string=preparation.status,status:DisplaySnapshot['source_processing']['status']=rawStatus==='working'||rawStatus==='ready'||rawStatus==='failed'?rawStatus:'idle';
 const saved='last_success' in preparation?preparation.last_success:undefined,draft=preparation.draft??saved?.draft;
 const items=(value:unknown):Record<string,unknown>[]=>Array.isArray(value)?value.filter((item):item is Record<string,unknown>=>!!item&&typeof item==='object'):[]
 const work=items(draft?.work).flatMap(item=>{const title=displayText(item.title).trim().slice(0,80),text=displayText(item.text).trim().slice(0,500);return title&&text?[{title,text,...addedAt(item),stored:storedId(item)}]:[]}).slice(0,6)
 // Legacy `{text}` interests that bypassed profileDraftSchema are split the same way the schema does.
 const interests=items(draft?.interests).flatMap(item=>{const label=displayText(item.label).trim(),text=displayText(item.text).trim();if(!label&&!text)return [];const parts=label?{label,detail:displayText(item.detail).trim()}:legacyInterestParts(text);return [{label:parts.label.slice(0,PROFILE_INTEREST_LABEL_MAX).trim(),detail:parts.detail.slice(0,PROFILE_INTEREST_DETAIL_MAX).trim(),line:(text||interestDisplayText(parts)).replace(/\s+/gu,' ').slice(0,100).trim(),...addedAt(item),stored:storedId(item)}]}).slice(0,8)
 const keywords=items(draft?.keywords).flatMap(item=>{const text=displayText(item.text).trim().slice(0,24);return [...text].length>=2?[{text,...addedAt(item),stored:storedId(item)}]:[]}).slice(0,6)
 const withIds=<T extends {stored:string|undefined}>(prefix:string,rows:T[],key:(row:T)=>string):({id:string}&Omit<T,'stored'>)[]=>{const ids=profileEntryIds(prefix,rows.map(key));return rows.map(({stored,...row},index)=>({id:stored??ids[index]!,...row}))}
 // `interests` stays one line per interest (<=100 chars) for clients that read strings; `interest_items` carries the structure.
 // A hand-written self-introduction is no longer a profile source; it only shows while no generated profile exists yet.
 const interestItems=withIds('i',interests,row=>row.label)
 // The user's own introduction (written on any device) shows in place of Nova's while it is not empty.
 const written='written_about' in preparation?preparation.written_about:undefined,writtenText=displayText(written?.text).trim(),generatedAbout=displayText(draft?(draft.about?.text??''):life.profile.about)
 const aboutAuthor=writtenText?'you' as const:draft?.about?'nova' as const:!draft&&life.profile.about?'you' as const:undefined
 const profilePresentation:NonNullable<DisplaySnapshot['profile_presentation']>={...(aboutAuthor?{about_author:aboutAuthor}:{}),...(written!==undefined?{about_version:written?.version??0}:{}),about:(writtenText||generatedAbout).slice(0,5000),work:withIds('w',work,row=>row.title),interests:interestItems.map(row=>row.line),interest_items:interestItems.map(({line:_,...row})=>row),keywords:withIds('k',keywords,row=>row.text),source:preparation.draft?'current':saved?.draft?'last_success':'empty'};
 // host.snapshot().timeline.cards already excludes dismissed cards (TimelineBrief keeps that state, not the card).
 const timelineEntries=(timeline.cards??[]).flatMap(row=>{
  const time=timelineTime(row.time),observedAt=cardObservedAt(row,time,timeline);
  if(!observedAt)return [];
  const facts=Array.isArray(row.facts)?row.facts:[],steps=Array.isArray(row.next_steps)?row.next_steps:[];
  const kind=TIMELINE_CARD_KINDS.includes(row.kind as typeof TIMELINE_CARD_KINDS[number])?row.kind as typeof TIMELINE_CARD_KINDS[number]:'insight';
  const seen=new Set<string>(),people=(Array.isArray(row.people)?row.people:[]).flatMap(person=>{const name=displayText((person as Record<string,unknown>|null)?.name).trim().slice(0,60);if(!name||seen.has(name))return [];seen.add(name);return [{name}]}).slice(0,8);
  return [{key:displayText(row.id),kind:'timeline',text:displayText(row.title),observed_at:observedAt,time,evidence_ids:[],brief:{kind,title:displayText(row.title),category:displayText(row.category),status_label:displayText(row.status_label),facts:facts.slice(0,3).map(fact=>pick(fact as Record<string,unknown>,['label','tone','text'])),why_now:displayText(row.why_now),next_steps:steps.slice(0,3).map(step=>pick(step as Record<string,unknown>,['title','detail'])),people,actions:(Array.isArray(row.actions)?row.actions:[]).slice(0,2).flatMap(action=>{const a=action as Record<string,unknown>;return (a.kind==='discuss'||a.kind==='draft')&&displayText(a.label)?[{label:displayText(a.label).slice(0,40),kind:a.kind}]:[]}),uncertainty:displayText(row.uncertainty),...companion(row),...cardState(row)}}];
 });
 const conversations=(state.conversations?.items??[]).slice(-128).map(row=>({...pick(row,['id','kind','title','created_at','updated_at','generation_status','mode']),preview:displayText(row.last_message),...(row.build?{build_status:row.build.status}:{})}));
 const opening=timelineOpeningSchema.safeParse(timeline.opening);
 return {schema_version:1,capabilities:{schedules:schedules&&state.capabilities.schedules===true},...(schedules?{schedules:scheduleProjection(host,state.settings.timezone??'UTC')}:{}),...(opening.success?{timeline_opening:opening.data}:{}),pending_approvals:approvals??pendingApprovals(host,()=>null,Date.now()),timeline_entries:timelineEntries,timeline_available_evidence_ids:[],conversations,processing_provider:llm?{id:llm.baseUrl+'|'+llm.model,label:llm.model}:null,source_processing:{status,needs_update:'needs_update' in preparation&&preparation.needs_update===true},revision:state.revision,goals:life.goals.map(row=>pick(row,fields)),todos:life.todos.map(row=>pick(row,fields)),ideas:life.ideas.map(row=>pick(row,fields)),profile:life.profile,profile_presentation:profilePresentation,...profileExtras(profileMemory(state.memory?.entries??[]),schedules&&'item_sources' in preparation&&preparation.item_sources?preparation.item_sources:undefined),...(typeof state.profile_remark==='string'?{profile_remark:displayText(state.profile_remark).slice(0,200)}:{}),timeline:(timeline.cards??[]).map(card),feed:state.feed.slice(-200).map(row=>card({...row,body:row.prepared?.text??row.why_now})),notifications:host.notifications.display().map(card),chat:chatWindow(host).map(({row,request})=>{const turn=request?turns.get(request):undefined;return {...pick(row,['id','conversation_id','role','text','created_at','turn_id','status','failure_reason']),...chatVoice(row),...(turn?{turn_id:turn,...(row.role==='user'?{id:'user_'+turn}:{})}:{})}})};
}
