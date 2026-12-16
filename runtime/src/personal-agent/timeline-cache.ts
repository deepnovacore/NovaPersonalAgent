import {z} from 'zod'
import {BoundedJsonStore} from '../storage/bounded-json.js'
import {emptyTimelineGroupIndex,readTimelineGroupIndex,type TimelineGroupIndex} from '../model/timeline-groups.js'
import type {TimelineReplyCard} from './timeline-brief.js'

const HOUR=60*60*1000
/** Positive and negative screening indexes age out with the timeline's own two-week window. */
/** The topic index lives as long as the briefing window it serves (two weeks), so a quiet topic is not re-screened every three days. */
const INDEX_TTL=14*24*HOUR
/** Cached stage replies only describe one model/system/prompt triple; a day is long enough to absorb repeated runs. */
const STAGE_TTL=24*HOUR
/**
 * Every screened original of the window must survive between rounds: an entry evicted by count is screened (and paid for)
 * again, and its write evicts another, so a busy two weeks (5,000+ messages) would re-screen a fixed share every round.
 */
export const TIMELINE_CACHE_MAX_TOPICS=8192
export const TIMELINE_CACHE_MAX_SCREENED=32768
const MAX_TOPICS=TIMELINE_CACHE_MAX_TOPICS
const MAX_SCREENED=TIMELINE_CACHE_MAX_SCREENED
const MAX_STAGES=512
/** The store's own bound, and a write limit below it: a write that cannot fit is skipped instead of failing the run. */
const STORE_BYTES=24*1024*1024
const MAX_WRITE_BYTES=20*1024*1024
const WRITE_DEBOUNCE_MS=1000

const memberSchema=z.object({id:z.string(),version:z.string()})
const topicSchema=z.object({scope:z.string(),title:z.string(),at:z.number(),members:z.array(memberSchema)})
const screenedSchema=z.object({scope:z.string(),id:z.string(),version:z.string(),at:z.number()})
export const timelineCacheStageKindSchema=z.enum(['select','reconcile','batch'])
const stageSchema=z.object({key:z.string(),kind:timelineCacheStageKindSchema,at:z.number(),payload:z.unknown()})
/** The incremental group index of each account scope (07). Optional, so a cache written before it still opens. */
const groupIndexSchema=z.object({scope:z.string(),at:z.number(),index:z.unknown()})
const documentSchema=z.object({version:z.literal(1),topics:z.array(topicSchema),screened:z.array(screenedSchema),stages:z.array(stageSchema),group_indexes:z.array(groupIndexSchema).optional()})
type Document=z.infer<typeof documentSchema>
type TopicEntry=z.infer<typeof topicSchema>
type StageEntry=z.infer<typeof stageSchema>
export type TimelineCacheStageKind=z.infer<typeof timelineCacheStageKindSchema>

const emptyDocument=():Document=>({version:1,topics:[],screened:[],stages:[]})
const topicKey=(topic:Pick<TopicEntry,'scope'|'title'|'members'>):string=>topic.scope+'\0'+topic.title+'\0'+topic.members.map(member=>member.id+'\u0001'+member.version).join('\u0002')
const clone=<T>(value:T):T|undefined=>{try{return structuredClone(value)}catch{return undefined}}

/** A reused topic is referenced by its surviving members, never by a stored prose or quote. */
export interface TimelineCacheTopic {
 readonly scope:string
 readonly title:string
 readonly at:number
 readonly members:readonly {readonly id:string;readonly version:string}[]
}
export interface TimelineCachedTopic {
 readonly title:string
 readonly members:readonly {readonly id:string;readonly version:string}[]
}
export interface TimelineCacheStage {
 readonly kind:TimelineCacheStageKind
 readonly payload:unknown
}
/**
 * One generation's view of the cache. A run created before `clear()` keeps writing into its
 * own epoch, so late model replies can never repopulate a cache the caller just discarded.
 */
