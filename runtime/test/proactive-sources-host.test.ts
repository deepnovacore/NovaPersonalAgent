import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,readFile,realpath,rm,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {PersonalStore,initialState,type PersonalState} from '../src/personal-agent/store.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import type {Notice} from '../src/ledger-v2/push-notice.js'
import type {MemoryEntry} from '../src/memory/entry.js'
import {timelineSaidKey,type TimelineCardView} from '../src/personal-agent/timeline-digest.js'
import type {EvidenceSource} from '../src/understanding/candidates.js'
import type {DiscoverySnapshot} from '../src/personal-agent/host.js'
import type {PreparedMaterial} from '../src/personal-agent/contracts.js'
import type {DailyBriefSlot} from '../src/personal-agent/daily-brief.js'
import {feedNotification} from '../src/notifications/feed.js'
import type {NotificationChannelAdapter} from '../src/notifications/contracts.js'

// The sources on the host: the rule-based deadline triage at every digest slot no model brief leads, claimed once per slot once settled and released by the digest slot the
// same tick sends (each its own message); and the model brief leading the morning (and, when on, the evening) slot's group, taking in the timeline's new cards and the todos due.
// Each is re-checked against what it names before it is said.

// Slots (UTC here): morning 08:30, afternoon 13:30, evening 18:30. 2026-12-07 is a Monday.
const T=(hhmm:string,day='2026-12-07')=>Date.parse(`${day}T${hhmm}:00Z`)
const OLD='2026-11-01T00:00:00.000Z'
/** One line per message of a digest slot's group, `· {title} — {why_now}` from its own envelope: each line is a separate message. */
const lines=(group:readonly {proactive?:{source:{title?:string|undefined};why_now?:string|undefined}|undefined}[])=>group.map(m=>`· ${m.proactive?.source.title??''} — ${m.proactive?.why_now??''}`)

type BriefWriter=(snapshot:DiscoverySnapshot,slot:DailyBriefSlot,signal:AbortSignal)=>Promise<PreparedMaterial|null>
interface Todo {id:string;title:string;due:string|null;status?:'open'|'doing'|'waiting'|'done'|'cancelled';note?:string;updated_at?:string;goal_id?:string|null;version?:number;provenance_refs?:string[]}
const lifeState=(todos:readonly Todo[],goals:readonly {id:string;title:string;status?:'active'|'paused'|'completed'|'archived'}[]=[])=>({
 todos:todos.map(t=>({id:t.id,title:t.title,note:t.note??'',version:t.version??1,created_at:OLD,updated_at:t.updated_at??OLD,status:t.status??'open',due:t.due,goal_id:t.goal_id??null,idea_id:null,...(t.provenance_refs?{provenance_refs:t.provenance_refs,auto_recorded:true}:{})})),
 ideas:[],goals:goals.map(g=>({id:g.id,title:g.title,note:'',version:1,created_at:OLD,updated_at:OLD,status:g.status??'active',success_criteria:'',idea_id:null,cadence:'off'})),
 profile:{about:'',version:0},receipts:{}})

/** The memory entry mirroring a todo as the life store has it now: `m-<id>`, `life.id` the todo id, its version the todo's. */
const mirror=(t:{id:string;title:string;version:number;status:string;due:string|null;goal_id:string|null}):MemoryEntry=>({id:'m-'+t.id,version:t.version,content:t.title,kind:'todo',origin:'stated',source_refs:[{type:'conversation',ref:'chat:old',observed_at:OLD}],evidence_refs:['ev:'+t.id],observed_at:OLD,recorded_at:OLD,topic:'work',status:'active',corrected_to:null,confidence_note:null,life:{id:t.id,version:t.version,status:t.status as never,due:t.due,goal_id:t.goal_id,idea_id:null,success_criteria:null}})
/** A plain memory a timeline card cites (`memory:mc-<card>`). */
const fact=(id:string):MemoryEntry=>({id,version:1,content:'fact '+id,kind:'fact',origin:'stated',source_refs:[{type:'conversation',ref:'chat:old',observed_at:OLD}],evidence_refs:[],observed_at:OLD,recorded_at:OLD,topic:'work',status:'active',corrected_to:null,confidence_note:null})

const card=(id:string,over:Partial<TimelineCardView>={}):TimelineCardView=>({id,version:'v1',kind:'attention',title:'Card '+id,why_now:'Why '+id,status_label:'待回复',next_steps:[{title:'Reply '+id}],time:{due_on:null,scheduled_on:null},refs:['conversation:'+id],sources_available:true,historical:false,...over})

/** One ranked article strong enough to push, for a news item waiting in a digest. */
const ARTICLE={id:'n1',source_id:'bbc',title:'Voice model news',summary:'Voice models improve latency',url:'https://example.com/n1',published_at:'2026-12-07T06:00:00.000Z',first_seen:'2026-12-07T06:00:00.000Z',content_hash:'h1',read:false,saved:false}
const newsState=()=>({version:1,profile_version:1,enabled:true,explore:false,interests:[{id:'voice',text:'Voice AI',weight:1}],blocked:[],sources:[],rank_error:null,items:[{...ARTICLE,ranking:{id:'n1',matches:[{interest_id:'voice',score:1,quote:ARTICLE.title}],reason:'相关',profile_version:1,ready_at:ARTICLE.first_seen}}]})

