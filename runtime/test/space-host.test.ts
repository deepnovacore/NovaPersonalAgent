import type {SpaceHostModules} from '../src/space-host/config.js';
import type {RelaySdkClient,SignedEnvelope} from '../src/space-host/relay-transport.js';
import type {PersonalMemoryResource} from '../src/memory/personal-memory.js';
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {realpath,mkdtemp,readFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {PersonalAgentHost} from '../src/personal-agent/host.js';
import {SuggestionPool} from '../src/core/suggestions.js';
import {SpaceHost,type SpaceHostTransport} from '../src/space-host/service.js';
import {displaySnapshot} from '../src/space-host/projection.js';
import './helpers/space-host-sync-open.js'

test('source processing display exposes bounded profile text without inference source details',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'space-source-status-')),host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'one-space',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null});
 try{await host.open({deferBackground:true});const read=host.snapshot.bind(host);host.snapshot=()=>({...read(),profile_preparation:{...read().profile_preparation,status:'working',needs_update:true,draft:{about:{text:'private inferred portrait',refs:[]},work:[],interests:[]},sources:[{id:'private-ref',version:'private-version',observed_at:new Date().toISOString(),label:'private source'}]}}) as ReturnType<typeof host.snapshot>;
  const snapshot=displaySnapshot(host) as unknown as Record<string,unknown>;assert.deepEqual(snapshot.source_processing,{status:'working',needs_update:true});assert.equal(JSON.stringify(snapshot).includes('private-ref'),false);assert.equal(JSON.stringify(snapshot).includes('private source'),false);assert.equal((snapshot.profile_presentation as {about:string}).about,'private inferred portrait');assert.equal('profile_preparation' in snapshot,false);
  host.snapshot=()=>({...read(),profile_preparation:{...read().profile_preparation,status:'future-private-status',needs_update:false}}) as unknown as ReturnType<typeof host.snapshot>;assert.deepEqual((displaySnapshot(host) as unknown as Record<string,unknown>).source_processing,{status:'idle',needs_update:false});
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
});

test('Host retains Life idempotency, remaps dependencies, conflicts, and display allowlist after restart',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'space-host-'));const sent:Record<string,unknown>[]=[];
 const transport:SpaceHostTransport={start:()=>Promise.resolve(()=>{ /* Test callback intentionally has no side effects. */ }),send:(_to,body)=>{sent.push(body);return Promise.resolve();},stream:()=>Promise.resolve(),clients:()=>['phone']};
 const make=()=>new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null});
 let host=make(),space=new SpaceHost({path:join(dir,'space.json'),space:'s',host,transport});
 const intent=(op_id:string,input:Record<string,unknown>,extra={})=>({v:1,type:'intent',op_id,kind:'life.mutate',input,created_at:Date.now(),...extra});
 try{await host.open({deferBackground:true});await space.open();
  const goal=intent('g',{op:'create',kind:'goal',title:'Goal'},{temp_id:'local-g'});await space.receive('phone',goal);await space.receive('phone',goal);
  assert.equal(host.life.snapshot().goals.length,1);
  await space.receive('phone',intent('t',{op:'create',kind:'todo',title:'Todo',goal_id:'local-g'},{depends_on:['g']}));
  assert.equal(host.life.snapshot().todos[0]!.goal_id,host.life.snapshot().goals[0]!.id);
  await space.receive('phone',intent('p',{op:'profile',about:'first'},{base_version:0}));
  assert.ok(!['accepted','completed'].includes(String(sent.find(x=>x.op_id==='p')?.status)),'a hand-written profile intent is not applied');assert.deepEqual(host.life.snapshot().profile,{about:'',version:0});
  const snapshot=space.snapshot();assert.ok(Array.isArray(snapshot.timeline));assert.ok(Array.isArray(snapshot.chat));assert.equal('receipts' in snapshot,false);
  const revision=space.snapshot().revision;await space.close();await host.close();host=make();space=new SpaceHost({path:join(dir,'space.json'),space:'s',host,transport});await host.open({deferBackground:true});await space.open();await space.receive('phone',goal);assert.equal(host.life.snapshot().goals.length,1);await space.receive('phone',intent('next',{op:'create',kind:'idea',title:'after restart'}));assert.ok(space.snapshot().revision>revision);
 }finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
});

