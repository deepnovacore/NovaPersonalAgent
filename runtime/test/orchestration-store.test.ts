import {test, type TestContext} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp, realpath, rm,stat} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {OrchestrationStore} from '../src/orchestration/store.js'
import type {OrchCard,WorkerView} from '../src/orchestration/contracts.js'

const card = (): OrchCard => ({id:'card-1',title:'Review',why_now:'Updated',facts:[],next_steps:[],links:[],steps_text:null,worker_id:null,created_at:new Date().toISOString(),updated_at:new Date().toISOString(),source:{source_kind:'github',source_ref:'https://github.com/a/b/issues/1',dedupe_key:'issue-1',revision:'1',workspace_id:null,disposition:'suggest',observe_note:null,actions:['run','steps','dismiss']}})

async function fixture(t: TestContext) {
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-store-')))
  const path=join(directory,'state.sqlite')
  const store=new OrchestrationStore(path)
  t.after(async()=>{store.close();await rm(directory,{recursive:true,force:true})})
  return {store,path}
}

test('inbox deduplication, cursor and card commit atomically; rollback keeps cursor',async t=>{
  const {store}=await fixture(t)
  const event={provider:'github' as const,account:'test',event_id:'1',payload:'{}'}
  assert.equal(store.admit(event,card(),{key:'poll',value:'etag-1'}),true)
  assert.equal(store.admit(event,card(),{key:'poll',value:'etag-2'}),false)
  assert.equal(store.cursor('poll'),'etag-1')
  assert.equal(store.snapshot().cards.length,1)
  assert.throws(()=>store.admit({...event,event_id:'2'}, {...card(),title:''},{key:'poll',value:'bad'}))
  assert.equal(store.cursor('poll'),'etag-1')
})

test('snapshots reuse committed revisions but never cache uncommitted state',async t=>{
  const {store}=await fixture(t),initial=store.snapshot()
  const reads=t.mock.method(store,'list')
  assert.deepEqual(store.snapshot(),initial);assert.equal(reads.mock.callCount(),0)
  assert.throws(()=>store.transaction(()=>{store.put('card','card-1',card());assert.equal(store.snapshot().cards.length,1);throw Error('rollback')}),/rollback/u)
  const afterRollback=reads.mock.callCount()
  assert.deepEqual(store.snapshot(),initial);assert.equal(store.snapshot().cards.length,0)
  assert.equal(reads.mock.callCount(),afterRollback)
  store.admit({provider:'github',account:'test',event_id:'1',payload:'{}'},card())
  assert.notEqual(store.snapshot(),initial);assert.equal(store.snapshot().cards.length,1)
  assert.deepEqual(store.snapshot(),store.snapshot())
})

test('mutating a snapshot cannot mutate the cached arrays or nested records',async t=>{
  const {store}=await fixture(t)
  store.admit({provider:'github',account:'test',event_id:'1',payload:'{}'},card())
  const expected=store.snapshot(),snapshot=store.snapshot()
  snapshot.cards[0]!.source.actions.length=0;snapshot.cards[0]!.facts.push('changed')
  snapshot.github.bound_repos.push('bad/repo');snapshot.plugins[0]!.event_sources.length=0
  snapshot.policies[0]!.allowed_actions.length=0;snapshot.cards.length=0
  assert.deepEqual(store.snapshot(),expected)
})

test('database records schema version and upgrades legacy version zero without losing cards',async t=>{
  const {store,path}=await fixture(t)
  assert.equal(store.db.prepare('PRAGMA user_version').get()!.user_version,1)
  store.admit({provider:'github',account:'test',event_id:'1',payload:'{}'},card())
  store.db.exec('PRAGMA user_version=0');store.close()
  const reopened=new OrchestrationStore(path)
  try {assert.equal(reopened.db.prepare('PRAGMA user_version').get()!.user_version,1);assert.equal(reopened.snapshot().cards.length,1)}finally{reopened.close()}
})

test('revision guards and dismissal survive reopening',async t=>{
  const {store,path}=await fixture(t)
  store.admit({provider:'github',account:'test',event_id:'1',payload:'{}'},card())
  assert.throws(()=>store.act('card-1','old','dismiss'),/card_revision_conflict/u)
  store.act('card-1','1','steps')
  assert.ok(store.snapshot().cards[0]!.steps_text)
  store.act('card-1','1','dismiss')
  store.close()
  const reopened=new OrchestrationStore(path)
  try {assert.equal(reopened.snapshot().cards.length,0)} finally {reopened.close()}
})

test('observe only records intent and daily budget downgrades subsequent cards',async t=>{
  const {store}=await fixture(t)
  store.setPolicy({source:'github',mode:'observe',daily_budget:1,allowed_actions:['analyze']})
  for(let index=1;index<=2;index++)store.admit({provider:'github',account:'test',event_id:String(index),payload:'{}'},{...card(),id:`card-${index}`,source:{...card().source,dedupe_key:`issue-${index}`}})
  assert.equal(store.snapshot().cards[0]!.source.disposition,'would_auto_run')
  assert.equal(store.snapshot().cards[1]!.source.disposition,'suggest')
  assert.equal(store.snapshot().workers.length,0)
})

