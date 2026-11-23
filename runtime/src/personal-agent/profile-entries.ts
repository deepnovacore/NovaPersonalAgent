import {createHash} from 'node:crypto'
import {profileAddedAt} from './display-contract.js'

/**
 * The profile is append-only between compactions. Every work item, interest and keyword is an entry with a persistent `id`
 * (assigned once, when it is first stored, never recomputed) and `added_at` (when it first appeared, from its own source times).
 * Appending never rewrites an existing entry; a periodic compaction merges duplicates, retires stale entries and converges to
 * the display caps. Between compactions the visible profile is the newest `PROFILE_LIMITS` entries of each kind.
 */
export const PROFILE_LIMITS={work:6,interests:8,keywords:6} as const
/** Any kind beyond twice its cap asks for a compaction. */
export const PROFILE_COMPACT_FACTOR=2
/** Appends stop at four times the cap; candidates beyond it wait for the next compaction. */
export const PROFILE_STORE_FACTOR=4
export const PROFILE_ENTRY_REFS=24
export type ProfileKind=keyof typeof PROFILE_LIMITS
const PREFIX:Record<ProfileKind,string>={work:'w',interests:'i',keywords:'k'}

interface EntryMeta {id?:string|undefined;added_at?:string|undefined}
interface Ref {entry_id:string;version:unknown}
type Work=EntryMeta&{title:string;text:string;refs:Ref[]}
type Interest=EntryMeta&{label:string;detail:string;text:string;refs:Ref[]}
type Keyword=EntryMeta&{text:string;refs:Ref[]}
export interface ProfileEntries {work:Work[];interests:Interest[];keywords?:Keyword[]|undefined}

/** Case, width, whitespace and punctuation do not make a different entry. */
export const normalizedEntryText=(text:string)=>text.normalize('NFKC').toLowerCase().replace(/[\s\p{P}\p{S}]+/gu,'')
/** The naming field of an entry: a work title, an interest label, a keyword. */
export function profileEntryName(kind:ProfileKind,entry:{title?:string;label?:string;text?:string}):string{
 return kind==='work'?entry.title??'':kind==='interests'?entry.label??entry.text??'':entry.text??''
}
/** Keys an entry is a duplicate under: its name, and for work and interests also its body. */
function entryKeys(kind:ProfileKind,entry:{title?:string;label?:string;text?:string;detail?:string}):string[]{
 const keys=[normalizedEntryText(profileEntryName(kind,entry))]
 if(kind!=='keywords'){const body=normalizedEntryText(kind==='work'?entry.text??'':entry.detail||entry.text||'');if(body)keys.push(kind+':body:'+body)}
 return keys.filter(Boolean)
}
const baseId=(kind:ProfileKind,name:string)=>PREFIX[kind]+'_'+createHash('sha256').update(name.normalize('NFKC').replace(/\s+/gu,' ').trim().toLowerCase()).digest('hex').slice(0,12)

/**
 * Gives every entry without an id a persistent one, and re-assigns a stored id that an earlier entry already holds.
 * Existing unique ids are never changed. A new id derives from the entry name, made unique against every id in use.
 */
export function assignProfileIds<T extends ProfileEntries>(draft:T):T{
 const used=new Set<string>(),kept=new Set<object>()
 const kinds=(['work','interests','keywords'] as const)
 // Ids already stored keep priority over new ones, in stored order; a later holder of the same id gets a fresh one.
 for(const kind of kinds)for(const entry of (draft[kind]??[]) as EntryMeta[])if(entry.id&&!used.has(entry.id)){used.add(entry.id);kept.add(entry)}
 const fresh=(kind:ProfileKind,name:string)=>{const base=baseId(kind,name);let id=base,count=1;while(used.has(id))id=`${base}-${++count}`;used.add(id);return id}
 const next={...draft} as T
 for(const kind of kinds){
  const list=draft[kind] as (EntryMeta&{title?:string;label?:string;text?:string})[]|undefined
  if(!list)continue
  ;(next as Record<string,unknown>)[kind]=list.map(entry=>kept.has(entry)?entry:{...entry,id:fresh(kind,profileEntryName(kind,entry))})
 }
 return next
}

/** Earliest valid source time among an entry's references; undefined when none is known (never "now"). */
export function earliestAddedAt(times:readonly (string|undefined)[]):string|undefined{
 return times.flatMap(at=>{if(!at||!profileAddedAt.safeParse(at).success)return [];const ms=Date.parse(at);return Number.isFinite(ms)?[{at,ms}]:[]}).sort((a,b)=>a.ms-b.ms)[0]?.at
}

export interface AppendStats {candidates:number;dedup_dropped:number;appended:number;overflow:number}
/**
 * Appends new candidates after the stored entries. A candidate whose name or body already exists (normalized), or repeats an
 * earlier candidate, is dropped; existing entries are never touched. `addedAt` dates each new entry from its own references.
 */