test('real PersonalAgentHost model path streams preview, survives disconnect and executes retried chat once',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'space-chat-'));const sent:Record<string,unknown>[]=[];const previews:Record<string,unknown>[]=[];let calls=0,finish!:()=>void;const gate=new Promise<void>(r=>{finish=r});let offline=false;
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null});
 host.setConversationRuntime((_conversation,emit)=>Promise.resolve(({runTurn:async()=>{calls++;emit({type:'caption',role:'assistant',text:'preview',final:false});await gate;return {assistant:'durable reply'}},close:()=>Promise.resolve()})),()=>{ /* Test callback intentionally has no side effects. */ });
 const transport:SpaceHostTransport={start:()=>Promise.resolve(()=>{ /* Test callback intentionally has no side effects. */ }),send:(_to,body)=>{if(offline)return Promise.reject(Error('offline'));sent.push(body);return Promise.resolve();},stream:(_to,body)=>{previews.push(body);return Promise.resolve();},clients:()=>['phone']};
 const space=new SpaceHost({path:join(dir,'space.json'),space:'s',host,transport});const value={v:1,type:'intent',op_id:'chat-1',kind:'chat.send',created_at:Date.now(),expires_at:Date.now()+30000,input:{conversation_id:'chat:main',text:'hi'}};
 try{await host.open({deferBackground:true});await space.open();await space.receive('phone',value);await space.receive('phone',value);await new Promise(r=>setImmediate(r));assert.equal(calls,1);assert.equal(previews[0]?.type,'chat.delta');offline=true;finish();await space.waitForChats();offline=false;await space.flush();assert.equal(sent.filter(x=>x.type==='chat.final').length,1);assert.equal(sent.find(x=>x.type==='chat.final')?.text,'durable reply');assert.equal(space.snapshot().chat.find(row=>row.role==='user')?.id,'user_chat-1');assert.equal(space.snapshot().chat.find(row=>row.role==='user')?.turn_id,'chat-1');assert.ok(host.snapshot().notifications.pending_intents>0||host.notifications.snapshot().deliveries.some(row=>row.source.type==='space_chat'));await space.receive('phone',value);assert.equal(calls,1)}finally{finish();await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
});

test('model failure reason survives final delivery, snapshot and Host restart without provider details',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'space-failure-')),sent:Record<string,unknown>[]=[];
 const make=()=>new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null});
 let host=make();host.setConversationRuntime(()=>Promise.resolve({runTurn:()=>Promise.reject(Object.assign(Error('sk-secret https://private.example'),{reason:'provider_http_auth'})),close:()=>Promise.resolve()}),()=>undefined);
 const transport:SpaceHostTransport={start:()=>Promise.resolve(()=>undefined),send:(_to,body)=>{sent.push(body);return Promise.resolve()},stream:()=>Promise.resolve(),clients:()=>['phone']};
 const space=new SpaceHost({path:join(dir,'space.json'),space:'s',host,transport});
 try{await host.open({deferBackground:true});await space.open();await space.receive('phone',{v:1,type:'intent',op_id:'chat',kind:'chat.send',created_at:Date.now(),expires_at:Date.now()+30000,input:{conversation_id:'chat:main',text:'hi'}});await space.waitForChats();
  assert.equal(sent.find(row=>row.type==='chat.final')?.error,'authentication');assert.equal(space.snapshot().chat.find(row=>row.role==='user')?.failure_reason,'authentication');assert.equal(JSON.stringify(sent).includes('sk-secret'),false);assert.equal((await readFile(join(dir,'personal.json'),'utf8')).includes('sk-secret'),false);
  await space.close();await host.close();host=make();await host.open({deferBackground:true});assert.equal(host.spaceChatMessages().find(row=>row.role==='user')?.failure_reason,'authentication');
 }finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
});

