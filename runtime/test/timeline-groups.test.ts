import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {applyTimelineReconcile,dedupeTimelineReconcile,assignTimelinePriorOwners,assignTimelineTopics,dirtyTimelineGroups,pruneTimelineGroups,readTimelineGroupIndex,recordTimelineBatch,timelineGroupAnchor,timelineGroupBatches,timelineReconcileRequest,timelineRefsHash,validateTimelineReconcile,type TimelineGroup,type TimelineGroupRecord,type TimelineGroupTopic,type TimelinePendingTopic} from '../src/model/timeline-groups.js'

// The phone reads the same file (clients/flutter/test/timeline_groups_test.dart).
const vectors=JSON.parse(readFileSync(new URL('../../../tests/fixtures/timeline-profile/v2/incremental/vectors.json',import.meta.url),'utf8')) as {
 refs_hash:{refs:string[];hash:string}[];records:Record<string,TimelineGroupRecord>
 cold_start:{topics:TimelineGroupTopic[];expected_groups:TimelineGroup[]}
 groups:TimelineGroup[];topics:TimelineGroupTopic[]
 assign:{attached:{topic:number;group_id:string}[];pending:TimelinePendingTopic[]}
 request:unknown;reply:{attach:{topic:string;to_group:string}[];new_groups:{members:string[]}[]}
 applied:TimelineGroup[];degraded:TimelineGroup[];dirty_after_apply:string[];dirty_with_changed:{changed:string[];dirty:string[]}
 invalid_replies:{reply:unknown;reason:string;group_count:number;topic_count:number}[]
 collision:{topic:TimelineGroupTopic;new_group_id:string}
 prune:{absent:string[];remaining:string[]}
 batches:{groups:string[];expected:string[][];additions:{added:string;expected:string[][]}[]}
 anchors:{group_id:string;anchor:boolean}[]
 prior_owners:{groups:TimelineGroup[];cards:{id:string;evidence_ids:string[]}[];expected:Record<string,string>}
 dedupe:{reply:unknown;expected:{reply:unknown;dropped:number}}[]
 record_among:{batch:string[];among:string[];cards:{id:string;refs:string[]}[];now:string;expected:TimelineGroup[]}
 record_batch:{batch:string[];cards:{id:string;refs:string[]}[];retracted:string[];now:string;expected:TimelineGroup[]}
}
const look=(id:string)=>vectors.records[id]
const bare=(id:string):TimelineGroup=>({group_id:id,title:'',refs:[id],chats:[],first_at:'',last_at:'',card_ids:[],published_refs_hash:null,last_written_at:null})

