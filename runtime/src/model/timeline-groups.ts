import {createHash} from 'node:crypto'
import {titleSimilarity} from '../personal-agent/timeline-cluster.js'

/**
 * Incremental grouping (07): groups found in earlier runs stay fixed; a run only places its new topics. Pure functions, mirrored
 * one for one by `clients/flutter/lib/context/timeline_groups.dart` and checked by both ends against
 * `tests/fixtures/timeline-profile/v2/incremental/vectors.json`.
 */
export const TIMELINE_GROUP_INDEX_VERSION=1
/** Writing packs at most this many groups into one batch. */
export const TIMELINE_GROUP_BATCH_MAX=4
export interface TimelineGroup {
 /** Earliest member's durable id and that member's date; never the title, so a renamed matter keeps its id. */
 readonly group_id:string
 readonly title:string
 /** Durable ids only. They are kept after leaving the window until every member has left. */
 readonly refs:readonly string[]
 readonly chats:readonly string[]
 readonly first_at:string
 readonly last_at:string
 /** Published cards written from this group. */
 readonly card_ids:readonly string[]
 /** Hash of `refs` when the group's cards were last published; null until then. */
 readonly published_refs_hash:string|null
 readonly last_written_at:string|null
 /** Consecutive writes of this source set (`failed_refs_hash`) that came back unusable; any other source set starts at zero. */
 readonly failures?:number
 readonly failed_refs_hash?:string
}
export interface TimelineGroupIndex {readonly schema_version:typeof TIMELINE_GROUP_INDEX_VERSION;readonly groups:readonly TimelineGroup[]}
/** What the grouping reads of one original: its time, its conversation and (for excerpts) its text. */
/** `author` (optional) is a stable request-independent label of who wrote it; it only ranks candidate groups (07 step 2). */
export interface TimelineGroupRecord {readonly at:string;readonly chat:string;readonly text:string;readonly author?:string}
export interface TimelineGroupTopic {readonly title:string;readonly refs:readonly string[]}
export interface TimelinePendingTopic {readonly topic:number;readonly overlaps:readonly string[]}
export interface TimelineReconcileReply {readonly attach:readonly {readonly topic:string;readonly to_group:string}[];readonly new_groups:readonly {readonly members:readonly string[]}[]}

const sha256=(text:string)=>createHash('sha256').update(text).digest('hex')
const sorted=(values:Iterable<string>)=>[...new Set(values)].sort((a,b)=>a<b?-1:a>b?1:0)
const byGroupId=(a:TimelineGroup,b:TimelineGroup)=>a.group_id<b.group_id?-1:a.group_id>b.group_id?1:0
/**
 * 07 step 2 (rolling grouping, one card per group, group size cap) is paused: on the 11-15 draft gold it cut recall. Off, a
 * cold start places every new topic in one grouping call as step 1 did, groups have no size cap, and composition may write
 * several cards per topic. Kept on both ends (clients/flutter/lib/context/timeline_groups.dart `timelineRollingReconcile`).
 */
export const TIMELINE_ROLLING_RECONCILE=false
/** With rolling grouping, a group that holds this many originals takes no more topics; a new topic starts its own group. */
export const TIMELINE_GROUP_CAP_REFS=40
/** The size cap in force: none while rolling grouping is off. */
export const TIMELINE_GROUP_MAX_REFS=TIMELINE_ROLLING_RECONCILE?TIMELINE_GROUP_CAP_REFS:Number.POSITIVE_INFINITY
const open=(group:TimelineGroup,maxRefs:number)=>group.refs.length<maxRefs
/** The groups a request describes, in group id order: the offered ones (or all) that still take topics. */
const offeredGroups=(groups:readonly TimelineGroup[],offered:readonly string[]|undefined,maxRefs:number)=>{const wanted=offered?new Set(offered):undefined;return [...groups].filter(group=>open(group,maxRefs)&&(!wanted||wanted.has(group.group_id))).sort(byGroupId)}
export const emptyTimelineGroupIndex=():TimelineGroupIndex=>({schema_version:TIMELINE_GROUP_INDEX_VERSION,groups:[]})
/** Identity of a source set: the sorted, distinct durable ids. */
export const timelineRefsHash=(refs:Iterable<string>):string=>sha256(JSON.stringify(sorted(refs)))

