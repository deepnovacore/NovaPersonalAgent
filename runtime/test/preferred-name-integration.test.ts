import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm,readFile,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalStore,initialState} from '../src/personal-agent/store.js'
import {DatabaseSync} from 'node:sqlite'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js'
import {SubstrateMemoryResource} from '../src/memory-substrate/resource.js'
import {initializeMemory,memoryOperation,type MemoryOperation} from '../src/memory-substrate/store.js'
import {UnifiedRetrieval} from '../src/memory/retrieval.js'
import {buildAssembly} from '../src/composition/assembly.js'
import {buildRealtimeAssembly} from '../src/composition/realtime-assembly.js'
import {VirtualClock} from '../src/core/clock.js'
import {settingsSchema} from '../src/config/config.js'
import {parseCapabilityRegistry} from '../src/config/capability-registry.js'
import type {RealtimeProvider} from '../src/realtime/protocol.js'
import type {ToolCallReady} from '../src/realtime/bridge.js'
import type {ExplicitMemoryArguments} from '../src/memory/explicit-memory.js'

const gateway={async *stream(){await Promise.reject(Error('unexpected model call'))},complete(){throw Error('unexpected model call')}}
async function fixture(worker=false){
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-name-integration-')),path=join(root,'personal.json'),db=new DatabaseSync(join(root,'ledger.sqlite'));initializeMemory(db)
 // Real transactional ledger, with an in-process transport to keep these domain tests independent of worker boot.
 const client=worker?new MemoryLedgerClient(join(root,'worker.sqlite')):{open:()=>Promise.resolve(),memory:(operation:MemoryOperation,input:unknown)=>Promise.resolve(operation==='enable_files'?null:memoryOperation(db,operation,input))} as MemoryLedgerClient
 const memory=new SubstrateMemoryResource({client,userId:'test',model:'fixture',gateway,inputConsent:true,conversationProviders:['chat'],closeClient:worker})
 await memory.open({deferBackground:true})
 const hosts:PersonalAgentHost[]=[],graphs:ReturnType<typeof buildRealtimeAssembly>[]=[]
 const create=async(consumer='chat')=>{const host=new PersonalAgentHost({path,userScope:'test',memory:()=>memory,explicitMemoryConsumer:()=>consumer,pool:new SuggestionPool(),evidence:()=>null});hosts.push(host);await host.open({deferBackground:true});return host}
 const graph=async(host:PersonalAgentHost)=>{
  const provider:RealtimeProvider={connect:()=>Promise.resolve({epoch:1,provider_session_id:'fixture'}),sendAudio:()=>Promise.resolve(),replaceResponseAdaptation:()=>Promise.resolve(),injectHostItem:item=>Promise.resolve({session_epoch:1,host_item_id:item.host_item_id,provider_item_id:'provider-'+item.host_item_id}),createResponse:()=>Promise.resolve(),cancelResponse:()=>Promise.resolve(),close:()=>Promise.resolve(),async *events(signal){if(!signal.aborted)await new Promise<void>(resolve=>signal.addEventListener('abort',()=>resolve(),{once:true}))}}
  const core=buildAssembly({settings:settingsSchema.parse({executors:[]}),gateway,clock:new VirtualClock(),blackboard:{path:join(root,'board-'+graphs.length+'.sqlite'),ownerId:'fixture'},capabilities:parseCapabilityRegistry({version:1,modules:{search:{enabled:false},camera:{enabled:false},coding:{enabled:false},knowledge:{enabled:false}}})})
  const built=buildRealtimeAssembly({core,provider,sharedPersonal:{host,memory},memoryConsumerFingerprint:'chat',memoryReadMode:'text',onDiagnostic:()=>undefined});graphs.push(built);await built.start();return built
 }
 return {root,path,memory,create,graph,async close(){for(const graph of graphs)await graph.stop();for(const host of hosts)await host.close();await memory.close();db.close();await rm(root,{recursive:true,force:true})}}
}
async function tool(graph:ReturnType<typeof buildRealtimeAssembly>,requestId:string,text:string,args:ExplicitMemoryArguments){
 const originRef=await graph.bridge.acceptUserTranscript(text)
 const call:ToolCallReady={kind:'tool_call_ready',call_id:requestId,item_id:'item-'+requestId,name:'memory__remember',arguments:JSON.parse(JSON.stringify(args)) as ToolCallReady['arguments'],response_id:'response',session_epoch:0}
 return {result:await graph.bridge.acceptToolCall(call,{originRef,userTurn:{originRef,sessionEpoch:0,acceptedUserInputRevision:1,stillWanted:()=>true}}),originRef,call}
}
const configure=(host:PersonalAgentHost,id:string,name:string)=>host.command({type:'personal.command',request_id:id,method:'identity.configure',params:{assistant_name:'小星',user_name:name}}) as Promise<{ok:boolean;error?:string}>