test('Host cancellation aborts active model and rejects goal-shaped mobile actions',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'space-cancel-'));let calls=0;const sent:Record<string,unknown>[]=[];
 let modelEntered!:()=>void;
 const modelStarted=new Promise<void>(resolve=>{modelEntered=resolve});
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null});
 host.setConversationRuntime(()=>Promise.resolve(({runTurn:(_text,signal)=>{calls++;modelEntered();return new Promise<never>((_resolve,reject)=>signal.addEventListener('abort',()=>reject(Error('conversation_cleared')),{once:true}));},close:()=>Promise.resolve()})),()=>{ /* Test callback intentionally has no side effects. */ });
 const transport:SpaceHostTransport={start:()=>Promise.resolve(()=>{ /* Test callback intentionally has no side effects. */ }),send:(_to,body)=>{sent.push(body);return Promise.resolve();},stream:()=>Promise.resolve(),clients:()=>['phone']};const space=new SpaceHost({path:join(dir,'space.json'),space:'s',host,transport});
 try{await host.open({deferBackground:true});await space.open();await space.receive('phone',{v:1,type:'intent',op_id:'chat',kind:'chat.send',created_at:Date.now(),expires_at:Date.now()+30000,input:{conversation_id:'chat:main',text:'hi'}});await modelStarted;await space.receive('phone',{v:1,type:'intent',op_id:'cancel',kind:'chat.cancel',created_at:Date.now(),input:{op_id:'chat'}});await space.waitForChats();assert.equal(calls,1);assert.equal(sent.find(x=>x.type==='chat.final')?.status,'cancelled');await assert.rejects(space.requestMobileAction('phone',{tool:'device_run_task',args:{goal:'plan my day'}}));const action=await space.requestMobileAction('phone',{tool:'reminder.create',args:{title:'Test',due:'2026-10-24T00:00:00.000Z'}});await space.receive('phone',{v:1,type:'intent',op_id:'result',kind:'mobile.result',created_at:Date.now(),input:{action_id:action.action_id,status:'unknown'}});assert.equal(space.mobileResult(action.action_id)?.status,'unknown')}finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
});

test('key delivery persists one randomized envelope per epoch and recipient across ambiguous retry and restart',async()=>{
 const {DurableKeyDelivery}=await import('../src/space-host/key-delivery.js');const dir=await mkdtemp(join(await realpath(tmpdir()),'space-keys-'));let generated=0,sends=0;const payloads:unknown[]=[];
 const options={path:join(dir,'keys.json'),create:()=>Promise.resolve(({random:++generated})),send:(value:Record<string,unknown>)=>{payloads.push(value);if(++sends===1)return Promise.reject(Error('lost response'));;return Promise.resolve();}};
 try{let delivery=new DurableKeyDelivery(options);await delivery.open();await assert.rejects(delivery.deliver(1,'phone'));delivery=new DurableKeyDelivery(options);await delivery.open();await delivery.deliver(1,'phone');await delivery.deliver(1,'phone');assert.equal(generated,1);assert.deepEqual(payloads[0],payloads[1]);assert.equal(sends,2);await delivery.deliver(2,'phone');assert.equal(generated,2)}finally{await rm(dir,{recursive:true,force:true})}
});

test('pairing computes fingerprint locally, pins returned keys, and invitation uses local Host key',async()=>{
 const {SpaceHostController}=await import('../src/space-host/config.js');const dir=await mkdtemp(join(await realpath(tmpdir()),'space-pinning-'));const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null});
 const pinned={selected_version:1,device:'phone',signingPublicKey:{x:'signed'},encryptionPublicKey:{x:'encrypted'}},identity={device:'host',signingPublicKey:{x:'host-sign'},signingPrivateKey:{d:'host'},encryptionPublicKey:{x:'host-enc'},encryptionPrivateKey:{d:'enc'}};
 let confirmations=0,requestState:'valid'|'missing'|'expired'='valid';const sdk={crypto:{deviceFingerprint:()=> 'local-fingerprint'},RelayClient:class { pendingPairings(){return Promise.resolve(requestState==='missing'?[]:[{...pinned,id:'request',space:'s',expiresAt:Date.now()+(requestState==='expired'?-1:10000),fingerprint:'relay-forged'}]);} confirmPairing(){confirmations++;return Promise.resolve({...pinned,encryptionPublicKey:{x:'attacker'}});} createInvitation(){return Promise.resolve({id:'invite',space:'attacker',host:'attacker',hostSigningPublicKey:{x:'attacker'}});}}} as unknown as SpaceHostModules;
 const config={v:1 as const,mode:'host' as const,space:'s',personal_path:host.path,relay_url:'https://relay.example',epoch:1,identity,content_key:'x'.repeat(43),members:[]};const controller=new SpaceHostController(join(dir,'config.json'),config,host,sdk);
 try{requestState='missing';await assert.rejects(controller.confirmPairing('request','local-fingerprint'),/pairing_request_expired/);requestState='expired';await assert.rejects(controller.confirmPairing('request','local-fingerprint'),/pairing_request_expired/);assert.equal(confirmations,0);assert.equal(config.members.length,0);requestState='valid';await assert.rejects(controller.confirmPairing('request','relay-forged'),/pairing_fingerprint_mismatch/);assert.equal(confirmations,0);await assert.rejects(controller.confirmPairing('request','local-fingerprint'),/pairing_key_mismatch/);assert.equal(config.members.length,0);const invitation=await controller.invitation();assert.deepEqual(invitation.hostSigningPublicKey,identity.signingPublicKey);assert.equal(invitation.space,'s');assert.equal(invitation.host,'host')}finally{await rm(dir,{recursive:true,force:true})}
});