/** A group stays while any of its members is still in the window. */
export function pruneTimelineGroups(groups:readonly TimelineGroup[],present:(id:string)=>boolean):TimelineGroup[]{
 return groups.filter(group=>group.refs.some(present))
}

/**
 * A topic whose every original is already in one group joins it without a model call (and changes nothing). Any other topic
 * is new, including one that shares only some originals with a group: those shared originals are often background or a
 * forward, so the model decides, with every overlapping group named.
 */
export function assignTimelineTopics(groups:readonly TimelineGroup[],topics:readonly TimelineGroupTopic[]):{attached:{topic:number;group_id:string}[];pending:TimelinePendingTopic[]}{
 const ordered=[...groups].sort(byGroupId),members=ordered.map(group=>new Set(group.refs))
 const attached:{topic:number;group_id:string}[]=[],pending:TimelinePendingTopic[]=[]
 topics.forEach((topic,index)=>{
  const refs=[...new Set(topic.refs)]
  if(!refs.length)return
  const home=ordered.findIndex((_,i)=>refs.every(ref=>members[i]!.has(ref)))
  if(home>=0){attached.push({topic:index,group_id:ordered[home]!.group_id});return}
  pending.push({topic:index,overlaps:ordered.filter((_,i)=>refs.some(ref=>members[i]!.has(ref))).map(group=>group.group_id)})
 })
 return {attached,pending}
}

const span=(refs:readonly string[],records:(id:string)=>TimelineGroupRecord|undefined)=>{
 const rows=refs.flatMap(id=>{const record=records(id);return record?[{id,...record}]:[]}).sort((a,b)=>a.at<b.at?-1:a.at>b.at?1:a.id<b.id?-1:a.id>b.id?1:0)
 return rows
}
const EXCERPT_CHARS=80
const excerpt=(text:string)=>text.replace(/\s+/gu,' ').trim().slice(0,EXCERPT_CHARS)

/**
 * The incremental grouping request: existing groups as `g0..gM` (in group id order, summaries only) and the new topics as
 * `n0..nK` with their first and last short excerpts. Conversations are request-local labels.
 */
export function timelineReconcileRequest(groups:readonly TimelineGroup[],topics:readonly TimelineGroupTopic[],pending:readonly TimelinePendingTopic[],records:(id:string)=>TimelineGroupRecord|undefined,offered?:readonly string[],maxRefs:number=TIMELINE_GROUP_MAX_REFS){
 // Only the offered groups (candidate recall, 07 step 2) are described; all of them when none is named.
 const ordered=offeredGroups(groups,offered,maxRefs),gid=new Map(ordered.map((group,i)=>[group.group_id,'g'+i])),chats=new Map<string,string>()
 const chat=(name:string)=>{if(!chats.has(name))chats.set(name,'c'+chats.size);return chats.get(name)!}
 const groupRows=ordered.map((group,i)=>({id:'g'+i,title:group.title,chats:group.chats.map(chat),from:group.first_at,to:group.last_at}))
 const topicRows=pending.map((entry,i)=>{
  const topic=topics[entry.topic]!,rows=span(topic.refs,records)
  return {id:'n'+i,title:topic.title,chats:sorted(rows.map(row=>row.chat)).map(chat),from:rows[0]?.at??'',to:rows.at(-1)?.at??'',
   excerpts:rows.length>1?[excerpt(rows[0]!.text),excerpt(rows.at(-1)!.text)]:rows.map(row=>excerpt(row.text)),
   // Only overlaps with groups the request describes: a full or unoffered group is not a place this topic can go.
   ...(entry.overlaps.some(id=>gid.has(id))?{overlaps:entry.overlaps.flatMap(id=>gid.get(id)??[])}:{})}
 })
 return {groups:groupRows,topics:topicRows}
}