async function fixture(options:{todos?:Todo[];goals?:{id:string;title:string}[];settings?:Partial<PersonalState['settings']>;mirrors?:boolean;start?:number;news?:boolean;understood?:EvidenceSource[];brief?:BriefWriter;adapters?:NotificationChannelAdapter[]}={}){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-sources-host-')),path=join(dir,'personal.json')
 if(options.news)await writeFile(path+'.news.json',JSON.stringify(newsState()),{mode:0o600})
 const state=initialState();state.settings={...state.settings,timezone:'UTC',quiet_start:'00:00',quiet_end:'00:00',...options.settings};await new PersonalStore(path).write(state)
 const writeLife=(todos:readonly Todo[])=>writeFile(path+'.life.json',JSON.stringify(lifeState(todos,options.goals)),{mode:0o600})
 await writeLife(options.todos??[])
 let clock=options.start??T('07:00')
 // Memory follows the live life store (todo mirrors) plus the memories cards cite; purged entries are gone, listed or read.
 const purged=new Set<string>(),gone=new Set<string>(),unreadable=new Set<string>(),fail={list:false,evidence:false,timeline:false}
 // `list` runs once before the next memory list; `listGate` holds every memory list until it settles; `get` holds reads of `mc-gate` (and with them the write queue of whoever reads it) until it settles.
 const hooks:{list?:(()=>Promise<void>)|undefined;listGate?:Promise<void>|undefined;get?:Promise<void>|undefined}={},reads={list:0}
 let current:PersonalAgentHost|undefined
 const rows=()=>(options.mirrors===false||!current?[]:current.life.snapshot().todos.map(mirror)).filter(row=>!purged.has(row.id))
 const memory={productSurfaces:true,
  get:async(id:string)=>{if(id==='mc-gate'&&hooks.get)await hooks.get;return purged.has(id)?null:rows().find(row=>row.id===id)??(id.startsWith('mc-')?fact(id):null)},
  list:async()=>{reads.list++;const hook=hooks.list;hooks.list=undefined;if(hook)await hook();if(hooks.listGate)await hooks.listGate;if(fail.list)throw Error('memory_unavailable');return {entries:rows(),cursor:null}},
  // The timeline's message read: failing it makes the timeline mark itself unavailable, as a failed refresh does.
  timelineEvidence:()=>fail.timeline?Promise.reject(Error('timeline_evidence_unavailable')):Promise.resolve([{id:'im:seed',version:'1',kind:'im',text:'早上好',observed_at:OLD}]),
  canReadConversationEvidence:(ref:string)=>Promise.resolve(!unreadable.has(ref)),
  purgeEntry:(id:string)=>{purged.add(id);return Promise.resolve({status:'complete',operation_id:'op-'+id,removed_evidence_ids:[],removed_entry_ids:[]})},
  // With a brief writer: a memory whose source a model may process may go into its input (todo mirrors cite `ev:<todo>`).
  ...(options.brief?{canProcessEvidence:()=>Promise.resolve(true)}:{})}
 // The timeline is replaced by fixed cards and a last success time; the rest of its snapshot is real. Before its first read and after a failed one it has no inputs, so no card's sources are available.
 const timeline={cards:[] as TimelineCardView[],last_success_at:null as string|null}
 const make=()=>{
  const host=new PersonalAgentHost({path,userScope:'u',pool:new SuggestionPool(),memory:()=>memory as never,evidence:ref=>{if(fail.evidence)throw Error('evidence_unavailable');return gone.has(ref)?null:{subject_key:ref,source:{type:'conversation',ref}}},evidenceRefs:()=>[],now:()=>new Date(clock),...(options.adapters?{notificationAdapters:options.adapters}:{}),...(options.brief?{prepareBrief:options.brief}:{}),...(options.understood?{understand:(source:EvidenceSource)=>{options.understood!.push(source);return Promise.resolve([])}}:{})})
  current=host
  const real=host.timeline.snapshot.bind(host.timeline)
  host.timeline.snapshot=((persisted?:boolean)=>{const s=real(persisted);return {...s,cards:(s.input_count===0?timeline.cards.map(c=>({...c,sources_available:false})):timeline.cards) as never,checkpoint:{...s.checkpoint,last_success_at:timeline.last_success_at}}})
  return host
 }
 const pushes:Notice[]=[]
 const attach=async(h:PersonalAgentHost,deferBackground=false)=>{await h.open({deferBackground});h.proactivePush=notice=>{pushes.push(notice);return Promise.resolve()}}
 let host=make();await attach(host)
 const f={dir,pushes,timeline,purged,gone,unreadable,fail,hooks,reads,
  get host(){return host},
  at:(ms:number)=>{clock=ms},now:()=>clock,
  proactive:()=>host.conversationSnapshot().messages.filter(m=>m.origin==='proactive'),
  /** The messages each digest slot released, one array per slot in the order they arrived. */
  groups:()=>{const out=new Map<string,ReturnType<typeof f.proactive>>();for(const m of f.proactive()){const g=m.proactive?.group;if(g!==undefined)out.set(g,[...out.get(g)??[],m])}return [...out.values()]},
  feed:()=>host.snapshot().feed,
  sourced:(type:'deadline')=>host.snapshot().feed.filter(i=>i.source.type===type),
  main:()=>host.syncConversations().state().items.find(c=>c.id==='chat:main')!,
  async tick(ms:number){clock=ms;await host.scheduledTick();await host.flushNotifications();await f.settle()},
  settle:async()=>{await host.syncConversations().edit(()=>{/* waits its turn */});await new Promise(resolve=>setTimeout(resolve,10))},
  /** Marks a todo done (or another status) in the live life store; its memory mirror follows. */
  async setTodo(id:string,patch:{status?:string;due?:string|null}){const row=host.life.snapshot().todos.find(t=>t.id===id)!;await host.life.mutate({op:'update',kind:'todo',id,expected_version:row.version,...patch},'test-'+id+'-'+row.version)},
  /** A user message now, so gated messages wait for the conversation to go quiet (two minutes). */
  async talk(){quickRuntime(host);await host.submitConversationText('chat:main','在吗');await host.waitConversation('chat:main')},
  /** Restarts; `deferBackground` starts the way the desktop does: background work (and with it the timeline's first read) waits for `startBackgroundWork`. */
  async reopen(change?:(state:PersonalState)=>void,deferBackground=false){await host.close();if(change){const store=new PersonalStore(path),saved=await store.read();change(saved);await store.write(saved)}host=make();await attach(host,deferBackground)},
  /** Restarts with a new life store: the store is read when the host opens. */
  async relife(todos:Todo[]){await host.close();await writeLife(todos);host=make();await attach(host)},
  async stored(){await host.close();const saved=await new PersonalStore(path).read();host=make();await attach(host);return saved},
  async close(){await host.close();await rm(dir,{recursive:true,force:true})}}
 return f
}
const quickRuntime=(h:PersonalAgentHost)=>h.setConversationRuntime(()=>Promise.resolve({runTurn:()=>Promise.resolve({assistant:'Reply'}),close:()=>Promise.resolve()}),()=>{/* no transport */})
const fresh=(f:{timeline:{last_success_at:string|null}},day='2026-12-07')=>{f.timeline.last_success_at=new Date(T('07:00',day)).toISOString()}
const configure=(h:PersonalAgentHost,params:Record<string,unknown>)=>h.command({type:'personal.command',request_id:'configure-'+JSON.stringify(params),method:'discovery.configure',params}) as Promise<{ok:boolean}>
/** A digest-tier Discovery item about a message, waiting for the next digest. */
const waitingItem=async(f:Awaited<ReturnType<typeof fixture>>)=>{const snapshot={...(await f.host.discoverySnapshot()),evidence_refs:['conversation:x']};assert.equal(await f.host.admit({kind:'notify',summary:'Waiting item',why_now:'x moved',evidence_refs:['conversation:x'],memory_refs:[],timing:'digest'},snapshot),'admitted')}

test('morning slot: a triage of todos due today and overdue is added as digest and leaves with the same tick\'s digest, pushed once',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'},{id:'t2',title:'回复供应商合同',due:'2026-12-05',status:'waiting'},{id:'t3',title:'Later thing',due:'2026-12-09'},{id:'t4',title:'Undated thing',due:null}]})
 try{
  await f.tick(T('08:29'));assert.deepEqual(f.sourced('deadline'),[],'not before the slot')
  await f.tick(T('08:30'))
  const items=f.sourced('deadline');assert.equal(items.length,1)
  const triage=items[0]!
  assert.deepEqual([triage.arbitration?.tier,triage.arbitration?.reason,triage.timing],['digest','default',undefined])
  assert.deepEqual(triage.source,{type:'deadline',ref:'digest:UTC:2026-12-07:morning'});assert.equal(triage.subject_key,'deadline:digest:UTC:2026-12-07:morning')
  assert.equal(triage.title,'有 2 件事到期');assert.equal(triage.why_now,'逾期 1 件、今天到期 1 件：「回复供应商合同」「写季度报告」')
  assert.equal(triage.prepared?.text,'· 「回复供应商合同」已逾期 2 天（截止 12月5日） · 卡在：在等别人 → 建议：跟进一下，或改期\n· 「写季度报告」今天到期 → 建议：今天收尾，或改到明天')
  assert.deepEqual(triage.memory_refs,[{entry_id:'m-t2',version:1},{entry_id:'m-t1',version:1}],'each line cites its todo\'s memory')
  assert.deepEqual(triage.deadline_todos,[{todo_id:'t2',version:1,due:'2026-12-05',status:'waiting',state:'overdue'},{todo_id:'t1',version:1,due:'2026-12-07',status:'open',state:'due_today'}])
  assert.equal(triage.arbitration?.group,'digest:UTC:2026-12-07:morning','released by the same tick\'s slot')
  const digests=f.groups();assert.equal(digests.length,1)
  assert.deepEqual(lines(digests[0]!),['· 有 2 件事到期 — 逾期 1 件、今天到期 1 件：「回复供应商合同」「写季度报告」'])
  assert.equal(f.pushes.length,1,'pushed once');assert.equal(f.pushes[0]!.title,'有 2 件事到期','the push names the triage\'s own message')
  await f.tick(T('08:31'));await f.tick(T('09:00'))
  assert.equal(f.sourced('deadline').length,1,'a slot is processed once');assert.equal(f.groups().length,1);assert.equal(f.pushes.length,1)
 }finally{await f.close()}
})

test('a todo without a memory mirror is not triaged: nothing is said that cannot be re-checked and purged',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],mirrors:false})
 try{
  await f.tick(T('08:30'));assert.equal(f.sourced('deadline').length,0);assert.equal(f.groups().length,0)
  const saved=await f.stored();assert.ok(saved.proactive_said['sources:deadline:digest:UTC:2026-12-07:morning'],'settled with nothing to say')
 }finally{await f.close()}
})

