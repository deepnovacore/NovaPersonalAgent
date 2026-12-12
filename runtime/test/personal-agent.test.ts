import {UnifiedRetrieval} from '../src/memory/retrieval.js';
import {once} from 'node:events';
import {readFileSync} from 'node:fs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm, realpath } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { PersonalAgentHost, countSourceGroundedContextCards, type DiscoverySnapshot } from '../src/personal-agent/host.js';
import {DiscoveryWindow} from '../src/personal-agent/discovery-window.js';
import type {ContextInput} from '../src/personal-agent/context-candidates.js';
import { SuggestionPool } from '../src/core/suggestions.js';
import type { MemoryEntry } from '../src/memory/entry.js';
import type { PersonalMemoryResource } from '../src/memory/personal-memory.js';
import { parseDesktopControl } from '../src/desktop.js';
import { ClientCommands } from '../src/server/client-protocol.js';
// Quiet hours (default 22:00-08:00) follow the machine's zone unless a test sets one. These fixtures use fixed clocks
// (or the real clock) and expect delivery, so pin the zone instead of depending on where and when the suite runs.
process.env.TZ = 'UTC'
const now = new Date('2026-09-11T10:00:00Z');
const entry = (id = 'plan', version = 1): MemoryEntry => ({ id, version, content: 'Today prepare a demo', kind: 'plan', origin: 'stated', source_refs: [{ type: 'conversation', ref: 'conversation:1', observed_at: now.toISOString() }], observed_at: now.toISOString(), recorded_at: now.toISOString(), topic: 'work', status: 'active', corrected_to: null, confidence_note: null });
const proposal = (id = 'plan', version = 1) => ({ kind: 'question' as const, summary: 'Check demo materials?', why_now: 'You said the demo is today', evidence_refs: [] as string[], memory_refs: [{ entry_id: id, version }], timing: 'now' as const });
test('acceptance source-to-card proof requires a current source ref and version',()=>{
 const cards=[
  {tab:'goals' as const,refs:[{entry_id:'source:file-a',version:'v2'}]},
  {tab:'ideas' as const,refs:[{entry_id:'source:file-a',version:'v1'}]},
  {tab:'ideas' as const,refs:[{entry_id:'memory:unrelated',version:3}]},
  {tab:'ideas' as const,refs:[{entry_id:'memory:stated',version:4},{entry_id:'source:file-b',version:'v7'}]},
 ];
 const entries=[{kind:'file' as const,id:'source:file-a',version:'v2',content:'Current'}, {kind:'file' as const,id:'source:file-b',version:'v7',content:'Current'}];
 assert.deepEqual(countSourceGroundedContextCards(cards,entries),{cards:2,ideas:1,goals:1});
 assert.deepEqual(countSourceGroundedContextCards([],entries),{cards:0,ideas:0,goals:0});
});
test('discovery prioritizes dated open Life objects and excludes inactive objects without hiding history',async()=>{
 const f=await fixture()
 try{
  f.entries.clear()
  for(let i=0;i<20;i++)f.entries.set('fact'+i,{...entry('fact'+i),kind:'fact'})
  const life=(id:string,status:'open'|'done'|'cancelled',due:string):MemoryEntry=>({...entry(id),kind:'todo',life:{id,version:1,status,due,goal_id:null,idea_id:null,success_criteria:null}})
  f.entries.set('due',life('due','open','2026-09-12'))
  f.entries.set('later',life('later','open','2026-10-01'))
  f.entries.set('done',life('done','done','2026-09-10'))
  f.entries.set('cancelled',life('cancelled','cancelled','2026-09-10'))
  const snapshot=await f.host.discoverySnapshot()
  assert.deepEqual(snapshot.memory.slice(0,2).map(row=>row.id),['due','later'])
  assert.equal(snapshot.memory.some(row=>['done','cancelled'].includes(row.id)),false)
  assert.equal(f.host.snapshot().memory.entries.some(row=>row.id==='done'),true)
 }finally{await f.close()}
})
test('batch notifications coalesce and ready at the same revision is not swallowed',async()=>{
 const f=await fixture();let refreshes=0,discoveries=0
 const refresh=f.host.refreshMemory.bind(f.host)
 f.host.refreshMemory=async()=>{refreshes++;await refresh()}
 f.host.discover=()=>{discoveries++;return Promise.resolve()}
 try{
  await f.host.admit(proposal(),await f.host.discoverySnapshot());const id=f.host.snapshot().feed[0]!.id
  f.entries.delete('plan')
  await Promise.all(Array.from({length:200},()=>f.host.sourceChanged({revision:1,phase:'invalidated'})))
  assert.ok(refreshes<=2);assert.equal(discoveries,0);assert.equal(await f.host.canDeliver(id),false)
  await Promise.all(Array.from({length:200},()=>f.host.sourceChanged({revision:1,phase:'ready'})))
  assert.equal(discoveries,1)
  await f.host.sourceChanged({revision:1,phase:'ready'});assert.equal(discoveries,1)
  await f.host.sourceChanged({revision:3,phase:'ready'});assert.equal(discoveries,2)
  await f.host.sourceChanged({revision:2,phase:'ready'});assert.equal(discoveries,3,'an older batch completing later still triggers discovery')
 }finally{await f.close()}
})
test('source progress updates publish status at most every two seconds without refreshing memory or discovery',async t=>{
 const f=await fixture();let refreshes=0,discoveries=0
 f.host.refreshMemory=()=>{refreshes++;return Promise.resolve()}
 f.host.discover=()=>{discoveries++;return Promise.resolve()}
 let notices=0;const unsubscribe=f.host.subscribe(()=>{notices++})
 try{t.mock.timers.enable({apis:['setTimeout','Date']});for(let n=0;n<100;n++)f.host.sourceProgressChanged();assert.equal(notices,0);t.mock.timers.tick(2000);assert.equal(notices,1);for(let n=0;n<100;n++)f.host.sourceProgressChanged();t.mock.timers.tick(1999);assert.equal(notices,1);t.mock.timers.tick(1);assert.equal(notices,2);assert.equal(refreshes,0);assert.equal(discoveries,0)}finally{t.mock.timers.reset();unsubscribe();await f.close()}
})
test('failed batch refresh remains retryable and arrivals during refresh are drained',async()=>{
 const f=await fixture();const refresh=f.host.refreshMemory.bind(f.host);let fail=true,discoveries=0
 f.host.refreshMemory=async()=>{if(fail){fail=false;throw Error('temporary')}await refresh()}
 f.host.discover=()=>{discoveries++;return Promise.resolve()}
 try{
  await assert.rejects(f.host.sourceChanged({revision:1,phase:'invalidated'}),/temporary/)
  await f.host.sourceChanged({revision:1,phase:'invalidated'})
  await Promise.all([f.host.sourceChanged({revision:2,phase:'invalidated'}),f.host.sourceChanged({revision:2,phase:'ready'}),f.host.sourceChanged({revision:3,phase:'ready'})])
  assert.equal(discoveries,1)
 }finally{await f.close()}
})
async function fixture() { const dir = await mkdtemp(join(await realpath(tmpdir()), 'nova-host-')); const entries = new Map([['plan', entry()]]); const memory = { productSurfaces:true, get: (id: string) => Promise.resolve(entries.get(id) ?? null), list: () => Promise.resolve({ entries: [...entries.values()], cursor: null }) } as unknown as PersonalMemoryResource; const make = () => new PersonalAgentHost({discoveryWindow:{quietMs:0,maxMs:0}, path: join(dir, 'feed.json'), userScope: 'local', memory: () => memory, pool: new SuggestionPool(), now: () => now, evidence: ref => ref.startsWith('task:') ? { subject_key: 'task:demo', source: { type: 'task', ref }, task_ref: { work_id: 'demo' } } : ref.startsWith('conversation:') ? {subject_key:ref,source:{type:'conversation',ref}} : null }); const host = make(); await host.open(); return { dir, entries, host, make, close: async () => { await host.close(); await rm(dir, { recursive: true, force: true }); } }; }
test('ten positive deterministic admission cases with stable evidence; not live model quality', async () => { const f = await fixture(); try {
    const cases=JSON.parse(readFileSync(new URL('../../../tests/fixtures/personal-agent/v1/discovery-cases.json',import.meta.url),'utf8')) as {positive:{id:string;content:string;summary:string}[]};
    assert.equal(cases.positive.length,10);
    for (const example of cases.positive) {
        const id=example.id;
        f.entries.set(id,{...entry(id),content:example.content});
        const snapshot = await f.host.discoverySnapshot();
        assert.equal(await f.host.admit({...proposal(id),summary:example.summary}, snapshot), 'admitted');
    }
    assert.equal(f.host.snapshot().feed.length, 10);
    assert(f.host.snapshot().feed.every(item => item.delivery.spoken_at === null));
}
finally {
    await f.close();
} });
test('ten deterministic silence/rejection boundaries', async () => {
    const f = await fixture();
    try {
        const s = await f.host.discoverySnapshot(), p = proposal();
        const cases: [
            unknown,
            DiscoverySnapshot
        ][] = [
            [{ ...p, evidence_refs: [], memory_refs: [] }, s],
            [{ ...p, summary: '' }, s],
            [{ ...p, summary: 'a'.repeat(201) }, s],
            [{ ...p, why_now: 'a'.repeat(201) }, s],
            [{ ...p, kind: 'execute' }, s],
            [{ ...p, memory_refs: [{ entry_id: 'missing', version: 1 }] }, s],
            [{ ...p, memory_refs: [{ entry_id: 'plan', version: 2 }] }, s],
            [{ ...p, evidence_refs: ['task:outside'] }, s],
            [p, { ...s, user_scope: 'other' }],
            [{ ...p, priority: 100 }, s],
        ];
        for (const [input, snapshot] of cases)
            assert.equal(await f.host.admit(input, snapshot), 'rejected');
        assert.equal(f.host.snapshot().feed.length, 0);
    }
    finally {
        await f.close();
    }
});
test('dismissal remains active and dedupe survives restart and unrelated evidence', async () => {
    const f = await fixture();
    try {
        const s = await f.host.discoverySnapshot();
        assert.equal(await f.host.admit(proposal(), s), 'admitted');
        const id = f.host.snapshot().feed[0]!.id;
        await f.host.action({ id, action: 'dismiss' });
        assert.equal(f.host.snapshot().feed[0]!.lifecycle, 'active');
        await f.host.close();
        const reopened = f.make();
        await reopened.open();
        try {
            assert.equal(await reopened.admit({ ...proposal(), evidence_refs: ['conversation:unrelated'] }, { ...s, evidence_refs: ['conversation:unrelated'] }), 'suppressed_duplicate');
            assert.equal(await reopened.admit(proposal(), s), 'suppressed_duplicate');
            assert.equal(reopened.snapshot().feed[0]!.user_state, 'dismissed');
        }
        finally {
            await reopened.close();
        }
    }
    finally {
        await f.close();
    }
});
test('same task date key ignores extra runtime evidence', async () => { const f = await fixture(); try {
    const p = { ...proposal(), memory_refs: [], evidence_refs: ['task:1'] }, s = { ...await f.host.discoverySnapshot(), evidence_refs: ['task:1', 'task:2'] };
    assert.equal(await f.host.admit(p, s), 'admitted');
    assert.equal(await f.host.admit({ ...p, evidence_refs: ['task:1', 'task:2'] }, s), 'suppressed_duplicate');
}
finally {
    await f.close();
} });
test('memory correction race rejects admission and invalidates pending delivery', async () => { const f = await fixture(); try {
    const s = await f.host.discoverySnapshot();
    await f.host.admit(proposal(), s);
    const id = f.host.snapshot().feed[0]!.id;
    f.entries.set('plan', entry('plan', 2));
    assert.equal(await f.host.admit(proposal(), s), 'rejected');
    assert.equal(await f.host.canDeliver(id), false);
    assert.equal(f.host.snapshot().feed[0]!.lifecycle, 'invalidated');
    await assert.rejects(f.host.action({ id, action: 'presented' }));
    assert.equal(f.host.snapshot().feed[0]!.delivery.presented_at, null);
}
finally {
    await f.close();
} });
test('batch evidence invalidation commits only on change and retracts dependent suggestions',async()=>{
 const f=await fixture()
 try{
  const refs=['task:first','task:second'];const snapshot={...await f.host.discoverySnapshot(),evidence_refs:refs}
  assert.equal(await f.host.admit({...proposal(),evidence_refs:refs},snapshot),'admitted')
  const item=f.host.snapshot().feed[0]!,pool=f.host.options.pool
  assert.equal(pool.get(item.suggestion_id!)?.status,'pending')
  const before=f.host.snapshot().revision
  await f.host.invalidateEvidenceMany(['task:first','task:first','unrelated'])
  assert.equal(f.host.snapshot().revision,before+1)
  assert.equal(f.host.snapshot().feed[0]!.lifecycle,'invalidated')
  assert.equal(pool.get(item.suggestion_id!)?.status,'withdrawn')
  const invalidated=f.host.snapshot().revision
  await f.host.invalidateEvidenceMany(['task:first','task:second'])
  await f.host.invalidateEvidenceMany([])
  assert.equal(f.host.snapshot().revision,invalidated,'repeated and empty batches do not write the feed')
 }finally{await f.close()}
})
test('a suggestion withdrawn before it reached the user leaves no unread count; a seen one is left alone',async()=>{
 for(const seen of [false,true]){
  const f=await fixture()
  try{
   assert.equal(await f.host.admit(proposal(),await f.host.discoverySnapshot()),'admitted')
   await f.host.flushNotifications()
   const item=f.host.snapshot().feed[0]!
   const unread=()=>f.host.conversationSnapshot().unread_count
   const before=unread()
   if(seen)await f.host.action({id:item.id,action:'presented'})
   assert.equal(before,1)
   f.entries.set('plan',entry('plan',2))
   await f.host.revalidate()
   assert.equal(f.host.snapshot().feed[0]!.lifecycle,'invalidated')
   assert.equal(unread(),seen?before:0)
  }finally{await f.close()}
 }
})
test('delivery types remain independent and act requires explicit configured authorization', async () => { const f = await fixture(); try {
    await f.host.admit(proposal(), await f.host.discoverySnapshot());
    const id = f.host.snapshot().feed[0]!.id;
    await f.host.action({ id, action: 'presented' });
    assert(f.host.snapshot().feed[0]!.delivery.presented_at);
    assert.equal(f.host.snapshot().feed[0]!.delivery.spoken_at, null);
    await assert.rejects(f.host.action({ id, action: 'act' }), /unsupported/);
    await f.host.action({ id, action: 'snooze', snooze_until: '2026-09-12T00:00:00Z' });
    assert.equal(await f.host.canDeliver(id), false);
}
finally {
    await f.close();
} });
test('authenticated protocol validates bounded controls and remote request dedupe', async () => { const control = { type: 'personal.command', request_id: 'r1', method: 'discovery.configure', params: { enabled: false } }; assert.deepEqual(parseDesktopControl(JSON.stringify(control)), control); assert.throws(() => parseDesktopControl(JSON.stringify({ ...control, request_id: 'x'.repeat(129) }))); let count = 0; const remote = new ClientCommands('conn'), raw = JSON.stringify({ type: 'client.command', request_id: 'r1', connection_id: 'conn', payload: control }); await remote.receive(raw, () => { count++; }); await remote.receive(raw, () => { count++; }); assert.equal(count, 1); });
test('durable configuration, duplicate result and exclusive owner', async () => { const f = await fixture(); try {
    const other = f.make();
    await assert.rejects(other.open(), /locked/);
    const c = { type: 'personal.command', request_id: 'config', method: 'discovery.configure', params: { enabled: false, interval_minutes: 60 } };
    assert.deepEqual(await f.host.command(c), await f.host.command(c));
    await f.host.close();
    await other.open();
    try {
        assert.equal(other.snapshot().settings.discovery_enabled, false);
        assert.equal(other.snapshot().settings.discovery_interval_minutes, 60);
    }
    finally {
        await other.close();
    }
}
finally {
    await f.close();
} });
test('task result updates the same matter and preserves dismissal independently', async () => { const f = await fixture(); try {
    const p = { ...proposal(), memory_refs: [], evidence_refs: ['task:1'] }, s = { ...await f.host.discoverySnapshot(), evidence_refs: ['task:1'] };
    await f.host.admit(p, s);
    const id = f.host.snapshot().feed[0]!.id;
    await f.host.action({ id, action: 'dismiss' });
    await f.host.taskResult('demo', 'Demo completed');
    const item = f.host.snapshot().feed[0]!;
    assert.equal(item.id, id);
    assert.equal(item.lifecycle, 'resolved');
    assert.equal(item.user_state, 'dismissed');
    assert.equal(item.kind, 'task_result');
    await f.host.taskResult('independent', 'Another completed');
    assert.equal(f.host.snapshot().feed.length, 2);
}
finally {
    await f.close();
} });
test('concurrent command retries apply once and scope mismatch fails closed', async () => { const f = await fixture(); try {
    const command = { type: 'personal.command', request_id: 'same', method: 'discovery.configure', params: { enabled: false } };
    const [a, b] = await Promise.all([f.host.command(command), f.host.command(command)]);
    assert.deepEqual(a, b);
    await f.host.close();
    const other = new PersonalAgentHost({ ...f.host.options, userScope: 'another' });
    await assert.rejects(other.open(), /scope_mismatch/);
}
finally {
    await f.close();
} });
test('kernel ownership releases after owner process is killed; durable dedupe remains', async () => {
 const {fork}=await import('node:child_process');const {writeFile}=await import('node:fs/promises');
 const f=await fixture();let child:ReturnType<typeof fork>|undefined;
 try {
  const snapshot=await f.host.discoverySnapshot();await f.host.admit(proposal(),snapshot);await f.host.close();
  const script=join(f.dir,'lock-owner.mjs');await writeFile(script,`import {acquirePersonalLock} from ${JSON.stringify(new URL('../src/personal-agent/store.js',import.meta.url).href)};await acquirePersonalLock(${JSON.stringify(f.host.path)});process.on('message',()=>process.send('alive'));process.send('ready');`);
  child=fork(script,{stdio:['ignore','ignore','pipe','ipc']});await once(child,'message');
  const blocked=f.make();await assert.rejects(blocked.open(),/locked/);
  const exited=once(child,'exit');child.kill('SIGKILL');await exited;child=undefined;
  const recovered=f.make();await recovered.open();try{assert.equal(await recovered.admit(proposal(),snapshot),'suppressed_duplicate')}finally{await recovered.close()}
 }finally{child?.kill('SIGKILL');await f.close()}
})
test('turning discovery off fences an in-flight model proposal',async()=>{
 const f=await fixture();await f.host.close();let finish!:(value:ReturnType<typeof proposal>)=>void;let called!:()=>void;const started=new Promise<void>(resolve=>{called=resolve});
 const host=new PersonalAgentHost({...f.host.options,discover:async()=>{called();return await new Promise(resolve=>{finish=resolve})}});
 try{await host.open();const run=host.discover();await started;await host.command({type:'personal.command',request_id:'off',method:'discovery.configure',params:{enabled:false}});finish(proposal());await run;assert.equal(host.snapshot().feed.length,0)}finally{await host.close();await f.close()}
})
test('distinct concrete tasks sharing one preference remain distinct matters',async()=>{
 const f=await fixture();await f.host.close();
 const host=new PersonalAgentHost({...f.host.options,evidence:ref=>({subject_key:ref,source:{type:'task',ref},task_ref:{work_id:ref}})});
 try{await host.open();const snapshot={...await host.discoverySnapshot(),evidence_refs:['task:one','task:two']};assert.equal(await host.admit({...proposal(),evidence_refs:['task:one']},snapshot),'admitted');assert.equal(await host.admit({...proposal(),evidence_refs:['task:two']},snapshot),'admitted');assert.equal(host.snapshot().feed.length,2)}finally{await host.close();await f.close()}
})
test('discovery keeps distinct concrete tasks that share background memory and coalesces one task across evidence refs',async()=>{
 const f=await fixture();await f.host.close()
 const host=new PersonalAgentHost({...f.host.options,evidenceRefs:()=>['task:one','task:one-again','task:two'],evidence:ref=>({subject_key:ref==='task:one-again'?'task:one':ref,source:{type:'task',ref},task_ref:{work_id:ref==='task:one-again'?'task:one':ref}}),discover:()=>Promise.resolve([
  {...proposal(),kind:'question',summary:'First task',evidence_refs:['task:one']},
  {...proposal(),kind:'notify',summary:'Same task again',evidence_refs:['task:one-again']},
  {...proposal(),kind:'notify',summary:'Second task',evidence_refs:['task:two']},
 ])})
 try{await host.open();await host.discover();assert.deepEqual(host.snapshot().feed.map(item=>item.title),['First task','Second task'])}finally{await host.close();await f.close()}
})
test('private receipt replay explicitly requires a fresh projection',async()=>{
 const f=await fixture();try{const command={type:'personal.command',request_id:'page',method:'memory.list',params:{}};const first=await f.host.command(command) as {ok:boolean;data?:unknown};assert(first.ok&&first.data);const replay=await f.host.command(command) as {ok:boolean;data?:unknown;reload_required?:boolean};assert.equal(replay.ok,true);assert.equal(replay.reload_required,true);assert.equal(replay.data,undefined)}finally{await f.close()}
})


