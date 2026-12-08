import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm,realpath,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {OwnerGateCache,ownerGateView} from '../src/personal-agent/owner-gate.js'
import {RUN_HERE_FILE,OWNER_FILE,runsHere,timelineProfileAllows} from '../src/ledger-v2/background-owner.js'
import {TimelineBrief,type TimelineInput} from '../src/personal-agent/timeline-brief.js'

const names={phone:{name:'iPhone',model:'iPhone16,1'},mac:{name:'MacBook',model:'Mac'}}
const synced=(owner:string|null,runHere=false)=>({mode:'synced',device:'mac',members:['mac','phone'],owner:{preference:'auto',extraction:owner,all:owner},runHere})

test('the notice view appears only off the owner of a synced Space with other members',()=>{
 assert.deepEqual(ownerGateView(synced('phone'),names),{owner_name:'iPhone',run_here:false})
 assert.deepEqual(ownerGateView(synced(null,true),names),{owner_name:null,run_here:true})
 assert.equal(ownerGateView(synced('mac'),names),null,'the owner shows nothing')
 assert.equal(ownerGateView({mode:'local'},names),null)
 assert.equal(ownerGateView({...synced('phone'),members:['mac']},names),null,'a sole member owns everything')
})

test('the cached view refreshes when stale, reports only real changes, and toggles through the Space',async()=>{
 let status:Record<string,unknown>=synced('phone'),changes=0,clock=0;const requests:unknown[]=[]
 const cache=new OwnerGateCache(async input=>{requests.push(input);if(input.action==='run_here')status={...status,runHere:input.on};return status},()=>names,()=>{changes++},()=>clock)
 assert.equal(cache.view(),null,'nothing is known before the first answer')
 await cache.refresh()
 assert.deepEqual(cache.view(),{owner_name:'iPhone',run_here:false});assert.equal(changes,1)
 await cache.refresh();assert.equal(changes,1,'an unchanged answer pushes no snapshot')
 await cache.setRunHere(true)
 assert.deepEqual(cache.view(),{owner_name:'iPhone',run_here:true});assert.equal(changes,2)
 assert.deepEqual(requests.at(-1),{action:'run_here',on:true})
 const before=requests.length;cache.view();assert.equal(requests.length,before,'a fresh view does not ask again')
 clock+=61_000;cache.view();assert.equal(requests.length,before+1,'a stale view refreshes in the background')
})

test('updating here lets the Timeline and profile run without changing the owner decision',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'owner-gate-'))
 try{
  await writeFile(join(dir,OWNER_FILE),JSON.stringify({all:false,extraction:false,sole:false,at:Date.now()}))
  assert.equal(timelineProfileAllows(dir),false)
  await writeFile(join(dir,RUN_HERE_FILE),JSON.stringify({on:true}))
  assert.equal(runsHere(dir),true);assert.equal(timelineProfileAllows(dir),true)
  assert.equal(timelineProfileAllows(null),true,'a local-only Space always may')
 }finally{await rm(dir,{recursive:true,force:true})}
})

test('a paused desktop schedules no Timeline synthesis; a refresh the user asks for still runs',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'owner-gate-brief-'))
 const input:TimelineInput={id:'message',version:'v1',kind:'im',text:'Synthetic release finished',observed_at:'2026-10-17T01:00:00Z',relation:'participant'}
 let calls=0,allowed=false
 const brief=new TimelineBrief(join(dir,'timeline.json'),()=>{calls++;return Promise.resolve({cards:[]})},()=>undefined,{allowed:()=>allowed})
 try{
  await brief.open();brief.update([input],'2026-10-17','UTC')
  await brief.refresh({force:false});assert.equal(calls,0,'another device owns the work')
  allowed=true;await brief.refresh({force:false});assert.equal(calls,1)
  allowed=false;brief.update([input,{...input,id:'second'}],'2026-10-17','UTC')
  await brief.refresh({force:true});assert.equal(calls,2,'a manual refresh is the user asking for it')
 }finally{await brief.close();await rm(dir,{recursive:true,force:true})}
})