/** Checks a reply against the request it answers; null when it is usable, otherwise the reason. */
export function validateTimelineReconcile(reply:unknown,groupCount:number,topicCount:number):{ok:true;value:TimelineReconcileReply}|{ok:false;reason:string}{
 if(!reply||typeof reply!=='object'||Array.isArray(reply))return {ok:false,reason:'reply_schema'}
 // A missing collection is empty; a present one must be an array (null is no answer).
 const raw=reply as Record<string,unknown>,attach='attach' in raw?raw.attach:[],created='new_groups' in raw?raw.new_groups:[]
 // Strict, so a reply in another protocol's shape (`groups`) is not read as "no merges". The one exception is `type`:
 // models echo the JSON mode back as "type":"json_object", which carries nothing.
 const only=(value:object,keys:readonly string[])=>Object.keys(value).every(key=>keys.includes(key))
 if(!only(raw,['attach','new_groups','type'])||!Array.isArray(attach)||!Array.isArray(created))return {ok:false,reason:'reply_schema'}
 // Canonical ids only (no leading zeros), so `n0` and `n00` cannot name one topic twice.
 const seen=new Set<string>(),topic=(id:unknown)=>typeof id==='string'&&/^n(?:0|[1-9]\d{0,5})$/u.test(id)&&Number(id.slice(1))<topicCount
 const out:{attach:{topic:string;to_group:string}[];new_groups:{members:string[]}[]}={attach:[],new_groups:[]}
 for(const row of attach as unknown[]){
  if(!row||typeof row!=='object'||Array.isArray(row)||!only(row,['topic','to_group']))return {ok:false,reason:'row_schema'}
  const {topic:id,to_group:to}=row as Record<string,unknown>
  if(!topic(id))return {ok:false,reason:'unknown_topic'}
  if(typeof to!=='string'||!/^g(?:0|[1-9]\d{0,5})$/u.test(to)||Number(to.slice(1))>=groupCount)return {ok:false,reason:'unknown_group'}
  if(seen.has(id as string))return {ok:false,reason:'repeated_topic'}
  seen.add(id as string);out.attach.push({topic:id as string,to_group:to})
 }
 for(const row of created as unknown[]){
  const members=row&&typeof row==='object'&&!Array.isArray(row)&&only(row,['members'])?(row as Record<string,unknown>).members:undefined
  if(!Array.isArray(members))return {ok:false,reason:'row_schema'}
  if(!members.length)return {ok:false,reason:'empty_members'}
  for(const id of members){
   if(!topic(id))return {ok:false,reason:'unknown_topic'}
   if(seen.has(id as string))return {ok:false,reason:'repeated_topic'}
   seen.add(id as string)
  }
  out.new_groups.push({members:members as string[]})
 }
 return {ok:true,value:out}
}

function grown(group:TimelineGroup,refs:readonly string[],records:(id:string)=>TimelineGroupRecord|undefined):TimelineGroup{
 const all=sorted([...group.refs,...refs]),rows=span(refs,records)
 const first=rows[0]?.at,last=rows.at(-1)?.at
 return {...group,refs:all,chats:sorted([...group.chats,...rows.map(row=>row.chat)]),
  first_at:first&&(group.first_at===''||first<group.first_at)?first:group.first_at,last_at:last&&last>group.last_at?last:group.last_at}
}
function created(existing:Set<string>,title:string,refs:readonly string[],records:(id:string)=>TimelineGroupRecord|undefined):TimelineGroup{
 const rows=span(refs,records),earliest=rows[0]
 const base=earliest?`${earliest.id}@${earliest.at.slice(0,10)}`:`${sorted(refs)[0]}@`
 let id=base;for(let n=2;existing.has(id);n++)id=`${base}~${n}`
 existing.add(id)
 return {group_id:id,title:title.slice(0,160),refs:sorted(refs),chats:sorted(rows.map(row=>row.chat)),first_at:earliest?.at??'',last_at:rows.at(-1)?.at??'',card_ids:[],published_refs_hash:null,last_written_at:null}
}
/**
 * Applies a validated reply. Existing groups only grow (never merge or split); a topic the reply does not list becomes its own
 * group. Without a reply (none was needed, or it stayed invalid after one repair) every pending topic becomes its own group and
 * the existing groups are untouched.
 */