export function appendProfileEntries<T extends ProfileEntries>(previous:T,candidates:ProfileEntries,addedAt:(refs:readonly Ref[])=>string|undefined):{draft:T;stats:AppendStats}{
 const stats:AppendStats={candidates:0,dedup_dropped:0,appended:0,overflow:0}
 const next={...previous,work:[...previous.work],interests:[...previous.interests],...(previous.keywords||candidates.keywords?.length?{keywords:[...(previous.keywords??[])]}:{})} as T
 for(const kind of ['work','interests','keywords'] as const){
  const stored=(next[kind]??[]) as (EntryMeta&{title?:string;label?:string;text?:string;detail?:string;refs:Ref[]})[]
  const seen=new Set(stored.flatMap(entry=>entryKeys(kind,entry)))
  for(const candidate of (candidates[kind]??[]) as typeof stored){
   stats.candidates++
   const keys=entryKeys(kind,candidate)
   if(!keys.length||keys.some(key=>seen.has(key))){stats.dedup_dropped++;continue}
   if(stored.length>=PROFILE_LIMITS[kind]*PROFILE_STORE_FACTOR){stats.overflow++;continue}
   for(const key of keys)seen.add(key)
   const {id:_,added_at:__,...fields}=candidate,at=addedAt(candidate.refs)
   stored.push({...fields,...(at?{added_at:at}:{})});stats.appended++
  }
  if(kind==='keywords'&&!stored.length)delete (next as Record<string,unknown>).keywords
  else (next as Record<string,unknown>)[kind]=stored
 }
 return {draft:assignProfileIds(next),stats}
}

/** The visible profile between compactions: the newest cap entries of each kind by `added_at`, in stored order. */
export function visibleProfile<T extends ProfileEntries>(draft:T):T{
 const pick=<E extends EntryMeta>(list:readonly E[],limit:number)=>{
  if(list.length<=limit)return [...list]
  // Entries without a known time count as oldest; among equals the later stored entry is newer.
  const ranked=list.map((entry,index)=>({index,ms:entry.added_at?Date.parse(entry.added_at):-Infinity})).sort((a,b)=>b.ms-a.ms||b.index-a.index).slice(0,limit)
  const keep=new Set(ranked.map(row=>row.index));return list.filter((_,index)=>keep.has(index))
 }
 return {...draft,work:pick(draft.work,PROFILE_LIMITS.work),interests:pick(draft.interests,PROFILE_LIMITS.interests),...(draft.keywords?{keywords:pick(draft.keywords,PROFILE_LIMITS.keywords)}:{})}
}

export type CompactionReason='first'|'rebuild'|'manual'|'daily'|'oversize'
/**
 * When the next profile step is a compaction instead of an append: the first generation or a rebuild after the generation rule
 * changed, a manual refresh, any kind beyond twice its cap, or a new local day with appends since the last compaction
 * (at most once per natural day).
 */
export function profileCompactionDue(state:{draft:ProfileEntries|null;generation_current:boolean;manual:boolean;compacted_day?:string|undefined;appended_since:number;local_day:string|undefined}):CompactionReason|null{
 if(!state.draft)return 'first'
 if(!state.generation_current)return 'rebuild'
 if(state.manual)return 'manual'
 if((['work','interests','keywords'] as const).some(kind=>(state.draft![kind]?.length??0)>PROFILE_LIMITS[kind]*PROFILE_COMPACT_FACTOR))return 'oversize'
 if(state.appended_since>0&&state.local_day&&state.compacted_day!==state.local_day)return 'daily'
 return null
}

export interface CompactedEntry {from?:readonly string[];refs:Ref[]}
/**
 * Applies a compaction to the stored entries. An entry that merges stored ones (`from`) keeps the earliest of their ids and
 * `added_at` and the union of their references; a new entry gets a new id and is dated by its own references.
 */
export function mergeCompacted<K extends ProfileKind,E extends EntryMeta&CompactedEntry>(kind:K,previous:readonly (EntryMeta&{refs:Ref[]})[],compacted:readonly E[],addedAt:(refs:readonly Ref[])=>string|undefined):(Omit<E,'from'>&EntryMeta)[]{
 const byId=new Map(previous.flatMap(entry=>entry.id?[[entry.id,entry] as const]:[]))
 const claimed=new Set<string>()
 return compacted.slice(0,PROFILE_LIMITS[kind]).map(entry=>{
  const {from,...fields}=entry
  const sources=(from??[]).flatMap(id=>{const prior=byId.get(id);return prior&&!claimed.has(id)?[prior]:[]})
  const earliest=sources.map((prior,index)=>({prior,index,ms:prior.added_at?Date.parse(prior.added_at):Infinity})).sort((a,b)=>a.ms-b.ms||a.index-b.index)[0]?.prior
  for(const prior of sources)claimed.add(prior.id!)
  const refs=[...new Map([...fields.refs,...sources.flatMap(prior=>prior.refs)].map(ref=>[ref.entry_id+'\u0000'+String(ref.version),ref])).values()].slice(0,PROFILE_ENTRY_REFS)
  const at=earliestAddedAt([...sources.map(prior=>prior.added_at),addedAt(fields.refs)])
  return {...fields,refs,...(earliest?.id?{id:earliest.id}:{}),...(at?{added_at:at}:{})} as Omit<E,'from'>&EntryMeta
 })
}
