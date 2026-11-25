import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {resolve as resolvePath} from 'node:path'
import {resolveTimelineTime,resolveTimelineTimeDetailed,effectiveTimelineAnchor,quoteDates,quoteDatesInText,messageDate,hasDateExpression,modelTemporalSchema,temporalSchema} from '../src/personal-agent/timeline-time.js'
interface FixtureCase {name:string;text?:string;quote:string;observed_at:string;timezone:string;source_kind:string;message_date:string|null;dates:string[];claim?:{role:'occurred'|'started'|'deadline'|'scheduled';date:string}}
const context={local_date:'2026-10-17',timezone:'Asia/Shanghai'}
const source={id:'m',kind:'im',observed_at:'2026-10-12T18:00:00Z',text:'10月12日完成验收。10月10日开始，10月20日交付。'}
const resolve=(temporal:Parameters<typeof resolveTimelineTime>[0],sources=[source])=>resolveTimelineTime(temporal,sources,context)
test('old discussion is anchored to source local date, not synthesis date or touched background file',()=>{
 const time=resolve({kind:'synthesis',dates:[]},[source,{id:'f',kind:'file',observed_at:'2026-10-17T09:00:00Z',text:'background'}])!
 assert.equal(time.anchor_date,'2026-10-13');assert.equal(time.anchor_basis,'reported');assert.equal(time.evidence_to,'2026-10-13');assert.equal(time.as_of,'2026-10-17')
})
test('occurrence and deadline come from dated quotes; ongoing duration stops at last report',()=>{
 const dates=[{role:'occurred' as const,date:'2026-10-12',ref:'m',quote:'10月12日完成验收'}]
 assert.equal(resolve({kind:'event',dates})!.anchor_date,'2026-10-12')
 const due=resolve({kind:'deadline',dates:[{role:'deadline',date:'2026-10-20',ref:'m',quote:'10月20日交付'}]})!
 assert.equal(due.anchor_date,'2026-10-13');assert.equal(due.anchor_basis,'reported');assert.equal(due.due_on,'2026-10-20');assert.equal(due.last_reported_on,'2026-10-13')
 const ongoing=resolve({kind:'ongoing',dates:[{role:'started',date:'2026-10-10',ref:'m',quote:'10月10日开始'}]})!
 assert.equal(ongoing.started_on,'2026-10-10');assert.equal(ongoing.anchor_date,'2026-10-13')
})
test('an unsupported, contradictory, impossible or future date claim is dropped alone and the card falls back to its reported anchor',()=>{
 for(const date of ['2026-10-17','2025-10-12','2026-02-30','2027-10-12']){
  const detailed=resolveTimelineTimeDetailed({kind:'event',dates:[{role:'occurred',date,ref:'m',quote:'10月12日完成验收'}]},[source],context)!
  assert.equal(detailed.dropped,1,date);assert.deepEqual(detailed.temporal.dates,[]);assert.equal(detailed.time.occurred_on,null)
  assert.equal(detailed.time.anchor_basis,'reported');assert.equal(detailed.time.anchor_date,'2026-10-13')
 }
 // A date claim citing an input that is not there is an invented reference: the card itself is rejected.
 assert.equal(resolve({kind:'event',dates:[{role:'occurred',date:'2026-10-12',ref:'other',quote:'10月12日完成验收'}]}),null)
 // A deadline whose date cannot be verified keeps the card as an ongoing matter at its report.
 for(const dates of [[],[{role:'deadline' as const,date:'2026-10-21',ref:'m',quote:'10月20日交付'}]]){
  const detailed=resolveTimelineTimeDetailed({kind:'deadline',dates},[source],context)!
  assert.equal(detailed.time.kind,'ongoing');assert.equal(detailed.time.due_on,null);assert.equal(detailed.time.anchor_basis,'reported');assert.equal(detailed.time.anchor_date,'2026-10-13');assert.equal(detailed.temporal.kind,'ongoing')
 }
 // One bad claim does not take the verified one down with it.
 const mixed=resolveTimelineTimeDetailed({kind:'deadline',dates:[{role:'started',date:'2026-10-09',ref:'m',quote:'10月10日开始'},{role:'deadline',date:'2026-10-20',ref:'m',quote:'10月20日交付'}]},[source],context)!
 assert.equal(mixed.dropped,1);assert.equal(mixed.time.started_on,null);assert.equal(mixed.time.due_on,'2026-10-20');assert.equal(mixed.time.kind,'deadline')
 // A duplicated role keeps the first verified claim.
 const twice=resolveTimelineTimeDetailed({kind:'event',dates:[{role:'occurred',date:'2026-10-12',ref:'m',quote:'10月12日完成验收'},{role:'occurred',date:'2026-10-10',ref:'m',quote:'10月10日开始'}]},[source],context)!
 assert.equal(twice.dropped,1);assert.equal(twice.time.occurred_on,'2026-10-12')
 // A start after the occurrence contradicts it: the start claim goes, the occurrence stays.
 const late=resolveTimelineTimeDetailed({kind:'event',dates:[{role:'occurred',date:'2026-10-10',ref:'m',quote:'10月10日开始'},{role:'started',date:'2026-10-12',ref:'m',quote:'10月12日完成验收'}]},[source],context)!
 assert.equal(late.dropped,1);assert.equal(late.time.occurred_on,'2026-10-10');assert.equal(late.time.started_on,null)
})