export function applyTimelineReconcile(groups:readonly TimelineGroup[],topics:readonly TimelineGroupTopic[],pending:readonly TimelinePendingTopic[],reply:TimelineReconcileReply|undefined,records:(id:string)=>TimelineGroupRecord|undefined,offered?:readonly string[],maxRefs:number=TIMELINE_GROUP_MAX_REFS):TimelineGroup[]{
 const ordered=[...groups].sort(byGroupId),ids=new Set(ordered.map(group=>group.group_id)),listed=new Set<number>()
 // `g` numbers index the offered groups, in the order the request described them.
 const shown=offeredGroups(groups,offered,maxRefs).map(group=>group.group_id)
 const topicOf=(id:string)=>pending[Number(id.slice(1))]!.topic
 // The size cap holds within one reply too: an attach lands only while its group is not yet full, and a new group takes
 // members, in order, only while it is not full. A topic turned away stands alone.
 for(const row of reply?.attach??[]){
  const at=ordered.findIndex(group=>group.group_id===shown[Number(row.to_group.slice(1))]),topic=topicOf(row.topic)
  if(!open(ordered[at]!,maxRefs))continue
  listed.add(topic)
  ordered[at]=grown(ordered[at]!,topics[topic]!.refs,records)
 }
 const added:TimelineGroup[]=[]
 for(const row of reply?.new_groups??[]){
  const members:number[]=[],refs=new Set<string>()
  for(const topic of row.members.map(topicOf)){if(members.length&&refs.size>=maxRefs)continue;members.push(topic);for(const ref of topics[topic]!.refs)refs.add(ref)}
  members.forEach(topic=>listed.add(topic))
  added.push(created(ids,members.map(topic=>topics[topic]!.title).filter(Boolean).join(' / '),members.flatMap(topic=>topics[topic]!.refs),records))
 }
 for(const entry of pending)if(!listed.has(entry.topic))added.push(created(ids,topics[entry.topic]!.title,topics[entry.topic]!.refs,records))
 return [...ordered,...added].sort(byGroupId)
}

/**
 * A group is written again only when its source set differs from the one its cards were published from, or one of its
 * originals changed content. A member that ages into history (or leaves the window) stays in `refs`, so that is no change.
 */
export function dirtyTimelineGroups(groups:readonly TimelineGroup[],changed:ReadonlySet<string>=new Set()):TimelineGroup[]{
 return [...groups].sort(byGroupId).filter(group=>group.published_refs_hash!==timelineRefsHash(group.refs)||group.refs.some(ref=>changed.has(ref)))
}
/** A batch boundary follows a group whose id hashes onto it, so a cut depends on that group alone. */
export const timelineGroupAnchor=(groupId:string):boolean=>Number.parseInt(sha256(groupId).slice(0,8),16)%3===0
/** Changed groups in group id order, cut after every anchor group and after at most four groups. */
export function timelineGroupBatches(groups:readonly TimelineGroup[]):string[][]{
 const batches:string[][]=[];let batch:string[]=[]
 for(const group of [...groups].sort(byGroupId)){
  batch.push(group.group_id)
  if(batch.length>=TIMELINE_GROUP_BATCH_MAX||timelineGroupAnchor(group.group_id)){batches.push(batch);batch=[]}
 }
 if(batch.length)batches.push(batch)
 return batches
}
/**
 * After one batch was published: its groups take the published source set, and each card goes to the batch group it shares
 * the most originals with (first by id on a tie). A card the review took back leaves `card_ids`.
 */
export function recordTimelineBatch(groups:readonly TimelineGroup[],batch:readonly string[],cards:readonly {id:string;refs:readonly string[]}[],retracted:readonly string[],now:string,among:readonly string[]=batch):TimelineGroup[]{
 // Cards compete for an owner among every group written alongside them (`among`); only those won by a group of `batch` are
 // recorded now, so a card of another group in the same writing request is neither taken nor removed from its group.
 const rivals=[...groups].filter(group=>among.includes(group.group_id)||batch.includes(group.group_id)).sort(byGroupId),gone=new Set(retracted),owner=new Map<string,string[]>()
 for(const card of cards){
  let best:TimelineGroup|undefined,score=0
  for(const group of rivals){const shared=card.refs.filter(ref=>group.refs.includes(ref)).length;if(shared>score){best=group;score=shared}}
  if(best&&batch.includes(best.group_id))owner.set(best.group_id,[...(owner.get(best.group_id)??[]),card.id])
 }
 const moved=new Set([...owner.values()].flat())
 return groups.map(group=>{
  const kept=group.card_ids.filter(id=>!gone.has(id)&&(!moved.has(id)||owner.get(group.group_id)?.includes(id)))
  if(!batch.includes(group.group_id))return kept.length===group.card_ids.length?group:{...group,card_ids:kept}
  const {failures:_failures,failed_refs_hash:_failed,...written}=group
  return {...written,card_ids:sorted([...kept,...owner.get(group.group_id)??[]]),published_refs_hash:timelineRefsHash(group.refs),last_written_at:now}
 })
}
/** A writing failure caused by the reply itself (format or evidence), never by the provider or the network. */
export const TIMELINE_CONTENT_FAILURES:ReadonlySet<string>=new Set(['invalid_format','invalid_json','invalid_evidence'])
/** How many unusable replies in a row set a group aside. */
export const TIMELINE_GROUP_FAILURE_LIMIT=2
/** Consecutive unusable writes of the group's current source set. */
export const timelineGroupFailures=(group:TimelineGroup):number=>typeof group.failures==='number'&&group.failed_refs_hash===timelineRefsHash(group.refs)?group.failures:0
/**
 * Records an unusable reply for each group of a failed writing part. A group that failed before is written alone next time, so a
 * neighbour's bad reply never sets it aside; at the limit it is set aside: marked written (no new card, its published cards
 * stand) until its source set changes or a manual refresh retries it.
 */