export interface TimelineCacheRun {
 getTopics():TimelineCacheTopic[]
 getScreened():{id:string;version:string}[]
 appendBatchResult(result:{topics:readonly TimelineCachedTopic[];screened:readonly {id:string;version:string}[]}):void
 /** The groups this scope's cards were written from; empty when there are none yet. */
 getGroupIndex?():TimelineGroupIndex
 putGroupIndex?(index:TimelineGroupIndex):void
 getStage(key:string):TimelineCacheStage|undefined
 putStage(key:string,kind:TimelineCacheStageKind,payload:unknown):void
 deleteStage(key:string):void
 commit():Promise<void>
}
export interface TimelineCachePort {
 open():Promise<void>
 beginRun(scope:string):TimelineCacheRun
 clear():Promise<void>
 /** Drops only what depends on these originals (withdrawn or deleted); every other entry stays reusable. */
 forget(ids:readonly string[]):Promise<void>
 flush():Promise<void>
}
/** Optional incremental cache wiring for one timeline generation. */
export interface TimelineRunOptions {
 readonly cache?:TimelineCachePort
 readonly scope:string
 readonly force:boolean
 /** Awaited right before each model call is sent; a rejection stops that call. `waited` says the call was held back before its turn came. */
 readonly beforeModelCall?:(waited:boolean)=>Promise<void>
 /** Told of each model call as it is sent, for the run's record. */
 readonly onModelCall?:()=>void
 /** The ids the host will publish these generated cards under (undefined for one it would drop); the group index records them. */
 readonly identify?:(cards:readonly TimelineReplyCard[])=>(string|undefined)[]
}
export interface TimelineCacheOptions {
 readonly now?:()=>number
 /** The byte budget of one write; tests lower it to exercise eviction. */
 readonly maxWriteBytes?:number
}

/**
 * Durable incremental index for PC Timeline generation.
 *
 * Every operation is fail-open: a corrupt file, a schema change or a full disk only loses the
 * cache, never a briefing. Writes are serialized and debounced, and a write that cannot be
 * bounded to `MAX_WRITE_BYTES` is skipped rather than reported.
 */