test('mobile model tool schema advertises explicit actions and rejects a planning goal',async()=>{
 const {compileToolSchema}=await import('../src/core/tool-schema.js');const {spaceMobileArguments}=await import('../src/space-host/mobile-tools.js');
 const tools=compileToolSchema([],{includeSpaceMobile:true});assert.ok(tools.bindings.has('mobile__action'));assert.equal(tools.bindings.get('mobile__action')?.kind,'host');assert.equal(spaceMobileArguments.safeParse({operation:'action',device:'phone',goal:'plan the day'}).success,false);assert.equal(spaceMobileArguments.safeParse({operation:'action',device:'phone',action:{tool:'calendar.read',args:{start:'2026-10-23T00:00:00Z',end:'2026-10-24T00:00:00Z'}}}).success,true)
});

test('transport verifies and skips stale epoch before cursor ACK; key delivery precedes business send',async()=>{
 const {createRelaySpaceTransport}=await import('../src/space-host/relay-transport.js');const dir=await mkdtemp(join(await realpath(tmpdir()),'space-transport-'));let subscription:Parameters<RelaySdkClient['start']>[0]|undefined;const order:string[]=[];let received=0;
 const client={send:()=>{order.push('business');return Promise.resolve();},stream:()=>Promise.resolve(),start:(value:NonNullable<typeof subscription>)=>{subscription=value;return()=>{ /* Test callback intentionally has no side effects. */ }}};
 const crypto={encryptBody:()=> Promise.resolve('cipher'),decryptBody:()=>Promise.resolve(({v:1,type:'intent'})),signEnvelope:(value:Omit<SignedEnvelope,'sig'>)=>Promise.resolve(({...value,sig:'sig'})),verifyEnvelope:()=>{order.push('verified')},signControl:()=>Promise.resolve('')};
 try{const transport=await createRelaySpaceTransport({path:join(dir,'cache.json'),space:'s',epoch:2,identity:{device:'host',signingPublicKey:{},signingPrivateKey:{},encryptionPublicKey:{},encryptionPrivateKey:{}},members:{phone:{}},historicalMembers:{revoked:{}},contentKey:new Uint8Array(32),client,crypto,beforeSend:()=>{order.push('key');return Promise.resolve();}});const stop=await transport.start(()=>{received++;return Promise.resolve();},{load:()=>0,save:()=>Promise.resolve()});const old={v:1 as const,space:'s',id:'old',from:'phone',to:'host',chan:'mailbox' as const,epoch:1,expiresAt:null,body:'cipher',sig:'sig'};await subscription!.onMailbox(old,1);assert.equal(received,0);assert.deepEqual(order,['verified']);await subscription!.onMailbox({...old,from:'revoked'},2);assert.equal(received,0);assert.deepEqual(order,['verified','verified']);await subscription!.onMailbox({...old,epoch:2},2);assert.equal(received,1);await transport.send('phone',{type:'snapshot'},'msg');assert.deepEqual(order.slice(-2),['key','business']);await stop()}finally{await rm(dir,{recursive:true,force:true})}
});

test('Space settings isolate blackboard, knowledge, memory, owner and usage paths before composition',async()=>{
 const {scopeHostSpaceSettings}=await import('../src/space-host/config.js');const {settingsSchema}=await import('../src/config/config.js');const base=settingsSchema.parse({executors:[]});const identity={device:'host',signingPublicKey:{},signingPrivateKey:{},encryptionPublicKey:{},encryptionPrivateKey:{}};
 const scoped=scopeHostSpaceSettings(base,{v:1,mode:'host',space:'space-key',personal_path:'/private/new-space/personal.json',relay_url:'https://relay.example',epoch:1,identity,content_key:'x'.repeat(43),members:[]});
 for(const field of ['blackboard_path','knowledge_path','memory_path','workspace_graph_path'] as const){assert.ok(scoped[field].startsWith('/private/new-space/personal.json.'));assert.notEqual(scoped[field],base[field])}assert.equal(scoped.blackboard_owner_id,'space-key');assert.equal(scoped.memory_user_id,'space-key');assert.equal(scoped.memory_connection,'local');assert.equal(scoped.memory_token,null)
});