test('the same todo: said once due today, not again later that day, once more when overdue, then not again; a new due date is new',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
 try{
  await f.tick(T('08:30'));assert.equal(f.sourced('deadline').length,1)
  await f.tick(T('13:30'));await f.tick(T('18:30'));assert.equal(f.sourced('deadline').length,1,'later slots the same day say nothing')
  await f.tick(T('08:30','2026-12-08'))
  const second=f.sourced('deadline');assert.equal(second.length,2,'overdue the next day is said once more')
  assert.match(second.find(i=>i.source.ref.includes('2026-12-08'))!.prepared!.text,/已逾期 1 天/)
  await f.tick(T('13:30','2026-12-08'));await f.tick(T('08:30','2026-12-09'))
  assert.equal(f.sourced('deadline').length,2,'still overdue: not said again')
  // The user moves the due date (today, so not on that day) and it comes due again later.
  await f.relife([{id:'t1',title:'写季度报告',due:'2026-12-10',updated_at:new Date(T('10:00','2026-12-09')).toISOString(),version:2}])
  await f.tick(T('13:30','2026-12-09'));assert.equal(f.sourced('deadline').length,2,'not due yet, and changed today')
  await f.tick(T('08:30','2026-12-10'))
  const items=f.sourced('deadline').filter(i=>i.lifecycle==='active');assert.equal(items.length,1,'the new due date is new; the older triages no longer match the todo');assert.match(items[0]!.prepared!.text,/「写季度报告」今天到期/)
  const saved=await f.stored()
  assert.deepEqual(Object.keys(saved.proactive_said).filter(key=>key.startsWith('deadline:')).sort(),['deadline:t1:2026-12-07:due_today','deadline:t1:2026-12-07:overdue','deadline:t1:2026-12-10:due_today'])
 }finally{await f.close()}
})

test('changed today, named by the user in the last day, done, or overdue more than three days: not said',async()=>{
 const f=await fixture({todos:[
  {id:'changed',title:'Changed today',due:'2026-12-07',updated_at:new Date(T('07:30')).toISOString()},
  {id:'named',title:'写季度报告',due:'2026-12-07'},
  {id:'done',title:'Done thing',due:'2026-12-07',status:'done'},
  {id:'cancelled',title:'Cancelled thing',due:'2026-12-06',status:'cancelled'},
  {id:'stale',title:'Stale thing',due:'2026-12-03'},
  {id:'edge',title:'Three days',due:'2026-12-04'},
  {id:'kept',title:'Kept thing',due:'2026-12-07',status:'doing'}]})
 try{
  quickRuntime(f.host)
  f.at(T('08:00'));await f.host.submitConversationText('chat:main','今天先把写季度报告弄完');await f.host.waitConversation('chat:main')
  await f.tick(T('08:30'))
  const items=f.sourced('deadline');assert.equal(items.length,1)
  assert.equal(items[0]!.prepared!.text,'· 「Three days」已逾期 3 天（截止 12月4日） → 建议：今天处理掉，或改期/取消\n· 「Kept thing」今天到期 · 卡在：进行中 → 建议：今天收尾，或改到明天')
 }finally{await f.close()}
})

test('discovery off: no triage; a slot in quiet hours does not run',async()=>{
 const todos=[{id:'t1',title:'写季度报告',due:'2026-12-07'}]
 {
  const f=await fixture({todos})
  try{
   await f.host.command({type:'personal.command',request_id:'off',method:'discovery.configure',params:{enabled:false}})
   await f.tick(T('08:30'));assert.equal(f.sourced('deadline').length,0);assert.equal(f.proactive().length,0)
  }finally{await f.close()}
 }
 {
  const f=await fixture({todos,settings:{quiet_start:'22:00',quiet_end:'09:00'}})
  try{
   await f.tick(T('08:30'));assert.equal(f.sourced('deadline').length,0,'the morning slot is inside quiet hours')
   await f.tick(T('13:30'));const items=f.sourced('deadline');assert.equal(items.length,1,'the afternoon slot runs');assert.equal(items[0]!.source.ref,'digest:UTC:2026-12-07:afternoon')
   const saved=await f.stored()
   assert.equal(saved.proactive_said['sources:deadline:digest:UTC:2026-12-07:morning'],undefined);assert.ok(saved.proactive_said['sources:deadline:digest:UTC:2026-12-07:afternoon'])
   assert.equal(saved.dedupe.some(key=>key.startsWith('sources:')),false,'source claims stay out of dedupe')
  }finally{await f.close()}
 }
})

test('dedupe both ways: a todo Discovery already brought up is left out of the triage; after the triage, a proposal citing only that todo\'s memory is a duplicate',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'},{id:'t2',title:'回复供应商合同',due:'2026-12-07'}]})
 try{
  const snapshot=async()=>{const s=await f.host.discoverySnapshot();return {...s,memory:[mirror({id:'t1',title:'写季度报告',version:1,status:'open',due:'2026-12-07',goal_id:null}),mirror({id:'t2',title:'回复供应商合同',version:1,status:'open',due:'2026-12-07',goal_id:null})],evidence_refs:['conversation:x']}}
  f.at(T('08:00'))
  assert.equal(await f.host.admit({kind:'notify',summary:'Report reminder',why_now:'due',evidence_refs:[],memory_refs:[{entry_id:'m-t1',version:1}]},await snapshot()),'admitted')
  await f.tick(T('08:30'))
  const triage=f.sourced('deadline');assert.equal(triage.length,1);assert.equal(triage[0]!.why_now,'今天到期 1 件：「回复供应商合同」','t1 was already brought up')
  f.at(T('09:00'))
  assert.equal(await f.host.admit({kind:'notify',summary:'Contract reminder',why_now:'due',evidence_refs:[],memory_refs:[{entry_id:'m-t2',version:1}]},await snapshot()),'suppressed_duplicate','memory-only, all on todos the triage named')
  assert.equal(await f.host.admit({kind:'notify',summary:'Contract with evidence',why_now:'due',evidence_refs:['conversation:x'],memory_refs:[{entry_id:'m-t2',version:1}]},await snapshot()),'admitted','concrete evidence is a different matter')
 }finally{await f.close()}
})

test('feedback: three dismissed triages keep the next one on the Days feed only; another class is not affected',async()=>{
 const days=['2026-12-07','2026-12-08','2026-12-09','2026-12-10']
 const f=await fixture({todos:days.map((day,i)=>({id:'t'+i,title:'Todo number '+i,due:day}))})
 try{
  for(const day of days.slice(0,3)){
   await f.tick(T('08:30',day))
   const triage=f.sourced('deadline').find(i=>i.source.ref.includes(day))!;assert.equal(triage.arbitration?.tier,'digest',day)
   await f.tick(T('09:00',day));await f.host.action({id:triage.id,action:'dismiss'})
  }
  f.at(T('08:00',days[3]));await waitingItem(f)
  const before=f.groups().length
  await f.tick(T('08:30',days[3]))
  const triage=f.sourced('deadline').find(i=>i.source.ref.includes(days[3]!))!
  assert.deepEqual([triage.arbitration?.tier,triage.arbitration?.reason],['feed','feedback_downgrade'])
  assert.deepEqual(f.host.snapshot().proactive_arbitration.downgraded.map(d=>d.class),['deadline:suggestion'])
  assert.equal(f.feed().find(i=>i.title==='Waiting item')!.arbitration?.tier,'digest')
  assert.equal(f.groups().length,before+1);assert.deepEqual(lines(f.groups().at(-1)!),['· Waiting item — x moved'],'only the other item leaves with the digest')
  assert.equal(triage.lifecycle,'active','the triage stays on the Days feed')
 }finally{await f.close()}
})

test('a restart does not repeat a slot\'s sources, even when the digest claim was lost',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
 try{
  await f.tick(T('08:30'));assert.equal(f.sourced('deadline').length,1)
  await f.reopen();await f.tick(T('08:31'))
  await f.reopen(state=>{state.dedupe=state.dedupe.filter(key=>key!=='digest:UTC:2026-12-07:morning')});await f.tick(T('08:40'))
  assert.equal(f.sourced('deadline').length,1);assert.equal(f.groups().length,1)
 }finally{await f.close()}
})

