import {feedNotification,feedNotificationKey} from '../src/notifications/feed.js';
import {readStateText} from './support/personal-state-file.js';
import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,readFile,writeFile,rm,realpath,readdir} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {PersonalAgentHost} from '../src/personal-agent/host.js';
import {PersonalStore,PersonalStoreError,initialState,acquirePersonalLock,renamePersonalStoreFile,type PersonalState} from '../src/personal-agent/store.js';
import {createConversation} from '../src/personal-agent/conversations.js';
import {SuggestionPool} from '../src/core/suggestions.js';
import {SubstrateMemoryResource} from '../src/memory-substrate/resource.js';
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js';

const deferred=()=>{let resolve!:()=>void;const promise=new Promise<void>(done=>{resolve=done});return {promise,resolve}};

test('personal store replacement retries only transient Windows sharing failures',async()=>{
 let attempts=0
 await renamePersonalStoreFile('temporary','personal.json',()=>{attempts++;return attempts<4?Promise.reject(Object.assign(Error('sharing_violation'),{code:'EPERM'})):Promise.resolve()},'win32')
 assert.equal(attempts,4)
 attempts=0
 await assert.rejects(renamePersonalStoreFile('temporary','personal.json',()=>{attempts++;return Promise.reject(Object.assign(Error('permission_denied'),{code:'EPERM'}))},'linux'),/permission_denied/)
 assert.equal(attempts,1)
});

async function fixture(){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-restore-')),path=join(dir,'personal.json');
 const state=initialState();state.user_scope='fixture';state.revision=12;
 state.settings={discovery_enabled:false,discovery_interval_minutes:90,timezone:'Asia/Shanghai',proactive_daily_cap:4};
 state.conversations.items.push(createConversation('chat','Project discussion',null,'project-chat'));
 state.conversations.selected_id='project-chat';
 for(const item of state.conversations.items)item.messages.push({id:item.id+'-message',conversation_id:item.id,role:'user',text:'Preserved '+item.id,created_at:'2026-09-20T00:00:00Z'});
 state.conversations.items[1]!.coding_target={workspace_id:'workspace',session_id:'session',project:'Fixture project',title:'Fixture session',executor:'codex'};
 state.conversations.work_owners.work='project-chat';state.conversations.approval_owners.approval='project-chat';
 state.feed=[{id:'saved-feed',kind:'notify',title:'Saved reminder',why_now:'Retain history',evidence_refs:['fixture-evidence'],memory_refs:[],source:{type:'file',ref:'fixture-evidence'},subject_key:'fixture',task_ref:null,suggestion_id:null,priority:40,created_at:'2026-09-20T00:00:00Z',updated_at:'2026-09-20T00:00:00Z',expires_at:null,user_state:'dismissed',snooze_until:null,lifecycle:'active',delivery:{presented_at:null,notified_at:null,spoken_at:null}}];
 state.dedupe=['saved-dedupe'];state.receipts.saved={payload:'saved-payload',result:{ok:true}};
 const store=new PersonalStore(path);await store.write(state);
 const make=()=>new PersonalAgentHost({discoveryWindow:{quietMs:0,maxMs:0},path,userScope:'fixture',memory:()=>undefined,pool:new SuggestionPool(),evidence:ref=>ref==='fixture-evidence'?{subject_key:'fixture',source:{type:'file',ref}}:null});
 const preserved=(actual:PersonalState)=>{assert.deepEqual({...actual,revision:0},{...state,revision:0,...(actual.notifications_initialized?{notifications_initialized:true,notification_fingerprints:Object.fromEntries(state.feed.map(item=>[item.id,feedNotificationKey(feedNotification(item))]))}:{})})};
 return {dir,path,state,store,make,preserved,cleanup:()=>rm(dir,{recursive:true,force:true})};
}

test('source notifications before restore preserve conversations, bindings, feed and settings over three restarts',async()=>{
 const f=await fixture();
 try{for(let restart=0;restart<3;restart++){
  const host=f.make();try{
   await host.sourceChanged({revision:restart+1,phase:'invalidated'});await host.sourceChanged({revision:restart+1,phase:'ready'});await host.sourceChanged();
   f.preserved(await f.store.read());await host.open();f.preserved(await f.store.read());
  }finally{await host.close()}
  f.preserved(await f.store.read());
 }}finally{await f.cleanup()}
});