test('successful envelope cache compacts and settles while ambiguous failures reuse exact ciphertext',async()=>{
 const {createRelaySpaceTransport}=await import('../src/space-host/relay-transport.js');const {readFile}=await import('node:fs/promises');const dir=await mkdtemp(join(await realpath(tmpdir()),'space-cache-'));const envelopes:SignedEnvelope[]=[];let fail=true;
 const client={send:(value:SignedEnvelope)=>{envelopes.push(value);if(fail)return Promise.reject(Error('lost response'));;return Promise.resolve();},stream:()=>Promise.resolve(),start:()=>()=>{ /* Test callback intentionally has no side effects. */ }};
 const crypto={encryptBody:()=> Promise.resolve('x'.repeat(100000)),decryptBody:()=>Promise.resolve(({})),signEnvelope:(value:Omit<SignedEnvelope,'sig'>)=>Promise.resolve(({...value,sig:'sig'})),verifyEnvelope:()=>{ /* Test callback intentionally has no side effects. */ },signControl:()=>Promise.resolve('')};
 try{const transport=await createRelaySpaceTransport({path:join(dir,'cache.json'),space:'s',epoch:1,identity:{device:'host',signingPublicKey:{},signingPrivateKey:{},encryptionPublicKey:{},encryptionPrivateKey:{}},members:{phone:{}},contentKey:new Uint8Array(32),client,crypto});const payload={text:'a'.repeat(300000)};await assert.rejects(transport.send('phone',payload,'uncertain'));fail=false;await transport.send('phone',payload,'uncertain');assert.deepEqual(envelopes[0],envelopes[1]);await transport.settle?.('uncertain');for(let index=0;index<120;index++){await transport.send('phone',payload,'snapshot-'+index);await transport.settle?.('snapshot-'+index)}assert.ok((await readFile(join(dir,'cache.json'))).length<1024);assert.equal(envelopes.length,122)}finally{await rm(dir,{recursive:true,force:true})}
});

test('completed chat enters existing notification outbox and scoped push once while phone disconnects',async()=>{
 const {SpacePushDelivery}=await import('../src/space-host/push.js');const {spaceRelayNotificationAdapter}=await import('../src/notifications/adapters/space-relay.js');const dir=await mkdtemp(join(await realpath(tmpdir()),'space-chat-push-'));let pushes=0,offline=false,finish!:()=>void;const gate=new Promise<void>(resolve=>{finish=resolve});const spaceRef:{value?:SpaceHost}={};
 const push=new SpacePushDelivery({path:join(dir,'push.json'),gatewayUrl:'https://gateway.example',request:()=>{pushes++;return Promise.resolve(new Response(JSON.stringify({status:'accepted'}),{status:200,headers:{'content-type':'application/json'}}));}});
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null,notificationAdapters:[spaceRelayNotificationAdapter(()=>spaceRef.value)]});
 host.setConversationRuntime(()=>Promise.resolve(({runTurn:async()=>{await gate;return {assistant:'finished after disconnection'}},close:()=>Promise.resolve()})),()=>{ /* Test callback intentionally has no side effects. */ });
 const sent:Record<string,unknown>[]=[];const transport:SpaceHostTransport={start:()=>Promise.resolve(()=>{ /* Test callback intentionally has no side effects. */ }),send:(_to,body)=>{if(offline)return Promise.reject(Error('offline'));sent.push(body);return Promise.resolve();},stream:()=>Promise.resolve(),clients:()=>['phone']};const space=spaceRef.value=new SpaceHost({path:join(dir,'space.json'),space:'s',host,transport,push});
 try{await host.open({deferBackground:true});await space.open();await host.command({type:'personal.command',request_id:'name',method:'identity.configure',params:{assistant_name:'小星'}});await host.notifications.bind({id:'space-relay',provider:'space-relay',identity:'s',generation:1,user_scope:'test',status:'ready'});await host.configureNotifications('space-relay');host.startBackgroundWork();await host.flushNotifications();await space.receive('phone',{v:1,type:'intent',op_id:'register',kind:'push.register',created_at:Date.now(),input:{handle:'handle',credential:'credential'}});await space.receive('phone',{v:1,type:'intent',op_id:'chat',kind:'chat.send',created_at:Date.now(),expires_at:Date.now()+30000,input:{conversation_id:'chat:main',text:'hi'}});offline=true;finish();await space.waitForChats();assert.equal(pushes,1);assert.ok(host.notifications.snapshot().deliveries.some(row=>row.source.type==='space_chat'&&row.status==='accepted'&&row.title==='小星'));offline=false;await space.flush();await space.dispatchNotifications();await space.flush();assert.equal(pushes,1);assert.equal(sent.filter(row=>row.type==='chat.final').length,1)}finally{finish();await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
});