test('production memory tool mirrors current name to durable host settings; old receipts and ID forget use current memory',async()=>{
 const f=await fixture()
 try{
  let host=await f.create(),graph=await f.graph(host)
  assert.equal((await configure(host,'ui','旧名字')).ok,true)
  assert.equal((await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries[0]?.text,'旧名字')
  const first=await tool(graph,'first','请叫我新名字',{action:'set',kind:'preference',slot:'preferred_name',text:'新名字',quote:'叫我新名字'})
  assert.equal(first.result.code,'committed');assert.equal(host.identity().user_name,'新名字')
  const concurrent=await f.graph(host)
  const second=await tool(concurrent,'second','请叫我最新名字',{action:'set',kind:'preference',slot:'preferred_name',text:'最新名字',quote:'叫我最新名字'})
  assert.equal(second.result.code,'committed')
  const replay=await graph.bridge.acceptToolCall(first.call,{originRef:first.originRef,userTurn:{originRef:first.originRef,sessionEpoch:0,acceptedUserInputRevision:1,stillWanted:()=>true}})
  assert.equal(replay.code,'committed');assert.equal(host.identity().user_name,'最新名字')
  const turns=(await readFile(f.path,'utf8'));assert.match(turns,/最新名字/)
  const old=await configure(host,'ui','旧名字');assert.equal(old.ok,true);assert.equal(host.identity().user_name,'最新名字')
  const entry=(await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries[0]!
  const forgotten=await tool(graph,'forget','忘记我的称呼',{action:'forget',id:entry.id,quote:'忘记我的称呼'})
  assert.equal(forgotten.result.code,'committed');assert.equal(host.identity().user_name,'')
  await graph.stop();await host.close();host=await f.create();graph=await f.graph(host)
  assert.equal(host.snapshot().settings.user_name,'');assert.equal(host.identity().assistant_name,'小星')
 }finally{await f.close()}
})

test('a committed chat receipt whose settings sync failed is repaired on restart before identity is read',async()=>{
 const f=await fixture()
 try{
  let host=await f.create();const graph=await f.graph(host)
  const synchronize=host.synchronizePreferredName.bind(host);let fail=true
  host.synchronizePreferredName=()=>fail?(fail=false,Promise.reject(Error('settings unavailable'))):synchronize()
  const saved=await tool(graph,'rename','叫我恢复后的名字',{action:'set',kind:'preference',slot:'preferred_name',text:'恢复后的名字',quote:'叫我恢复后的名字'})
  assert.equal(saved.result.accepted,false)
  assert.equal(host.identity().user_name,'')
  assert.equal((await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries[0]?.text,'恢复后的名字')
  await graph.stop();await host.close();host=await f.create()
  assert.equal(host.identity().user_name,'恢复后的名字')
 }finally{await f.close()}
})

test('pending settings admission retries the same persisted turn; replay after a newer rename cannot roll it back',async()=>{
 const f=await fixture()
 try{
  let host=await f.create();const write=f.memory.writeExplicit.bind(f.memory);let fail=true
  f.memory.writeExplicit=async(...args)=>{const result=await write(...args);if(fail){fail=false;throw Error('lost reply after durable write')}return result}
  assert.equal((await configure(host,'ui-pending','早先名字')).ok,false)
  assert.equal(host.identity().user_name,'')
  await host.close();host=await f.create();assert.equal(host.identity().user_name,'早先名字')
  const graph=await f.graph(host)
  assert.equal((await tool(graph,'newer','叫我较新名字',{action:'set',kind:'preference',slot:'preferred_name',text:'较新名字',quote:'叫我较新名字'})).result.code,'committed')
  assert.equal((await configure(host,'ui-pending','早先名字')).ok,true)
  assert.equal(host.identity().user_name,'较新名字')
  assert.equal((await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries[0]?.text,'较新名字')
 }finally{await f.close()}
})

test('a rename admitted but not yet written at a crash cannot overwrite a newer name on replay',async()=>{
 for(const [label,name,change] of [['set','早先名字','set'],['clear','','set'],['set over a forget','早先名字','forget']] as const){
  const f=await fixture()
  try{
   let host=await f.create();assert.equal((await configure(host,'initial','原名字')).ok,true)
   const write=f.memory.writeExplicit.bind(f.memory)
   f.memory.writeExplicit=()=>Promise.reject(Error('crash before the durable write'))
   assert.equal((await configure(host,'ui-pending',name)).ok,false,label)
   f.memory.writeExplicit=write
   await host.close();host=await f.create();assert.equal(host.identity().user_name,'原名字',label)
   const graph=await f.graph(host)
   const newer=await tool(graph,'newer','叫我较新名字',change==='set'?{action:'set',kind:'preference',slot:'preferred_name',text:'较新名字',quote:'叫我较新名字'}:{action:'forget',slot:'preferred_name',quote:'叫我较新名字'})
   assert.equal(newer.result.code,'committed',label)
   const expected=change==='set'?'较新名字':''
   assert.deepEqual(await configure(host,'ui-pending',name).then(value=>[value.ok,value.error]),[false,'STORE_STALE_REVISION'],label)
   assert.equal(host.identity().user_name,expected,label)
   assert.equal((await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries[0]?.text??'',expected,label)
   // A new request is a new decision.
   assert.equal((await configure(host,'fresh','最后名字')).ok,true,label);assert.equal(host.identity().user_name,'最后名字',label)
  }finally{await f.close()}
 }
})

test('the ledger snapshot exists before a rename is persisted as pending, so every replay can be checked against it',async()=>{
 const f=await fixture()
 try{
  let host=await f.create();assert.equal((await configure(host,'initial','原名字')).ok,true)
  const begin=f.memory.beginExplicitTurn.bind(f.memory)
  f.memory.beginExplicitTurn=()=>Promise.reject(Error('crash before the snapshot'))
  assert.equal((await configure(host,'ui','早先名字')).ok,false)
  assert.doesNotMatch(await readFile(f.path,'utf8'),/identity_pending/)
  f.memory.beginExplicitTurn=begin
  assert.equal((await configure(host,'ui','早先名字')).ok,true);assert.equal(host.identity().user_name,'早先名字')
  // Interrupted without a newer name, the same request still finishes after a restart.
  const write=f.memory.writeExplicit.bind(f.memory)
  f.memory.writeExplicit=()=>Promise.reject(Error('crash before the durable write'))
  assert.equal((await configure(host,'again','后来名字')).ok,false)
  assert.match(await readFile(f.path,'utf8'),/identity_pending/)
  f.memory.writeExplicit=write
  await host.close();host=await f.create()
  f.memory.beginExplicitTurn=()=>Promise.reject(Error('a replay takes no new snapshot'))
  assert.equal((await configure(host,'again','后来名字')).ok,true);assert.equal(host.identity().user_name,'后来名字')
  f.memory.beginExplicitTurn=begin
  const twice=await Promise.all([configure(host,'twice','同名'),configure(host,'twice','同名')])
  assert.deepEqual(twice.map(value=>value.ok),[true,true]);assert.equal(host.identity().user_name,'同名')
 }finally{await f.close()}
})

test('a rename whose receipt is gone, or that never took a snapshot, is refused instead of written again',async()=>{
 const f=await fixture()
 try{
  let host=await f.create();assert.equal((await configure(host,'ui','早先名字')).ok,true)
  const write=f.memory.writeExplicit.bind(f.memory)
  f.memory.writeExplicit=()=>Promise.reject(Error('crash before the durable write'))
  assert.equal((await configure(host,'legacy','更早名字')).ok,false)
  f.memory.writeExplicit=write
  const graph=await f.graph(host)
  assert.equal((await tool(graph,'newer','叫我较新名字',{action:'set',kind:'preference',slot:'preferred_name',text:'较新名字',quote:'叫我较新名字'})).result.code,'committed')
  await graph.stop();await host.close()
  const store=new PersonalStore(f.path),state=await store.read(),pending=state.receipts.legacy!
  assert.ok(state.receipts.ui);delete state.receipts.ui
  // Persisted by a version that took the snapshot after the receipt.
  pending.result={identity_pending:true,turn:{sourceId:'identity:never-begun',text:'更早名字',occurredAt:new Date().toISOString()}}
  await store.write(state)
  host=await f.create()
  assert.equal((await configure(host,'ui','早先名字')).ok,false);assert.equal(host.identity().user_name,'较新名字')
  assert.deepEqual(await configure(host,'legacy','更早名字').then(value=>[value.ok,value.error]),[false,'STORE_STALE_REVISION'])
  assert.equal(host.identity().user_name,'较新名字')
 }finally{await f.close()}
})

test('a command that takes the request id while the snapshot is saved is not replaced',async()=>{
 const f=await fixture()
 try{
  const host=await f.create();assert.equal((await configure(host,'initial','原名字')).ok,true)
  const begin=f.memory.beginExplicitTurn.bind(f.memory)
  f.memory.beginExplicitTurn=async turn=>{const result=await begin(turn);assert.equal((await board(host,'shared','state',{})).ok,true);return result}
  assert.deepEqual(await configure(host,'shared','新名字').then(value=>[value.ok,value.error]),[false,'request_id_conflict'])
  assert.equal(host.identity().user_name,'原名字')
 }finally{await f.close()}
})

test('recall for scheduled work leaves out the preferred name and the sentence that set it',async()=>{
 const f=await fixture(true)
 try{
  const host=await f.create(),graph=await f.graph(host)
  assert.equal((await tool(graph,'name','以后叫我小林',{action:'set',kind:'preference',slot:'preferred_name',text:'小林',quote:'以后叫我小林'})).result.code,'committed')
  assert.equal((await tool(graph,'fact','我的称呼习惯是喝茶',{action:'set',kind:'preference',text:'称呼习惯喝茶',quote:'我的称呼习惯是喝茶'})).result.code,'committed')
  const retrieval=new UnifiedRetrieval({memory:()=>f.memory})
  assert.match(JSON.stringify(await retrieval.recall('称呼',{consumer:'chat'})),/小林/)
  const scheduled=await retrieval.recall('称呼',{consumer:'chat',excludePreferredName:true})
  assert.doesNotMatch(JSON.stringify(scheduled),/小林/);assert.match(JSON.stringify(scheduled.entries),/喝茶/)
 }finally{await f.close()}
})

test('failed memory admission never changes settings; explicit clear and 64-character names persist',async()=>{
 const f=await fixture()
 try{
  const host=await f.create();assert.equal((await configure(host,'initial','原名字')).ok,true)
  f.memory.options.inputConsent=false
  assert.equal((await configure(host,'denied','未授权名字')).ok,false)
  assert.equal(host.identity().user_name,'原名字')
  assert.equal(host.identity().assistant_name,'小星')
  f.memory.options.inputConsent=true
  assert.equal((await configure(host,'long','名'.repeat(64))).ok,true)
  assert.equal(host.identity().user_name.length,64)
  assert.equal((await configure(host,'clear','')).ok,true)
  assert.equal(host.identity().user_name,'')
  assert.deepEqual((await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries,[])
  const bypass=await host.command({type:'personal.command',request_id:'bypass',method:'discovery.configure',params:{user_name:'绕过'}}) as {ok:boolean};assert.equal(bypass.ok,false)
 }finally{await f.close()}
})


test('invalid preferred names are rejected before admission through slot and ID corrections',async()=>{
 const f=await fixture()
 try{
  let host=await f.create();assert.equal((await configure(host,'valid-name','有效名字')).ok,true)
  const graph=await f.graph(host),entry=(await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries[0]!
  for(const [i,name]of ['坏\u0000名字','坏\u200b名字','名'.repeat(65)].entries()){
   const args={action:'set' as const,kind:'preference' as const,text:name,quote:'修改称呼'}
   assert.equal((await tool(graph,'bad-slot-'+i,'修改称呼',{...args,slot:'preferred_name'})).result.accepted,false)
   assert.equal((await tool(graph,'bad-id-'+i,'修改称呼',{...args,id:entry.id})).result.accepted,false)
   assert.equal(host.identity().user_name,'有效名字')
   const retained=(await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries[0]!
   assert.equal(retained.text,'有效名字');assert.equal(retained.version,entry.version)
  }
  await graph.stop();await host.close();host=await f.create();assert.equal(host.identity().user_name,'有效名字')
 }finally{await f.close()}
})


test('a settings-only name survives memory activation and an explicit UI clear without a slot',async()=>{
 const f=await fixture()
 try{
  const state=initialState();state.user_scope='test';state.settings.user_name='已有称呼';await new PersonalStore(f.path).write(state)
  const host=await f.create();assert.equal(host.identity().user_name,'已有称呼')
  assert.deepEqual((await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries,[])
  assert.equal((await configure(host,'clear-legacy','')).ok,true)
  assert.equal(host.identity().user_name,'')
  await host.close();assert.equal((await f.create()).identity().user_name,'')
 }finally{await f.close()}
})

test('provider visibility changes cannot erase names or disclose an unauthorized forget',async()=>{
 const f=await fixture()
 try{
  let host=await f.create();assert.equal((await configure(host,'initial-provider','持久称呼')).ok,true)
  await host.close();host=await f.create('other-provider')
  assert.equal(host.identity().user_name,'持久称呼')
  assert.deepEqual(await f.memory.lookupExplicit({slot:'preferred_name'},'other-provider'),{entries:[],next_cursor:null})
  assert.equal((await configure(host,'unauthorized-clear','')).ok,false)
  assert.equal(host.identity().user_name,'持久称呼')
  await host.close();host=await f.create()
  // Simulate a committed forget whose settings mirror was interrupted.
  const turn=await f.memory.beginExplicitTurn({sourceId:'forget-before-mirror',text:'忘记称呼',occurredAt:new Date().toISOString()})
  await f.memory.writeExplicit(turn,'forget-before-mirror',{action:'forget',slot:'preferred_name',quote:'忘记称呼'},'chat')
  assert.equal(host.identity().user_name,'持久称呼')
  assert.deepEqual(await f.memory.lookupExplicit({slot:'preferred_name'},'chat'),{entries:[],next_cursor:null,forgotten:true})
  assert.deepEqual(await f.memory.lookupExplicit({slot:'preferred_name'},'other-provider'),{entries:[],next_cursor:null})
  await host.close();host=await f.create('other-provider');assert.equal(host.identity().user_name,'持久称呼')
  await host.close();host=await f.create();assert.equal(host.identity().user_name,'')
 }finally{await f.close()}
})

test('renaming only the assistant keeps a newer chat rename, writes no memory and works without memory consent',async()=>{
 const f=await fixture()
 try{
  const host=await f.create(),graph=await f.graph(host)
  const patch=(id:string,params:Record<string,unknown>)=>host.command({type:'personal.command',request_id:id,method:'identity.configure',params}) as Promise<{ok:boolean;error?:string}>
  assert.equal((await tool(graph,'chat','叫我小林',{action:'set',kind:'preference',slot:'preferred_name',text:'小林',quote:'叫我小林'})).result.code,'committed')
  const before=(await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries[0]!
  f.memory.options.inputConsent=false
  assert.equal((await patch('assistant-only',{assistant_name:'小星'})).ok,true)
  f.memory.options.inputConsent=true
  assert.deepEqual(host.identity(),{assistant_name:'小星',user_name:'小林'})
  assert.equal((await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries[0]!.version,before.version)
  assert.equal((await patch('user-only',{user_name:'小周'})).ok,true)
  assert.deepEqual(host.identity(),{assistant_name:'小星',user_name:'小周'})
  assert.equal((await patch('migrate',{assistant_name:'旧桌面名',if_default:true})).ok,true)
  assert.equal(host.identity().assistant_name,'小星','a migrated name yields to one already chosen')
  assert.equal((await patch('migrate-user',{user_name:'旧',if_default:true})).ok,false)
  const synchronize=host.synchronizePreferredName.bind(host);host.synchronizePreferredName=()=>Promise.reject(Error('memory unavailable'))
  assert.equal((await patch('assistant-only',{assistant_name:'小星'})).ok,true,'replaying an assistant-only edit never reads memory')
  host.synchronizePreferredName=synchronize
  assert.equal((await patch('empty',{})).ok,false)
 }finally{await f.close()}
})

test('the stored lowercase default reads as the product name',async()=>{
 const f=await fixture()
 try{
  const state=initialState();state.user_scope='test';state.settings.assistant_name='nova';await new PersonalStore(f.path).write(state)
  assert.equal((await f.create()).identity().assistant_name,'NearSide')
 }finally{await f.close()}
})

const board=(host:PersonalAgentHost,id:string,method:string,params:Record<string,unknown>)=>host.command({type:'personal.command',request_id:id,method,params}) as Promise<{ok:boolean;error?:string}>
const slotEntry=async(f:Awaited<ReturnType<typeof fixture>>)=>(await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).entries[0]!

test('memory-board correct, forget and purge of the preferred name reach settings and survive a restart',async()=>{
 const f=await fixture(true)
 try{
  let host=await f.create();assert.equal((await configure(host,'set','旧名字')).ok,true)
  let entry=await slotEntry(f)
  for(const [i,content] of ['名'.repeat(65),'两行\n名字','零宽\u200b名'].entries()){
   assert.deepEqual(await board(host,'bad-'+i,'memory.correct',{id:entry.id,expected_version:entry.version,content}).then(value=>[value.ok,value.error]),[false,'invalid_name'])
   assert.equal((await slotEntry(f)).version,entry.version)
  }
  assert.deepEqual(await board(host,'correct','memory.correct',{id:entry.id,expected_version:entry.version,content:'新名字'}).then(value=>[value.ok,value.error]),[true,undefined])
  assert.equal(host.identity().user_name,'新名字')
  await host.close();host=await f.create();assert.equal(host.identity().user_name,'新名字')
  entry=await slotEntry(f)
  assert.deepEqual(await board(host,'forget','memory.forget',{id:entry.id,expected_version:entry.version}).then(value=>[value.ok,value.error]),[true,undefined])
  assert.equal(host.identity().user_name,'')
  assert.equal((await f.memory.lookupExplicit({slot:'preferred_name'},'chat')).forgotten,true)
  assert.equal(host.modelIdentity().user_reset,true)
  await host.close();host=await f.create();assert.equal(host.identity().user_name,'')
  assert.equal((await configure(host,'again','再次')).ok,true);entry=await slotEntry(f)
  assert.deepEqual(await board(host,'purge','memory.purge',{id:entry.id,expected_version:entry.version}).then(value=>[value.ok,value.error]),[true,undefined])
  assert.equal(host.identity().user_name,'')
  await host.close();host=await f.create();assert.equal(host.identity().user_name,'')
 }finally{await f.close()}
})

test('editing another memory leaves the name alone, and a name saved while a purge runs is kept',async()=>{
 const f=await fixture(true)
 try{
  const host=await f.create(),graph=await f.graph(host)
  assert.equal((await configure(host,'set','小林')).ok,true)
  const saved=await tool(graph,'fact','我喜欢茶',{action:'set',kind:'preference',text:'喜欢茶',quote:'我喜欢茶'})
  assert.equal(saved.result.code,'committed')
  const other=(await f.memory.lookupExplicit({},'chat')).entries.find(entry=>entry.text==='喜欢茶')!
  assert.deepEqual(await board(host,'other','memory.forget',{id:other.id,expected_version:other.version}).then(value=>[value.ok,value.error]),[true,undefined])
  assert.equal(host.identity().user_name,'小林')
  const purge=f.memory.purgeEntry.bind(f.memory),entry=await slotEntry(f)
  f.memory.purgeEntry=async(...args)=>{const result=await purge(...args);await configureName();return result}
  let inner=false
  const configureName=async()=>{if(inner)return;inner=true;const turn=await f.memory.beginExplicitTurn({sourceId:'newer',text:'叫我小周',occurredAt:new Date().toISOString()});await f.memory.writeExplicit(turn,'newer',{action:'set',kind:'preference',scope:'user',slot:'preferred_name',text:'小周',quote:'叫我小周'},'chat')}
  assert.deepEqual(await board(host,'purge','memory.purge',{id:entry.id,expected_version:entry.version}).then(value=>[value.ok,value.error]),[true,undefined])
  assert.equal(host.identity().user_name,'小周')
 }finally{await f.close()}
})

test('a stored preferred name that is no name neither stops the host nor changes settings',async()=>{
 const f=await fixture()
 try{
  let host=await f.create();assert.equal((await configure(host,'set','小林')).ok,true)
  const lookup=f.memory.lookupExplicit.bind(f.memory)
  f.memory.lookupExplicit=async(query,consumer)=>{const page=await lookup(query,consumer);return {...page,entries:page.entries.map(entry=>({...entry,text:'很长\n'+'名'.repeat(80)}))}}
  await host.close();host=await f.create()
  assert.equal(host.identity().user_name,'小林')
  await host.synchronizePreferredName();assert.equal(host.identity().user_name,'小林')
  f.memory.lookupExplicit=async(query,consumer)=>{const page=await lookup(query,consumer);return {...page,entries:page.entries.map(entry=>({...entry,text:' '}))}}
  await host.synchronizePreferredName();assert.deepEqual([host.identity().user_name,host.modelIdentity().user_reset],['小林',undefined],'a blanked file is not the user clearing the name')
 }finally{await f.close()}
})

test('a graph outside the conversation pool answers under its host names; resets and typed text follow a rename',async()=>{
 const f=await fixture()
 try{
  const host=await f.create(),contexts:{content:string|null;identity?:string|undefined}[]=[],texts:string[]=[]
  assert.equal((await configure(host,'set','小林')).ok,true)
  const provider:RealtimeProvider={userResponseMode:'automatic',connect:()=>Promise.resolve({epoch:1,provider_session_id:'fixture'}),sendAudio:()=>Promise.resolve(),submitText:text=>{texts.push(text);return Promise.resolve()},replaceResponseAdaptation:context=>{contexts.push(context);return Promise.resolve()},injectHostItem:item=>Promise.resolve({session_epoch:1,host_item_id:item.host_item_id,provider_item_id:'provider-'+item.host_item_id}),createResponse:()=>Promise.resolve(),cancelResponse:()=>Promise.resolve(),close:()=>Promise.resolve(),async *events(signal){if(!signal.aborted)await new Promise<void>(resolve=>signal.addEventListener('abort',()=>resolve(),{once:true}))}}
  const core=buildAssembly({settings:settingsSchema.parse({executors:[]}),gateway,clock:new VirtualClock(),blackboard:{path:join(f.root,'board-names.sqlite'),ownerId:'fixture'},capabilities:parseCapabilityRegistry({version:1,modules:{search:{enabled:false},camera:{enabled:false},coding:{enabled:false},knowledge:{enabled:false}}})})
  const graph=buildRealtimeAssembly({core,provider,sharedPersonal:{host,memory:f.memory},suppressMemoryAdaptation:true,onDiagnostic:()=>undefined})
  try{
   await graph.start()
   assert.match(contexts.at(-1)!.content!,/"assistant_name":"小星","user_name":"小林"/u)
   assert.equal(contexts.at(-1)!.identity,contexts.at(-1)!.content)
   await graph.service.submitText('一');assert.equal(contexts.length,1)
   await board(host,'rename','identity.configure',{assistant_name:'小月'})
   await graph.service.submitText('二');await graph.service.submitText('三')
   assert.equal(contexts.length,2);assert.match(contexts[1]!.content!,/"assistant_name":"小月"/u)
   await board(host,'reset','identity.configure',{assistant_name:'NearSide'})
   await graph.service.submitText('四');assert.match(contexts[2]!.content!,/Your name is 诺诺 \(Nova in English\)\./u)
   assert.deepEqual(texts,['一','二','三','四'])
  }finally{await graph.stop()}
 }finally{await f.close()}
})

test('a purge finishes its cleanup and still clears the name when the first settings write fails',async()=>{
 const f=await fixture(true)
 try{
  const host=await f.create();assert.equal((await configure(host,'set','小林')).ok,true)
  const entry=await slotEntry(f),write=Reflect.get(PersonalStore.prototype,'write'),purge=f.memory.purgeEntry.bind(f.memory);let failed=false
  f.memory.purgeEntry=async(...args)=>{const result=await purge(...args);PersonalStore.prototype.write=function(...values){if(!failed){failed=true;return Promise.reject(Error('disk'))}return write.apply(this,values)};return result}
  try{assert.deepEqual(await board(host,'purge','memory.purge',{id:entry.id,expected_version:entry.version}).then(value=>[value.ok,value.error]),[true,undefined])}
  finally{PersonalStore.prototype.write=write}
  assert.equal(failed,true);assert.equal(host.identity().user_name,'')
 }finally{await f.close()}
})

test('only a chosen name going back to the default is a reset, and migration never undoes one',async()=>{
 const f=await fixture()
 try{
  let host=await f.create()
  const patch=(id:string,params:Record<string,unknown>)=>board(host,id,'identity.configure',params)
  assert.equal((await patch('same-default',{assistant_name:'NearSide'})).ok,true);assert.equal((await patch('same-empty',{user_name:''})).ok,true)
  assert.deepEqual(host.modelIdentity(),{assistant_name:'NearSide',user_name:''})
  assert.equal((await patch('migrate',{assistant_name:'旧名',if_default:true})).ok,true);assert.equal(host.identity().assistant_name,'旧名')
  assert.equal((await patch('reset',{assistant_name:'NearSide'})).ok,true)
  assert.equal((await patch('migrate-again',{assistant_name:'旧名',if_default:true})).ok,true)
  await host.close();host=await f.create()
  assert.deepEqual(host.modelIdentity(),{assistant_name:'NearSide',user_name:'',assistant_reset:true})
 }finally{await f.close()}
})
