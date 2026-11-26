/* eslint-disable @typescript-eslint/require-await */
import {test} from 'node:test'
import assert from 'node:assert/strict'
import {assertAcceptable,evaluateCandidates,validateCandidate} from '../src/understanding/candidates.js'
import {understandingFixture} from './support/understanding-fixture.js'
test('one source projects into multiple life facets; offsets and stale acceptance are deterministic',()=>{
 const rows=understandingFixture();assert.deepEqual(rows.map(r=>r.candidate.kind),['goal','idea','profile'])
 for(const r of rows)assertAcceptable(r,r.source)
 const row=rows[0]!
 assert.throws(()=>assertAcceptable(row,{...row.source,version:2}),/stale/)
 const {id,...raw}=row.candidate;assert.ok(id)
 assert.throws(()=>validateCandidate(row.source,{...raw,span:{...raw.span,quote:'fabricated'}}),/span/)
})
test('typed attribution and modality gate proposals; importance cannot grant authority',async()=>{
 const rows=understandingFixture(),source=rows[0]!.source
 const result=await evaluateCandidates(source,rows.map(r=>r.candidate),async()=>Object.fromEntries(rows.map(r=>[r.candidate.id,{...r.decision,importance:'critical',attribution:'other'}])),new AbortController().signal)
 assert.ok(result.every(r=>r.status==='withheld'))
 assert.throws(()=>assertAcceptable({...result[0]!,status:'proposed'},source),/withheld/)
 await assert.rejects(evaluateCandidates(source,rows.map(r=>r.candidate),async()=>({}),new AbortController().signal),/incomplete/)
})
test('a transient judgement is withheld while useful and above stay proposed',async()=>{
 const rows=understandingFixture(),source=rows[0]!.source
 const judge=(importance:'transient'|'useful'|'lasting')=>async()=>Object.fromEntries(rows.map(r=>[r.candidate.id,{...r.decision,importance}]))
 const transient=await evaluateCandidates(source,rows.map(r=>r.candidate),judge('transient'),new AbortController().signal)
 assert.ok(transient.every(r=>r.status==='withheld'&&r.reasons.includes('transient_importance')))
 for(const level of ['useful','lasting'] as const){
  const kept=await evaluateCandidates(source,rows.map(r=>r.candidate),judge(level),new AbortController().signal)
  assert.ok(kept.every(r=>r.status==='proposed'&&!r.reasons.includes('transient_importance')))
 }
})
test('a transient judgement never blocks an explicit update of an existing object',async()=>{
 const source={id:'synthetic-transient-update',version:1,origin:'user' as const,text:'把日语第一课归档。',observed_at:'2026-09-21T15:30:00Z',timezone:'Asia/Shanghai'}
 const candidate=validateCandidate(source,{source_id:source.id,source_version:1,span:{start:0,end:source.text.length,quote:source.text},kind:'idea',text:'日语第一课',operation:'update',patch:{status:'archived'}})
 const result=await evaluateCandidates(source,[candidate],async()=>({[candidate.id]:{attribution:'user',modality:'request',support:'supported',importance:'transient',capture:'explicit'}}),new AbortController().signal)
 assert.equal(result[0]!.status,'proposed');assert.deepEqual(result[0]!.reasons,[])
})
test('correcting source text without version bump invalidates prior acceptance',()=>{
 const r=understandingFixture()[0]!
 assert.throws(()=>assertAcceptable(r,{...r.source,text:r.source.text+'更正：暂时不学了。'}),/stale/)
})

test('explicit status updates preserve verified current-source intent without permitting rejected records',async()=>{
 const source={id:'synthetic-update',version:1,origin:'user' as const,text:'把日语第一课改到明天。',observed_at:'2026-09-21T15:30:00Z',timezone:'Asia/Shanghai'}
 const candidate=validateCandidate(source,{source_id:source.id,source_version:1,span:{start:0,end:source.text.length,quote:source.text},kind:'idea',text:'日语第一课',operation:'update',patch:{status:'archived'}})
 const result=await evaluateCandidates(source,[candidate],async()=>({[candidate.id]:{attribution:'user',modality:'request',support:'supported',importance:'useful',capture:'explicit'}}),new AbortController().signal)
 assert.equal(result[0]!.status,'proposed');assertAcceptable(result[0]!,source)
 const {id,...raw}=candidate;assert.ok(id)
 assert.throws(()=>validateCandidate(source,{...raw,patch:{status:'made-up'}}))
 assert.throws(()=>validateCandidate(source,{...raw,operation:'record',patch:{status:'archived'}}),/candidate_update_operation_required/)
 assert.throws(()=>validateCandidate(source,{...raw,kind:'todo' as never}),'a todo candidate is no longer valid')
 assert.throws(()=>validateCandidate(source,{...raw,patch:{due:'2026-09-22'} as never}),'a due patch is no longer valid')
})