test('Host reconnect republishes authoritative snapshot after an accepted receipt survived a crash alone',async()=>{
 const {readFile,writeFile}=await import('node:fs/promises');const dir=await mkdtemp(join(await realpath(tmpdir()),'space-receipt-crash-'));let sent:Record<string,unknown>[]=[];let offline=true;const transport:SpaceHostTransport={clients:()=>['phone'],start:()=>Promise.resolve(()=>{ /* Test callback intentionally has no side effects. */ }),stream:()=>Promise.resolve(),send:(_to,body)=>{if(offline)return Promise.reject(Error('offline'));sent.push(body);return Promise.resolve();}};
 const make=()=>new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null});let host=make(),space=new SpaceHost({path:join(dir,'space.json'),space:'s',host,transport});
 try{await host.open({deferBackground:true});await space.open();await space.receive('phone',{v:1,type:'intent',op_id:'created',kind:'life.mutate',created_at:Date.now(),input:{op:'create',kind:'todo',title:'durable authoritative change'}});await space.close();await host.close();const journal=JSON.parse(await readFile(join(dir,'space.json'),'utf8')) as {outbox:{body:{type:string}}[]};journal.outbox=journal.outbox.filter((row:{body:{type:string}})=>row.body.type==='receipt');await writeFile(join(dir,'space.json'),JSON.stringify(journal));host=make();space=new SpaceHost({path:join(dir,'space.json'),space:'s',host,transport});offline=false;sent=[];await host.open({deferBackground:true});await space.open();const snapshot=sent.find(row=>row.type==='snapshot')?.snapshot as {todos:{title:string}[]}|undefined;assert.equal(snapshot?.todos[0]?.title,'durable authoritative change');assert.equal(host.life.snapshot().todos.length,1)}finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
});

test('source intent text is never retained in the Host journal before or after ledger application',async()=>{
 const {readFile}=await import('node:fs/promises');const dir=await mkdtemp(join(await realpath(tmpdir()),'space-source-private-'));const secret='private-source-text-that-must-have-one-authority';const journalPath=join(dir,'space.json');let inspected=false;
 const memory={open:()=>Promise.resolve(),close:()=>Promise.resolve(),receiveSpaceSourceInput:async()=>{const admitted=await readFile(journalPath,'utf8');assert.equal(admitted.includes(secret),false);inspected=true;return {evidence_id:'evidence',retained:true}}} as unknown as PersonalMemoryResource;
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null});const transport:SpaceHostTransport={clients:()=>['phone'],start:()=>Promise.resolve(()=>{ /* Test callback intentionally has no side effects. */ }),stream:()=>Promise.resolve(),send:()=>Promise.resolve()};const space=new SpaceHost({path:journalPath,space:'s',host,transport});
 try{await host.open({deferBackground:true});await space.open();await space.receive('phone',{v:1,type:'intent',op_id:'source',kind:'source.input',created_at:Date.now(),input:{kind:'source_fact',source_id:'calendar',grant_revision:1,resource_id:'event',source_version:'v1',text:secret,relation:'self',occurred_at:'2026-10-23T00:00:00.000Z'}});assert.equal(inspected,true);assert.equal((await readFile(journalPath,'utf8')).includes(secret),false)}finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
});