test('a supporting memory and a concrete task do not suppress each other in either admission order',async()=>{
 for(const memoryFirst of [true,false]) {
  const f=await fixture()
  try {
   const snapshot={...await f.host.discoverySnapshot(),evidence_refs:['task:one']}
   const memoryOnly=proposal(),task={...proposal(),evidence_refs:['task:one']}
   for(const candidate of memoryFirst?[memoryOnly,task]:[task,memoryOnly])assert.equal(await f.host.admit(candidate,snapshot),'admitted')
   assert.equal(f.host.snapshot().feed.length,2)
  }finally{await f.close()}
 }
})

test('Feishu authorization status and login do not depend on model discovery', async () => {
    const f = await fixture();
    const host = new PersonalAgentHost({...f.host.options, path:join(f.dir,'feishu.json'), discover: () => Promise.reject(Error('模型请求失败（HTTPStatus400）'))});
    try {
        await host.open();
        host.setFeishu({snapshot:()=>({available:true,configured:true,state:'unauthorized'}),open:()=>Promise.resolve(),close:()=>Promise.resolve(),command:()=>Promise.resolve({available:true,configured:true,state:'unauthorized'})});
        for (const method of ['feishu.status','feishu.login','feishu.complete','feishu.bot.configure']) {
            const result = await host.command({type:'personal.command',request_id:method,method,params:{}}) as {ok:boolean;data?:{state:string}};
            assert.equal(result.ok,true,method);
            assert.equal(result.data?.state,'unauthorized');
        }
    } finally { await host.close(); await f.close(); }
});

