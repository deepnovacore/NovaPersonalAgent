import {z} from 'zod'
import type {TimelineInput} from './timeline-brief.js'
import {workbenchHash,type WorkbenchMatter} from './workbench-evidence.js'

export const TEMPORAL_RECIPE='temporal-v2'
const temporalGroupSchema=(maxMembers:number)=>z.object({
 members:z.array(z.string()).min(1).max(maxMembers),
 state:z.enum(['open','completed','cancelled','uncertain']),
 current:z.string(),basis:z.array(z.string()).min(1).max(8),
}).strict()
/** One model reply covers at most one bounded shard. */
export const temporalReplySchema=z.object({groups:z.array(temporalGroupSchema(512)).max(512)}).strict()
/** The reconciled result of every shard together; persisted and resolved as one. */
export const temporalResultSchema=z.object({groups:z.array(temporalGroupSchema(4096)).max(4096)}).strict()
type ReplyGroup=z.infer<typeof temporalReplySchema>['groups'][number]
/** A reply that breaks the coverage rules loses only its faulty groups: an unknown, repeated or already claimed member, or a
 * current/basis outside the group. Their matters, and any the reply left out, stand alone at their own state, so one bad group no
 * longer throws away a whole run's extraction (12-16: 57 calls lost to invalid_temporal_members). No merge is kept unchecked. */
export function repairTemporalGroups(ids:readonly string[],stateOf:(id:string)=>ReplyGroup['state'],groups:readonly ReplyGroup[]):ReplyGroup[]{
 const known=new Set(ids),seen=new Set<string>(),kept:ReplyGroup[]=[],closed=new Set<string>()
 for(const g of groups){
  if(new Set(g.members).size!==g.members.length||g.members.some(id=>!known.has(id)||seen.has(id))||!g.members.includes(g.current)||!g.basis.includes(g.current)||g.basis.some(id=>!g.members.includes(id))){
   // A dropped group that held a completion or cancellation may have been closing its open members: alone they are uncertain,
   // as when a review splits a closure, never resurrected as open.
   if(g.members.some(id=>known.has(id)&&(stateOf(id)==='completed'||stateOf(id)==='cancelled')))for(const id of g.members)closed.add(id)
   continue
  }
  for(const id of g.members)seen.add(id)
  kept.push(g)
 }
 return [...kept.map(g=>g.state==='open'&&g.members.some(id=>closed.has(id))?{...g,state:'uncertain' as const}:g),...ids.filter(id=>!seen.has(id)).map(id=>{const state=stateOf(id);return {members:[id],state:state==='open'&&closed.has(id)?'uncertain' as const:state,current:id,basis:[id]}})]
}
export interface TemporalGroup {id:string;members:WorkbenchMatter[];state:WorkbenchMatter['state'];current:WorkbenchMatter;basis:WorkbenchMatter[]}
/** Coverage and closure are code gates; semantic identity still requires evidence review. */
export function resolveWorkbenchGroups(matters:readonly WorkbenchMatter[],raw:unknown):TemporalGroup[]{
 const parsed=temporalResultSchema.parse(raw),byId=new Map(matters.map(m=>[m.id,m])),seen=new Set<string>()
 const groups=parsed.groups.map(group=>{
  for(const id of group.members){if(!byId.has(id)||seen.has(id))throw Error('invalid_temporal_members');seen.add(id)}
  if(!group.members.includes(group.current)||!group.basis.includes(group.current)||group.basis.some(id=>!group.members.includes(id)))throw Error('invalid_temporal_members')
  const members=group.members.map(id=>byId.get(id)!),current=byId.get(group.current)!,basis=group.basis.map(id=>byId.get(id)!)
  let state=group.state
  if((state==='completed'||state==='cancelled')&&(current.state!==state||current.assertion!=='direct'||!basis.some(m=>m.state===state&&m.assertion==='direct')))state='uncertain'
  if(members.some(m=>m.ownership==='other')&&members.some(m=>m.ownership==='user'))state='uncertain'
  // A claimed reopening must be confirmed; message receipt time cannot reopen a closed event.
  if(state==='open'&&(members.some(m=>m.state==='completed'||m.state==='cancelled')||current.assertion!=='direct'||current.state!=='open'||members.some(m=>m.ownership==='other')&&members.some(m=>m.ownership==='user')))state='uncertain'
  return {id:workbenchHash([...group.members].sort()),members,state,current,basis}
 })
 if(seen.size!==byId.size)throw Error('incomplete_temporal_coverage')
 return groups
}
/** Original quotations are retained; compact identifiers remove repeated hashes and paths. */
export function temporalIndex(matters:readonly WorkbenchMatter[],inputs:readonly TimelineInput[]=[]){
 const authors=new Map<string,number>()
 return matters.map((m,i)=>{
  return {id:'m'+i,kind:m.kind,title:m.title,state:m.state,ownership:m.ownership,assertion:m.assertion,reported_at:m.observed_at,quotes:m.refs.map(ref=>{const input=inputs.find(i=>i.id===ref.entry_id),author=input?.author;if(author&&!authors.has(author.key))authors.set(author.key,authors.size);return {text:ref.quote,reported_at:input?.observed_at,kind:input?.kind,author:author?{...author,key:'p'+authors.get(author.key)}:undefined}})}
 })
}
/** Repeated author metadata is factored out without shortening any original quotation. */
export function compactTemporalIndex(rows:ReturnType<typeof temporalIndex>){
 const authors:Record<string,NonNullable<(typeof rows)[number]['quotes'][number]['author']>>={}
 const keys=new Map<string,string>()
 const matters=rows.map(row=>({...row,quotes:row.quotes.map(quote=>{
  let key:string|undefined
  if(quote.author){const identity=JSON.stringify(quote.author);key=keys.get(identity);if(key===undefined){key='a'+keys.size;keys.set(identity,key);authors[key]=quote.author}}
  return {...quote,author:key}
 })}))
 return {authors,matters}
}