export function failTimelineGroups(groups:readonly TimelineGroup[],failed:readonly string[]):{groups:TimelineGroup[];set_aside:number}{
 let setAside=0
 const next=groups.map(group=>{
  if(!failed.includes(group.group_id))return group
  const hash=timelineRefsHash(group.refs),failures=timelineGroupFailures(group)+1
  if(failures<TIMELINE_GROUP_FAILURE_LIMIT)return {...group,failures,failed_refs_hash:hash}
  setAside++
  return {...group,failures,failed_refs_hash:hash,published_refs_hash:hash}
 })
 return {groups:next,set_aside:setAside}
}
/**
 * A rebuild (nothing published yet) regroups from scratch, but the failure record of a source set must survive it: otherwise a
 * first synthesis whose every part fails would regroup and retry the same unusable writes on every run without end.
 */
export function carryTimelineGroupFailures(previous:readonly TimelineGroup[],groups:readonly TimelineGroup[]):TimelineGroup[]{
 const failures=new Map(previous.flatMap(group=>{const count=timelineGroupFailures(group);return count?[[group.failed_refs_hash!,count] as const]:[]}))
 if(!failures.size)return [...groups]
 return groups.map(group=>{
  const hash=timelineRefsHash(group.refs),count=failures.get(hash)
  if(!count||timelineGroupFailures(group))return group
  return {...group,failures:count,failed_refs_hash:hash,...(count>=TIMELINE_GROUP_FAILURE_LIMIT?{published_refs_hash:hash}:{})}
 })
}
/** A manual refresh retries every group set aside. */
export function retryTimelineGroupsSetAside(groups:readonly TimelineGroup[]):TimelineGroup[]{
 return groups.map(group=>{
  if(timelineGroupFailures(group)<TIMELINE_GROUP_FAILURE_LIMIT)return group
  const {failures:_failures,failed_refs_hash:_failed,...rest}=group
  return {...rest,published_refs_hash:null}
 })
}
/** Parses a stored index; anything unreadable or of another schema version is an empty index (a full regroup). */
export function readTimelineGroupIndex(value:unknown):TimelineGroupIndex{
 if(!value||typeof value!=='object')return emptyTimelineGroupIndex()
 const raw=value as {schema_version?:unknown;groups?:unknown}
 if(raw.schema_version!==TIMELINE_GROUP_INDEX_VERSION||!Array.isArray(raw.groups))return emptyTimelineGroupIndex()
 const text=(v:unknown)=>typeof v==='string',list=(v:unknown)=>Array.isArray(v)&&v.every(text)
 const ok=raw.groups.every(group=>{const g=group as Record<string,unknown>|null;return !!g&&text(g.group_id)&&text(g.title)&&list(g.refs)&&list(g.chats)&&text(g.first_at)&&text(g.last_at)&&list(g.card_ids)&&(g.published_refs_hash===null||text(g.published_refs_hash))&&(g.last_written_at===null||text(g.last_written_at))})
 return ok?{schema_version:TIMELINE_GROUP_INDEX_VERSION,groups:structuredClone(raw.groups as TimelineGroup[])}:emptyTimelineGroupIndex()
}
/**
 * Which group may revise each published card: one group per card. A card in a group's `card_ids` belongs to it. A card no group
 * recorded (the first run on an index) goes to the not yet published group holding most of its originals, counting only originals
 * no other group shares (shared ones are background or a forward); first by group id on a tie, none without any.
 */