test('shared date fixture: every quote supports exactly the documented dates',()=>{
 const fixture=JSON.parse(readFileSync(resolvePath(import.meta.dirname,import.meta.dirname.includes('/dist/')?'../../..':'../..','tests/fixtures/personal-agent/v1/contract/dates.json'),'utf8')) as {cases:FixtureCase[];strict_cases:FixtureCase[];pending_cases:unknown[]}
 assert.ok(fixture.cases.length>=30)
 assert.ok(fixture.strict_cases.length>=18);assert.deepEqual(fixture.pending_cases,[],'every known misreading is fixed')
 for(const item of [...fixture.cases,...fixture.strict_cases]){
  const input={id:'q',kind:item.source_kind,observed_at:item.observed_at,text:item.text??item.quote}
  assert.equal(messageDate(input,item.timezone),item.message_date,item.name)
  // The quote is checked at its place in the whole cited text; a quote that is the whole text reads the same either way.
  assert.deepEqual(quoteDatesInText(input.text,item.quote,input,item.timezone),item.dates,item.name)
  if(!item.text)assert.deepEqual(quoteDates(item.quote,input,item.timezone),item.dates,item.name)
  // The occurred-date exemption recognizes exactly the quotes that carry a date expression for a message.
  if(item.message_date&&item.dates.length&&!item.text)assert.equal(hasDateExpression(item.quote),true,item.name)
  if(item.claim){
   // The model may write a day that does not exist: parsing keeps the card, the host drops only that claim and counts it.
   const temporal={kind:item.claim.role==='deadline'?'deadline' as const:'event' as const,dates:[{...item.claim,ref:'q',quote:item.quote}]}
   assert.equal(modelTemporalSchema.safeParse(temporal).success,true,item.name);assert.equal(temporalSchema.safeParse(temporal).success,false,'stored time stays strict')
   const resolved=resolveTimelineTimeDetailed(temporal,[input],{local_date:item.message_date!,timezone:item.timezone})!
   assert.equal(resolved.dropped,1,item.name);assert.deepEqual(resolved.temporal.dates,[]);assert.equal(resolved.time.kind,'ongoing');assert.equal(resolved.time.anchor_basis,'reported')
  }
 }
 assert.equal(hasDateExpression('明确交互以提问为入口'),false);assert.equal(hasDateExpression('v1.2 已发布'),false)
})

