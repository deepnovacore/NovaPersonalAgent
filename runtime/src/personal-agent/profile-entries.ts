import {profileAddedAt,profileEntryBaseId,profileEntryKey} from './display-contract.js'

/**
 * The profile is append-only between compactions. Every work item, interest and keyword is an entry with a persistent `id`
 * (assigned once, when it is first stored, never recomputed) and `added_at` (when it was first appended to the profile; a
 * merge keeps the earliest of the merged entries). `added_at` is not a source-message time.
 * Appending never rewrites an existing entry; a periodic compaction merges duplicates, retires stale entries and converges to
 * the display caps. Between compactions the visible profile is the newest `PROFILE_LIMITS` entries of each kind.
 */
export const PROFILE_LIMITS={work:6,interests:8,keywords:6} as const
/** Any kind beyond twice its cap asks for a compaction. */
export const PROFILE_COMPACT_FACTOR=2
/**
 * Appends stop at eight times the cap (48 work entries, as the phone keeps); candidates beyond it wait for the next compaction.
 * A first build appends its whole backlog before one compaction, so the store must hold a month of candidates.
 */
export const PROFILE_STORE_FACTOR=8
/**
 * Every reference an entry depends on is kept, so deleting any of its sources still finds it. A merge whose union would exceed
 * this bound is not applied (its stored entries stay as they are); display code limits what it shows on its own.
 */
export const PROFILE_ENTRY_REFS=256
export type ProfileKind=keyof typeof PROFILE_LIMITS
const PREFIX:Record<ProfileKind,string>={work:'w',interests:'i',keywords:'k'}

interface EntryMeta {id?:string|undefined;added_at?:string|undefined}
interface Ref {entry_id:string;version:unknown}
type Work=EntryMeta&{title:string;text:string;refs:Ref[]}
type Interest=EntryMeta&{label:string;detail:string;text:string;refs:Ref[]}
type Keyword=EntryMeta&{text:string;refs:Ref[]}
export interface ProfileEntries {work:Work[];interests:Interest[];keywords?:Keyword[]|undefined}

/**
 * Case, width, whitespace and punctuation do not make a different entry, but symbols that carry meaning inside a word do:
 * `+` and `#` after a letter, digit or another of themselves (C++, C#), and `.` before a letter or digit (.NET, Node.js).
 * Built on the shared id fold `profileEntryKey` (not NFKC), so a client can derive the same key.
 */
export const normalizedEntryText=(text:string)=>{
 const chars=[...profileEntryKey(text)],word=/[\p{L}\p{N}]/u,mark=/[\s\p{P}\p{S}]/u
 return chars.filter((char,index)=>{
  if(!mark.test(char))return true
  if(char==='+'||char==='#'){let i=index-1;while(i>=0&&chars[i]===char)i--;return i>=0&&word.test(chars[i]!)}
  return char==='.'&&index+1<chars.length&&word.test(chars[index+1]!)
 }).join('')
}
/** The naming field of an entry: a work title, an interest label, a keyword. */
export function profileEntryName(kind:ProfileKind,entry:{title?:string;label?:string;text?:string}):string{
 return kind==='work'?entry.title??'':kind==='interests'?entry.label??entry.text??'':entry.text??''
}
/** The normalized full name an entry is a duplicate under: the shared id fold, so case and width fold but symbols stay (C++, C# and .NET are distinct; c++ equals C++). */
const nameKey=(kind:ProfileKind,entry:{title?:string;label?:string;text?:string})=>profileEntryKey(profileEntryName(kind,entry))
/** The normalized body of a work item or interest. A body match alone is a duplicate only when the two share a source. */
// An empty detail falls back to the text, so this is a truthiness check and not a nullish one.
// eslint-disable-next-line @typescript-eslint/prefer-nullish-coalescing
const bodyKey=(kind:ProfileKind,entry:{text?:string;detail?:string})=>kind==='keywords'?'':normalizedEntryText(kind==='work'?entry.text??'':entry.detail||entry.text||'')
/** The same derivation as display-contract `profileEntryIds`, shared with the Dart client. */
const baseId=(kind:ProfileKind,name:string)=>profileEntryBaseId(PREFIX[kind],name)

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
 const next={...draft}
 for(const kind of kinds){
  const list=draft[kind] as (EntryMeta&{title?:string;label?:string;text?:string})[]|undefined
  if(!list)continue
  ;(next as Record<string,unknown>)[kind]=list.map(entry=>kept.has(entry)?entry:{...entry,id:fresh(kind,profileEntryName(kind,entry))})
 }
 return next
}

/** Earliest valid time among the given ones; undefined when none is valid. */
export function earliestAddedAt(times:readonly (string|undefined)[]):string|undefined{
 return times.flatMap(at=>{if(!at||!profileAddedAt.safeParse(at).success)return [];const ms=Date.parse(at);return Number.isFinite(ms)?[{at,ms}]:[]}).sort((a,b)=>a.ms-b.ms)[0]?.at
}