test('notifications during disk read stay pending until restored state is available',async t=>{
 const f=await fixture(),host=f.make(),entered=deferred(),resume=deferred();const read=Reflect.get(PersonalStore.prototype,'read');
 const mock=t.mock.method(PersonalStore.prototype,'read',async function(this:PersonalStore){if(this.path===f.path){entered.resolve();await resume.promise}return read.call(this)});
 const opening=host.open();
 try{await entered.promise;await host.sourceChanged({revision:1,phase:'ready'});f.preserved(JSON.parse(await readStateText(f.path)) as PersonalState);resume.resolve();await opening;await host.sourceChanged({revision:1,phase:'ready'});assert.ok((await read.call(f.store)).revision>12);f.preserved(await read.call(f.store))}
 finally{resume.resolve();await opening.catch(()=>undefined);mock.mock.restore();await host.close();await f.cleanup()}
});

test('direct persistence before open and after close cannot bypass ownership and restoration',async()=>{
 const f=await fixture(),host=f.make();
 try{await assert.rejects(host.taskResult('unexpected','Must not persist'),/personal_store_not_ready/);f.preserved(await f.store.read());await host.open();await host.close();await assert.rejects(host.taskResult('unexpected','Must not persist'),/personal_store_not_ready/);f.preserved(await f.store.read())}
 finally{await host.close();await f.cleanup()}
});

test('a damaged state file is preserved under a backup name instead of being overwritten',async()=>{
 const f=await fixture(),host=f.make();await writeFile(f.path,'{invalid-json');
 try{await host.sourceChanged();await host.open({deferBackground:true});const snapshot=host.conversationSnapshot();assert.equal(snapshot.state_notice?.code,'state_corrupt');assert.equal(await readFile(snapshot.state_notice.backup_path,'utf8'),'{invalid-json');await host.sourceChanged({revision:1,phase:'ready'})}
 finally{await host.close();await f.cleanup()}
});

test('failed ownership acquisition cannot write through pending source notifications',async()=>{
 const f=await fixture(),host=f.make(),release=await acquirePersonalLock(f.path);
 try{await host.sourceChanged();await assert.rejects(host.open(),/personal_store_locked/);await host.sourceChanged({revision:1,phase:'ready'});f.preserved(await f.store.read())}
 finally{await release();await host.close();await f.cleanup()}
});

test('close drains an in-flight source refresh and write before releasing ownership',async t=>{
 const f=await fixture(),host=f.make(),refreshEntered=deferred(),refreshResume=deferred(),writeEntered=deferred(),writeResume=deferred();await host.open();
 const refresh=host.refreshMemory.bind(host),write=Reflect.get(PersonalStore.prototype,'write');let refreshes=0,closingDone=false;
 host.refreshMemory=async()=>{refreshes++;refreshEntered.resolve();await refreshResume.promise;await refresh()};
 const mock=t.mock.method(PersonalStore.prototype,'write',async function(this:PersonalStore,state:PersonalState){if(this.path===f.path){writeEntered.resolve();await writeResume.promise}await write.call(this,state)});
 const changing=host.sourceChanged({revision:1,phase:'ready'});await refreshEntered.promise;
 const closing=host.close().then(()=>{closingDone=true});
 try{
  const late=host.sourceChanged({revision:2,phase:'ready'});await assert.rejects(acquirePersonalLock(f.path),/personal_store_locked/);assert.equal(closingDone,false);
  refreshResume.resolve();await writeEntered.promise;await assert.rejects(acquirePersonalLock(f.path),/personal_store_locked/);assert.equal(closingDone,false);
  writeResume.resolve();await changing;await late;await closing;assert.equal(refreshes,1);f.preserved(await f.store.read());const release=await acquirePersonalLock(f.path);await release();
 }finally{refreshResume.resolve();writeResume.resolve();await changing.catch(()=>undefined);await closing;mock.mock.restore();await host.close();await f.cleanup()}
});

test('substrate startup callbacks registered before memory open preserve personal state',async()=>{
 const f=await fixture(),host=f.make(),notices:Promise<void>[]=[];
 const resource=new SubstrateMemoryResource({client:new MemoryLedgerClient(join(f.dir,'memory.sqlite')),userId:'fixture',model:'fixture',gateway:{stream(){throw Error('unexpected model call')},complete(){return Promise.reject(Error('unexpected model call'))}}});
 resource.setOnChange(()=>{notices.push(host.sourceChanged())});resource.setOnSourceChange(change=>host.sourceChanged(change));
 try{await resource.open();await Promise.all(notices);assert.ok(notices.length>0);f.preserved(await f.store.read());await host.open();f.preserved(await f.store.read())}
 finally{await host.close();await resource.close();await f.cleanup()}
});