test('a source set hashes the same however it is ordered or repeated',()=>{
 for(const row of vectors.refs_hash)assert.equal(timelineRefsHash(row.refs),row.hash)
})
test('a cold start makes one group per topic, named by its earliest original and that date',()=>{
 const topics=vectors.cold_start.topics
 assert.deepEqual(applyTimelineReconcile([],topics,topics.map((_,topic)=>({topic,overlaps:[]})),undefined,look),vectors.cold_start.expected_groups)
})
test('a topic inside one group joins it without a call; a partial overlap goes to the model with that group named',()=>{
 assert.deepEqual(assignTimelineTopics(vectors.groups,vectors.topics),vectors.assign)
})
test('only the new topics are sent, with every existing group as a summary',()=>{
 assert.deepEqual(timelineReconcileRequest(vectors.groups,vectors.topics,vectors.assign.pending,look),vectors.request)
})
test('a reply grows existing groups and makes the rest new groups; existing groups never merge',()=>{
 assert.deepEqual(applyTimelineReconcile(vectors.groups,vectors.topics,vectors.assign.pending,vectors.reply,look),vectors.applied)
})
test('an invalid reply is named; without a usable reply every new topic stands alone and existing groups are unchanged',()=>{
 for(const row of vectors.invalid_replies){
  const result=validateTimelineReconcile(row.reply,row.group_count,row.topic_count)
  assert.equal(result.ok?'ok':result.reason,row.reason,JSON.stringify(row.reply))
 }
 const degraded=applyTimelineReconcile(vectors.groups,vectors.topics,vectors.assign.pending,undefined,look)
 assert.deepEqual(degraded,vectors.degraded)
 for(const group of vectors.groups)assert.deepEqual(degraded.find(row=>row.group_id===group.group_id),group)
})
test('only groups whose sources changed are written',()=>{
 assert.deepEqual(dirtyTimelineGroups(vectors.groups).map(group=>group.group_id),[],'unchanged groups cost nothing')
 assert.deepEqual(dirtyTimelineGroups(vectors.applied).map(group=>group.group_id),vectors.dirty_after_apply)
 assert.deepEqual(dirtyTimelineGroups(vectors.groups,new Set(vectors.dirty_with_changed.changed)).map(group=>group.group_id),vectors.dirty_with_changed.dirty)
})
test('a group id that is taken gets a suffix',()=>{
 const next=applyTimelineReconcile(vectors.applied,[vectors.collision.topic],[{topic:0,overlaps:[]}],undefined,look)
 assert.deepEqual(next.map(group=>group.group_id).filter(id=>!vectors.applied.some(group=>group.group_id===id)),[vectors.collision.new_group_id])
})
test('a group leaves once every one of its originals left the window',()=>{
 const absent=new Set(vectors.prune.absent)
 assert.deepEqual(pruneTimelineGroups(vectors.applied,id=>!absent.has(id)).map(group=>group.group_id),vectors.prune.remaining)
})
test('batch cuts depend on the groups themselves, so one new group touches one batch',()=>{
 for(const row of vectors.anchors)assert.equal(timelineGroupAnchor(row.group_id),row.anchor)
 assert.deepEqual(timelineGroupBatches(vectors.batches.groups.map(bare)),vectors.batches.expected)
 const before=new Set(vectors.batches.expected.map(batch=>JSON.stringify(batch)))
 for(const row of vectors.batches.additions){
  const after=timelineGroupBatches([...vectors.batches.groups,row.added].map(bare))
  assert.deepEqual(after,row.expected)
  const kept=new Set(after.map(batch=>JSON.stringify(batch)))
  assert.equal([...before].filter(batch=>!kept.has(batch)).length,1,row.added)
 }
})
test('a published batch records its source sets and cards; a card the review took back leaves its group',()=>{
 const row=vectors.record_batch
 assert.deepEqual(recordTimelineBatch(vectors.applied,row.batch,row.cards,row.retracted,row.now),row.expected)
 assert.equal(dirtyTimelineGroups(row.expected).some(group=>row.batch.includes(group.group_id)),false)
})
test('an index of another schema version is read as empty',()=>{
 assert.deepEqual(readTimelineGroupIndex({schema_version:1,groups:vectors.groups}).groups,vectors.groups)
 assert.deepEqual(readTimelineGroupIndex({schema_version:2,groups:vectors.groups}).groups,[])
 assert.deepEqual(readTimelineGroupIndex({schema_version:1,groups:[{group_id:1}]}).groups,[])
})
test('each published card is revised by one group only, never through a shared background original',()=>{
 const row=vectors.prior_owners
 assert.deepEqual(Object.fromEntries(assignTimelinePriorOwners(row.groups,row.cards)),row.expected)
})
test('a card written beside another group is neither taken by nor removed from the group being recorded',()=>{
 const row=vectors.record_among
 assert.deepEqual(recordTimelineBatch(vectors.applied,row.batch,row.cards,[],row.now,row.among),row.expected)
})
test('a topic listed twice keeps its first place; a group left empty goes',()=>{
 for(const row of vectors.dedupe)assert.deepEqual(dedupeTimelineReconcile(row.reply),row.expected)
})