export interface AppendStats {candidates:number;dedup_dropped:number;appended:number;overflow:number}
/**
 * Appends new candidates after the stored entries. A candidate whose name already exists (normalized), or whose body matches an
 * entry that shares one of its sources, or that repeats an earlier candidate that way, is dropped; existing entries are never
 * touched. `addedAt` is the moment of this append: a new entry records when it first entered the profile.
 */
export function appendProfileEntries<T extends ProfileEntries>(previous:T,candidates:ProfileEntries,addedAt:string|undefined):{draft:T;stats:AppendStats}{
 const stats:AppendStats={candidates:0,dedup_dropped:0,appended:0,overflow:0}
 const next={...previous,work:[...previous.work],interests:[...previous.interests],...(previous.keywords||candidates.keywords?.length?{keywords:[...(previous.keywords??[])]}:{})} as T
 for(const kind of ['work','interests','keywords'] as const){
  const stored=(next[kind]??[]) as (EntryMeta&{title?:string;label?:string;text?:string;detail?:string;refs:Ref[]})[]
  const names=new Set(stored.map(entry=>nameKey(kind,entry)))
  const duplicate=(candidate:typeof stored[number])=>{
   const body=bodyKey(kind,candidate),sources=new Set(candidate.refs.map(ref=>ref.entry_id))
   return names.has(nameKey(kind,candidate))||!!body&&stored.some(entry=>bodyKey(kind,entry)===body&&entry.refs.some(ref=>sources.has(ref.entry_id)))
  }
  for(const candidate of (candidates[kind]??[]) as typeof stored){
   stats.candidates++
   if(!nameKey(kind,candidate)||duplicate(candidate)){stats.dedup_dropped++;continue}
   if(stored.length>=PROFILE_LIMITS[kind]*PROFILE_STORE_FACTOR){stats.overflow++;continue}
   names.add(nameKey(kind,candidate))
   const {id:_,added_at:__,...fields}=candidate
   stored.push({...fields,...(addedAt?{added_at:addedAt}:{})});stats.appended++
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
export function profileCompactionDue(state:{draft:ProfileEntries|null;generation_current:boolean;manual:boolean;compacted_day?:string|undefined;appended_since:number;local_day:string|undefined;backlog?:boolean}):CompactionReason|null{
 if(!state.draft)return 'first'
 if(!state.generation_current)return 'rebuild'
 if(state.manual)return 'manual'
 // Only appends make a kind oversized; a compaction that could not shrink it is not retried until something new arrives.
 // While a backlog of source events remains, appends keep accumulating and one compaction follows once it is drained, as
 // the phone compacts once over all of a build's candidates: compacting every few batches drops what only one batch showed
 // and can never be recovered. A kind that reached the store bound compacts anyway, so no candidate overflows.
 const size=(kind:ProfileKind)=>state.draft![kind]?.length??0
 if(state.appended_since>0&&(['work','interests','keywords'] as const).some(kind=>size(kind)>PROFILE_LIMITS[kind]*PROFILE_COMPACT_FACTOR&&(!state.backlog||size(kind)>=PROFILE_LIMITS[kind]*PROFILE_STORE_FACTOR)))return 'oversize'
 if(state.appended_since>0&&state.local_day&&state.compacted_day!==state.local_day)return 'daily'
 return null
}

export interface CompactedEntry {from?:readonly string[];refs:Ref[]}
/**
 * Applies a compaction to the stored entries. An entry that merges stored ones (`from`) keeps the earliest of their ids and
 * `added_at` and the complete union of their references; a new entry gets a new id and `addedAt` (the moment of this
 * compaction). A merge whose references could not all be kept is not applied: the stored entries it named stay unchanged.
 */
export function mergeCompacted<K extends ProfileKind,E extends EntryMeta&CompactedEntry>(kind:K,previous:readonly (EntryMeta&{refs:Ref[]})[],compacted:readonly E[],addedAt:string|undefined):(Omit<E,'from'>&EntryMeta)[]{
 const byId=new Map(previous.flatMap(entry=>entry.id?[[entry.id,entry] as const]:[]))
 const claimed=new Set<string>()
 return compacted.slice(0,PROFILE_LIMITS[kind]).flatMap(entry=>{
  const {from,...fields}=entry
  const sources=(from??[]).flatMap(id=>{const prior=byId.get(id);return prior&&!claimed.has(id)?[prior]:[]})
  const refs=[...new Map([...fields.refs,...sources.flatMap(prior=>prior.refs)].map(ref=>[ref.entry_id+'\u0000'+String(ref.version),ref])).values()]
  if(refs.length>PROFILE_ENTRY_REFS)return sources.map(prior=>{claimed.add(prior.id!);return prior as unknown as Omit<E,'from'>&EntryMeta})
  const earliest=sources.map((prior,index)=>({prior,index,ms:prior.added_at?Date.parse(prior.added_at):Infinity})).sort((a,b)=>a.ms-b.ms||a.index-b.index)[0]?.prior
  for(const prior of sources)claimed.add(prior.id!)
  const at=sources.length?earliestAddedAt(sources.map(prior=>prior.added_at))??addedAt:addedAt
  return [{...fields,refs,...(earliest?.id?{id:earliest.id}:{}),...(at?{added_at:at}:{})}]
 })
}
