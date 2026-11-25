import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm,realpath,readFile,writeFile,readdir} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {z} from 'zod'
import {createExperienceHost,type ExperienceHostOptions} from '../src/experience/host.js'
import {resolveTimelineTime} from '../src/personal-agent/timeline-time.js'

const replySchema=z.object({ok:z.boolean(),error:z.string().optional(),data:z.unknown().optional()})
type Messages = Parameters<ExperienceHostOptions['complete']>[0]

test('isolated experience uses host life persistence and retains multi-turn history',async()=>{
 const directory=await mkdtemp(join(await realpath(tmpdir()),'experience-host-'))
 const calls:Messages[]=[]
 const options={path:join(directory,'personal.json'),personaId:'sample',name:'Sample',sourceVersion:'a'.repeat(64),records:[{id:'sample:1',source_id:'sample',kind:'mail',text:'Sample evidence',observed_at:'2026-01-01T00:00:00Z'}],memory:[{key:'sample',text:'Sample memory',kind:'fact',source:'sample:1',quote:'Sample'}],profile:{occupation:'Research'},snapshot:{source_version:'a'.repeat(64),profile:[{title:'Profile',text:'Sample profile',refs:['sample:1']}],timeline:[{title:'Sample event',summary:'Sample summary',refs:['sample:1']}]},complete:(messages:Messages)=>{calls.push(messages);return Promise.resolve('Sample reply')},refresh:()=>Promise.resolve({profile:[{title:'Updated',text:'New profile',refs:['sample:1']}],timeline:[]}),emit:()=>undefined}
 let host=await createExperienceHost(options)
 try{
  assert.equal(host.snapshot().profile_preparation.draft.work[0]!.text,'Sample profile')
  assert.equal(host.snapshot().memory.entries[0]!.content,'Sample memory')
  assert.equal(host.snapshot().memory.entries[0]!.source_refs[0]!.ref,'sample:1')
  const result=replySchema.parse(await host.command({type:'personal.command',request_id:'new',method:'life.mutate',params:{op:'create',kind:'todo',title:'Sample todo'}}))
  assert.equal(result.ok,true)
  const todo=host.snapshot().life.todos[0]!
  await host.command({type:'personal.command',request_id:'done',method:'life.mutate',params:{op:'update',kind:'todo',id:todo.id,expected_version:todo.version,status:'done'}})
  await host.input('chat:main','First','one');await host.wait('chat:main')
  await host.input('chat:main','Second','two');await host.wait('chat:main')
  assert.ok(calls[1]!.some(message=>message.content==='First'))
  await host.command({type:'personal.command',request_id:'refresh',method:'profile.refresh',params:{}})
  assert.equal(z.object({source_version:z.string()}).parse(JSON.parse(await readFile(options.path+'.experience.json','utf8'))).source_version,options.sourceVersion)
  await host.close();host=await createExperienceHost(options)
  assert.equal(host.snapshot().life.todos[0]!.status,'done')
  assert.equal(host.snapshot().conversations.messages.length,4)
  assert.equal(host.snapshot().profile_preparation.draft.work[0]!.text,'New profile')
  const discussed=replySchema.parse(await host.command({type:'personal.command',request_id:'discuss',method:'conversations.discuss',params:{text:'Review this completed action',references:[{kind:'todo',id:todo.id,version:2}]}}))
  assert.equal(discussed.ok,false);assert.equal(discussed.error,'stale_reference')
  await host.command({type:'personal.command',request_id:'reopen',method:'life.mutate',params:{op:'update',kind:'todo',id:todo.id,expected_version:2,status:'open'}})
  const nextDiscussion=replySchema.parse(await host.command({type:'personal.command',request_id:'discuss-open',method:'conversations.discuss',params:{text:'Plan this action',references:[{kind:'todo',id:todo.id,version:3}]}}))
  assert.equal(nextDiscussion.ok,true);await host.wait('chat:main')
  const source=await host.command({type:'personal.command',request_id:'read',method:'source.read',params:{id:'sample:1'}})
  assert.equal(z.object({data:z.object({text:z.string()})}).parse(source).data.text,'Sample evidence')
 }finally{await host.close();await rm(directory,{recursive:true,force:true})}
})

