import {createHash} from 'node:crypto'
import {interleave} from './sampling.js'
import {digestEligible} from './context-candidates.js'
import type {ContextEntry} from './workbench-context.js'
import type {TimelineInput} from './timeline-brief.js'
import type {MemoryEntry} from '../memory/entry.js'

/** Use Profile's authorized document pool and stated memories; retain original dates. */
export function timelineContextInputs(files:readonly ContextEntry[],memories:readonly MemoryEntry[],retainedIds:readonly string[]=[]):TimelineInput[]{
 const groups=new Map<string,TimelineInput[]>()
 for(const entry of [...files].sort((a,b)=>('mtime_ms' in b?b.mtime_ms:0)-('mtime_ms' in a?a.mtime_ms:0))){
  if(!('kind' in entry)||entry.kind!=='file'||!digestEligible(entry))continue
  const group='project:'+createHash('sha256').update(entry.root).digest('hex'),rows=groups.get(group)??[]
  rows.push({id:entry.id,version:String(entry.version),kind:'file',group,text:entry.content,observed_at:new Date(entry.mtime_ms).toISOString(),source:{evidence_id:entry.id,type:'file',label:entry.rel_path.split(/[\\/]/u).at(-1)!.slice(0,120),observed_at:new Date(entry.mtime_ms).toISOString()}});groups.set(group,rows)
 }
 const selected=interleave(groups.values(),128),ids=new Set(selected.map(input=>input.id)),retained=new Set(retainedIds),historical=[...groups.values()].flat().filter(input=>retained.has(input.id)&&!ids.has(input.id)).map(input=>({...input,history_only:true}))
 return [...memories.map(entry=>({id:'memory:'+entry.id,version:String(entry.version),kind:'memory',text:entry.content,observed_at:entry.observed_at,evidence_refs:entry.evidence_refs??[],...(entry.sources?.[0]?{source:entry.sources[0]}:{})})),...selected,...historical]
}

/** Keep the two-week message pool intact; model requests are bounded in the writer. */
export function selectTimelineInputs(inputs:readonly TimelineInput[]):TimelineInput[]{
 const groups=new Map<string,TimelineInput[]>(),seen=new Set<string>()
 for(const input of inputs){if(seen.has(input.id))continue;seen.add(input.id);const key=input.group??input.kind,rows=groups.get(key)??[];rows.push({...input,text:input.text.slice(0,4000)});groups.set(key,rows)}
 return interleave(groups.values(),Number.POSITIVE_INFINITY)
}

/**
 * Screening batches cut at day boundaries (the UTC day of each input), each day in a fixed order (group, time, id), and
 * split only when one day exceeds a request. A batch's content then depends on its own day alone: when the two-week
 * window slides past midnight or a new message arrives, only the first and the latest day change, and every other batch
 * repeats its earlier request (and cached reply) exactly.
 */
// With repeated notifications folded, a day's batch is mostly people's messages; screening recall falls when one request
// holds many of them (a live 7-day run kept 99 topics at 200 rows vs 137 before folding), so screening asks smaller.
export const TIMELINE_SCREENING_ROWS=80,TIMELINE_SCREENING_CHARS=24000
export function timelineScreeningBatches(inputs:readonly TimelineInput[]):TimelineInput[][]{
 const days=new Map<string,{input:TimelineInput;at:number}[]>()
 inputs.forEach((input,at)=>{const day=input.observed_at?.slice(0,10)??'',rows=days.get(day)??[];rows.push({input,at});days.set(day,rows)})
 // Ties keep the incoming order, which is already stable within one conversation.
 const order=(a:{input:TimelineInput;at:number},b:{input:TimelineInput;at:number})=>(a.input.group??a.input.kind).localeCompare(b.input.group??b.input.kind)||(a.input.observed_at??'').localeCompare(b.input.observed_at??'')||a.at-b.at
 return [...days.keys()].sort().flatMap(day=>timelineBatches(days.get(day)!.sort(order).map(row=>row.input),TIMELINE_SCREENING_ROWS,TIMELINE_SCREENING_CHARS))
}

/** Each input is inspected in exactly one bounded request. */
export function timelineBatches(inputs:readonly TimelineInput[],maxRows=200,maxChars=60000):TimelineInput[][]{
 const batches:TimelineInput[][]=[];let batch:TimelineInput[]=[],size=0
 for(const input of inputs){if(batch.length&&(size+input.text.length>maxChars||batch.length>=maxRows)){batches.push(batch);batch=[];size=0}batch.push(input);size+=input.text.length}
 if(batch.length)batches.push(batch)
 return batches
}