test('Feishu controls and delivery ledger stay separate from execution authorization', async () => {
    const f = await fixture();
    let calls=0;
    try {
        f.host.setFeishu({snapshot:()=>({available:true,state:'ready'}),open:()=>Promise.resolve(),close:()=>Promise.resolve(),command:(method)=>{calls++;return Promise.resolve({method})}});
        const command={type:'personal.command',request_id:'feishu-configure-test',method:'feishu.bot.configure',params:{enabled:true}};
        assert.equal((await f.host.command(command) as {ok:boolean}).ok,true);
        await f.host.command(command);assert.equal(calls,1);
        assert.deepEqual(f.host.snapshot().feishu,{available:true,state:'ready'});
        await f.host.admit(proposal(),await f.host.discoverySnapshot());
        const item=f.host.snapshot().feed[0]!;
        await f.host.imDelivered(item.id);
        const delivered=f.host.snapshot().feed[0]!;
        assert(delivered.delivery.im_sent_at);
        assert.equal(delivered.delivery.presented_at,null);
        assert.equal(delivered.delivery.notified_at,null);
        assert.equal(delivered.delivery.spoken_at,null);
        await f.host.action({id:item.id,action:'open'});
        await assert.rejects(f.host.action({id:item.id,action:'act'}),/unsupported/);
    } finally { await f.close(); }
});