test('a snoozed triage comes back on its own as a message with its own source',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
 try{
  await f.tick(T('08:30'));assert.equal(f.groups().length,1)
  await f.host.action({id:f.sourced('deadline')[0]!.id,action:'snooze',snooze_until:new Date(T('11:00')).toISOString()})
  await f.tick(T('11:00'))
  const back=f.proactive().filter(m=>m.proactive?.group===undefined)
  assert.deepEqual(back.map(m=>[m.proactive?.kind,m.proactive?.source.type,m.proactive?.source.id]),[['suggestion','deadline','digest:UTC:2026-12-07:morning']])
  assert.ok(back[0]!.text.startsWith('有 1 件事到期\n'))
 }finally{await f.close()}
})

test('a snoozed triage whose todo is done, moved or deleted meanwhile does not come back',async()=>{
 for(const change of ['done','moved','cancelled'] as const){
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
  try{
   await f.tick(T('08:30'))
   await f.host.action({id:f.sourced('deadline')[0]!.id,action:'snooze',snooze_until:new Date(T('11:00')).toISOString()})
   f.at(T('10:00'));await f.setTodo('t1',change==='moved'?{due:'2026-12-09'}:{status:change})
   await f.tick(T('11:00'))
   assert.deepEqual(f.proactive().filter(m=>m.proactive?.group===undefined),[],change)
   await f.host.revalidate()
   assert.deepEqual(f.sourced('deadline').map(i=>i.lifecycle),['invalidated'],change)
  }finally{await f.close()}
 }
})

test('a digest waiting for the conversation to end is not sent once a todo it names is done',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'},{id:'t2',title:'回复供应商合同',due:'2026-12-07'}]})
 try{
  f.at(T('08:29'));await f.talk()
  await f.tick(T('08:30'));assert.equal(f.groups().length,0,'waits for the conversation');assert.equal(f.sourced('deadline').length,1)
  f.at(T('08:31'));await f.setTodo('t1',{status:'done'})
  await f.tick(T('08:40'))
  assert.equal(f.groups().length,0,'the triage naming the done todo is not said')
  assert.equal(f.pushes.length,0)
  await f.host.revalidate();assert.equal(f.sourced('deadline')[0]!.lifecycle,'invalidated')
 }finally{await f.close()}
})

test('turning discovery off stops a queued triage: neither the waiting digest nor a snoozed triage is sent',async()=>{
 {
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
  try{
   f.at(T('08:29'));await f.talk()
   await f.tick(T('08:30'));assert.equal(f.groups().length,0)
   f.at(T('08:31'));await f.host.command({type:'personal.command',request_id:'off',method:'discovery.configure',params:{enabled:false}})
   await f.tick(T('08:40'));assert.equal(f.groups().length,0);assert.equal(f.pushes.length,0)
  }finally{await f.close()}
 }
 {
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
  try{
   await f.tick(T('08:30'));assert.equal(f.groups().length,1)
   await f.host.action({id:f.sourced('deadline')[0]!.id,action:'snooze',snooze_until:new Date(T('11:00')).toISOString()})
   f.at(T('10:00'));await f.host.command({type:'personal.command',request_id:'off',method:'discovery.configure',params:{enabled:false}})
   await f.tick(T('11:00'))
   assert.deepEqual(f.proactive().filter(m=>m.proactive?.group===undefined),[])
  }finally{await f.close()}
 }
})

test('a failed read does not use up the slot: the triage and digest retry the next minute',async()=>{
 {
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
  try{
   f.fail.list=true;await f.tick(T('08:30'))
   assert.equal(f.sourced('deadline').length,0);assert.equal(f.groups().length,0,'the digest waits for the triage')
   f.fail.list=false;await f.tick(T('08:31'))
   assert.equal(f.sourced('deadline').length,1)
   assert.deepEqual(f.groups().map(d=>lines(d)),[['· 有 1 件事到期 — 今天到期 1 件：「写季度报告」']],'it leaves with the morning digest')
   const saved=await f.stored();assert.ok(saved.dedupe.includes('digest:UTC:2026-12-07:morning'));assert.ok(saved.proactive_said['sources:deadline:digest:UTC:2026-12-07:morning'])
  }finally{await f.close()}
 }
 {
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
  try{
   f.fail.list=true;await f.tick(T('08:30'));await f.tick(T('09:00'));await f.tick(T('09:31'))
   f.fail.list=false;await f.tick(T('09:32'))
   assert.equal(f.sourced('deadline').length,0,'after the one-hour window the slot is given up')
  }finally{await f.close()}
 }
})

test('a feed item that arrives after the triage read the feed holds the triage back to the next tick',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
 try{
  const snapshot=async()=>({...(await f.host.discoverySnapshot()),memory:[mirror({id:'t1',title:'写季度报告',version:1,status:'open',due:'2026-12-07',goal_id:null})],evidence_refs:[]})
  const prepared=await snapshot()
  // A Discovery item lands while the triage reads memory: the list call is where the reads wait.
  const host=f.host,list=(host as unknown as {options:{memory:()=>{list:()=>Promise<unknown>}}}).options.memory(),original=list.list.bind(list);let once=true
  list.list=async()=>{const page=await original();if(once){once=false;f.at(T('08:30'));assert.equal(await host.admit({kind:'notify',summary:'Report reminder',why_now:'due',evidence_refs:[],memory_refs:[{entry_id:'m-t1',version:1}]},prepared),'admitted')}return page}
  await f.tick(T('08:30'))
  assert.equal(f.sourced('deadline').length,0,'not decided from a feed it did not see')
  await f.tick(T('08:31'))
  assert.equal(f.sourced('deadline').length,0,'the next tick sees the item and leaves the todo out');const saved=await f.stored();assert.ok(saved.proactive_said['sources:deadline:digest:UTC:2026-12-07:morning'])
 }finally{await f.close()}
})

test('a triage naming a todo a model consumer may not read stays out of that consumer\'s context',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'回复内部报价',due:'2026-12-07',provenance_refs:['ev:secret']}]})
 try{
  await f.tick(T('08:30'));assert.equal(f.groups().length,1)
  const triage=f.sourced('deadline')[0]!,digest=f.groups()[0]![0]!;assert.equal(digest.id,'feed:'+triage.id)
  f.unreadable.add('ev:secret')
  assert.equal(await f.host.productFeedAuthorized(triage.id,'consumer-1'),false)
  assert.equal((await f.host.productConversation(f.main(),'consumer-1')).messages.some(m=>m.id===digest.id),false,'the triage\'s message is left out')
  f.unreadable.clear()
  assert.equal(await f.host.productFeedAuthorized(triage.id,'consumer-1'),true)
  assert.equal((await f.host.productConversation(f.main(),'consumer-1')).messages.some(m=>m.id===digest.id),true,'readable again: back in context')
 }finally{await f.close()}
})

test('digest slot claims older than 30 days are dropped when a digest is claimed',async()=>{
 const f=await fixture()
 try{
  await f.reopen(state=>{state.dedupe=['digest:UTC:2026-11-01:morning','digest:UTC:2026-11-07:evening','digest:UTC:2026-11-08:morning','other-key']})
  await f.tick(T('08:30'))
  const saved=await f.stored()
  assert.deepEqual(saved.dedupe.sort(),['digest:UTC:2026-11-08:morning','digest:UTC:2026-12-07:morning','other-key'])
 }finally{await f.close()}
})