test('run reservation is idempotent, workspace-exclusive and never replayed after restart',async t=>{
  const {store,path}=await fixture(t)
  store.bind({workspace_id:'workspace-1',name:'Test',repo:{owner:'a',name:'b',url:'https://github.com/a/b'},directory_label:'test',backend:'opencode',default_branch:null,busy_worker_id:null,canonical_path:'/private/vault/root',identity:{dev:1,ino:2}})
  const candidate=card();candidate.source.workspace_id='workspace-1'
  store.admit({provider:'github',account:'test',event_id:'1',payload:'{}'},candidate)
  const first=store.reserve('card-1','1')
  assert.equal(first.created,true)
  assert.equal(first.mandate.strength,'explicit')
  assert.equal(store.reserve('card-1','1').worker.worker_id,first.worker.worker_id)
  assert.equal(store.reserve('card-1','1').created,false)
  store.admit({provider:'github',account:'test',event_id:'2',payload:'{}'},{...candidate,id:'card-2'})
  assert.throws(()=>store.reserve('card-2','1'),/project_busy/u)
  store.close()
  const reopened=new OrchestrationStore(path)
  try {
    assert.equal(reopened.snapshot().workers[0]!.state,'unknown')
    assert.equal(reopened.reserve('card-1','1').created,false)
    assert.throws(()=>reopened.reserve('card-2','1'),/project_busy/u)
    assert.doesNotMatch(JSON.stringify(reopened.snapshot()),/canonical_path|private|"identity"/u)
  }finally {reopened.close()}
})

test('retention deletes payloads before dedupe and audit records',async t=>{
  const {store}=await fixture(t),now=Date.now()
  store.admit({provider:'github',account:'test',event_id:'1',payload:'private body'},card())
  store.prune(now+91*86400_000)
  assert.equal(store.snapshot().cards.length,0)
  assert.equal(store.db.prepare('SELECT payload FROM inbox').get()!.payload,null)
  assert.equal(store.db.prepare('SELECT count(*) AS n FROM audit').get()!.n,1)
  assert.equal(store.admit({provider:'github',account:'test',event_id:'1',payload:'private body'},card()),false)
  store.prune(now+181*86400_000)
  assert.equal(store.db.prepare('SELECT count(*) AS n FROM inbox').get()!.n,0)
  assert.equal(store.db.prepare('SELECT count(*) AS n FROM audit').get()!.n,0)
})

test('failed startup rolls card back and permits one new reservation for the same revision',async t=>{
  const {store}=await fixture(t)
  store.bind({workspace_id:'w',name:'Test',repo:{owner:'a',name:'b',url:'https://github.com/a/b'},directory_label:'test',backend:'opencode',default_branch:null,busy_worker_id:null,canonical_path:'/workspace',identity:{dev:1,ino:2}})
  const candidate=card();candidate.source.workspace_id='w'
  store.admit({provider:'github',account:'test',event_id:'1',payload:'{}'},candidate)
  const first=store.reserve(candidate.id,'1').worker
  store.rollbackStart({...first,state:'failed'})
  assert.equal(store.requireCard(candidate.id,'1').source.disposition,'suggest')
  assert.equal(store.requireCard(candidate.id,'1').worker_id,null)
  const retry=store.reserve(candidate.id,'1')
  assert.notEqual(retry.worker.worker_id,first.worker_id)
  assert.equal(store.reserve(candidate.id,'1').worker.worker_id,retry.worker.worker_id)
})

test('event bodies can exceed the unrelated TaskService 16MB JSON limit',async t=>{
  const {store,path}=await fixture(t)
  store.setPolicy({source:'github',mode:'off',daily_budget:0,allowed_actions:[]})
  for(let index=0;index<300;index++)store.admit({provider:'github',account:'test',event_id:String(index),payload:'x'.repeat(60000)},card())
  assert.ok((await stat(path)).size>16*1024*1024)
  assert.equal(store.snapshot().cards.length,0)
  assert.equal(store.snapshot().workers.length,0)
})