test('close requested during restoration waits for open before releasing ownership',async t=>{
 const f=await fixture(),host=f.make(),entered=deferred(),resume=deferred();const read=Reflect.get(PersonalStore.prototype,'read');
 const mock=t.mock.method(PersonalStore.prototype,'read',async function(this:PersonalStore){if(this.path===f.path){entered.resolve();await resume.promise}return read.call(this)});
 const opening=host.open();await entered.promise;let closed=false;
 const closing=host.close().then(()=>{closed=true});
 try{
  await new Promise<void>(resolve=>setImmediate(resolve));assert.equal(closed,false);
  await assert.rejects(acquirePersonalLock(f.path),/personal_store_locked/);
  resume.resolve();await opening;await closing;f.preserved(await read.call(f.store));
  await assert.rejects(host.taskResult('after-close','Must not persist'),/personal_store_not_ready/);
  const release=await acquirePersonalLock(f.path);await release();
 }finally{resume.resolve();await opening.catch(()=>undefined);await closing;mock.mock.restore();await host.close();await f.cleanup()}
});

test('source open can await a notification without processing unrestored companion state',async()=>{
 const f=await fixture(),host=f.make();let sourcesOpening=false,refreshes=0;
 const refresh=host.refreshMemory.bind(host);host.refreshMemory=async()=>{assert.equal(sourcesOpening,false);refreshes++;await refresh()};
 host.setSources({list:()=>[],command:()=>Promise.resolve(null),open:async()=>{sourcesOpening=true;await host.sourceChanged({revision:1,phase:'ready'});sourcesOpening=false}});
 try{await host.open();assert.ok(refreshes>=2);f.preserved(await f.store.read())}
 finally{await host.close();await f.cleanup()}
});

test('read and scope errors retain the original bytes and reject subsequent writes',async t=>{
 const f=await fixture(),before=await readFile(f.path,'utf8');
 for(const fail of ['read','scope']){
  const host=fail==='scope'?new PersonalAgentHost({discoveryWindow:{quietMs:0,maxMs:0},path:f.path,userScope:'wrong-scope',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null}):f.make();
  const mock=fail==='read'?t.mock.method(PersonalStore.prototype,'read',()=>Promise.reject(Error('disk read failed'))):undefined;
  try{await assert.rejects(host.open(),fail==='read'?/disk read failed/:/scope_mismatch/);await host.sourceChanged();await assert.rejects(host.taskResult('after-failure','Must not persist'),/personal_store_not_ready/);assert.equal(await readFile(f.path,'utf8'),before)}
  finally{mock?.mock.restore();await host.close()}
 }
 await f.cleanup();
});

test('failed source drain still closes resources and releases ownership',async()=>{
 const f=await fixture(),host=f.make(),entered=deferred(),resume=deferred();let sourcesClosed=false;
 host.setSources({list:()=>[],command:()=>Promise.resolve(null),close:()=>{sourcesClosed=true;return Promise.resolve()}});await host.open();
 host.refreshMemory=async()=>{entered.resolve();await resume.promise;throw Error('source refresh failed')};
 const changing=assert.rejects(host.sourceChanged({revision:1,phase:'ready'}),/source refresh failed/);await entered.promise;
 const closing=host.close();const outcome=closing.catch(error=>error as unknown);
 try{resume.resolve();await changing;await outcome;assert.equal(sourcesClosed,true);f.preserved(await f.store.read());const release=await acquirePersonalLock(f.path);await release()}
 finally{resume.resolve();await outcome;await host.close();await f.cleanup()}
});

test('a repeated open immediately followed by close remains idempotent',async()=>{
 const f=await fixture(),host=f.make();
 try{await host.open();await Promise.all([host.open(),host.close()]);f.preserved(await f.store.read());const release=await acquirePersonalLock(f.path);await release()}
 finally{await host.close();await f.cleanup()}
});

test('text submitted while closing is rejected before it is persisted or run',async t=>{
 const f=await fixture(),gate=deferred(),entered=deferred();let runs=0;
 const host=f.make();
 t.after(async()=>{gate.resolve();await host.close();await f.cleanup()});
 host.setConversationRuntime(()=>Promise.resolve({runTurn:()=>{runs++;return Promise.resolve({assistant:'reply'})},close:()=>Promise.resolve()}),()=>{/* no renderer */});
 host.setSources({list:()=>[],command:()=>Promise.resolve(null),close:()=>{entered.resolve();return gate.promise}});
 await host.open();
 // Queued behind the lifecycle flip: admission checks passed, the write had not started.
 const queued=host.submitConversationText('chat:main','queued before close','queued');
 const closing=host.close();
 await assert.rejects(queued,/unavailable/u);
 await entered.promise;
 await assert.rejects(host.submitConversationText('chat:main','late message','late'),/unavailable/u);
 gate.resolve();await closing;
 const saved=(await f.store.read()).conversations.items.flatMap(item=>item.messages);
 assert.equal(saved.some(message=>message.request_id==='queued'||message.request_id==='late'),false);
 assert.equal(runs,0);
});