function sampleOptions(path:string,version='a'.repeat(64),id='sample:1'){
 return {path,personaId:'sample',name:'Sample',sourceVersion:version,records:[{id,source_id:'sample',kind:'mail',text:'Current source '+version[0],observed_at:'2026-01-01T00:00:00Z'}],memory:[],profile:{},snapshot:{source_version:version,profile:[{title:'Baseline',text:'Baseline '+version[0],refs:[id]}],timeline:[{title:'Current event',summary:'Current summary',refs:[id]}]},complete:()=> Promise.resolve('Sample reply'),refresh:()=>Promise.resolve({profile:[],timeline:[]}),emit:()=>undefined}
}
test('structured Timeline details survive refresh and restart and reject ungrounded nested references',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'experience-details-'))
 const base=sampleOptions(join(root,'personal.json'))
 const details={kind:'attention',category:'Delivery',why_now:'Review is pending',status_label:'Blocked',facts:[{label:'Dependency',tone:'warning',text:'Review is pending',quote:'Current source a',ref:'sample:1'}],people:[],next_steps:[{title:'Ask for review',detail:'Confirm the pending review before delivery'}],uncertainty:'No later confirmation',temporal:{kind:'unknown',dates:[]},actions:[{kind:'draft',label:'Draft review request'}],question:{text:'Is the review still blocking delivery?',options:[{label:'Still blocking'},{label:'Resolved'}]},closing:'Review wrapped up'}
 let timeline=[{...base.snapshot.timeline[0]!,...details}]
 const options={...base,refresh:()=>Promise.resolve({profile:[],timeline})}
 let host=await createExperienceHost(options)
 try{
  const refresh=()=>host.command({type:'personal.command',request_id:'refresh',method:'timeline.refresh',params:{}})
  await refresh()
  const card=host.snapshot().timeline.cards[0]!
  assert.equal(card.kind,'attention');assert.equal(card.status_label,'Blocked');assert.equal(card.category,'Delivery')
  assert.equal(card.facts?.[0]?.text,'Review is pending');assert.equal(card.next_steps?.[0]?.title,'Ask for review')
  assert.equal(card.uncertainty,'No later confirmation');assert.equal(card.actions[0]?.label,'Draft review request');assert.equal((card as {question?:{text:string}}).question?.text,'Is the review still blocking delivery?','persona projections keep a valid question');assert.equal((card as {closing?:string}).closing,'Review wrapped up')
  await host.close();host=await createExperienceHost(options)
  assert.deepEqual(host.snapshot().timeline.cards[0],card)
  timeline=[{...timeline[0]!,facts:[{...details.facts[0]!,ref:'missing'}]}]
  await assert.rejects(refresh(),/experience_reference_invalid/)
  assert.deepEqual(host.snapshot().timeline.cards[0],card)
  // A fact quote follows the main timeline rule: a mismatched quote is removed and the fact stays; a fact without one is valid.
  timeline=[{...timeline[0]!,facts:[{...details.facts[0]!,quote:'Invented quote'},{label:'',tone:'neutral',text:'No quote here',ref:'sample:1'} as typeof details.facts[0]]}]
  await refresh()
  assert.deepEqual(host.snapshot().timeline.cards[0]!.facts?.map(fact=>[fact.text,fact.quote]),[['Review is pending',undefined],['No quote here',undefined]])
  // People quotes and date claims stay strict.
  timeline=[{...timeline[0]!,people:[{name:'Sample',quote:'Invented quote',ref:'sample:1'}]} as typeof timeline[0]]
  await assert.rejects(refresh(),/experience_reference_invalid/)
  timeline=[{...details,...base.snapshot.timeline[0]!,temporal:{kind:'deadline',dates:[{role:'deadline',date:'2026-10-10',ref:'sample:1',quote:'Invented quote'}]}} as typeof timeline[0]]
  await assert.rejects(refresh(),/experience_reference_invalid/)
 }finally{await host.close();await rm(root,{recursive:true,force:true})}
})
test('source upgrades and malformed saved projections recover the bundled baseline without losing old bytes',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'experience-upgrade-')),path=join(root,'personal.json'),file=path+'.experience.json'
 try{
  for(const [bytes,id] of [[JSON.stringify({source_version:'a'.repeat(64),profile:[{title:'Old',text:'Old profile',refs:['sample:1']}],timeline:[]}),'sample:1'],[JSON.stringify({source_version:'a'.repeat(64),profile:[{title:'Old',text:'Old profile',refs:['retired']}],timeline:[]}),'sample:2'],['{broken','sample:3']] as const){
   await writeFile(file,bytes,{mode:0o600})
   const host=await createExperienceHost(sampleOptions(path,'b'.repeat(64),id))
   try{assert.equal(host.snapshot().profile_preparation.draft.work[0]!.text,'Baseline b')}finally{await host.close()}
   assert.ok((await readdir(root)).some(name=>name.startsWith('personal.json.experience.json.recovery-')))
   const backups=await Promise.all((await readdir(root)).filter(name=>name.startsWith('personal.json.experience.json.recovery-')).map(name=>readFile(join(root,name),'utf8')))
   assert.ok(backups.includes(bytes))
  }
  const mismatched=sampleOptions(path);mismatched.snapshot.source_version='c'.repeat(64)
  await assert.rejects(createExperienceHost(mismatched),/experience_source_version_mismatch/)
 }finally{await rm(root,{recursive:true,force:true})}
})
test('chat retains source text and attribution without oversized ingestion metadata',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'experience-context-')),calls:Messages[]=[]
 const base=sampleOptions(join(root,'personal.json'))
 const host=await createExperienceHost({...base,records:[{...base.records[0]!,metadata:{sender_name:'Sample Author',thread_id:'thread-1',ingestion_log:'x'.repeat(140000)}}],complete:(messages:Messages)=>{calls.push(messages);return Promise.resolve('Grounded reply')}})
 try{
  await host.input('chat:main','What is the latest?','context');await host.wait('chat:main')
  assert.equal(calls.length,1)
  assert.ok(calls[0]![0]!.content.includes('Current source a'));assert.ok(calls[0]![0]!.content.includes('Sample Author'));assert.ok(calls[0]![0]!.content.includes('thread-1'))
  assert.equal(calls[0]![0]!.content.includes('ingestion_log'),false)
  assert.ok(host.snapshot().conversations.messages.some(message=>message.text==='Grounded reply'))
 }finally{await host.close();await rm(root,{recursive:true,force:true})}
})
test('displayed Timeline card discussion and draft use exact versioned source context',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'experience-timeline-')),calls:Messages[]=[]
 const options={...sampleOptions(join(root,'personal.json')),complete:(messages:Messages)=>{calls.push(messages);return Promise.resolve('Grounded sample reply')}}
 const host=await createExperienceHost(options)
 try{
  const card=host.snapshot().timeline.cards[0]!
  const request={type:'personal.command',request_id:'timeline-discuss',method:'conversations.discuss',params:{text:'Discuss this event',references:[{kind:'timeline',id:card.id,version:String(card.version)}]}}
  const result=replySchema.parse(await host.command(request));assert.equal(result.ok,true,JSON.stringify(result));await host.wait('chat:main')
  assert.ok(calls[0]![0]!.content.includes('Current event'));assert.ok(calls[0]![0]!.content.includes('referenced_material'))
  const started=replySchema.parse(await host.command({...request,request_id:'timeline-draft',method:'conversations.start',params:{...request.params,title:'Draft',references:[{kind:'timeline',id:card.id,version:String(card.version),interaction:'draft'}]}}))
  assert.equal(started.ok,true,JSON.stringify(started));await host.wait(z.object({data:z.object({conversation_id:z.string()})}).parse(started).data.conversation_id)
  const stale=replySchema.parse(await host.command({...request,request_id:'stale-timeline',params:{...request.params,references:[{kind:'timeline',id:card.id,version:'retired'}]}}))
  assert.equal(stale.ok,false);assert.equal(stale.error,'stale_reference')
  assert.ok(host.snapshot().timeline.cards[0]!.actions.length>=2)
 }finally{await host.close();await rm(root,{recursive:true,force:true})}
})