/** Holds the write queue (a revalidation reading `mc-gate`), queues `params` behind it, runs the tick's reads under the old settings, then lets the queue go. */
async function configureWhileQueued(f:Awaited<ReturnType<typeof fixture>>,params:Record<string,unknown>,at:number){
 const snapshot={...(await f.host.discoverySnapshot()),memory:[fact('mc-gate')],evidence_refs:[]}
 assert.equal(await f.host.admit({kind:'notify',summary:'Gate',why_now:'gate',evidence_refs:[],memory_refs:[{entry_id:'mc-gate',version:1}],timing:'feed'},snapshot),'admitted')
 let release:()=>void=()=>undefined;f.hooks.get=new Promise<void>(resolve=>{release=resolve})
 const held=f.host.revalidate();await new Promise(resolve=>setTimeout(resolve,10))
 const configured=configure(f.host,params);await new Promise(resolve=>setTimeout(resolve,10))
 const ticking=f.tick(at);await new Promise(resolve=>setTimeout(resolve,30))
 release();f.hooks.get=undefined;await held;assert.equal((await configured).ok,true);await ticking
}

test('a triage read that keeps failing holds the slot\'s digest at most five minutes: a waiting news item goes then, the triage joins a later digest',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],news:true})
 try{
  f.at(T('08:00'));assert.equal(await f.host.admitNews(ARTICLE,'相关'),'admitted')
  assert.equal(f.feed().find(i=>i.source.type==='news')?.arbitration?.tier,'digest')
  f.fail.list=true
  await f.tick(T('08:30'));await f.tick(T('08:34'));assert.equal(f.groups().length,0,'held while the triage may still settle')
  await f.tick(T('08:35'))
  assert.deepEqual(f.groups().map(d=>lines(d)),[['· Voice model news — 相关']],'the news goes five minutes after the slot')
  f.fail.list=false;await f.tick(T('08:40'))
  const triage=f.sourced('deadline');assert.equal(triage.length,1,'the triage settles later within the window');assert.equal(triage[0]!.arbitration?.group,undefined,'and waits')
  await f.tick(T('13:30'))
  assert.deepEqual(lines(f.groups().at(-1)!),['· 有 1 件事到期 — 今天到期 1 件：「写季度报告」'],'it leaves with the next digest')
 }finally{await f.close()}
})

test('a brief time changed between the tick\'s reads and the digest\'s commit: the old slot is not claimed or sent',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
 try{
  f.at(T('08:00'));await waitingItem(f)
  f.fail.list=true;await f.tick(T('08:30'));assert.equal(f.groups().length,0)
  // After the hold the digest no longer waits for the triage and goes first; the user's new morning time is in the queue before it, and before the sources' commit.
  f.fail.list=false;await configureWhileQueued(f,{briefing_outlook_time:'09:00'},T('08:36'))
  assert.equal(f.sourced('deadline').length,0,'no triage for the old slot either')
  assert.equal(f.groups().length,0,'not sent at the old time')
  await f.tick(T('09:00'))
  assert.equal(f.groups().length,1,'sent at the new time');assert.deepEqual(lines(f.groups()[0]!),['· 有 1 件事到期 — 今天到期 1 件：「写季度报告」','· Waiting item — x moved'])
 }finally{await f.close()}
})

test('a triage that comes back after a snooze is the triage\'s own message: it carries the item\'s dependencies, stays out of model context, and goes with a purge of its memory',async()=>{
 const understood:EvidenceSource[]=[]
 const f=await fixture({todos:[{id:'t1',title:'回复内部报价',due:'2026-12-07',provenance_refs:['ev:secret']}],understood})
 try{
  // Snoozed before its digest went: nothing protected precedes the message it comes back as.
  f.at(T('08:29'));await f.talk()
  await f.tick(T('08:30'));assert.equal(f.groups().length,0,'waits for the conversation')
  const triage=f.sourced('deadline')[0]!
  await f.host.action({id:triage.id,action:'snooze',snooze_until:new Date(T('11:00')).toISOString()})
  await f.tick(T('08:40'));assert.equal(f.groups().length,0,'the digest does not carry a snoozed item')
  await f.tick(T('11:00'))
  const back=f.proactive().find(m=>m.proactive?.group===undefined)!;assert.ok(back.id.startsWith('feed:'+triage.id+':'),'the snoozed occurrence has its own id');assert.match(back.text,/回复内部报价/)
  const stored=f.main().messages.find(m=>m.id===back.id)!
  assert.deepEqual(f.host.messageContextDependencies(stored),f.host.feedContextDependencies(triage.id),'it depends on the triage as the first occurrence does')
  f.unreadable.add('ev:secret')
  assert.equal((await f.host.productConversation(f.main(),'consumer-1')).messages.some(m=>m.id===back.id),false,'a consumer that may not read the todo does not get it')
  f.unreadable.clear()
  // Background understanding reads only messages without dependencies around the user's latest one.
  f.at(T('11:10'));await f.talk();await new Promise(resolve=>setTimeout(resolve,30))
  assert.ok(understood.length>0,'the user message was understood');assert.ok(understood.every(source=>!source.context?.includes('回复内部报价')),'the snoozed triage is not sent to the understanding model')
  await f.host.command({type:'personal.command',request_id:'purge-t1',method:'memory.purge',params:{id:'m-t1',expected_version:1}})
  assert.equal(f.sourced('deadline').length,0)
  assert.equal(f.main().messages.some(m=>m.id===back.id||m.text.includes('回复内部报价')),false,'purging the todo\'s memory removes the snoozed message too')
 }finally{await f.close()}
})

test('a memory read that does not return holds the slot\'s digest five minutes only: a waiting news item goes then, the triage settles later for the next digest, once',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],news:true})
 try{
  f.at(T('08:00'));assert.equal(await f.host.admitNews(ARTICLE,'相关'),'admitted')
  let release:()=>void=()=>undefined;f.hooks.listGate=new Promise<void>(resolve=>{release=resolve})
  const first=f.tick(T('08:30'));await new Promise(resolve=>setTimeout(resolve,30))
  assert.equal(f.groups().length,0,'held while the triage reads')
  const reading=f.reads.list
  await Promise.race([f.tick(T('08:35')),new Promise(resolve=>setTimeout(resolve,500))])
  assert.deepEqual(f.groups().map(d=>lines(d)),[['· Voice model news — 相关']],'the news goes five minutes after the slot, the read still pending')
  assert.equal(f.sourced('deadline').length,0);assert.equal(f.reads.list,reading,'a tick does not start a second read while one is pending')
  f.hooks.listGate=undefined;release();await first;await f.settle()
  const triage=f.sourced('deadline');assert.equal(triage.length,1,'the triage settles once the read returns');assert.equal(triage[0]!.arbitration?.group,undefined,'and waits')
  await f.tick(T('08:36'));assert.equal(f.sourced('deadline').length,1,'one triage')
  await f.tick(T('13:30'))
  assert.equal(f.sourced('deadline').length,1,'one triage');assert.deepEqual(lines(f.groups().at(-1)!),['· 有 1 件事到期 — 今天到期 1 件：「写季度报告」'],'it leaves with the next digest')
 }finally{await f.close()}
})

test('a morning time moved earlier while the slot waits in the queue, both times within the window: the slot is released under its new time',async()=>{
 const f=await fixture()
 try{
  f.at(T('08:00'));await waitingItem(f)
  await configureWhileQueued(f,{briefing_outlook_time:'08:00'},T('08:36'))
  assert.equal(f.groups().length,1)
  assert.equal(f.feed().find(i=>i.title==='Waiting item')!.arbitration?.group,'digest:UTC:2026-12-07:morning','released by the morning slot, claimed under its new time')
 }finally{await f.close()}
})

test('a tick whose memory read does not return sends the slot\'s digest itself when the five minutes run out',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],news:true})
 try{
  f.at(T('08:00'));assert.equal(await f.host.admitNews(ARTICLE,'相关'),'admitted')
  let release:()=>void=()=>undefined;f.hooks.listGate=new Promise<void>(resolve=>{release=resolve})
  // 100 ms short of the hold: this tick's own wait runs out while the read is still pending.
  const ticking=f.tick(T('08:35')-100)
  assert.equal(await Promise.race([ticking.then(()=>'returned'),new Promise(resolve=>setTimeout(resolve,1000,'pending'))]),'returned','the tick does not wait for the read past the hold')
  assert.deepEqual(f.groups().map(d=>lines(d)),[['· Voice model news — 相关']]);assert.equal(f.sourced('deadline').length,0)
  f.hooks.listGate=undefined;release();await f.settle()
  assert.equal(f.sourced('deadline')[0]?.arbitration?.group,undefined,'the triage settles afterwards and waits for the next slot')
 }finally{await f.close()}
})