export class TimelineCache implements TimelineCachePort {
 readonly #store:BoundedJsonStore<Document>
 readonly #now:()=>number
 readonly #maxWriteBytes:number
 #document:Document=emptyDocument()
 #epoch=0
 #tail:Promise<void>=Promise.resolve()
 #timer:ReturnType<typeof setTimeout>|undefined
 #dirty=false
 constructor(readonly path:string,options:TimelineCacheOptions={}){
  this.#store=new BoundedJsonStore(path,documentSchema,STORE_BYTES)
  this.#now=options.now??Date.now
  this.#maxWriteBytes=Math.min(options.maxWriteBytes??MAX_WRITE_BYTES,MAX_WRITE_BYTES)
 }
 /** Opening never throws: an unreadable cache is treated as empty. */
 async open():Promise<void>{
  try{this.#document=this.#prune(await this.#store.read(emptyDocument()))}
  catch{this.#document=emptyDocument()}
 }
 beginRun(scope:string):TimelineCacheRun{
  const epoch=this.#epoch
  const current=():boolean=>epoch===this.#epoch
  return {
   getTopics:()=>current()?this.#topics(scope):[],
   getScreened:()=>current()?this.#screened(scope):[],
   appendBatchResult:result=>{if(current())this.#append(scope,result)},
   getGroupIndex:()=>current()?this.#groupIndex(scope):emptyTimelineGroupIndex(),
   putGroupIndex:index=>{if(current())this.#putGroupIndex(scope,index)},
   getStage:key=>current()?this.#stage(key):undefined,
   putStage:(key,kind,payload)=>{if(current())this.#put(key,kind,payload)},
   deleteStage:key=>{if(current())this.#delete(key)},
   commit:()=>current()?this.#flush():Promise.resolve(),
  }
 }
 /** Discards both indexes and every stage; an in-flight run's later writes are dropped by the epoch bump. */
 async clear():Promise<void>{
  this.#epoch++
  if(this.#timer!==undefined){clearTimeout(this.#timer);this.#timer=undefined}
  this.#document=emptyDocument()
  this.#dirty=true
  await this.#enqueue()
 }
 /**
  * A withdrawn original leaves the indexes one entry at a time: topics that held it, its screening verdict and the group
  * refs naming it (the group's source set then changes, so its card is written again without it, and its title, which the
  * model may have written from it, is dropped). Stage replies are keyed
  * by request hashes and may quote it anywhere, so they are dropped as a class; they only live a day. A run begun before
  * read the original and is stopped by its caller; the epoch bump drops its later writes.
  */
 async forget(ids:readonly string[]):Promise<void>{
  const gone=new Set(ids)
  if(!gone.size)return
  this.#epoch++
  if(this.#timer!==undefined){clearTimeout(this.#timer);this.#timer=undefined}
  const groupIndexes=this.#document.group_indexes?.map(entry=>{
   const index=readTimelineGroupIndex(entry.index)
   const groups=index.groups.flatMap(group=>{const refs=group.refs.filter(ref=>!gone.has(ref));return refs.length?[refs.length===group.refs.length?group:{...group,refs,title:''}]:[]})
   return {...entry,index:{...index,groups}}
  })
  this.#document={version:1,
   topics:this.#document.topics.filter(topic=>!topic.members.some(member=>gone.has(member.id))),
   screened:this.#document.screened.filter(entry=>!gone.has(entry.id)),
   stages:[],...(groupIndexes?.length?{group_indexes:groupIndexes}:{})}
  this.#dirty=true
  await this.#enqueue()
 }
 /** Settles the debounced write queue without discarding the cache. */
 async flush():Promise<void>{
  await this.#flush()
 }
 #topics(scope:string):TimelineCacheTopic[]{
  const now=this.#now()
  return this.#document.topics.filter(topic=>topic.scope===scope&&now-topic.at<=INDEX_TTL).map(topic=>({scope:topic.scope,title:topic.title,at:topic.at,members:topic.members.map(member=>({...member}))}))
 }
 #screened(scope:string):{id:string;version:string}[]{
  const now=this.#now(),seen=new Map<string,{id:string;version:string}>()
  for(const entry of this.#document.screened)if(entry.scope===scope&&now-entry.at<=INDEX_TTL)seen.set(entry.id,{id:entry.id,version:entry.version})
  return [...seen.values()]
 }
 #append(scope:string,result:{topics:readonly TimelineCachedTopic[];screened:readonly {id:string;version:string}[]}):void{
  const now=this.#now()
  const topics=new Map(this.#document.topics.map(topic=>[topicKey(topic),topic]))
  for(const topic of result.topics){
   const members=[...new Map(topic.members.map(member=>[member.id,{id:member.id,version:member.version}])).values()]
   if(!members.length)continue
   const entry:TopicEntry={scope,title:topic.title,at:now,members}
   topics.set(topicKey(entry),entry)
  }
  const screened=new Map(this.#document.screened.map(entry=>[entry.scope+'\0'+entry.id,entry]))
  for(const entry of result.screened)screened.set(scope+'\0'+entry.id,{scope,id:entry.id,version:entry.version,at:now})
  this.#document={...this.#document,
   topics:[...topics.values()].sort((a,b)=>a.at-b.at),
   screened:[...screened.values()].sort((a,b)=>a.at-b.at)}
  this.#document=this.#prune(this.#document)
  this.#touch()
 }
 #groupIndex(scope:string):TimelineGroupIndex{
  return readTimelineGroupIndex(this.#document.group_indexes?.find(entry=>entry.scope===scope)?.index)
 }
 #putGroupIndex(scope:string,index:TimelineGroupIndex):void{
  const stored=clone(index)
  if(stored===undefined)return
  this.#document={...this.#document,group_indexes:[...(this.#document.group_indexes??[]).filter(entry=>entry.scope!==scope),{scope,at:this.#now(),index:stored}]}
  this.#touch()
 }
 #stage(key:string):TimelineCacheStage|undefined{
  const now=this.#now(),entry=this.#document.stages.find(stage=>stage.key===key)
  if(!entry||now-entry.at>STAGE_TTL)return undefined
  const payload=clone(entry.payload)
  return payload===undefined?undefined:{kind:entry.kind,payload}
 }
 #put(key:string,kind:TimelineCacheStageKind,payload:unknown):void{
  const stored=clone(payload)
  if(stored===undefined)return
  const entry:StageEntry={key,kind,at:this.#now(),payload:stored}
  this.#document={...this.#document,stages:[...this.#document.stages.filter(stage=>stage.key!==key),entry]}
  this.#document=this.#prune(this.#document)
  this.#touch()
 }
 #delete(key:string):void{
  const stages=this.#document.stages.filter(stage=>stage.key!==key)
  if(stages.length===this.#document.stages.length)return
  this.#document={...this.#document,stages}
  this.#touch()
 }
 #prune(document:Document):Document{
  const now=this.#now()
  const topics=document.topics.filter(topic=>now-topic.at<=INDEX_TTL).sort((a,b)=>a.at-b.at).slice(-MAX_TOPICS)
  const screened=document.screened.filter(entry=>now-entry.at<=INDEX_TTL).sort((a,b)=>a.at-b.at).slice(-MAX_SCREENED)
  const stages=document.stages.filter(stage=>now-stage.at<=STAGE_TTL).sort((a,b)=>a.at-b.at).slice(-MAX_STAGES)
  // A group index lives while its groups do: the generator drops groups whose originals all left the window.
  return {version:1,topics,screened,stages,...(document.group_indexes?.length?{group_indexes:document.group_indexes}:{})}
 }
 #touch():void{
  this.#dirty=true
  if(this.#timer!==undefined)return
  this.#timer=setTimeout(()=>{this.#timer=undefined;void this.#enqueue()},WRITE_DEBOUNCE_MS)
  this.#timer.unref?.()
 }
 #flush():Promise<void>{
  if(this.#timer!==undefined){clearTimeout(this.#timer);this.#timer=undefined}
  if(!this.#dirty)return this.#tail
  return this.#enqueue()
 }
 #enqueue():Promise<void>{
  const run=this.#tail.then(()=>this.#write())
  this.#tail=run.catch(()=>undefined)
  return run.catch(()=>undefined)
 }
 async #write():Promise<void>{
  if(!this.#dirty)return
  this.#dirty=false
  try{
   const document=this.#prune(this.#document)
   const stages=[...document.stages]
   // Byte eviction is by oldest stage first, written batches before screening and grouping replies: those are small, and
   // losing one re-bills a whole screening pass or regroups every batch after it. The index keeps every reusable topic.
   let text=JSON.stringify({...document,stages})
   while(Buffer.byteLength(text)>this.#maxWriteBytes&&stages.length){const batch=stages.findIndex(stage=>stage.kind==='batch');stages.splice(batch>=0?batch:0,1);text=JSON.stringify({...document,stages})}
   // An index too large on its own keeps its newest entries rather than leaving an old file on disk: an evicted topic or
   // screened message is screened again on a later run, never trusted from a stale copy.
   const topics=[...document.topics],screened=[...document.screened]
   while(Buffer.byteLength(text)>this.#maxWriteBytes&&(topics.length||screened.length)){
    if(topics.length>=screened.length/8)topics.splice(0,Math.max(1,topics.length>>3));else screened.splice(0,Math.max(1,screened.length>>3))
    text=JSON.stringify({...document,topics,screened,stages})
   }
   // Group indexes too large on their own are dropped rather than leaving older publication hashes on disk: the next run
   // regroups from scratch instead of trusting a stale copy.
   let groupIndexes=document.group_indexes
   if(Buffer.byteLength(text)>this.#maxWriteBytes&&groupIndexes?.length){groupIndexes=undefined;const {group_indexes:_dropped,...rest}=document;text=JSON.stringify({...rest,topics,screened,stages})}
   if(Buffer.byteLength(text)>this.#maxWriteBytes)return
   if(groupIndexes===undefined&&document.group_indexes?.length){const {group_indexes:_dropped,...rest}=document;this.#document={...this.#document,group_indexes:[]};await this.#store.write({...rest,topics,screened,stages});return}
   await this.#store.write({...document,topics,screened,stages})
  }catch{/* the cache is optional; generation must not fail because the index could not be persisted */}
 }
}