test('a caller flush returns without chasing rows queued after it started, and the next pass delivers them',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'space-flush-window-')),journalPath=join(dir,'space.json'),delivered:string[]=[];
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null});
 const gate=()=>{let resolve!:()=>void;const promise=new Promise<void>(done=>{resolve=done});return {promise,resolve}};
 const firstSend=gate(),releaseFirst=gate(),nextQueued=gate(),nextSend=gate(),releaseNext=gate();
 const queued=async()=>{const saved=JSON.parse(await readFile(journalPath,'utf8')) as {outbox:{body:Record<string,unknown>}[]};return saved.outbox.map(row=>String(row.body.id))};
 const within=async<T>(work:Promise<T>,detail:string)=>{let timer:ReturnType<typeof setTimeout>|undefined;try{return await Promise.race([work,new Promise<never>((_,reject)=>{timer=setTimeout(()=>reject(Error(detail)),15000)})])}finally{clearTimeout(timer)}};
 const transport:SpaceHostTransport={start:()=>Promise.resolve(()=>undefined),stream:()=>Promise.resolve(),clients:()=>['phone'],send:async(_to,body)=>{
  if(body.id==='trigger'){firstSend.resolve();await releaseFirst.promise}
  if(body.id==='follow-up'){nextSend.resolve();await releaseNext.promise}
  delivered.push(String(body.id))
 }};
 const space=new SpaceHost({path:journalPath,space:'s',host,transport});
 let initial:Promise<void>|undefined,followUp:Promise<void>|undefined;
 try{
  await host.open({deferBackground:true});await space.open();
  initial=space.notify({v:1,type:'notification',title:'first',body:'first'},'trigger');
  await within(firstSend.promise,'first send did not begin');
  // notify calls flush only after its journal write completes. Observe that boundary while the first send is blocked.
  const flush=space.flush.bind(space);
  space.flush=()=>{const pass=flush();nextQueued.resolve();return pass};
  followUp=space.notify({v:1,type:'notification',title:'later',body:'later'},'follow-up');
  await within(nextQueued.promise,'follow-up did not enter the flush queue');
  assert.ok((await queued()).includes('follow-up'));
  releaseFirst.resolve();
  await within(Promise.all([initial,nextSend.promise]),'first caller must return while the follow-up send is blocked');
  assert.ok(delivered.includes('trigger'));
  assert.ok(!delivered.includes('follow-up'));
  releaseNext.resolve();await within(followUp,'follow-up did not complete');
  assert.ok(delivered.includes('follow-up'));
  assert.deepEqual(await queued(),[]);
 }finally{releaseFirst.resolve();releaseNext.resolve();await Promise.allSettled([initial,followUp]);await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
});


test('Host rejects stale Client chat targeting a conversation now in plan mode',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'space-plan-read-only-'));let calls=0;const sent:Record<string,unknown>[]=[];
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null});
 host.setConversationRuntime(()=>Promise.resolve({runTurn:()=>{calls++;return Promise.resolve({assistant:'should not run'})},close:()=>Promise.resolve()}),()=>undefined);
 const transport:SpaceHostTransport={clients:()=>['phone'],start:()=>Promise.resolve(()=>undefined),send:(_to,body)=>{sent.push(body);return Promise.resolve()},stream:()=>Promise.resolve()};
 const space=new SpaceHost({path:join(dir,'space.json'),space:'test',host,transport});
 try{
  await host.open({deferBackground:true});await space.open();
  const show=await host.command({type:'personal.command',request_id:'show',method:'presentation.set',params:{mode:'workbench'}},{client_id:'desktop:local'}) as {ok:boolean};assert.equal(show.ok,true);
  const mode=await host.command({type:'personal.command',request_id:'plan-mode',method:'conversations.mode',params:{id:'chat:main',mode:'plan'}},{client_id:'desktop:local'}) as {ok:boolean};assert.equal(mode.ok,true);
  await space.receive('phone',{v:1,type:'intent',op_id:'stale-chat',kind:'chat.send',input:{conversation_id:'chat:main',text:'continue'},created_at:Date.now(),expires_at:Date.now()+30000});await space.waitForChats();
  assert.equal(calls,0);assert.equal(sent.find(row=>row.type==='receipt'&&row.op_id==='stale-chat')?.error,'conversation_read_only');
  assert.equal(host.spaceChatMessages().length,0);
 }finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
});

test('a relay transport failure reaches the client as a closed code, not raw fetch text',async()=>{
 const {SpaceHostController}=await import('../src/space-host/config.js');const dir=await mkdtemp(join(await realpath(tmpdir()),'space-relay-down-'));const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 const identity={device:'host',signingPublicKey:{x:'host-sign'},signingPrivateKey:{d:'host'},encryptionPublicKey:{x:'host-enc'},encryptionPrivateKey:{d:'enc'}},offline=new TypeError('fetch failed'),sdk={crypto:{deviceFingerprint:()=>'local-fingerprint'},RelayClient:class { pendingPairings(){return Promise.reject(offline);} createInvitation(){return Promise.reject(offline);} }}
 const config={v:1 as const,mode:'host' as const,space:'s',personal_path:host.path,relay_url:'https://relay.example',epoch:1,identity,content_key:'x'.repeat(43),members:[]},controller=new SpaceHostController(join(dir,'config.json'),config,host,sdk as unknown as SpaceHostModules)
 try{await assert.rejects(controller.pairings(),/^Error: relay_unreachable$/u);await assert.rejects(controller.invitation(),/^Error: relay_unreachable$/u)}finally{await host.close();await rm(dir,{recursive:true,force:true})}
});