// The model brief at a digest slot: it leads the slot's group, takes in the timeline's new cards and the todos due, and stands in for the triage there.

const MORNING='digest:UTC:2026-12-07:morning'
/** A brief writer test double: records each snapshot it is given and answers with `answer(snapshot)`; null answers are empty, thrown errors are failures. */
function writer(answer:(snapshot:DiscoverySnapshot,call:number)=>PreparedMaterial|null|Error){
 const seen:DiscoverySnapshot[]=[]
 const write:BriefWriter=snapshot=>{seen.push(structuredClone(snapshot));const out=answer(snapshot,seen.length);return out instanceof Error?Promise.reject(out):Promise.resolve(out)}
 return {seen,write}
}
/** A brief that speaks of what it was given, citing every card message and todo mirror, and claiming `covered` as given. */
const speaks=(covered:{timeline_cards:string[];due_todos:string[]})=>(snapshot:DiscoverySnapshot):PreparedMaterial=>({prepared:{trust:'untrusted_external',text:'今天先回 a，再交季度报告',evidence_refs:snapshot.evidence_refs.slice(0,16)},memory_refs:snapshot.memory.filter(m=>m.kind==='todo').slice(0,16).map(m=>({entry_id:m.id,version:m.version!})),action_label:'查看简报',covered})
const briefOf=(f:Awaited<ReturnType<typeof fixture>>)=>f.feed().find(i=>i.subject_key.startsWith('brief:'))
const quota=(f:Awaited<ReturnType<typeof fixture>>)=>f.host.notifications.deliveredToday(['brief','suggestion'],'UTC',f.now(),true)

test('weekday morning, outlook on by default: the brief takes in the new cards, the todos due and what follows, leads the group, and is pushed and counted once',async()=>{
 const w=writer(speaks({timeline_cards:['a','not-given'],due_todos:['t1','not-given']}))
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'},{id:'t9',title:'Later thing',due:'2026-12-09'}],brief:w.write})
 try{
  assert.equal(f.host.snapshot().settings.briefing_outlook_enabled,true,'on by default')
  f.timeline.cards=[card('a'),card('i',{kind:'insight'}),card('m',{refs:['conversation:m','memory:mc-m']})];fresh(f)
  f.at(T('08:00'));await waitingItem(f)
  await Promise.all([f.tick(T('08:30')),f.tick(T('08:30'))])
  assert.equal(w.seen.length,1,'one brief per slot, however many ticks run')
  const daily=w.seen[0]!.daily!
  assert.deepEqual(daily.timeline_cards,[{id:'a',kind:'attention',title:'Card a',why_now:'Why a',status_label:'待回复',next_step:'Reply a'}],'current message-only cards, insight and memory-citing cards left out')
  assert.deepEqual(daily.due_todos,[{todo_id:'t1',title:'写季度报告',state:'due_today',days_overdue:0,status:'open',note:''}])
  assert.deepEqual(daily.following,['Waiting item'],'the titles of the messages that follow the brief')
  assert.ok(w.seen[0]!.evidence_refs.includes('conversation:a'),'the card\'s message refs may be cited');assert.ok(w.seen[0]!.memory.some(m=>m.id==='m-t1'),'the todo\'s memory mirror may be cited')
  const brief=briefOf(f)!
  assert.deepEqual(brief.timeline_cards,[{id:'a',said_key:timelineSaidKey(card('a')),version:'v1'}],'only cards it was given and covered')
  assert.deepEqual(brief.deadline_todos,[{todo_id:'t1',version:1,due:'2026-12-07',status:'open',state:'due_today'}],'only todos it was given and covered')
  assert.deepEqual([brief.arbitration?.tier,brief.arbitration?.reason,brief.arbitration?.group],['digest','brief',MORNING])
  assert.equal(f.groups().length,1)
  const group=f.groups()[0]!
  assert.deepEqual(group.map(m=>[m.proactive?.kind,m.proactive?.source.title,m.proactive?.group]),[['brief','今日前瞻',MORNING],['suggestion','Waiting item',MORNING]],'the brief first, then the others, one group')
  assert.ok(group[0]!.text.startsWith('今日前瞻\n今天先回 a'))
  assert.equal(f.pushes.length,1,'one push for the group');assert.equal(quota(f),1,'one place of the daily allowance')
  assert.equal(f.sourced('deadline').length,0,'no rule-based triage where the brief speaks')
  const saved=await f.stored();assert.ok(saved.proactive_said[timelineSaidKey(card('a'))]);assert.ok(saved.proactive_said['deadline:t1:2026-12-07:due_today'])
  await f.tick(T('13:30'));await f.tick(T('18:30'))
  assert.equal(w.seen.length,1,'no brief at the afternoon slot, nor at the evening slot with the review off');assert.equal(f.sourced('deadline').length,0,'the todo the brief spoke of is not triaged again that day')
 }finally{await f.close()}
})

test('before it is sent: a brief whose todo is done or whose card was rewritten is not sent, the others are; one the timeline cannot check yet waits instead',async()=>{
 for(const change of ['done','rewritten'] as const){
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],brief:writer(speaks({timeline_cards:['a'],due_todos:['t1']})).write})
  try{
   f.timeline.cards=[card('a')];fresh(f)
   f.at(T('08:00'));await waitingItem(f)
   f.at(T('08:29'));await f.talk()
   await f.tick(T('08:30'));assert.equal(f.groups().length,0,'waits for the conversation');assert.ok(briefOf(f)?.arbitration?.group)
   f.at(T('08:31'))
   if(change==='done')await f.setTodo('t1',{status:'done'});else f.timeline.cards=[card('a',{version:'v2',why_now:'Rewritten a'})]
   await f.tick(T('08:40'))
   assert.deepEqual(f.groups().map(g=>g.map(m=>m.proactive?.source.title)),[['Waiting item']],change)
   await f.host.revalidate();assert.equal(briefOf(f)!.lifecycle,'invalidated',change)
  }finally{await f.close()}
 }
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],brief:writer(speaks({timeline_cards:['a'],due_todos:[]})).write})
 try{
  f.timeline.cards=[card('a')];fresh(f);await f.host.refreshTimeline()
  f.at(T('08:00'));await waitingItem(f)
  f.at(T('08:29'));await f.talk()
  await f.tick(T('08:30'));assert.equal(f.groups().length,0)
  f.fail.timeline=true;await f.host.refreshTimeline().catch(()=>undefined);assert.equal(f.host.timeline.snapshotFor('local'),null)
  await f.tick(T('08:40'))
  assert.deepEqual(f.groups().map(g=>g.map(m=>m.proactive?.source.title)),[['Waiting item']],'the other message goes')
  await f.host.revalidate();assert.equal(briefOf(f)!.lifecycle,'active','not withdrawn while the timeline cannot tell')
  f.fail.timeline=false;await f.host.refreshTimeline()
  await f.tick(T('08:45'))
  assert.deepEqual(f.groups().map(g=>g.map(m=>m.proactive?.source.title)),[['Waiting item','今日前瞻']],'said with its group once the card checks')
  assert.equal(f.pushes.length,1,'still one push for the group')
 }finally{await f.close()}
})

