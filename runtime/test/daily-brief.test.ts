import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {briefForSlot,dailyBriefSettings,isQuietTime} from '../src/personal-agent/daily-brief.js'
import {dueDigestSlots} from '../src/personal-agent/arbitration.js'
import {initialState,PersonalStore} from '../src/personal-agent/store.js'
import type {PersonalSettings} from '../src/personal-agent/contracts.js'

const settings={discovery_enabled:true,discovery_interval_minutes:30,timezone:'Asia/Shanghai',briefing_outlook_enabled:true}
/** Briefs follow the digest slots: the brief of each due morning or evening slot that has one. */
const briefs=(input:PersonalSettings,now:Date,claimed:Iterable<string>=[])=>dueDigestSlots(input,now,claimed).flatMap(slot=>{const brief=briefForSlot(input,slot);return brief?[brief]:[]})
test('the outlook is on and the review off by default; briefs follow the digest slots: local dates, weekdays and the slot window are respected',()=>{
 const unset={discovery_enabled:true,discovery_interval_minutes:30,timezone:'Asia/Shanghai'}
 assert.deepEqual([dailyBriefSettings(unset).briefing_outlook_enabled,dailyBriefSettings(unset).briefing_review_enabled,dailyBriefSettings(unset).briefing_weekdays],[true,false,[1,2,3,4,5]])
 assert.equal(briefs(unset,new Date('2026-09-14T00:30:00Z'))[0]?.kind,'outlook','on by default')
 assert.deepEqual(briefs(unset,new Date('2026-09-14T10:30:00Z')),[],'the review stays off by default')
 assert.deepEqual(briefs({...unset,briefing_outlook_enabled:false},new Date('2026-09-14T00:30:00Z')),[],'switched off explicitly')
 const due=briefs(settings,new Date('2026-09-14T00:30:00Z'))
 assert.equal(briefs({...settings,discovery_enabled:false},new Date('2026-09-14T00:30:00Z')).length,1,'discovery does not switch the brief')
 assert.equal(due[0]?.local_date,'2026-09-14');assert.equal(due[0]?.kind,'outlook');assert.equal(due[0]?.dedupe_key,'brief:Asia/Shanghai:2026-09-14:outlook')
 assert.deepEqual(briefs(settings,new Date('2026-09-13T00:30:00Z')),[],'Sunday is not a brief weekday')
 assert.equal(briefs(settings,new Date('2026-09-14T01:29:00Z')).length,1,'within the slot window')
 assert.deepEqual(briefs(settings,new Date('2026-09-14T01:31:00Z')),[],'past the slot window')
 assert.deepEqual(dueDigestSlots(settings,new Date('2026-09-14T05:30:00Z'),[]).map(slot=>briefForSlot(settings,slot)),[null],'the afternoon slot has no brief')
 assert.equal(briefs({...settings,timezone:'America/Los_Angeles'},new Date('2026-09-14T15:30:00Z'))[0]?.local_date,'2026-09-14')
 assert.equal(briefs({...settings,timezone:'Pacific/Kiritimati'},new Date('2026-09-13T18:30:00Z'))[0]?.local_date,'2026-09-14')
})
test('quiet hours span midnight and DST slots never duplicate or invent a missing time',()=>{
 assert.equal(isQuietTime(settings,new Date('2026-09-14T15:00:00Z')),true)
 assert.equal(isQuietTime(settings,new Date('2026-09-14T23:59:00Z')),true)
 assert.equal(isQuietTime(settings,new Date('2026-09-15T00:00:00Z')),false)
 const dst={...settings,timezone:'America/New_York',briefing_weekdays:[7],briefing_outlook_time:'02:30',quiet_start:'00:00',quiet_end:'00:00'}
 assert.deepEqual(briefs(dst,new Date('2026-03-08T07:30:00Z')),[])
 const fall={...dst,briefing_outlook_time:'01:30'}
 const first=briefs(fall,new Date('2026-11-01T05:35:00Z')),again=briefs(fall,new Date('2026-11-01T06:35:00Z'))
 assert.equal(first.length,1)
 assert.deepEqual(again.map(brief=>brief.dedupe_key),first.map(brief=>brief.dedupe_key),'the repeated 01:30 folds into the same brief key')
 assert.deepEqual(briefs(fall,new Date('2026-11-01T06:35:00Z'),dueDigestSlots(fall,new Date('2026-11-01T05:35:00Z'),[]).map(slot=>slot.dedupe_key)),[],'and into the same slot key')
})
test('durable briefing claim survives restart independently from proposal dedupe',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-brief-'))
 try {
 const path=join(dir,'state.json'),now=new Date('2026-09-14T00:30:00Z'),state=initialState()
 state.settings=settings
 const [slot]=dueDigestSlots(settings,now,state.dedupe),due=briefForSlot(settings,slot!);assert.ok(due)
 state.dedupe.push(slot!.dedupe_key,due.dedupe_key,'proposal-independent')
 await new PersonalStore(path).write(state)
 const reopened=await new PersonalStore(path).read()
 assert.deepEqual(dueDigestSlots(reopened.settings,now,reopened.dedupe),[]);assert.ok(reopened.dedupe.includes(due.dedupe_key))
 }finally{await rm(dir,{recursive:true,force:true})}
})