export function assignTimelinePriorOwners(groups:readonly TimelineGroup[],cards:readonly {id:string;evidence_ids:readonly string[]}[]):Map<string,string>{
 const ordered=[...groups].sort(byGroupId),owner=new Map<string,string>(),known=new Set(cards.map(card=>card.id))
 for(const group of ordered)for(const id of group.card_ids)if(known.has(id)&&!owner.has(id))owner.set(id,group.group_id)
 const holders=new Map<string,number>()
 for(const group of ordered)for(const ref of new Set(group.refs))holders.set(ref,(holders.get(ref)??0)+1)
 for(const card of cards){
  if(owner.has(card.id))continue
  let best:string|undefined,score=0
  for(const group of ordered){
   if(group.published_refs_hash!==null)continue
   const refs=new Set(group.refs),shared=new Set(card.evidence_ids.filter(ref=>refs.has(ref)&&holders.get(ref)===1)).size
   if(shared>score){best=group.group_id;score=shared}
  }
  if(best)owner.set(card.id,best)
 }
 return owner
}
/**
 * A topic the reply lists more than once keeps its first place (attach before new_groups, in order); later mentions are
 * dropped, and a new group left empty goes with them. Grouping only arranges membership, so this costs at most one topic's
 * placement, where rejecting the reply would scatter every new topic. Anything else malformed is left for the validator.
 */
export function dedupeTimelineReconcile(reply:unknown):{reply:unknown;dropped:number}{
 if(!reply||typeof reply!=='object'||Array.isArray(reply))return {reply,dropped:0}
 const raw=reply as Record<string,unknown>
 if(('attach' in raw&&!Array.isArray(raw.attach))||('new_groups' in raw&&!Array.isArray(raw.new_groups)))return {reply,dropped:0}
 const seen=new Set<unknown>();let dropped=0
 const attach=(raw.attach as unknown[]|undefined)?.filter(row=>{
  if(!row||typeof row!=='object'||Array.isArray(row))return true
  const id=(row as Record<string,unknown>).topic
  if(typeof id!=='string')return true
  if(seen.has(id)){dropped++;return false}
  seen.add(id);return true
 })
 const groups=(raw.new_groups as unknown[]|undefined)?.flatMap(row=>{
  if(!row||typeof row!=='object'||Array.isArray(row))return [row]
  const members=(row as Record<string,unknown>).members
  if(!Array.isArray(members))return [row]
  const kept=members.filter(id=>{if(typeof id!=='string')return true;if(seen.has(id)){dropped++;return false}seen.add(id);return true})
  return kept.length||!members.length?[{...row,members:kept}]:[]
 })
 if(!dropped)return {reply,dropped:0}
 return {reply:{...raw,...(attach?{attach}:{}),...(groups?{new_groups:groups}:{})},dropped}
}

/** A rolling grouping chunk spans at most this many days from its first topic, and holds at most this many topics (07 step 2). */
export const TIMELINE_CHUNK_DAYS=4
export const TIMELINE_CHUNK_TOPICS=25
const DAY=86400000
/** When a topic starts: its earliest member's time; a topic with no known member sorts first. */
/** When a topic starts, in milliseconds (its earliest member by instant, not by how the time is written); NaN when unknown. */
const topicStart=(topic:TimelineGroupTopic,records:(id:string)=>TimelineGroupRecord|undefined)=>{const times=topic.refs.flatMap(id=>{const at=records(id)?.at;const ms=at===undefined?NaN:Date.parse(at);return Number.isFinite(ms)?[ms]:[]});return times.length?Math.min(...times):NaN}
/**
 * Splits the topics to place into chunks in time order (by first member, then topic index). A chunk closes before a topic that
 * starts more than four days after the chunk's first topic, or once it holds 25 topics. Each chunk is placed by one grouping call
 * that sees the groups the earlier chunks made, so a cold start or a rebuild rolls forward through the window.
 */