test('a brief that fails or comes back empty: the others go without it; a retry that works arrives on its own in the same group; three failures leave the slot with no brief and no triage',async()=>{
 {
  const w=writer((snapshot,call)=>call===1?Error('offline'):speaks({timeline_cards:[],due_todos:['t1']})(snapshot))
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],brief:w.write})
  try{
   f.at(T('08:00'));await waitingItem(f)
   await f.tick(T('08:30'))
   assert.deepEqual(f.groups().map(g=>g.map(m=>m.proactive?.source.title)),[['Waiting item']],'the group goes without the brief');assert.equal(f.sourced('deadline').length,0,'and without a triage')
   await f.tick(T('08:34'));assert.equal(w.seen.length,1,'retried five minutes after')
   await f.tick(T('08:35'));assert.equal(w.seen.length,2)
   assert.deepEqual(w.seen[1]!.daily?.following,['Waiting item'],'what already went with the group')
   assert.deepEqual(f.groups().map(g=>g.map(m=>[m.proactive?.source.title,m.proactive?.group])),[[['Waiting item',MORNING],['今日前瞻',MORNING]]],'the brief arrives on its own with the same group')
   assert.equal(f.pushes.length,1,'no second push for the group');assert.equal(quota(f),1)
  }finally{await f.close()}
 }
 {
  const w=writer(()=>null)
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],brief:w.write})
  try{
   f.at(T('08:00'));await waitingItem(f)
   await f.tick(T('08:30'));await f.tick(T('08:35'))
   assert.equal(w.seen.length,1,'empty is final');assert.deepEqual(f.groups().map(g=>g.map(m=>m.proactive?.source.title)),[['Waiting item']]);assert.equal(f.sourced('deadline').length,0)
  }finally{await f.close()}
 }
 {
  const w=writer(()=>Error('offline'))
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],brief:w.write})
  try{
   for(const at of ['08:30','08:35','08:40','08:45','08:50'])await f.tick(T(at))
   assert.equal(w.seen.length,3,'three attempts');assert.equal(briefOf(f),undefined);assert.equal(f.sourced('deadline').length,0,'no triage at a slot the brief leads')
   await f.tick(T('13:30'));assert.equal(f.sourced('deadline').length,1,'the afternoon slot triages the todo instead')
  }finally{await f.close()}
 }
})

test('no brief at a weekend morning, at 13:30, at the evening slot with the review off, or with the outlook switched off: the triage runs there; with the review on the evening brief leads',async()=>{
 const todos=[{id:'t1',title:'写季度报告',due:'2026-12-05'}]
 for(const [label,day,at,settings,briefs,triage] of [
  ['Saturday morning','2026-12-05','08:30',{},0,MORNING.replace('12-07','12-05')],
  ['13:30','2026-12-07','13:30',{},0,'digest:UTC:2026-12-07:afternoon'],
  ['evening, review off','2026-12-07','18:30',{},0,'digest:UTC:2026-12-07:evening'],
  ['outlook switched off','2026-12-07','08:30',{briefing_outlook_enabled:false},0,MORNING],
  ['evening, review on','2026-12-07','18:30',{briefing_review_enabled:true},1,null],
 ] as const){
  const w=writer(speaks({timeline_cards:[],due_todos:['t1']}))
  const f=await fixture({todos,settings,brief:w.write,start:T('07:00',day)})
  try{
   await f.tick(T(at,day))
   assert.equal(w.seen.length,briefs,label)
   assert.deepEqual(f.sourced('deadline').map(i=>i.source.ref),triage===null?[]:[triage],label)
   if(briefs){assert.equal(briefOf(f)?.title,'今日回顾',label);assert.equal(f.groups()[0]![0]!.proactive?.kind,'brief',label)}
  }finally{await f.close()}
 }
})

test('discovery off with the outlook on: the brief is written without cards or todos due and names none; a brief written with them is not voided by turning discovery off',async()=>{
 {
  const w=writer(speaks({timeline_cards:['a'],due_todos:['t1']}))
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],brief:w.write})
  try{
   f.timeline.cards=[card('a')];fresh(f)
   assert.equal((await configure(f.host,{discovery_enabled:false})).ok,true)
   await f.tick(T('08:30'))
   assert.equal(w.seen.length,1,'the brief follows its own switch')
   assert.deepEqual([w.seen[0]!.daily?.timeline_cards,w.seen[0]!.daily?.due_todos],[[],[]],'no cards or todos due given')
   assert.equal(w.seen[0]!.evidence_refs.includes('conversation:a'),false,'nor their message refs')
   const brief=briefOf(f)!;assert.deepEqual([brief.timeline_cards,brief.deadline_todos],[undefined,undefined],'covered ids it was not given are dropped')
   assert.equal(f.groups()[0]![0]!.proactive?.kind,'brief');assert.equal(f.sourced('deadline').length,0)
  }finally{await f.close()}
 }
 {
  const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}],brief:writer(speaks({timeline_cards:['a'],due_todos:['t1']})).write})
  try{
   f.timeline.cards=[card('a')];fresh(f)
   f.at(T('08:29'));await f.talk()
   await f.tick(T('08:30'));assert.equal(f.groups().length,0);assert.ok(briefOf(f)!.deadline_todos&&briefOf(f)!.timeline_cards)
   assert.equal((await configure(f.host,{discovery_enabled:false})).ok,true)
   await f.host.revalidate();assert.equal(briefOf(f)!.lifecycle,'active','discovery off does not void a brief')
   await f.tick(T('08:40'));assert.deepEqual(f.groups().map(g=>g.map(m=>m.proactive?.kind)),[['brief']],'and it is still sent')
  }finally{await f.close()}
 }
})

test('a brief naming a todo a model consumer may not read stays out of that consumer\'s context',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'回复内部报价',due:'2026-12-07',provenance_refs:['ev:secret']}],brief:writer(speaks({timeline_cards:[],due_todos:['t1']})).write})
 try{
  await f.tick(T('08:30'))
  const brief=briefOf(f)!,message=f.groups()[0]![0]!;assert.deepEqual(brief.deadline_todos?.map(t=>t.todo_id),['t1']);assert.equal(message.id,'feed:'+brief.id)
  f.unreadable.add('ev:secret')
  assert.equal(await f.host.productFeedAuthorized(brief.id,'consumer-1'),false)
  assert.equal((await f.host.productConversation(f.main(),'consumer-1')).messages.some(m=>m.id===message.id),false,'the brief\'s message is left out')
  f.unreadable.clear()
  assert.equal((await f.host.productConversation(f.main(),'consumer-1')).messages.some(m=>m.id===message.id),true,'readable again: back in context')
 }finally{await f.close()}
})

test('the rule-based timeline brief is gone: fresh new cards produce no timeline item at any slot, with or without a brief writer',async()=>{
 for(const brief of [undefined,writer(speaks({timeline_cards:['a'],due_todos:[]})).write]){
  const f=await fixture(brief?{brief}:{})
  try{
   f.timeline.cards=[card('a'),card('b',{kind:'deadline'})];fresh(f)
   for(const at of ['08:30','13:30','18:30'])await f.tick(T(at))
   assert.equal(f.feed().filter(i=>String(i.source.type)==='timeline').length,0)
   const saved=await f.stored();assert.equal(Object.keys(saved.proactive_said).some(key=>key.startsWith('sources:timeline:')),false,'no timeline source claim')
  }finally{await f.close()}
 }
})

test('a snoozed triage due back is refused, not deferred, once discovery is off',async()=>{
 const f=await fixture({todos:[{id:'t1',title:'写季度报告',due:'2026-12-07'}]})
 try{
  await f.tick(T('13:30'));const triage=f.sourced('deadline')[0]!
  await f.host.action({id:triage.id,action:'snooze',snooze_until:new Date(T('15:00')).toISOString()})
  assert.equal((await configure(f.host,{discovery_enabled:false})).ok,true)
  f.at(T('15:00'))
  assert.equal(await f.host.notificationValidity(feedNotification(f.sourced('deadline')[0]!)),'invalid','a triage follows discovery')
 }finally{await f.close()}
})

// Said is recorded when a message is delivered, not when its item is made.

/** The `proactive_said` keys of things said (not the slot claims). */
const saidKeys=async(f:Awaited<ReturnType<typeof fixture>>)=>Object.keys((await new PersonalStore(join(f.dir,'personal.json')).read()).proactive_said).filter(key=>!key.startsWith('sources:')).sort()
/** Holds every message back, as a spent allowance would, until the returned function runs. */
const holdAll=(host:PersonalAgentHost)=>{const original=host.notificationValidity.bind(host);host.notificationValidity=async message=>await original(message)==='invalid'?'invalid':'defer';return ()=>{host.notificationValidity=original}}
const REPORT={id:'t1',title:'写季度报告',due:'2026-12-07'}