test('gateway timeline time survives projection, discussion, refresh versioning and restart while legacy snapshots still load',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'experience-time-')),calls:Messages[]=[]
 const base=sampleOptions(join(root,'personal.json'))
 const records=[{...base.records[0]!,text:'Deadline 2026-01-10. Meeting 2026-01-12. Revised deadline 2026-01-13.'}]
 const resolve=(kind:'deadline'|'scheduled',date:string)=>resolveTimelineTime({kind,dates:[{role:kind,date,ref:'sample:1',quote:records[0]!.text}]},records,{local_date:'2026-01-20',timezone:'UTC'})!
 const due=resolve('deadline','2026-01-10'),scheduled=resolve('scheduled','2026-01-12')
 assert.equal(due.due_on,'2026-01-10');assert.equal(scheduled.scheduled_on,'2026-01-12')
 assert.notEqual(due.anchor_date,due.last_reported_on);assert.notEqual(scheduled.anchor_date,scheduled.last_reported_on)
 let timeline=[{title:'Deadline',summary:'Sample deadline',refs:['sample:1'],time:due},{title:'Meeting',summary:'Sample meeting',refs:['sample:1'],time:scheduled}]
 const options={...base,records,refresh:()=>Promise.resolve({profile:[],timeline}),complete:(messages:Messages)=>{calls.push(messages);return Promise.resolve('Grounded sample reply')}}
 let host=await createExperienceHost(options)
 const refresh=()=>host.command({type:'personal.command',request_id:'time-refresh',method:'timeline.refresh',params:{}})
 try{
  assert.deepEqual(host.snapshot().timeline.cards[0]!.time,{as_of:'2026-01-01',kind:'event',last_reported_on:'2026-01-01'})
  await refresh()
  const cards=host.snapshot().timeline.cards
  assert.deepEqual(cards.map(card=>card.time),[due,scheduled])
  for(const [index,card] of cards.entries()){
   const result=replySchema.parse(await host.command({type:'personal.command',request_id:'time-discuss-'+index,method:'conversations.discuss',params:{text:'Discuss the actual date',references:[{kind:'timeline',id:card.id,version:card.version}]}}))
   assert.equal(result.ok,true,JSON.stringify(result));await host.wait('chat:main')
   const system=z.object({referenced_material:z.object({text:z.string()})}).parse(JSON.parse(calls[index]![0]!.content.split('\n')[1]!))
   assert.deepEqual(z.object({card:z.object({time:z.unknown()})}).parse(JSON.parse(system.referenced_material.text)).card.time,card.time)
  }
  timeline=[{...timeline[0]!,time:resolve('deadline','2026-01-13')},timeline[1]!]
  await refresh()
  const changed=host.snapshot().timeline.cards
  assert.notEqual(changed[0]!.version,cards[0]!.version)
  assert.equal(changed[1]!.version,cards[1]!.version)
  const stale=replySchema.parse(await host.command({type:'personal.command',request_id:'stale-time',method:'conversations.discuss',params:{text:'Discuss old date',references:[{kind:'timeline',id:cards[0]!.id,version:cards[0]!.version}]}}))
  assert.equal(stale.ok,false);assert.equal(stale.error,'stale_reference')
  const saved=z.object({source_version:z.string(),timeline:z.array(z.object({time:z.unknown()}))}).parse(JSON.parse(await readFile(options.path+'.experience.json','utf8')))
  assert.equal(saved.source_version,options.sourceVersion);assert.deepEqual(saved.timeline.map(row=>row.time),timeline.map(row=>row.time))
  await host.close();host=await createExperienceHost(options)
  assert.deepEqual(host.snapshot().timeline.cards.map(card=>({time:card.time,version:card.version})),changed.map(card=>({time:card.time,version:card.version})))
 }finally{await host.close();await rm(root,{recursive:true,force:true})}
})