test('brief writer keeps empty distinct from malformed or failed model attempts',async()=>{
 const {GatewayPersonalWriter}=await import('../src/model/personal-writer.js')
 const snapshot={user_scope:'local',local_date:'2026-09-14',weekday:'Monday',timezone:'Asia/Shanghai',memory:[],evidence_refs:['allowed'],recent_delivery:[]}
 const slot={kind:'outlook' as const,local_date:snapshot.local_date,timezone:snapshot.timezone,scheduled_at:'2026-09-14T00:30:00Z',dedupe_key:'brief:test'}
 for(const text of ['null','not JSON',JSON.stringify({text:'invented',evidence_refs:['unknown'],memory_refs:[]})]){
  const writer=new GatewayPersonalWriter({model:'m',gateway:{async *stream(){/* preparation never streams */},complete:()=>Promise.resolve({text})}})
  if(text==='null')assert.equal(await writer.prepareBrief(snapshot,slot,new AbortController().signal),null)
  else await assert.rejects(writer.prepareBrief(snapshot,slot,new AbortController().signal))
 }
 const writer=new GatewayPersonalWriter({model:'m',gateway:{async *stream(){/* preparation never streams */},complete:()=>Promise.reject(Error('offline'))}})
 await assert.rejects(writer.prepareBrief(snapshot,slot,new AbortController().signal),/offline/)
})


test('brief schema is included in provider-visible prompt for JSON-object gateways',async()=>{
 const {GatewayPersonalWriter}=await import('../src/model/personal-writer.js')
 const writer=new GatewayPersonalWriter({model:'m',gateway:{async *stream(){/* preparation never streams */},complete:request=>{
  assert.match(request.system,/用中文撰写简报/);assert.match(request.system,/不写覆盖说明/);assert.match(request.system,/转换到 snapshot.timezone/);const body=JSON.parse(request.prompt) as {schema:unknown;snapshot:{memory:{evidence_refs?:string[]}[]}};assert.deepEqual(body.schema,request.jsonSchema);assert.ok(JSON.stringify(body.schema).includes('memory_refs'));assert.equal(body.snapshot.memory[0]?.evidence_refs,undefined);assert.ok(!request.prompt.includes('nested-not-approved'));assert.ok(!request.prompt.includes('chat:1'));return Promise.resolve({text:'null'})
 }}})
 await writer.prepareBrief({user_scope:'local',local_date:'2026-10-04',weekday:'Sunday',timezone:'Asia/Shanghai',memory:[{id:'m',version:1,content:'task',kind:'todo',origin:'stated',source_refs:[{type:'conversation',ref:'chat:1',observed_at:'2026-10-04T00:00:00Z'}],evidence_refs:['nested-not-approved'],observed_at:'2026-10-04T00:00:00Z',recorded_at:'2026-10-04T00:00:00Z',topic:'work',status:'active',corrected_to:null,confidence_note:null}],evidence_refs:['allowed'],recent_delivery:[]},{kind:'outlook',local_date:'2026-10-04',timezone:'Asia/Shanghai',scheduled_at:'2026-10-04T14:26:00Z',dedupe_key:'brief:test'},new AbortController().signal)
})

test('the brief writer is told to take in the cards and due todos, not to repeat what follows, and to name what it covered; covered passes through',async()=>{
 const {GatewayPersonalWriter}=await import('../src/model/personal-writer.js')
 const snapshot={user_scope:'local',local_date:'2026-09-14',weekday:'Monday',timezone:'Asia/Shanghai',memory:[],evidence_refs:['allowed'],recent_delivery:[]}
 const slot={kind:'outlook' as const,local_date:snapshot.local_date,timezone:snapshot.timezone,scheduled_at:'2026-09-14T00:30:00Z',dedupe_key:'brief:test'}
 const answer={text:'今天有两件事',evidence_refs:['allowed'],memory_refs:[],covered:{timeline_cards:['c1'],due_todos:['t1','unknown']}}
 let system='',schema=''
 const writer=new GatewayPersonalWriter({model:'m',gateway:{async *stream(){/* preparation never streams */},complete:request=>{system=request.system;schema=JSON.stringify(request.jsonSchema);return Promise.resolve({text:JSON.stringify(answer)})}}})
 const prepared=await writer.prepareBrief(snapshot,slot,new AbortController().signal)
 assert.match(system,/timeline_cards/);assert.match(system,/due_todos/);assert.match(system,/following/);assert.match(system,/逾期几天或今天到期/);assert.match(system,/covered\.timeline_cards 与 covered\.due_todos/)
 assert.ok(schema.includes('covered'))
 assert.deepEqual(prepared?.covered,answer.covered,'the writer passes covered through as given; the host drops ids it did not give')
 const proposal=new GatewayPersonalWriter({model:'m',gateway:{async *stream(){/* preparation never streams */},complete:request=>{assert.ok(!JSON.stringify(request.jsonSchema).includes('covered'));return Promise.resolve({text:JSON.stringify(answer)})}}})
 assert.equal(await proposal.prepareProposal(snapshot,{kind:'notify',summary:'A',why_now:'B',evidence_refs:['allowed'],memory_refs:[]},new AbortController().signal),null,'a proposal has no covered field')
})