test('said on delivery: a triage still waiting records nothing and is not made twice; once delivered its todo is recorded',async()=>{
 const f=await fixture({todos:[REPORT]})
 try{
  f.at(T('08:29'));await f.talk()
  await f.tick(T('08:30'));assert.equal(f.sourced('deadline').length,1);assert.equal(f.groups().length,0,'waits for the conversation')
  assert.deepEqual(await saidKeys(f),[],'made, not said')
  await f.tick(T('08:40'))
  assert.deepEqual(await saidKeys(f),['deadline:t1:2026-12-07:due_today'])
 }finally{await f.close()}
})

test('a group not sent within three hours of its slot is given up: items wait for the next slot, a brief is dropped and its todo may be brought up again',async()=>{
 const w=writer(speaks({timeline_cards:['a'],due_todos:['t1']}))
 const f=await fixture({todos:[REPORT],brief:w.write})
 try{
  f.timeline.cards=[card('a')];fresh(f)
  f.at(T('08:00'));await waitingItem(f)
  const release=holdAll(f.host)
  await f.tick(T('08:30'));assert.equal(f.groups().length,0)
  await f.tick(T('11:29'));assert.ok(f.feed().find(i=>i.title==='Waiting item')!.arbitration?.group,'still trying')
  assert.deepEqual(await saidKeys(f),[],'nothing delivered, nothing said')
  await f.tick(T('11:31'))
  assert.equal(f.feed().find(i=>i.title==='Waiting item')!.arbitration?.group,undefined,'waits again')
  assert.ok(Date.parse(briefOf(f)!.expires_at!)<=T('11:31'),'the brief is over')
  release()
  await f.tick(T('13:30'))
  assert.deepEqual(f.groups().map(g=>g.map(m=>m.proactive?.group)),[['digest:UTC:2026-12-07:afternoon','digest:UTC:2026-12-07:afternoon']])
  assert.deepEqual(f.groups()[0]!.map(m=>m.proactive?.kind),['suggestion','suggestion'],'no stale brief')
  assert.equal(f.sourced('deadline').length,1,'the todo the dropped brief spoke of is triaged')
  assert.deepEqual(await saidKeys(f),['deadline:t1:2026-12-07:due_today'],'the card of the dropped brief was never said')
 }finally{await f.close()}
})

test('an external channel: said is settled right after the dispatch, from the receipt',async()=>{
 const adapter:NotificationChannelAdapter={providerId:'test-im',inspect:()=>Promise.resolve(true),prepare:n=>Promise.resolve([{title:n.title,body:n.body}]),send:()=>Promise.resolve({kind:'accepted',receipt:{message_id:'1'}})}
 const f=await fixture({todos:[REPORT],adapters:[adapter]})
 try{
  await f.host.notifications.bind({id:'im',provider:'test-im',user_scope:'u',identity:'self',generation:1,status:'ready'});await f.host.configureNotifications('im')
  await f.tick(T('08:30'))
  assert.equal(f.sourced('deadline')[0]!.arbitration?.said_at,new Date(T('08:30')).toISOString())
  assert.deepEqual(await saidKeys(f),['deadline:t1:2026-12-07:due_today'])
 }finally{await f.close()}
})

test('a triage dismissed before it was delivered is not made again; a proposal about a waiting triage\'s todo is a duplicate',async()=>{
 const f=await fixture({todos:[REPORT]})
 try{
  const release=holdAll(f.host)
  await f.tick(T('08:30'))
  const snapshot={...(await f.host.discoverySnapshot()),memory:[mirror({...REPORT,version:1,status:'open',goal_id:null})]}
  assert.equal(await f.host.admit({kind:'notify',summary:'Report reminder',why_now:'due',evidence_refs:[],memory_refs:[{entry_id:'m-t1',version:1}]},snapshot),'suppressed_duplicate')
  await f.host.action({id:f.sourced('deadline')[0]!.id,action:'dismiss'});release()
  await f.tick(T('13:30'));assert.equal(f.sourced('deadline').length,1);assert.equal(f.groups().length,0)
 }finally{await f.close()}
})

test('everything a brief says it covered is a dependency of it, cited by the model or not',async()=>{
 const w=writer(snapshot=>({...speaks({timeline_cards:['a'],due_todos:['t1']})(snapshot),prepared:{trust:'untrusted_external',text:'x',evidence_refs:['conversation:a']},memory_refs:[]}))
 const f=await fixture({todos:[REPORT],brief:w.write})
 try{
  f.timeline.cards=[card('a'),card('b')];fresh(f)
  await f.tick(T('08:30'))
  const brief=briefOf(f)!
  assert.deepEqual(brief.memory_refs,[{entry_id:'m-t1',version:1}]);assert.deepEqual(brief.evidence_refs,['conversation:a'])
 }finally{await f.close()}
})

test('a local send cut off by a restart was never said: the item waits and goes at the next slot',async()=>{
 const f=await fixture({todos:[REPORT]})
 try{
  holdAll(f.host)
  await f.tick(T('08:30'))
  const file=join(f.dir,'personal.json.notifications.json')
  await f.host.close()
  const saved=JSON.parse(await readFile(file,'utf8')) as {deliveries:{status:string}[]};for(const d of saved.deliveries)d.status='sending';await writeFile(file,JSON.stringify(saved))
  await f.reopen()
  await f.tick(T('08:40'))
  assert.equal(f.sourced('deadline')[0]!.arbitration?.said_at,undefined);assert.deepEqual(await saidKeys(f),[])
  await f.tick(T('13:30'))
  assert.equal(f.groups().length,1);assert.deepEqual(await saidKeys(f),['deadline:t1:2026-12-07:due_today'])
 }finally{await f.close()}
})

test('outlook and review at the same time: neither brief ends the other',async()=>{
 const f=await fixture({todos:[REPORT],brief:writer(speaks({timeline_cards:[],due_todos:['t1']})).write,settings:{briefing_review_enabled:true,briefing_review_time:'08:30'}})
 try{
  await f.tick(T('08:30'));await f.tick(T('08:36'))
  assert.deepEqual(f.proactive().map(m=>m.proactive?.source.title).sort(),['今日前瞻','今日回顾'].sort())
 }finally{await f.close()}
})

test('a place is kept for a brief still to be retried: its group never passes five messages',async()=>{
 const w=writer((snapshot,call)=>call===1?Error('offline'):speaks({timeline_cards:[],due_todos:[]})(snapshot))
 const f=await fixture({todos:[REPORT],brief:w.write})
 try{
  f.at(T('08:00'))
  for(let i=0;i<5;i++){const ref='conversation:w'+i,snapshot={...(await f.host.discoverySnapshot()),evidence_refs:[ref]};assert.equal(await f.host.admit({kind:'notify',summary:'Waiting '+i,why_now:'moved',evidence_refs:[ref],memory_refs:[],timing:'digest'},snapshot),'admitted')}
  await f.tick(T('08:30'));assert.equal(f.groups()[0]!.length,4)
  await f.tick(T('08:35'));assert.equal(f.groups()[0]!.length,5);assert.equal(f.groups()[0]!.at(-1)!.proactive?.kind,'brief')
 }finally{await f.close()}
})

test('an outlook switched on after its slot already sent five messages adds no sixth',async()=>{
 const w=writer(speaks({timeline_cards:[],due_todos:[]}))
 const f=await fixture({todos:[REPORT],brief:w.write,settings:{briefing_outlook_enabled:false}})
 try{
  f.at(T('08:00'))
  for(let i=0;i<5;i++){const ref='conversation:w'+i,snapshot={...(await f.host.discoverySnapshot()),evidence_refs:[ref]};assert.equal(await f.host.admit({kind:'notify',summary:'Waiting '+i,why_now:'moved',evidence_refs:[ref],memory_refs:[],timing:'digest'},snapshot),'admitted')}
  await f.tick(T('08:30'));assert.equal(f.groups()[0]!.length,5)
  await configure(f.host,{briefing_outlook_enabled:true})
  await f.tick(T('08:40'));assert.equal(f.groups()[0]!.length,5)
 }finally{await f.close()}
})