for(const background of ['discovery','scheduled processing','notification delivery'])test(`pending optional ${background} does not hold startup or lose shutdown ownership`,async()=>{
 const f=await fixture(),host=f.make(),entered=deferred(),resume=deferred();
 const stalled=async()=>{entered.resolve();await resume.promise};
 if(background==='discovery')host.discover=stalled;else if(background==='scheduled processing')host.sourceProcessingAgent.tick=stalled;else host.notifications.dispatch=stalled;
 await host.sourceChanged({revision:1,phase:'ready'});
 const opening=host.open();let timer:ReturnType<typeof setTimeout>|undefined;
 try{
  await entered.promise;
  const opened=await Promise.race([opening.then(()=>true),new Promise<boolean>(resolve=>{timer=setTimeout(()=>resolve(false),1000)})]);
  assert.equal(opened,true,'optional background work must not block the backend readiness handshake');
  f.preserved(await f.store.read());
  let closed=false;const closing=host.close().then(()=>{closed=true});
  await new Promise<void>(resolve=>setImmediate(resolve));
  assert.equal(closed,false);await assert.rejects(acquirePersonalLock(f.path),/personal_store_locked/);
  resume.resolve();await closing;f.preserved(await f.store.read());
  const release=await acquirePersonalLock(f.path);await release();
 }finally{clearTimeout(timer);resume.resolve();await opening;await host.close();await f.cleanup()}
});


test('a source notification immediately after open is processed before its acknowledgement',async()=>{
 const f=await fixture(),host=f.make();
 try{await host.open();let refreshed=0;const refresh=host.refreshMemory.bind(host);
  host.refreshMemory=async()=>{refreshed++;await refresh()};
  await host.sourceChanged({revision:1,phase:'ready'});
  assert.ok(refreshed>0,'the completed startup drain must not swallow a new notification');
  f.preserved(await f.store.read());
 }finally{await host.close();await f.cleanup()}
});


test('composition can restore state before starting optional work',async()=>{
 const f=await fixture(),host=f.make(),resume=deferred();const entered=new Set<string>();
 const background=(name:string)=>async()=>{entered.add(name);await resume.promise};
 host.discover=background('discovery');host.sourceProcessingAgent.tick=background('processing');host.notifications.dispatch=background('notifications');
 try{
  await host.sourceChanged({revision:1,phase:'ready'});
  await host.open({deferBackground:true});
  await host.sourceChanged({revision:2,phase:'ready'});
  await new Promise<void>(resolve=>setImmediate(resolve));
  assert.deepEqual([...entered],[],'restoring state must not compete with the connection handshake');
  f.preserved(await f.store.read());
  host.startBackgroundWork();resume.resolve();
  await host.sourceChanged({revision:2,phase:'ready'});await host.scheduledTaskTick();await host.flushNotifications();
  assert.deepEqual([...entered].sort(),['discovery','notifications','processing']);
 }finally{resume.resolve();await host.close();await f.cleanup()}
});


test('restoration does not schedule profile, digest or context generation before activation',async t=>{
 const f=await fixture(),host=f.make(),entered:string[]=[]
 for(const [name,service] of [['profile',host.profileWarmup],['digests',host.projectDigests],['context',host.workbenchContext]] as const)
  t.mock.method(service,'startGeneration',()=>{entered.push(name)})
 try{
  await host.open({deferBackground:true});await host.refreshMemory()
  assert.equal(entered.length,0,'even implicit update scheduling must wait until the connection is ready')
  host.startBackgroundWork()
  assert.ok(entered.includes('profile'));assert.ok(entered.includes('context'))
 }finally{await host.close();await f.cleanup()}
})