test('a claim quoting a fragment of a longer date expression is dropped at its place in the source',()=>{
 const ctx={local_date:'2026-11-23',timezone:'Asia/Shanghai'}
 const msg={id:'m',kind:'im',observed_at:'2026-11-23T02:00:00Z',text:'下下周一上线，下周一至周五集中测试，坐13号线过去'}
 for(const [quote,date] of [['下周一','2026-11-30'],['周五','2026-11-27'],['周五','2026-12-04'],['3号','2026-12-03']] as const){
  const resolved=resolveTimelineTimeDetailed({kind:'scheduled',dates:[{role:'scheduled',date,ref:'m',quote}]},[msg],ctx)!
  assert.equal(resolved.dropped,1,quote+' '+date);assert.equal(resolved.time.scheduled_on,null)
 }
 const kept=resolveTimelineTimeDetailed({kind:'scheduled',dates:[{role:'scheduled',date:'2026-12-07',ref:'m',quote:'下下周一上线'}]},[msg],ctx)!
 assert.equal(kept.dropped,0);assert.equal(kept.time.scheduled_on,'2026-12-07')
})

test('weekday, N-hao and English claims resolve through the card, and the plain message-day occurrence exemption knows them',()=>{
 const msg={id:'m',kind:'im',observed_at:'2026-11-23T02:00:00Z',text:'下周三前提交，周五 demo，大后天先联调'}
 const ctx={local_date:'2026-11-23',timezone:'Asia/Shanghai'}
 const due=resolveTimelineTime({kind:'deadline',dates:[{role:'deadline',date:'2026-12-02',ref:'m',quote:'下周三前提交'},{role:'scheduled',date:'2026-11-26',ref:'m',quote:'大后天先联调'}]},[msg],ctx)!
 assert.equal(due.due_on,'2026-12-02');assert.equal(due.scheduled_on,'2026-11-26')
 // 大后天 is +3: claiming +2 is dropped.
 assert.equal(resolveTimelineTimeDetailed({kind:'scheduled',dates:[{role:'scheduled',date:'2026-11-25',ref:'m',quote:'大后天先联调'}]},[msg],ctx)!.dropped,1)
 // An occurred claim equal to the message day is only exempt when the quote has no date expression of its own.
 const today={id:'t',kind:'im',observed_at:'2026-11-27T02:00:00Z',text:'周五 demo 已完成'}
 assert.equal(resolveTimelineTimeDetailed({kind:'event',dates:[{role:'occurred',date:'2026-11-27',ref:'t',quote:'周五 demo 已完成'}]},[today],{local_date:'2026-11-27',timezone:'Asia/Shanghai'})!.time.occurred_on,'2026-11-27')
})
test('file modification and collection time are not event timestamps; background is excluded',()=>{
 const files=[{...source,kind:'file'}]
 assert.equal(resolve({kind:'unknown',dates:[]},files)!.anchor_date,null)
 assert.equal(resolve({kind:'background',dates:[]}),null)
 assert.equal(resolve({kind:'event',dates:[]})!.anchor_basis,'reported')
})
test('relative dates use the message day and timezone; explicit calendar dates may come from documents',()=>{
 const msg={...source,text:'昨天验收，明天交付。'}
 assert.equal(resolve({kind:'event',dates:[{role:'occurred',date:'2026-10-12',ref:'m',quote:'昨天验收'}]},[msg])!.occurred_on,'2026-10-12')
 assert.equal(resolve({kind:'deadline',dates:[{role:'deadline',date:'2026-10-14',ref:'m',quote:'明天交付'}]},[msg])!.due_on,'2026-10-14')
 const doc={...source,kind:'file',text:'2026-11-02 发布'}
 assert.equal(resolve({kind:'deadline',dates:[{role:'deadline',date:'2026-11-02',ref:'m',quote:doc.text}]},[doc])!.due_on,'2026-11-02')
 assert.equal(resolve({kind:'event',dates:[{role:'occurred',date:'2026-10-12',ref:'m',quote:'昨天验收'}]},[{...msg,kind:'file'}])!.occurred_on,null,'a document has no message day for relative words: the claim is dropped, the card stays')
})

test('a future appointment is placed at its report while keeping its planned date',()=>{
 const inputs=[{...source,text:'2026-10-20 项目讨论会'}]
 const time=resolve({kind:'scheduled',dates:[{role:'scheduled',date:'2026-10-20',ref:'m',quote:inputs[0]!.text}]},inputs)!
 assert.equal(time.anchor_date,'2026-10-13');assert.equal(time.anchor_basis,'reported');assert.equal(time.scheduled_on,'2026-10-20');assert.equal(time.due_on,null)
})