test('new revisions reset terminal bindings and cannot reuse a running older revision',async t=>{
  const {store}=await fixture(t)
  store.bind({workspace_id:'w',name:'Test',repo:{owner:'a',name:'b',url:'https://github.com/a/b'},directory_label:'test',backend:'opencode',default_branch:null,busy_worker_id:null,canonical_path:'/workspace',identity:{dev:1,ino:2}})
  const candidate=card();candidate.source.workspace_id='w'
  const admit=(revision:string)=>store.admit({provider:'github',account:'test',event_id:revision,payload:'{}'},{...candidate,source:{...candidate.source,revision}})
  admit('1');const first=store.reserve(candidate.id,'1').worker
  admit('2');assert.throws(()=>store.reserve(candidate.id,'2'),/card_revision_conflict/u)
  store.updateWorker({...first,state:'ready'})
  store.transaction(()=>store.put('card',candidate.id,{...store.requireCard(candidate.id,'2'),source:{...candidate.source,revision:'2',disposition:'done'}}))
  admit('3')
  assert.equal(store.requireCard(candidate.id,'3').worker_id,null)
  assert.equal(store.requireCard(candidate.id,'3').source.disposition,'suggest')
  const next=store.reserve(candidate.id,'3')
  assert.notEqual(next.worker.worker_id,first.worker_id)
  assert.equal(store.reserve(candidate.id,'3').mandate.mandate_id,next.mandate.mandate_id)
})

test('capacity drops only the event, advances cursor and records a visible audited error',async t=>{
  const {store}=await fixture(t)
  store.db.prepare("WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<100000) INSERT INTO inbox SELECT 'github','test',CAST(x AS TEXT),NULL,'2026-11-07T00:00:00.000Z' FROM n").run()
  assert.equal(store.admit({provider:'github',account:'test',event_id:'overflow',payload:'{}'},card(),{key:'poll',value:'next'}),false)
  assert.equal(store.cursor('poll'),'next')
  assert.match(store.snapshot().github.error!,/orch_inbox_capacity/u)
  assert.equal(store.db.prepare("SELECT count(*) AS n FROM audit WHERE kind='event_dropped_capacity'").get()!.n,1)
  store.db.prepare('DELETE FROM inbox').run()
  store.db.prepare("WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<10000) INSERT INTO records SELECT 'card',CAST(x AS TEXT),?,? FROM n").run(JSON.stringify(card()),new Date().toISOString())
  assert.equal(store.admit({provider:'github',account:'test',event_id:'overflow-card',payload:'{}'},card(),{key:'poll',value:'next-card'}),false)
  assert.equal(store.cursor('poll'),'next-card')
  assert.match(store.snapshot().github.error!,/orch_card_capacity/u)
})

test('unknown workers retain workspace exclusivity but do not exhaust global capacity; snapshots are bounded by time',async t=>{
  const {store}=await fixture(t)
  store.bind({workspace_id:'w',name:'Test',repo:{owner:'a',name:'b',url:'https://github.com/a/b'},directory_label:'test',backend:'opencode',default_branch:null,busy_worker_id:null,canonical_path:'/workspace',identity:{dev:1,ino:2}})
  const candidate=card();candidate.source.workspace_id='w'
  store.admit({provider:'github',account:'test',event_id:'1',payload:'{}'},candidate)
  const template=store.reserve(candidate.id,'1').worker
  store.rollbackStart({...template,state:'failed'})
  store.transaction(()=>{for(let i=0;i<200;i++){
    const worker:WorkerView={...template,worker_id:`history-${i}`,workspace_id:`other-${i}`,state:i<100?'unknown':'ready',updated_at:new Date(1700000000000+i*1000).toISOString()}
    store.put('worker',worker.worker_id,worker)
  }})
  const worker=store.reserve(candidate.id,'1').worker
  assert.equal(worker.state,'queued')
  assert.equal(store.snapshot().workers.filter(worker=>worker.state==='unknown').length,64)
  assert.equal(store.snapshot().workers.filter(worker=>worker.state==='ready').length,63)
  assert.ok(store.snapshot().workers.some(worker=>worker.worker_id==='history-199'))
  assert.ok(!store.snapshot().workers.some(worker=>worker.worker_id==='history-100'))
})

test('a followed Feishu card can reserve a context-only worker once, even with a stale workspace link',async t=>{
  const {store}=await fixture(t)
  store.transaction(()=>store.put('config','feishu',{state:'ready',chats:[{chat_id:'chat-1',name:'Team',kind:'group',selected:true,last_active:null}],last_event_at:null,error:null}))
  const item=card()
  item.source={...item.source,source_kind:'feishu',source_ref:'feishu://message/om_message',chat_id:'chat-1',workspace_id:'removed'}
  store.admit({provider:'feishu',account:'test',event_id:'om_message',payload:'{}'},item)
  assert.throws(()=>store.reserve(item.id,'stale'),/card_revision_conflict/u)
  assert.throws(()=>store.reserve(item.id,item.source.revision,true),/orch_auto_not_authorized/u)
  const first=store.reserve(item.id,item.source.revision)
  assert.equal(first.worker.workspace_id,null)
  assert.equal(first.mandate.scope.workspace_id,null)
  assert.deepEqual(first.mandate.scope.actions,['analyze'])
  assert.equal(store.reserve(item.id,item.source.revision).worker.worker_id,first.worker.worker_id)
  assert.equal(store.snapshot().cards[0]?.source.workspace_id,null)
})