test('a relay that does not answer a pairing read never holds up other commands or the conversation queue',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'space-pairings-slow-'));const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 let release!:()=>void;const gate=new Promise<void>(resolve=>{release=resolve})
 host.setSpaceHost({pairings:async()=>{await gate;return []},open:()=>Promise.resolve(),close:()=>Promise.resolve(),status:()=>({mode:'host'})} as unknown as Parameters<typeof host.setSpaceHost>[0])
 const local={client_id:'desktop:local'}
 try{
  await host.open({deferBackground:true})
  const denied=await host.command({type:'personal.command',request_id:'remote-pairings',method:'space.pairings',params:{}},{client_id:'phone'}) as {error?:string};assert.equal(denied.error,'local_desktop_required')
  const pairings=host.command({type:'personal.command',request_id:'pairings',method:'space.pairings',params:{}},local) as Promise<{ok:boolean;data:unknown}>
  const other=host.command({type:'personal.command',request_id:'create',method:'conversations.create',params:{}},local)
  const first=await Promise.race([other,new Promise(resolve=>setTimeout(()=>resolve('blocked'),1000))]);assert.notEqual(first,'blocked');assert.equal((first as {ok:boolean}).ok,true)
  release();assert.deepEqual(await pairings,{type:'personal.result',request_id:'pairings',ok:true,data:[]})
 }finally{release();await host.close();await rm(dir,{recursive:true,force:true})}
});

test('profile edits from any paired device reach the Host as personal commands, with capabilities per device',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'space-profile-edit-'));const sent:Record<string,unknown>[]=[];
 const transport:SpaceHostTransport={start:()=>Promise.resolve(()=>{ /* Test callback intentionally has no side effects. */ }),send:(_to,body)=>{sent.push(body);return Promise.resolve();},stream:()=>Promise.resolve(),clients:()=>['owner-phone','tablet']};
 const host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null});
 const space=new SpaceHost({path:join(dir,'space.json'),space:'s',host,transport,owner:()=>'owner-phone'});
 const calls:{method:string;params:unknown}[]=[];
 const intent=(op_id:string,kind:string,input:Record<string,unknown>,extra={})=>({v:1,type:'intent',op_id,kind,input,created_at:Date.now(),...extra});
 const receipt=(op_id:string)=>sent.find(x=>x.op_id===op_id&&x.type==='receipt');
 try{await host.open({deferBackground:true});await space.open();
  // An older Host shape (no source processing, no memory) advertises neither.
  assert.deepEqual(space.snapshot('tablet').host_capabilities,[]);
  const memory={sourceProcessing:()=>Promise.resolve({}),forgetEntry:()=>Promise.resolve({})} as unknown as PersonalMemoryResource;
  (host.options as {memory:()=>PersonalMemoryResource|undefined}).memory=()=>memory;
  assert.deepEqual(space.snapshot('tablet').host_capabilities,['profile.edit.v1','memory.forget.v1'],'not only the owner');
  host.command=(command:{method:string;params:unknown})=>{calls.push({method:command.method,params:command.params});return Promise.resolve({ok:true,data:command.method==='profile.about'?{version:3}:{ok:true}})};
  await space.receive('tablet',intent('s1','profile.suppress',{section:'interests',names:['夜跑']}));
  await space.receive('tablet',intent('a1','profile.about',{about:'我自己写的'},{base_version:2}));
  await space.receive('tablet',intent('m1','memory.forget',{id:'mem-1',expected_version:'v7'}));
  assert.deepEqual(calls,[{method:'profile.suppress',params:{section:'interests',names:['夜跑']}},{method:'profile.about',params:{about:'我自己写的',expected_version:2}},{method:'memory.forget',params:{id:'mem-1',expected_version:'v7'}}]);
  assert.equal(receipt('s1')?.status,'accepted');assert.deepEqual(receipt('a1')?.result,{id:'profile',version:3});assert.equal(receipt('m1')?.status,'accepted');
  // Replays are answered from the journal, never applied twice.
  await space.receive('tablet',intent('s1','profile.suppress',{section:'interests',names:['夜跑']}));assert.equal(calls.length,3);
  // Malformed input and Host refusals come back as rejected receipts.
  await space.receive('tablet',intent('bad','profile.suppress',{section:'timeline',names:['x']}));assert.equal(receipt('bad')?.status,'rejected');assert.equal(calls.length,3);
  host.command=()=>Promise.resolve({ok:false,error:'version_conflict'});
  await space.receive('tablet',intent('a2','profile.about',{about:'stale'},{base_version:1}));assert.equal(receipt('a2')?.status,'conflict','a stale base asks the device to retry');
 }finally{await space.close();await host.close();await rm(dir,{recursive:true,force:true})}
});