export function timelineTopicChunks(topics:readonly TimelineGroupTopic[],pending:readonly TimelinePendingTopic[],records:(id:string)=>TimelineGroupRecord|undefined):TimelinePendingTopic[][]{
 // Unknown starts sort first; then by instant, then by topic index.
 const key=(ms:number)=>Number.isFinite(ms)?ms:-Infinity
 const ordered=[...pending].map(entry=>({entry,at:topicStart(topics[entry.topic]!,records)})).sort((a,b)=>key(a.at)-key(b.at)||a.entry.topic-b.entry.topic)
 const chunks:TimelinePendingTopic[][]=[];let chunk:TimelinePendingTopic[]=[],first=NaN
 for(const {entry,at} of ordered){
  const far=chunk.length>0&&Number.isFinite(first)&&Number.isFinite(at)&&at-first>TIMELINE_CHUNK_DAYS*DAY
  if(chunk.length&&(chunk.length>=TIMELINE_CHUNK_TOPICS||far)){chunks.push(chunk);chunk=[]}
  if(!chunk.length)first=at
  chunk.push(entry)
 }
 if(chunk.length)chunks.push(chunk)
 return chunks
}
/** Above this size the existing-group summaries are not all sent: a chunk gets its candidate groups instead. */
export const TIMELINE_CANDIDATE_BUDGET_CHARS=30000
export const TIMELINE_CANDIDATE_MAX=60
/**
 * The groups a chunk's grouping call describes. All of them while their summaries fit in about 30 KB; beyond that, every group a
 * chunk topic partly overlaps, then the best of the rest up to 60, ranked by: a shared conversation (1), time closeness
 * (1/(1+gap in days)), title similarity to a chunk topic (x2), a shared author (1); ties by group id. Returned in group id order.
 */
export function timelineCandidateGroups(groups:readonly TimelineGroup[],topics:readonly TimelineGroupTopic[],chunk:readonly TimelinePendingTopic[],records:(id:string)=>TimelineGroupRecord|undefined,maxRefs:number=TIMELINE_GROUP_MAX_REFS):string[]{
 const ordered=[...groups].filter(group=>open(group,maxRefs)).sort(byGroupId)
 // Measured as sent: the request's own summaries, with request-local conversation labels (UTF-16 length).
 if(JSON.stringify(timelineReconcileRequest(ordered,topics,chunk,records,undefined,maxRefs).groups).length<=TIMELINE_CANDIDATE_BUDGET_CHARS)return ordered.map(group=>group.group_id)
 const rows=chunk.flatMap(entry=>span(topics[entry.topic]!.refs,records))
 const chats=new Set(rows.map(row=>row.chat)),authors=new Set(rows.flatMap(row=>row.author?[row.author]:[]))
 const from=rows.length?Math.min(...rows.map(row=>Date.parse(row.at))):NaN,to=rows.length?Math.max(...rows.map(row=>Date.parse(row.at))):NaN
 const titles=chunk.map(entry=>topics[entry.topic]!.title).filter(Boolean)
 const forced=new Set(chunk.flatMap(entry=>entry.overlaps))
 const score=(group:TimelineGroup):number=>{
  const sameChat=group.chats.some(name=>chats.has(name))?1:0
  const start=Date.parse(group.first_at),end=Date.parse(group.last_at)
  const gap=Number.isFinite(from)&&Number.isFinite(start)&&Number.isFinite(end)?Math.max(0,start-to,from-end)/DAY:Infinity
  const time=Number.isFinite(gap)?1/(1+gap):0
  const title=titles.reduce((best,text)=>Math.max(best,titleSimilarity(group.title,text)),0)
  const people=authors.size&&group.refs.some(id=>{const author=records(id)?.author;return author!==undefined&&authors.has(author)})?1:0
  return sameChat+time+2*title+people
 }
 const ranked=ordered.filter(group=>!forced.has(group.group_id)).map(group=>({id:group.group_id,score:score(group)})).sort((a,b)=>b.score-a.score||(a.id<b.id?-1:a.id>b.id?1:0))
 const chosen=new Set([...ordered.filter(group=>forced.has(group.group_id)).map(group=>group.group_id),...ranked.slice(0,Math.max(0,TIMELINE_CANDIDATE_MAX-forced.size)).map(row=>row.id)])
 return ordered.filter(group=>chosen.has(group.group_id)).map(group=>group.group_id)
}