test('message date mistakenly supplied as occurrence falls back to reported time without inventing an event date',()=>{
 const source={id:'message',kind:'im',text:'明确交互以提问为入口',observed_at:'2026-10-13T01:00:00Z'}
 const time=resolveTimelineTime({kind:'event',dates:[{role:'occurred',date:'2026-10-13',ref:source.id,quote:source.text}]},[source],{local_date:'2026-10-17',timezone:'Asia/Shanghai'})
 assert.equal(time?.anchor_date,'2026-10-13');assert.equal(time?.anchor_basis,'reported');assert.equal(time?.occurred_on,null)
 assert.equal(resolveTimelineTime({kind:'event',dates:[{role:'occurred',date:'2026-10-16',ref:source.id,quote:source.text}]},[source],{local_date:'2026-10-17',timezone:'Asia/Shanghai'})!.occurred_on,null)
})


test('future mail schedules and deadlines use report placement without changing activity or evidence dates',()=>{
 for(const [kind,planned] of [['scheduled','2026-12-11'],['deadline','2026-11-24']] as const){
  const mail={id:'mail',kind:'mail',observed_at:'2026-10-28T01:00:00Z',text:planned+' 活动'}
  const time=resolveTimelineTime({kind,dates:[{role:kind,date:planned,ref:mail.id,quote:mail.text}]},[mail],{local_date:'2026-11-02',timezone:'Asia/Shanghai'})!
  assert.equal(time.kind,kind);assert.equal(time.anchor_basis,'reported');assert.equal(time.anchor_date,'2026-10-28')
  assert.equal(time.due_on,kind==='deadline'?planned:null);assert.equal(time.scheduled_on,kind==='scheduled'?planned:null)
  assert.equal(time.last_reported_on,'2026-10-28');assert.equal(time.evidence_from,'2026-10-28');assert.equal(time.evidence_to,'2026-10-28')
 }
})

test('past dates keep their activity anchor; future undated plans use synthesis placement without changing the deadline',()=>{
 for(const kind of ['deadline','scheduled'] as const)for(const planned of ['2026-11-01','2026-11-02','2026-11-24']){
  for(const sourceKind of ['mail','file']){
   const source={id:'source',kind:sourceKind,observed_at:'2026-10-28T01:00:00Z',text:planned+' 活动'}
   const time=resolveTimelineTime({kind,dates:[{role:kind,date:planned,ref:source.id,quote:source.text}]},[source],{local_date:'2026-11-02',timezone:'Asia/Shanghai'})!
   const clamp=planned>'2026-11-02'
   assert.equal(time.anchor_basis,clamp?'reported':kind);assert.equal(time.anchor_date,clamp?(sourceKind==='mail'?'2026-10-28':'2026-11-02'):planned)
   if(sourceKind==='file')assert.equal(time.last_reported_on,null)
  }
 }
})

test('effectiveTimelineAnchor clamps legacy cards using saved as_of, not the wall clock',()=>{
 const time={anchor_date:'2026-12-11',anchor_basis:'scheduled' as const,due_on:null,scheduled_on:'2026-12-11',last_reported_on:'2026-10-28',as_of:'2026-11-02'}
 assert.deepEqual(effectiveTimelineAnchor(time),{anchor_date:'2026-10-28',anchor_basis:'reported'})
 assert.deepEqual(effectiveTimelineAnchor({...time,anchor_basis:'deadline',due_on:'2026-11-24'}),{anchor_date:'2026-10-28',anchor_basis:'reported'})
 assert.deepEqual(effectiveTimelineAnchor({...time,as_of:'2026-12-11'}),{anchor_date:'2026-12-11',anchor_basis:'scheduled'})
 assert.deepEqual(effectiveTimelineAnchor({...time,last_reported_on:null}),{anchor_date:'2026-11-02',anchor_basis:'reported'})
 assert.equal(time.anchor_date,'2026-12-11','the saved object remains untouched')
})