test('shared C retrieval reuses exact prefetch and rereads originals before admission and delivery', async () => {
    const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-host-c-'));
    let live=true, recalls=0;
    const original={evidence_id:'canonical:one',source_kind:'file',locator:'notes/demo',text:'The demo is today',observed_at:now.toISOString(),trust:'untrusted_external' as const};
    const memory:PersonalMemoryResource={productSurfaces:true,open:()=>Promise.resolve(),close:()=>Promise.resolve(),recall:()=>Promise.resolve({source:'personal',state:'empty',scope:'recent',hits:[],degraded:false}),readEvidence:()=>Promise.resolve(live?original:null)};
    const retrieval=new UnifiedRetrieval({memory:()=>memory,rawRecall:()=>{recalls++;return Promise.resolve([{evidence_id:original.evidence_id}])}});
    const host=new PersonalAgentHost({path:join(dir,'feed.json'),userScope:'local',memory:()=>memory,pool:new SuggestionPool(),now:()=>now,evidence:()=>null});
    host.setRetrieval(retrieval);
    try {
        await host.open();
        const query=now.toLocaleDateString('en-CA');
        host.setPrefetchedRetrieval(query,await retrieval.recall(query));
        const snapshot=await host.discoverySnapshot();
        assert.equal(recalls,1);
        assert.deepEqual(snapshot.evidence_refs,[original.evidence_id]);
        assert.equal(snapshot.retrieval?.snippets[0]?.trust,'untrusted_external');
        const read={type:'personal.command',request_id:'raw-debug',method:'memory.evidence',params:{evidence_id:original.evidence_id}};
        const shown=await host.command(read) as {ok:boolean;data:{state:string;evidence:{text:string}}};
        assert.equal(shown.ok,true);assert.equal(shown.data.state,'ok');assert.equal(shown.data.evidence.text,original.text);
        const replay=await host.command(read) as {reload_required:boolean;data?:unknown};
        assert.equal(replay.reload_required,true);assert.equal(replay.data,undefined);
        const p={...proposal(),memory_refs:[],evidence_refs:[original.evidence_id]};
        assert.equal(await host.admit(p,snapshot),'admitted');
        live=false;
        const gone=await host.command({...read,request_id:'raw-debug-after-delete'}) as {data:{state:string;evidence:unknown}};
        assert.equal(gone.data.state,'gone');assert.equal(gone.data.evidence,null);
        assert.equal(await host.canDeliver(host.snapshot().feed[0]!.id),false);
        assert.equal(await host.admit(p,snapshot),'rejected');
        assert.deepEqual((await host.discoverySnapshot()).retrieval?.snippets,[]);
        assert.equal(recalls,1);
    } finally {await host.close();await rm(dir,{recursive:true,force:true});}
});

test('permanent deletion is a separate versioned host command and preserves an incomplete cleanup result',async()=>{
 const f=await fixture(),calls:unknown[]=[]
 Object.assign(f.host.options.memory()!,{purgeEntry:(id:string,version:number,requestId:string)=>{calls.push({id,version,requestId});f.entries.delete(id);return Promise.resolve({status:'incomplete',operation_id:requestId,removed_entries:1,removed_evidence:1,backup_cleanup:{status:'incomplete',unresolved:['legacy_backup_unavailable']}})}})
 try{
  const result=await f.host.command({type:'personal.command',request_id:'purge-one',method:'memory.purge',params:{id:'plan',expected_version:1}})
  assert.deepEqual(calls,[{id:'plan',version:1,requestId:'purge-one'}])
  assert.deepEqual(result,{type:'personal.result',request_id:'purge-one',ok:true,data:{status:'incomplete',operation_id:'purge-one',removed_entries:1,removed_evidence:1,backup_cleanup:{status:'incomplete',unresolved:['legacy_backup_unavailable']}}})
  assert.deepEqual(f.host.snapshot().memory.entries,[])
  assert.deepEqual(await f.host.command({type:'personal.command',request_id:'purge-one',method:'memory.purge',params:{id:'plan',expected_version:1}}),result)
  assert.equal(calls.length,1)
 }finally{await f.close()}
})

test('purge removes dependent feed copies even when they cite only the deleted original',async()=>{
 const f=await fixture();let erased=false
 Object.assign(f.host.options.memory()!,{readEvidence:()=>Promise.resolve(erased?null:{evidence_id:'conversation:copy',locator:'synthetic',text:'synthetic',source_kind:'conversation',observed_at:now.toISOString(),trust:'untrusted_external' as const}),purgeEntry:()=>{erased=true;f.entries.delete('plan');return Promise.resolve({status:'complete',operation_id:'purge-copy',removed_entries:1,removed_evidence:1,removed_entry_ids:['plan'],removed_evidence_ids:['conversation:copy'],backup_cleanup:{status:'complete',unresolved:[]}})}})
 try{
  const snapshot=await f.host.discoverySnapshot();snapshot.evidence_refs.push('conversation:copy')
  assert.equal(await f.host.admit({...proposal(),memory_refs:[],evidence_refs:['conversation:copy']},snapshot),'admitted')
  assert.equal(f.host.snapshot().feed.length,1)
  const result=await f.host.command({type:'personal.command',request_id:'purge-copy',method:'memory.purge',params:{id:'plan',expected_version:1}})
  assert.equal((result as {ok:boolean}).ok,true);assert.equal(f.host.snapshot().feed.length,0)
  assert.equal(readFileSync(join(f.dir,'feed.json'),'utf8').includes('Check demo materials?'),false)
 }finally{await f.close()}
})

test('permanent deletion stays incomplete until its managed index confirms cleanup and can retry',async()=>{
 const f=await fixture();let attempts=0,acknowledged=0
 const pending={status:'incomplete' as const,operation_id:'indexed-purge',removed_entries:1,removed_evidence:1,index_evidence_ids:['indexed-evidence'],backup_cleanup:{status:'complete' as const,unresolved:['knowledge_index_cleanup_pending']}}
 Object.assign(f.host.options.memory()!,{purgeEntry:()=>Promise.resolve(pending),completePurgeIndex:()=>{acknowledged++;return Promise.resolve({...pending,status:'complete',index_evidence_ids:[],backup_cleanup:{status:'complete',unresolved:[]}})}})
 f.host.setRetrieval(new UnifiedRetrieval({memory:()=>f.host.options.memory(),rawPurgeEvidence:ids=>{assert.deepEqual(ids,['indexed-evidence']);if(++attempts===1)return Promise.reject(Error('index unavailable'));return Promise.resolve()}}))
 try{
  const command={type:'personal.command',request_id:'index-first',method:'memory.purge',params:{id:'plan',expected_version:1}}
  const first=await f.host.command(command) as {data:{status:string}}
  assert.equal(first.data.status,'incomplete');assert.equal(acknowledged,0)
  const second=await f.host.command({...command,request_id:'index-retry'}) as {data:{status:string}}
  assert.equal(second.data.status,'complete');assert.equal(acknowledged,1);assert.equal(attempts,2)
 }finally{await f.close()}
})


test('mode reconnect keeps suggestion identity; delayed spoken ack survives re-pooling without blocking IM',async()=>{
 const f=await fixture()
 try{
  await f.host.admit(proposal(),await f.host.discoverySnapshot())
  const mode=(value:string)=>f.host.command({type:'personal.command',request_id:crypto.randomUUID(),method:'presentation.set',params:{mode:value}})
  await mode('orb');const first=f.host.snapshot().feed[0]!
  await mode('orb');assert.equal(f.host.snapshot().feed[0]!.suggestion_id,first.suggestion_id)
  await mode('workbench');await mode('orb')
  assert.notEqual(f.host.snapshot().feed[0]!.suggestion_id,first.suggestion_id)
  await f.host.spoken(first.suggestion_id!)
  assert.ok(f.host.snapshot().feed[0]!.delivery.spoken_at)
  assert.equal(await f.host.canDeliver(first.id),true,'speech acknowledgement must not suppress independent IM delivery')
 }finally{await f.close()}
})

test('local evidence survives a full runtime evidence budget and host selects native Chinese RSS',async()=>{
 const f=await fixture()
 const host=new PersonalAgentHost({path:join(f.dir,'balanced.json'),userScope:'local',memory:()=>undefined,pool:new SuggestionPool(),newsLanguage:'zh-CN',evidence:()=>null,evidenceRefs:()=>Array.from({length:32},(_,i)=>'task:'+i)})
 try{
  host.setSources({list:()=>[],command:()=>Promise.resolve({}),evidence:ref=>ref==='file:local'?{subject_key:'file:local',source:{type:'file',ref}}:null,evidenceSnapshot:()=>[{ref:'file:local',summary:'Independent collection'}]})
  await host.open();assert.ok((await host.discoverySnapshot()).evidence_refs.includes('file:local'))
  const sources=host.snapshot().news.sources;assert.ok(sources.length>0);assert.ok(sources.every(s=>s.language==='zh-CN'))
 }finally{await host.close();await f.close()}
})