test('an unreadable state file is preserved and the host starts empty with a notice',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-corrupt-')),path=join(dir,'personal.json')
 const diagnostics:string[]=[]
 await writeFile(path,'{"conversations":',{mode:0o600})
 const host=new PersonalAgentHost({discoveryWindow:{quietMs:0,maxMs:0},path,userScope:'fixture',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null,onDiagnostic:code=>diagnostics.push(code)})
 try{
  await host.open({deferBackground:true})
  const snapshot=host.conversationSnapshot()
  assert.equal(snapshot.state_notice?.code,'state_corrupt')
  assert.equal(snapshot.state_notice?.original_path,path)
  assert.match(snapshot.state_notice?.backup_path??'',/personal\.json\.state_corrupt-/u)
  assert.ok(await readFile(snapshot.state_notice.backup_path,'utf8').then(text=>text==='{"conversations":'))
  // The host may commit fresh empty state at the original path; the damaged bytes stay in the backup.
  const current = await readFile(path,'utf8').catch(()=>null)
  assert.ok(current===null || (JSON.parse(current) as {schema_version:number}).schema_version===1)
  assert.ok(diagnostics.includes('state_recovered_state_corrupt'))
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('a newer state version fails loudly without touching the file',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-version-')),path=join(dir,'personal.json')
 const state={...initialState(),schema_version:2}
 const text=JSON.stringify(state)
 await writeFile(path,text,{mode:0o600})
 const host=new PersonalAgentHost({discoveryWindow:{quietMs:0,maxMs:0},path,userScope:'fixture',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 try{
  await assert.rejects(host.open({deferBackground:true}),/state_version_unsupported/u)
  assert.equal(await readFile(path,'utf8'),text)
 }finally{await host.close().catch(()=>undefined);await rm(dir,{recursive:true,force:true})}
})

test('the personal store reports capacity, corruption and version with stable codes',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-store-codes-')),path=join(dir,'personal.json')
 try{
  const store=new PersonalStore(path)
  await writeFile(path,Buffer.alloc(16*1024*1024+1,0x20),{mode:0o600})
  await assert.rejects(store.read(),(error:unknown)=>error instanceof PersonalStoreError&&error.code==='personal_store_capacity')
  const moved=await store.quarantine('personal_store_capacity')
  assert.equal(moved.from,path);assert.match(moved.to,/personal_store_capacity-/u)
  await writeFile(path,'not json',{mode:0o600})
  await assert.rejects(store.read(),(error:unknown)=>error instanceof PersonalStoreError&&error.code==='state_corrupt')
  await writeFile(path,JSON.stringify({...initialState(),schema_version:99}),{mode:0o600})
  await assert.rejects(store.read(),(error:unknown)=>error instanceof PersonalStoreError&&error.code==='state_version_unsupported')
  // A newer build may add keys this schema does not know; it must still be unsupported, not corrupt.
  await writeFile(path,JSON.stringify({...initialState(),schema_version:2,goal_future:{}}),{mode:0o600})
  await assert.rejects(store.read(),(error:unknown)=>error instanceof PersonalStoreError&&error.code==='state_version_unsupported')
  const legacy:Record<string,unknown>={...initialState()};delete legacy.schema_version
  await writeFile(path,JSON.stringify(legacy),{mode:0o600})
  assert.equal((await store.read()).schema_version,1)
  await store.write(await store.read())
  assert.equal((JSON.parse(await readFile(path,'utf8')) as {schema_version:number}).schema_version,1)
 }finally{await rm(dir,{recursive:true,force:true})}
})

for(const shape of ['root-field','conversation-field','invalid-known-field'] as const)test(`incompatible readable state stays in place without an empty replacement: ${shape}`,async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-incompatible-')),path=join(dir,'personal.json')
 const state=initialState(),main=state.conversations.items[0]!,at=new Date().toISOString()
 main.messages=[{id:'preserved',conversation_id:main.id,role:'user',text:'Keep this history',created_at:at}]
 if(shape==='root-field')Object.assign(state,{future_metadata:{version:2}})
 else if(shape==='conversation-field')Object.assign(main,{future_metadata:{version:2}})
 else Object.assign(main,{persona:42})
 const text=JSON.stringify(state),backup='existing backup remains untouched'
 await writeFile(path,text,{mode:0o600});await writeFile(path+'.before-schedules.json',backup,{mode:0o600})
 const host=new PersonalAgentHost({discoveryWindow:{quietMs:0,maxMs:0},path,userScope:'fixture',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 try{
  await assert.rejects(host.open({deferBackground:true}),{code:'state_schema_incompatible'})
  await host.close()
  assert.equal(await readFile(path,'utf8'),text)
  assert.equal(await readFile(path+'.before-schedules.json','utf8'),backup)
  assert.equal((await readdir(dir)).some(name=>name.includes('.state_corrupt-')),false)
 }finally{await host.close().catch(()=>undefined);await rm(dir,{recursive:true,force:true})}
})