// ---- 07 step 2: rolling chunks, candidate recall, anchors.
const step2=vectors as unknown as {
 chunks:{records:Record<string,TimelineGroupRecord>;topics:TimelineGroupTopic[];pending:TimelinePendingTopic[];expected:TimelinePendingTopic[][]}
 candidates:{records:Record<string,TimelineGroupRecord>;groups:TimelineGroup[];topics:TimelineGroupTopic[];pending:TimelinePendingTopic[];expected:string[];small:{groups:TimelineGroup[];expected:string[]};request:unknown;reply:{attach:{topic:string;to_group:string}[];new_groups:{members:string[]}[]};applied:{group_id:string;refs:string[]}[]}
 history_anchors:{inputs:{id:string;observed_at:string;text:string}[];new_ids:string[];anchor_ids:string[];options:{budgetChars?:number;neighbourWindow?:number};expected:{ids:string[];history_complete:boolean|null}}[]
}
test('topics are placed in time-ordered chunks of at most four days and 25 topics',async()=>{
 const {timelineTopicChunks}=await import('../src/model/timeline-groups.js')
 const row=step2.chunks
 assert.deepEqual(timelineTopicChunks(row.topics,row.pending,id=>row.records[id]),row.expected)
})
test('beyond about 30 KB of summaries a chunk sees its candidate groups, overlapping ones always included',async()=>{
 const {timelineCandidateGroups,timelineReconcileRequest,applyTimelineReconcile}=await import('../src/model/timeline-groups.js')
 const row=step2.candidates,look=(id:string)=>row.records[id]
 assert.deepEqual(timelineCandidateGroups(row.groups,row.topics,row.pending,look),row.expected)
 assert.deepEqual(timelineCandidateGroups(row.small.groups,row.topics,row.pending,look),row.small.expected)
 assert.deepEqual(timelineReconcileRequest(row.groups,row.topics,row.pending,look,row.expected),row.request)
 const applied=applyTimelineReconcile(row.groups,row.topics,row.pending,row.reply,look,row.expected).filter(group=>group.refs.includes('n-a')||group.refs.includes('n-b')).map(group=>({group_id:group.group_id,refs:group.refs}))
 assert.deepEqual(applied,row.applied)
})
test('anchors keep new messages whole and trim the old half to the published evidence, the first message and state changes',async()=>{
 const {withTimelineAnchors}=await import('../src/model/timeline-anchors.js')
 for(const row of step2.history_anchors){
  const result=withTimelineAnchors({title:'t',inputs:row.inputs.map(input=>({...input,version:'1',kind:'im',group:'c'}))},new Set(row.new_ids),new Set(row.anchor_ids),row.options)
  assert.deepEqual({ids:result.inputs.map(input=>input.id),history_complete:result.history_complete??null},row.expected)
 }
})
test('a group of 40 originals takes no more topics: it is not offered, and an overlapping topic starts its own group',async()=>{
 const {assignTimelineTopics,timelineReconcileRequest,timelineCandidateGroups,applyTimelineReconcile,TIMELINE_GROUP_CAP_REFS}=await import('../src/model/timeline-groups.js')
 const row=(vectors as unknown as {group_cap:{records:Record<string,TimelineGroupRecord>;groups:TimelineGroup[];topics:TimelineGroupTopic[];max:number;assign:unknown;request:unknown;offered:string[];applied:{group_id:string;refs:string[]}[]}}).group_cap
 const look=(id:string)=>row.records[id]
 // The cap is tested at its own value, whether rolling grouping is on or not.
 const cap=TIMELINE_GROUP_CAP_REFS;assert.equal(cap,row.max)
 const assigned=assignTimelineTopics(row.groups,row.topics)
 assert.deepEqual(assigned,row.assign)
 assert.deepEqual(timelineReconcileRequest(row.groups,row.topics,assigned.pending,look,undefined,cap),row.request)
 assert.deepEqual(timelineCandidateGroups(row.groups,row.topics,assigned.pending,look,cap),row.offered)
 assert.deepEqual(applyTimelineReconcile(row.groups,row.topics,assigned.pending,{attach:[{topic:'n1',to_group:'g0'}],new_groups:[]},look,undefined,cap).map(group=>({group_id:group.group_id,refs:group.refs})),row.applied)
})
test('a group with an unknown start takes its first known member, and a short time string does not throw',async()=>{
 const {applyTimelineReconcile}=await import('../src/model/timeline-groups.js')
 const row=(vectors as unknown as {edge_times:{records:Record<string,TimelineGroupRecord>;groups:TimelineGroup[];topics:TimelineGroupTopic[];pending:TimelinePendingTopic[];reply:{attach:{topic:string;to_group:string}[];new_groups:{members:string[]}[]};expected:TimelineGroup[]}}).edge_times
 const result=applyTimelineReconcile(row.groups,row.topics,row.pending,row.reply,id=>row.records[id])
 assert.deepEqual(result,row.expected)
 assert.notEqual(result.find(group=>group.group_id==='zz@')!.first_at,'')
})
test('the cap holds within one reply: attaches stop once the group is full, the rest stand alone',async()=>{
 const {applyTimelineReconcile,TIMELINE_GROUP_CAP_REFS}=await import('../src/model/timeline-groups.js')
 const row=(vectors as unknown as {cap_in_reply:{records:Record<string,TimelineGroupRecord>;groups:TimelineGroup[];topics:TimelineGroupTopic[];pending:TimelinePendingTopic[];reply:{attach:{topic:string;to_group:string}[];new_groups:{members:string[]}[]};expected:{group_id:string;size:number}[]}}).cap_in_reply
 assert.deepEqual(applyTimelineReconcile(row.groups,row.topics,row.pending,row.reply,id=>row.records[id],undefined,TIMELINE_GROUP_CAP_REFS).map(group=>({group_id:group.group_id,size:group.refs.length})),row.expected)
})