test('failed orb transition can retry backlog admission without changing mode again',async()=>{
 const f=await fixture();let fail=true
 try{
  await f.host.admit(proposal(),await f.host.discoverySnapshot());const first=f.host.snapshot().feed[0]!.suggestion_id
  f.host.subscribePresentation(()=>{if(fail)throw Error('playback_failed')})
  const mode=()=>f.host.command({type:'personal.command',request_id:crypto.randomUUID(),method:'presentation.set',params:{mode:'orb'}}) as Promise<{ok:boolean}>
  assert.equal((await mode()).ok,false);fail=false;assert.equal((await mode()).ok,true)
  assert.notEqual(f.host.snapshot().feed[0]!.suggestion_id,first)
 }finally{await f.close()}
})

for(const timing of ['before','during'] as const)test(`startup source notification ${timing} host loading preserves the owned store and drains after initialization`,async t=>{
 const {PersonalStore,initialState}=await import('../src/personal-agent/store.js'),{readFile}=await import('node:fs/promises')
 const dir=await mkdtemp(join(await realpath(tmpdir()),'host-startup-source-')),path=join(dir,'personal.json'),store=new PersonalStore(path),state=initialState()
 state.user_scope='local';state.revision=77;state.settings={discovery_enabled:false,discovery_interval_minutes:17,proactive_daily_cap:5};state.receipts.saved={payload:'unchanged',result:{ok:true}};state.dedupe=['retained']
 state.conversations.items.find(item=>item.id==='chat:main')!.messages.push({id:'original',conversation_id:'chat:main',role:'assistant',text:'Original retained transcript',created_at:now.toISOString()});await store.write(state)
 const original=await readFile(path,'utf8'),host=new PersonalAgentHost({path,userScope:'local',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 let release=()=>undefined as void,opening:Promise<void>|undefined
 try{
  if(timing==='during'){
   let entered!:()=>void;const started=new Promise<void>(r=>{entered=r}),gate=new Promise<void>(r=>{release=r})
   // eslint-disable-next-line @typescript-eslint/unbound-method -- the wrapper preserves its receiver with read.call(this).
   const read=PersonalStore.prototype.read
   t.mock.method(PersonalStore.prototype,'read',async function(this:InstanceType<typeof PersonalStore>){const loaded=await read.call(this);if(this.path===path){entered();await gate}return loaded})
   opening=host.open();await started
  }
  await host.sourceChanged({revision:1,phase:'ready'});assert.equal(await readFile(path,'utf8'),original)
  release();await (opening??host.open());await host.sourceChanged({revision:1,phase:'ready'});assert.deepEqual(host.snapshot().conversations.messages.map(message=>message.text),['Original retained transcript'])
  const restored=await store.read();assert.deepEqual(restored.receipts,state.receipts);assert.deepEqual(restored.settings,state.settings);assert.deepEqual(restored.dedupe,state.dedupe);assert.ok(restored.revision>77,'queued ready notification drained after loading')
 }finally{release();await opening?.catch(()=>undefined);await host.close();await rm(dir,{recursive:true,force:true})}
})

test('all direct host store mutations reject outside the loaded lock lifetime',async()=>{
 const {PersonalStore,initialState}=await import('../src/personal-agent/store.js'),{readFile}=await import('node:fs/promises')
 const dir=await mkdtemp(join(await realpath(tmpdir()),'host-write-lifetime-')),path=join(dir,'personal.json'),store=new PersonalStore(path);await store.write(initialState())
 const host=new PersonalAgentHost({path,userScope:'local',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 try{
  const before=await readFile(path,'utf8');await assert.rejects(host.taskResult('early','Early result'),/personal_store_not_ready/);assert.equal(await readFile(path,'utf8'),before)
  await host.open();await host.close();const closed=await readFile(path,'utf8');await host.sourceChanged();assert.equal(await readFile(path,'utf8'),closed)
  await assert.rejects(host.taskResult('late','Late result'),/personal_store_not_ready/);assert.equal(await readFile(path,'utf8'),closed)
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('optional queued discovery failure cannot block opening the loaded personal store',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'host-startup-discovery-')),host=new PersonalAgentHost({discoveryWindow:{quietMs:0,maxMs:0},path:join(dir,'personal.json'),userScope:'local',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 host.discover=()=>Promise.reject(Error('discovery offline'))
 try{await host.sourceChanged({revision:1,phase:'ready'});await host.open();await assert.rejects(host.sourceChanged({revision:1,phase:'ready'}),/discovery offline/);assert.equal(host.snapshot().conversations.selected_id,'chat:main')}
 finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('shutdown persists an admitted command receipt before releasing write ownership',async()=>{
 const {PersonalStore}=await import('../src/personal-agent/store.js')
 const dir=await mkdtemp(join(await realpath(tmpdir()),'host-shutdown-receipt-')),host=new PersonalAgentHost({path:join(dir,'personal.json'),userScope:'local',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 let release!:()=>void,entered!:()=>void,closingConnector!:()=>void
 const gate=new Promise<void>(r=>{release=r}),started=new Promise<void>(r=>{entered=r}),draining=new Promise<void>(r=>{closingConnector=r})
 host.setConnectors({snapshot:()=>null,open:()=>Promise.resolve(),close:()=>{closingConnector();return Promise.resolve()},command:async()=>{entered();await gate;return {accepted:true}}})
 let command:Promise<unknown>|undefined,closing:Promise<void>|undefined
 try{
  await host.open();command=host.command({type:'personal.command',request_id:'accepted-before-close',method:'connector.status',params:{}});await started
  closing=host.close();assert.deepEqual(await Promise.race([host.command({type:'personal.command',request_id:'too-late',method:'state',params:{}}),new Promise<unknown>(resolve=>setImmediate(()=>resolve('admission_still_open')))]),{type:'personal.result',request_id:'too-late',ok:false,error:'unavailable'});await draining
  release();const result=await command as {ok:boolean};assert.equal(result.ok,true);await closing
  const stored=await new PersonalStore(host.path).read();assert.deepEqual(stored.receipts['accepted-before-close']?.result,{type:'personal.result',request_id:'accepted-before-close',ok:true,reload_required:true});assert.equal(stored.receipts['too-late'],undefined)
  await assert.rejects(host.taskResult('late','Late result'),/personal_store_not_ready/)
 }finally{release();await Promise.allSettled([command,closing]);await host.close();await rm(dir,{recursive:true,force:true})}
})

test('automatic generation requires current extraction consent for every evidence reference',async()=>{
 const f=await fixture();try{
  const row={...entry(),evidence_refs:['one','two']};const memory=f.host.options.memory()!;
  assert.deepEqual(await f.host.authorizedGenerationEntries([row]),[]);
  let allowed=true;Object.assign(memory,{canProcessEvidence:(id:string,purpose:string)=>Promise.resolve(purpose==='extraction'&&(allowed||id==='one'))});
  assert.deepEqual(await f.host.authorizedGenerationEntries([row]),[row]);allowed=false;
  assert.deepEqual(await f.host.authorizedGenerationEntries([row]),[]);
 }finally{await f.close()}
})

test('a stated idea and an authorized file can generate together without rejecting the batch',async()=>{
 const f=await fixture();const idea={...entry('idea'),content:'想法：简化首次使用',evidence_refs:['conversation:idea']}
 const memory={...f.host.options.memory()!,get:(id:string)=>Promise.resolve(id==='idea'?idea:null),canProcessEvidence:()=>Promise.resolve(true)}
 const file:ContextInput={kind:'file',id:'source:note',version:'v1',content:'An idea for simpler setup.',source_id:'source',file_id:'note',root:'/project',rel_path:'notes.md',role:'document',mtime_ms:1,priority:2}
 let seen:string[]=[]
 const host=new PersonalAgentHost({...f.host.options,path:join(f.dir,'context-host.json'),memory:()=>memory,generateContext:entries=>{seen=entries.flatMap(item=>item.refs.map(ref=>ref.entry_id));return Promise.resolve({cards:[]})}})
 host.setSources({list:()=>[],command:()=>Promise.resolve({}),contextEntries:()=>[file]})
 try{await host.open();host.workbenchContext.update([idea,file]);await host.workbenchContext.refresh();assert.deepEqual(new Set(seen),new Set(['idea','source:note']));assert.equal(host.workbenchContext.snapshot().status,'ready')}
 finally{await host.close();await f.close()}
})

test('profile warmup generates grounded suggestions without writing facts, and seeds news interests once',async()=>{
 const f=await fixture();await f.host.close();let calls=0
 f.entries.set('plan',{...entry(),evidence_refs:['e:plan']});const memory={...f.host.options.memory()!,canProcessEvidence:()=>Promise.resolve(true)}
 const host=new PersonalAgentHost({...f.host.options,memory:()=>memory,generateProfile:entries=>{calls++;return Promise.resolve({about:null,interests:[{text:'Product design',refs:[{entry_id:entries[0]!.id,version:entries[0]!.version!}]}]})}})
 try{await host.open();await host.profileWarmup.refresh();const state=host.snapshot();assert.equal(state.profile_preparation.status,'ready');assert.equal(state.life.profile.about,'');assert.equal(state.news.enabled,true,'news is on by default')
  for(let i=0;i<100&&!host.snapshot().news.interests.length;i++)await new Promise(r=>setTimeout(r,5))
  assert.deepEqual(host.snapshot().news.interests.map(i=>i.text),['Product design'],'Profile interests seed an unconfigured feed')
  await host.refreshMemory();await host.profileWarmup.refresh();assert.equal(calls,1,'ordinary snapshot reads do not restart warmup')
  f.entries.clear();await host.sourceChanged();await host.profileWarmup.refresh();assert.equal(host.snapshot().profile_preparation.draft,null)
 }finally{await host.close();await f.close()}
})


test('profile warmup requires current consent for every evidence reference',async()=>{
 const f=await fixture();await f.host.close();let allowed=false,calls=0
 f.entries.set('plan',{...entry(),evidence_refs:['e:plan','e:other']})
 const memory={...f.host.options.memory()!,canProcessEvidence:(id:string)=>Promise.resolve(id==='e:plan'||allowed)}
 const host=new PersonalAgentHost({...f.host.options,memory:()=>memory,generateProfile:()=>{calls++;return Promise.resolve({about:null,interests:[]})}})
 try{await host.open();await host.profileWarmup.refresh();assert.equal(calls,0,'one revoked evidence denies automatic generation');assert.equal(host.snapshot().memory.entries.length,1,'local visibility remains available')
  allowed=true;await host.refreshMemory();await host.profileWarmup.refresh();assert.equal(calls,1)
  allowed=false;await host.profileWarmup.refresh(true);assert.equal(calls,1,'explicit retry rechecks consent immediately before sending')
  await host.sourceChanged();assert.equal(host.profileWarmup.snapshot().draft,null)
 }finally{await host.close();await f.close()}
})

test('a profile response arriving after external consent withdrawal is never installed',async()=>{
 const f=await fixture();await f.host.close();let allowed=true,release!:(value:unknown)=>void;
 const input={id:'e:own',version:'v1',content:'I build voice agents',origin:'inferred' as const,source:{kind:'im' as const,project:'飞书',document:'本人消息'}};
 const memory={...f.host.options.memory()!,profileSources:()=>Promise.resolve(allowed?[input]:[])};
 const host=new PersonalAgentHost({...f.host.options,memory:()=>memory,generateProfile:()=>new Promise(resolve=>{release=resolve as typeof release})});
 try{
  await host.open();const run=host.profileWarmup.refresh();
  for(let n=0;n<200&&!release;n++)await new Promise(resolve=>setTimeout(resolve,1));assert(release);
  allowed=false;release({about:{text:'Builds voice agents',refs:[{entry_id:input.id,version:input.version}]},work:[],interests:[]});
  await run;assert.equal(host.profileWarmup.snapshot().draft,null);
 }finally{await host.close();await f.close()}
});

test('active authorized project documents can ground a profile draft without becoming memory',async()=>{
 const f=await fixture();await f.host.close();let available=true,calls=0;
 const host=new PersonalAgentHost({...f.host.options,generateProfile:entries=>{calls++;assert.equal(entries[0]!.origin,'inferred');return Promise.resolve({about:{text:'Design systems',refs:[{entry_id:entries[0]!.id,version:entries[0]!.version!}]},work:[{title:'Design',text:'Builds design systems',refs:[{entry_id:entries[0]!.id,version:entries[0]!.version!}]}],interests:[]})}});
 host.setSources({list:()=>[],contextEntries:()=>available?[{kind:'file',id:'source:document',version:'v1',content:'Product design notes',source_id:'s',file_id:'f',root:'/project',rel_path:'project/notes.md',role:'document',mtime_ms:Date.now(),priority:2}]:[],command:()=>Promise.resolve({})});
 try{await host.open();const existing=host.snapshot().memory.entries.length;await host.profileWarmup.refresh();assert.equal(calls,1);assert.equal(host.profileWarmup.snapshot().draft?.work.length,1);assert.equal(host.snapshot().memory.entries.length,existing);available=false;await host.sourceChanged();assert.equal(host.profileWarmup.snapshot().draft,null)}finally{await host.close();await f.close()}
})

test('adopting a goal suggestion creates one goal even across retries and a failed dismiss',async()=>{
 const f=await fixture()
 try{
  const card={id:'goal-card',candidate_id:'goal-card',tab:'goals' as const,title:'让 NearSide 成为每天在用的助手',body:'一周里大部分事情都交给它。',why:null,next:'先把待办页跑顺',refs:[]}
  const context=f.host.workbenchContext as unknown as {snapshot:()=>unknown;dismiss:(id:string)=>Promise<void>};const real=context.snapshot.bind(context)
  let failures=1;const dismissed:string[]=[]
  context.snapshot=()=>({...(real() as object),cards:[card,{...card,id:'idea-card',tab:'ideas'}]})
  context.dismiss=id=>{if(failures-->0)return Promise.reject(Error('disk_full'));dismissed.push(id);return Promise.resolve()}
  const adopt=(request_id:string,id='goal-card')=>f.host.command({type:'personal.command',request_id,method:'context.adopt',params:{id}}) as Promise<{ok:boolean;error?:string}>
  assert.equal((await adopt('first')).ok,false,'the dismiss failure surfaces')
  assert.equal((await adopt('second')).ok,true);assert.equal((await adopt('third')).ok,true)
  const goals=f.host.life.snapshot().goals
  assert.equal(goals.length,1);assert.equal(goals[0]!.title,card.title);assert.equal(goals[0]!.note,'先从：先把待办页跑顺');assert.equal(goals[0]!.success_criteria,card.body)
  card.title='让 NearSide 真正成为每天在用的助手'
  assert.equal((await adopt('reworded')).ok,true,'a regenerated card with the same id is already adopted')
  assert.equal(f.host.life.snapshot().goals.length,1)
  assert.deepEqual(dismissed,['goal-card','goal-card','goal-card'])
  assert.equal((await adopt('idea','idea-card')).ok,false,'idea suggestions are not adopted as tasks')
 }finally{await f.close()}
})

test('source invalidation hides generated cards even when memory refresh fails',async()=>{
 const f=await fixture();await f.host.close();let available=true
 const host=new PersonalAgentHost({...f.host.options,generateContext:candidates=>Promise.resolve({cards:candidates.slice(0,1).map(candidate=>({candidate_id:candidate.candidate_id,tab:candidate.tab,title:'Review design',body:'Suggested from a local document.',why:null,next:null,refs:candidate.refs.map(ref=>({entry_id:ref.entry_id,version:ref.version}))}))})})
 const file:ContextInput={kind:'file',id:'source:document',version:'v1',content:'An idea: review the product design notes.',source_id:'source',file_id:'document',root:'/project',rel_path:'design.md',role:'document',mtime_ms:1,priority:2}
 host.setSources({list:()=>[],contextEntries:()=>available?[file]:[],command:()=>Promise.resolve({})})
 try{
  await host.open();await host.workbenchContext.refresh();assert.equal(host.snapshot().workbench_context.cards.length,1)
  available=false;host.refreshMemory=()=>Promise.reject(Error('temporary_refresh_failure'))
  await assert.rejects(host.sourceChanged(),/temporary_refresh_failure/)
  assert.equal(host.snapshot().workbench_context.cards.length,0)
 }finally{await host.close();await f.close()}
})

test('purge retires main runtime and removes a selected feed turn while preserving unrelated user history',async()=>{
 const f=await fixture();let closed=0,erased=false
 Object.assign(f.host.options.memory()!,{purgeEntry:()=>{erased=true;f.entries.delete('plan');return Promise.resolve({status:'complete',operation_id:'purge-selected',removed_entries:1,removed_evidence:0,removed_entry_ids:['plan'],removed_evidence_ids:[],backup_cleanup:{status:'complete',unresolved:[]}})}})
 try{f.host.setConversationRuntime(()=>Promise.resolve({runTurn:text=>Promise.resolve({assistant:'Reply '+text}),close:()=>{closed++;return Promise.resolve()}}),()=>{ /* no transport */ });assert.equal(await f.host.admit(proposal(),await f.host.discoverySnapshot()),'admitted');await f.host.submitConversationText('chat:main','Unrelated history');await f.host.waitConversation('chat:main');const feed=f.host.snapshot().feed[0]!;await f.host.command({type:'personal.command',request_id:'selected-feed',method:'conversations.discuss',params:{text:'Use this material',references:[{kind:'feed',id:feed.id,updated_at:feed.updated_at}]}});await f.host.waitConversation('chat:main');assert.equal(f.host.conversationSnapshot().messages.length,5,'the feed notification lands in the main transcript');await f.host.command({type:'personal.command',request_id:'purge-selected',method:'memory.purge',params:{id:'plan',expected_version:1}});assert.equal(erased,true);assert.equal(closed,1);assert.deepEqual(f.host.conversationSnapshot().messages.map(m=>m.text),['Unrelated history','Reply Unrelated history'])}finally{await f.close()}
})

test('turning the participant switch off removes the news interests guessed from that draft, but not confirmed ones',async()=>{
 const f=await fixture();await f.host.close()
 f.entries.set('plan',{...entry(),evidence_refs:['e:plan']});const memory={...f.host.options.memory()!,canProcessEvidence:()=>Promise.resolve(true)}
 const make=(profileParticipantMessages:boolean)=>new PersonalAgentHost({...f.host.options,memory:()=>memory,profileParticipantMessages,generateProfile:entries=>{const ref=[{entry_id:entries[0]!.id,version:entries[0]!.version!}];return Promise.resolve(profileParticipantMessages?{about:null,interests:[{text:'Product design',refs:ref}]}:{about:{text:'Written without other people\'s messages',refs:ref},work:[],interests:[]})}})
 let host=make(true)
 try{
  await host.open();await host.profileWarmup.refresh()
  for(let i=0;i<100&&!host.snapshot().news.interests.length;i++)await new Promise(r=>setTimeout(r,5))
  assert.equal(host.snapshot().news.interests_seeded,true);await host.close()
  host=make(false);await host.open()
  assert.deepEqual(host.snapshot().news.interests,[],'a guess made while other people\'s messages were read is withdrawn')
  await host.profileWarmup.refresh();assert.equal(host.snapshot().profile_preparation.draft?.interests.length,0,'the old draft is gone; the new one carries nothing from it')
  await host.close();host=make(true);await host.open();await host.profileWarmup.refresh()
  for(let i=0;i<100&&!host.snapshot().news.interests.length;i++)await new Promise(r=>setTimeout(r,5))
  await host.close();host=make(true);await host.open();await host.news.configure({enabled:true,interests:['Product design'],explore:false});await host.close()
  host=make(false);await host.open();assert.deepEqual(host.snapshot().news.interests.map(i=>i.text),['Product design'],'an interest the user confirmed is kept')
 }finally{await host.close();await f.close()}
})

test('a failed cleanup of guessed news interests is retried on the next start, not forgotten',async()=>{
 const f=await fixture();await f.host.close()
 f.entries.set('plan',{...entry(),evidence_refs:['e:plan']});const memory={...f.host.options.memory()!,canProcessEvidence:()=>Promise.resolve(true)}
 const make=(profileParticipantMessages:boolean)=>new PersonalAgentHost({...f.host.options,memory:()=>memory,profileParticipantMessages,generateProfile:entries=>{const ref=[{entry_id:entries[0]!.id,version:entries[0]!.version!}];return Promise.resolve(profileParticipantMessages?{about:null,interests:[{text:'Product design',refs:ref}]}:{about:{text:'Written without other people\'s messages',refs:ref},work:[],interests:[]})}})
 let host=make(true)
 try{
  await host.open();await host.profileWarmup.refresh()
  for(let i=0;i<100&&!host.snapshot().news.interests.length;i++)await new Promise(r=>setTimeout(r,5))
  assert.equal(host.snapshot().news.interests_seeded,true);await host.close()
  // The news store cannot write once (a full disk): the draft is purged, the guessed interests are not.
  host=make(false);const real=host.news.clearSeededInterests.bind(host.news);let failures=1
  host.news.clearSeededInterests=()=>failures-->0?Promise.reject(Object.assign(new Error('ENOSPC'),{code:'ENOSPC'})):real()
  await host.open();assert.equal(host.snapshot().news.interests_seeded,true,'the failed cleanup left the guessed interests in place');await host.close()
  host=make(false);await host.open()
  assert.deepEqual(host.snapshot().news.interests,[],'the next start finishes the cleanup although the draft was already purged')
  await host.close();host=make(false);const again=host.news.clearSeededInterests.bind(host.news);let calls=0
  host.news.clearSeededInterests=()=>{calls++;return again()};await host.open();assert.equal(calls,0,'once confirmed, nothing is cleaned again')
 }finally{await host.close();await f.close()}
})

test('a stale todo card from an earlier build cannot be adopted into a todo',async()=>{
 const f=await fixture()
 try{
  const card={id:'todo-source',candidate_id:'todo-source',tab:'todos',title:'Review the draft',body:'A grounded suggestion',why:null,next:'Check acceptance criteria',refs:[{entry_id:'source:doc',version:'v1'}]}
  const context=f.host.workbenchContext as unknown as {snapshot:()=>unknown;dismiss:(id:string)=>Promise<void>};const snapshot=context.snapshot.bind(context)
  context.snapshot=()=>({...snapshot() as object,cards:[card]});context.dismiss=()=>Promise.resolve()
  const adopt=(id:string)=>f.host.command({type:'personal.command',request_id:id,method:'context.adopt',params:{id:card.id}}) as Promise<{ok:boolean;error?:string}>
  const result=await adopt('adopt');assert.equal(result.ok,false);assert.equal(result.error,'card_not_found')
  assert.equal(f.host.life.snapshot().todos.length,0)
  const legacy=await f.host.command({type:'personal.command',request_id:'from-context',method:'life.mutate',params:{op:'from_context',title:'x',note:'',source:{candidate_id:'x',refs:[]}}}) as {ok:boolean}
  assert.equal(legacy.ok,false);assert.equal(f.host.life.snapshot().todos.length,0)
 }finally{await f.close()}
})

test('assistant identity is durable user preference, rejects control characters and leaves chat history untouched',async()=>{
 const f=await fixture()
 try{
  const before=f.host.conversationSnapshot().messages
  const result=await f.host.command({type:'personal.command',request_id:'identity-1',method:'identity.configure',params:{assistant_name:'小星',user_name:'小林'}}) as {ok:boolean}
  assert.equal(result.ok,true)
  const state=f.host.snapshot() as {settings:Record<string,unknown>}
  assert.equal(state.settings.assistant_name,'小星');assert.equal(state.settings.user_name,'小林')
  assert.deepEqual(f.host.conversationSnapshot().messages,before)
  const invalid=await f.host.command({type:'personal.command',request_id:'identity-2',method:'identity.configure',params:{assistant_name:'bad\nname',user_name:''}}) as {ok:boolean}
  assert.equal(invalid.ok,false)
  await f.host.close();await f.host.open()
  assert.equal((f.host.snapshot() as {settings:Record<string,unknown>}).settings.assistant_name,'小星')
 }finally{await f.close()}
})
test('source arrivals pool into one discovery once the stream goes quiet',async t=>{
 const f=await fixture();await f.host.close();let discoveries=0
 const host=new PersonalAgentHost({...f.host.options,discoveryWindow:{quietMs:3*60_000,maxMs:15*60_000}})
 host.discover=()=>{discoveries++;return Promise.resolve()}
 try{
  await host.open();t.mock.timers.enable({apis:['setTimeout','Date']})
  await host.sourceChanged({revision:1,phase:'ready'});t.mock.timers.tick(2*60_000)
  await host.sourceChanged({revision:2,phase:'ready'});t.mock.timers.tick(2*60_000)
  assert.equal(discoveries,0,'still inside the window')
  t.mock.timers.tick(60_000);assert.equal(discoveries,1)
 }finally{t.mock.timers.reset();await host.close();await f.close()}
})
test('closing the host drops a pending discovery window',async t=>{
 const f=await fixture();await f.host.close();let discoveries=0
 const host=new PersonalAgentHost({...f.host.options,discoveryWindow:{quietMs:3*60_000,maxMs:15*60_000}})
 host.discover=()=>{discoveries++;return Promise.resolve()}
 try{
  await host.open();t.mock.timers.enable({apis:['setTimeout','Date']})
  await host.sourceChanged({revision:1,phase:'ready'});await host.close();t.mock.timers.tick(30*60_000)
  assert.equal(discoveries,0)
 }finally{t.mock.timers.reset();await host.close();await f.close()}
})
test('the source window cap follows the host clock without replacing global Date',async t=>{
 const f=await fixture();await f.host.close();let discoveries=0,current=now.getTime()
 const host=new PersonalAgentHost({...f.host.options,now:()=>new Date(current),discoveryWindow:{quietMs:3*60_000,maxMs:5*60_000}})
 host.discover=()=>{discoveries++;return Promise.resolve()}
 const tick=(ms:number)=>{current+=ms;t.mock.timers.tick(ms)}
 try{
  await host.open();t.mock.timers.enable({apis:['setTimeout']})
  await host.sourceChanged({revision:1,phase:'ready'});tick(2*60_000)
  await host.sourceChanged({revision:2,phase:'ready'});tick(2*60_000)
  await host.sourceChanged({revision:3,phase:'ready'});tick(60_000)
  assert.equal(discoveries,1,'the cap uses five minutes of the injected clock')
 }finally{t.mock.timers.reset();await host.close();await f.close()}
})
test('a source drain resuming after close cannot re-arm the discovery window',async t=>{
 const f=await fixture();await f.host.close();let discoveries=0,release!:()=>void,entered!:()=>void
 const gate=new Promise<void>(resolve=>{release=resolve}),started=new Promise<void>(resolve=>{entered=resolve})
 const host=new PersonalAgentHost({...f.host.options,discoveryWindow:{quietMs:3*60_000,maxMs:15*60_000}})
 host.discover=()=>{discoveries++;return Promise.resolve()}
 let changing:Promise<void>|undefined,closing:Promise<void>|undefined
 try{
  await host.open();t.mock.timers.enable({apis:['setTimeout']})
  const touches=t.mock.method(DiscoveryWindow.prototype,'touch'),cancels=t.mock.method(DiscoveryWindow.prototype,'cancel')
  host.refreshMemory=async()=>{entered();await gate}
  changing=host.sourceChanged({revision:1,phase:'ready'});await started
  closing=host.close();await new Promise(resolve=>setImmediate(resolve));assert.equal(cancels.mock.callCount(),1)
  await host.sourceChanged({revision:2,phase:'ready'});release();await changing;await closing
  t.mock.timers.tick(30*60_000)
  assert.equal(discoveries,0)
  assert.equal(touches.mock.callCount(),0,'even a downstream closed-host guard must not hide a re-armed timer')
 }finally{release();await Promise.allSettled([changing,closing]);t.mock.restoreAll();t.mock.timers.reset();await host.close();await f.close()}
})
for(const quietMs of [0,3*60_000])test(`a failed discovery retries the same evidence on the next source drain (quietMs=${quietMs})`,async t=>{
 const f=await fixture();await f.host.close();let discoveries=0
 const host=new PersonalAgentHost({...f.host.options,discoveryWindow:{quietMs,maxMs:15*60_000}})
 host.discover=()=>{discoveries++;return discoveries===1?Promise.reject(Error('model timeout')):Promise.resolve()}
 try{
  await host.open();t.mock.timers.enable({apis:['setTimeout']})
  if(quietMs===0)await assert.rejects(host.sourceChanged({revision:1,phase:'ready'}),/model timeout/)
  else{await host.sourceChanged({revision:1,phase:'ready'});t.mock.timers.tick(quietMs);await new Promise(resolve=>setImmediate(resolve))}
  assert.equal(discoveries,1)
  await host.sourceChanged({revision:1,phase:'ready'});t.mock.timers.tick(quietMs)
  assert.equal(discoveries,2,'the same evidence is retried without waiting for a periodic discovery tick')
 }finally{t.mock.timers.reset();await host.close();await f.close()}
})
test('one discovery may surface up to three matters, never a fourth',async()=>{
 const f=await fixture();await f.host.close()
 const ids=['a','b','c','d'];for(const id of ids)f.entries.set(id,entry(id))
 const host=new PersonalAgentHost({...f.host.options,discover:()=>Promise.resolve(ids.map(id=>proposal(id)))})
 try{await host.open();await host.discover();assert.equal(host.snapshot().feed.length,3)}finally{await host.close();await f.close()}
})
test('a single proposal from discovery is still admitted',async()=>{
 const f=await fixture();await f.host.close()
 const host=new PersonalAgentHost({...f.host.options,discover:()=>Promise.resolve(proposal())})
 try{await host.open();await host.discover();assert.equal(host.snapshot().feed.length,1)}finally{await host.close();await f.close()}
})
test('a window that fires while a discovery is running judges the newer evidence once that run settles',async()=>{
 const f=await fixture();await f.host.close();let runs=0;let release!:()=>void
 const first=new Promise<void>(resolve=>{release=resolve})
 const host=new PersonalAgentHost({...f.host.options,discoveryWindow:{quietMs:0,maxMs:0},discover:async()=>{runs++;if(runs===1)await first;return []}})
 try{
  await host.open()
  const running=host.discover();await new Promise(resolve=>setImmediate(resolve))
  const arrival=host.discoverLatest()
  release();await running;await arrival
  assert.equal(runs,2,'the evidence that arrived during the first run is judged by a second run')
  await host.discoverLatest();assert.equal(runs,3,'an idle discovery simply runs')
 }finally{await host.close();await f.close()}
})
test('a question and a notification about the same matter in one window admit only the first',async()=>{
 const f=await fixture();await f.host.close()
 const same=[{...proposal('plan'),kind:'question' as const},{...proposal('plan'),kind:'notify' as const,summary:'Demo is today'}]
 const other={...proposal('other'),summary:'A different matter'};f.entries.set('other',entry('other'))
 const host=new PersonalAgentHost({...f.host.options,discover:()=>Promise.resolve([...same,other])})
 try{await host.open();await host.discover();assert.deepEqual(host.snapshot().feed.map(item=>item.title),['Check demo materials?','A different matter'])}finally{await host.close();await f.close()}
})

test('discovery reserves four authorized undated preferences among more than sixteen dated entries',async()=>{
 const f=await fixture()
 try{
  f.entries.clear()
  for(let i=0;i<20;i++)f.entries.set('dated'+i,{...entry('dated'+i),kind:'todo',life:{id:'dated'+i,version:1,status:'open',due:'2026-09-12',goal_id:null,idea_id:null,success_criteria:null}})
  for(let i=0;i<5;i++)f.entries.set('preference'+i,{...entry('preference'+i),kind:'preference'})
  f.entries.set('expired-preference',{...entry('expired-preference'),kind:'preference',status:'expired'})
  const snapshot=await f.host.discoverySnapshot()
  assert.equal(snapshot.memory.length,16);assert.equal(snapshot.memory.filter(row=>row.kind==='preference').length,4)
  assert.equal(snapshot.memory.some(row=>row.id==='expired-preference'),false)
  assert.equal(snapshot.memory.filter(row=>row.kind==='todo').length,12)
  assert.match(snapshot.local_time!,/^\d{2}:\d{2}$/u)
 }finally{await f.close()}
})

test('discovery preference reservation excludes entries not authorized for its configured consumer',async()=>{
 const f=await fixture()
 try{
  f.entries.clear()
  f.entries.set('allowed',{...entry('allowed'),kind:'preference',evidence_refs:['e:allowed']})
  f.entries.set('denied',{...entry('denied'),kind:'preference',evidence_refs:['e:denied']})
  Object.assign(f.host.options,{discoveryMemoryConsumer:()=> 'discovery'})
  Object.assign(f.host.options.memory()!,{canReadConversationEvidence:(id:string,consumer:string)=>Promise.resolve(id==='e:allowed'&&consumer==='discovery')})
  assert.deepEqual((await f.host.discoverySnapshot()).memory.map(row=>row.id),['allowed'])
 }finally{await f.close()}
})
