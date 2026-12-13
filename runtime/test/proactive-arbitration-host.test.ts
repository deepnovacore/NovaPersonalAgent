import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,readFile,realpath,rm,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {PersonalStore,initialState,type PersonalState} from '../src/personal-agent/store.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {feedNotification} from '../src/notifications/feed.js'
import {proactiveEnvelopeSchema} from '../src/personal-agent/proactive-envelope.js'
import {ConversationSyncModel} from '../src/personal-agent/conversation-sync.js'
import type {Notice} from '../src/ledger-v2/push-notice.js'
import type {NotificationChannelAdapter} from '../src/notifications/contracts.js'
import type {FeedItem,PreparedMaterial} from '../src/personal-agent/contracts.js'
import {scheduledRun} from './support/scheduled-run.js'

// WP3: the host tiers gated feed items once, holds `digest`/`feed` items out of the conversation (on the Days feed),
// waits for a text conversation to go quiet, and lowers a class after repeated negative feedback.

const start=Date.parse('2026-12-06T10:00:00Z')
const context={todos:true,goals:false,tasks:false,memory:false,search:false,knowledge:false,messages:false}
type Timing='now'|'digest'|'feed'

async function fixture(options:{adapters?:NotificationChannelAdapter[];seed?:(state:PersonalState)=>void;news?:unknown;prepareBrief?:()=>Promise<PreparedMaterial>;settings?:Partial<PersonalState['settings']>;memory?:(gone:Set<string>)=>unknown;owner?:{all:boolean};discover?:()=>Promise<unknown[]>}={}){
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-arbitration-host-')),path=join(dir,'personal.json')
 const state=initialState();state.settings={...state.settings,timezone:'UTC',quiet_start:'00:00',quiet_end:'00:00',...options.settings};options.seed?.(state);await new PersonalStore(path).write(state)
 if(options.news)await writeFile(path+'.news.json',JSON.stringify(options.news),{mode:0o600})
 let clock=start
 // Evidence in `gone` no longer resolves: the next revalidation withdraws the items citing it.
 const gone=new Set<string>()
 const memory=options.memory?.(gone)
 const make=()=>new PersonalAgentHost({path,userScope:'u',pool:new SuggestionPool(),memory:()=>memory as never,evidence:ref=>gone.has(ref)?null:ref.startsWith('file:')?{subject_key:'project:1',source:{type:'file',ref}}:{subject_key:ref,source:{type:'conversation',ref}},evidenceRefs:()=>['file:1'],now:()=>new Date(clock),...(options.adapters?{notificationAdapters:options.adapters}:{}),...(options.prepareBrief?{prepareBrief:options.prepareBrief}:{}),...(options.discover?{discover:options.discover as never}:{}),...(options.owner?{backgroundAllowed:(work:string)=>work!=='all'||options.owner!.all}:{})})
 const pushes:Notice[]=[],tags:string[]=[]
 const listen=(h:PersonalAgentHost)=>{h.proactivePush=(notice,tag)=>{pushes.push(notice);tags.push(tag);return Promise.resolve()}}
 const host=make()
 await host.open();listen(host)
 const f={dir,host,pushes,tags,gone,
  at:(ms:number)=>{clock=ms},advance:(ms:number)=>{clock+=ms},now:()=>clock,
  proactive:()=>f.host.conversationSnapshot().messages.filter(m=>m.origin==='proactive'),
  item:(title:string)=>f.host.snapshot().feed.find(i=>i.title===title)!,
  delivered:(title:string)=>f.proactive().some(m=>m.text.startsWith(title+'\n')),
  arbitration:()=>f.host.snapshot().proactive_arbitration,
  async suggest(title:string,refs:string[],timing?:Timing,kind:'notify'|'question'='notify'){
   const result=await f.host.admit({kind,summary:title,why_now:title+' why',evidence_refs:refs,memory_refs:[],...(timing?{timing}:{})},{...(await f.host.discoverySnapshot()),evidence_refs:refs})
   assert.equal(result,'admitted',title);await f.host.flushNotifications()
  },
  /** One scheduler tick at `ms`, then whatever it queued is flushed and pushed. */
  async tick(ms:number){clock=ms;await f.host.scheduledTick();await f.host.flushNotifications();await f.settle()},
  // Pushes leave after the write queue moves on.
  settle:async()=>{await f.host.syncConversations().edit(()=>{/* waits its turn */});await new Promise(resolve=>setTimeout(resolve,10))},
  /** Closes the host and opens a new one on the same files, as a restart would. */
  async reopen(){await f.host.close();f.host=make();await f.host.open();listen(f.host)},
  /** Closes the host, changes its saved state (and optionally drops the notification record), then opens it again: a write lost in a crash. */
  async rewrite(change:(state:PersonalState)=>void,dropNotifications=false){await f.host.close();const store=new PersonalStore(path),saved=await store.read();change(saved);await store.write(saved);if(dropNotifications)await rm(path+'.notifications.json',{force:true});f.host=make();await f.host.open();listen(f.host)},
  async close(){await f.host.close();await rm(dir,{recursive:true,force:true})}}
 return f
}
type Fixture=Awaited<ReturnType<typeof fixture>>

/** A text conversation whose reply waits until `release` is called: the user message stays pending meanwhile. */
function hangingRuntime(f:Fixture){
 let release:()=>void=()=>undefined
 f.host.setConversationRuntime(()=>Promise.resolve({runTurn:()=>new Promise(resolve=>{release=()=>resolve({assistant:'Reply'})}),close:()=>Promise.resolve()}),()=>{/* no transport */})
 return {release:()=>release()}
}
const quickRuntime=(f:Fixture)=>f.host.setConversationRuntime(()=>Promise.resolve({runTurn:()=>Promise.resolve({assistant:'Reply'}),close:()=>Promise.resolve()}),()=>{/* no transport */})

test('Discovery timing: digest and feed stay on the Days feed only, now enters the conversation, none defaults to digest',async()=>{
 const f=await fixture()
 try{
  await f.suggest('Digest matter',['conversation:a'],'digest')
  await f.suggest('Feed matter',['conversation:b'],'feed')
  await f.suggest('Untimed matter',['conversation:c'])
  await f.settle()
  assert.deepEqual(['Digest matter','Feed matter','Untimed matter'].map(t=>{const a=f.item(t).arbitration;return [a?.tier,a?.reason]}),[['digest','model'],['feed','model'],['digest','default']])
  assert.deepEqual(['Digest matter','Feed matter'].map(t=>f.item(t).timing),['digest','feed'],'#admit keeps the proposal timing')
  assert.equal(f.item('Untimed matter').timing,undefined)
  assert.deepEqual(f.proactive(),[],'nothing enters the conversation');assert.deepEqual(f.pushes,[],'nothing is pushed')
  assert.equal(f.host.notifications.snapshot().deliveries.length,0,'no notification intent was written');assert.equal(f.host.snapshot().notifications.pending_intents,0)
  assert.ok(['Digest matter','Feed matter','Untimed matter'].every(t=>f.item(t).lifecycle==='active'),'the items stay on the Days feed')
  assert.deepEqual(f.arbitration(),{downgraded:[],pending_digest:2},'two items wait for a digest')
  await f.suggest('Urgent matter',['conversation:d'],'now');await f.settle()
  assert.deepEqual([f.item('Urgent matter').arbitration?.tier,f.item('Urgent matter').arbitration?.reason],['now','model'])
  assert.ok(f.delivered('Urgent matter'));assert.equal(f.pushes.length,1)
  // Decided once: a later commit (on a later clock, so a re-decision would show in `decided_at`) does not re-decide or deliver the waiting items.
  f.advance(60_000)
  await f.host.command({type:'personal.command',request_id:'touch',method:'conversations.select',params:{id:'chat:main'}});await f.host.flushNotifications()
  assert.equal(f.item('Digest matter').arbitration?.decided_at,new Date(start).toISOString());assert.equal(f.proactive().length,1)
 }finally{await f.close()}
})

test('a pending digest stops counting once it is dismissed, snoozed or expired',async()=>{
 const f=await fixture()
 try{
  for(const t of ['One','Two','Three'])await f.suggest(t,['conversation:'+t])
  assert.equal(f.arbitration().pending_digest,3)
  await f.host.action({id:f.item('One').id,action:'dismiss'});await f.host.action({id:f.item('Two').id,action:'snooze',snooze_until:new Date(start+3600_000).toISOString()})
  assert.equal(f.arbitration().pending_digest,1)
  f.advance(25*3600_000);assert.equal(f.arbitration().pending_digest,0,'expired after a day')
 }finally{await f.close()}
})

test('the daily brief is decided digest for its own reason and leads its slot\'s group, delivered with it',async()=>{
 const material:PreparedMaterial={prepared:{trust:'untrusted_external',text:'Prepared brief',evidence_refs:['file:1']},memory_refs:[],action_label:'继续讨论'}
 const f=await fixture({settings:{briefing_outlook_enabled:true,discovery_enabled:false},prepareBrief:()=>Promise.resolve(material)})
 try{
  f.at(Date.parse('2026-12-07T08:30:00Z'));await f.host.scheduledTick();await f.host.flushNotifications()
  // 2026-12-07 is a Monday: briefs default to weekdays.
  const brief=f.host.snapshot().feed.find(i=>i.subject_key.startsWith('brief:'))!
  assert.deepEqual([brief.arbitration?.tier,brief.arbitration?.reason,brief.arbitration?.group],['digest','brief',slotKey('morning')])
  assert.ok(f.delivered('今日前瞻'),'the brief reaches the main conversation with its slot\'s group')
 }finally{await f.close()}
})

test('goal proposals and check-ins are decided now (user cadence); a snoozed item always comes back into the conversation',async()=>{
 const base=(id:string,over:Partial<FeedItem>):FeedItem=>({id,kind:'question',title:id,why_now:id+' why',evidence_refs:[],memory_refs:[],source:{type:'conversation',ref:'conversation:'+id},subject_key:'goal:'+id,task_ref:null,suggestion_id:null,priority:40,created_at:new Date(start).toISOString(),updated_at:new Date(start).toISOString(),expires_at:null,user_state:'new',snooze_until:null,lifecycle:'active',delivery:{presented_at:null,notified_at:null,spoken_at:null},...over})
 const f=await fixture({seed:state=>{state.notifications_initialized=true
  // The proposal cites a live message of the user's (an hour old, so not a conversation in progress).
  state.conversations.items.find(c=>c.id==='chat:main')!.messages.push({id:'m1',conversation_id:'chat:main',role:'user',text:'I want to practice',created_at:new Date(start-3600_000).toISOString()})
  state.feed.push(
  base('proposal',{goal_proposal:{title:'Practice',success_criteria:'',cadence:'daily',topic_key:'t',revision:'r',evidence_refs:['message:chat:main:m1']}}),
  base('checkin',{goal_checkin:{local_date:'2026-12-06',items:[{goal_id:'g',goal_version:1,text:'Did you practice?',recalled:null}]}}))}})
 try{
  // The first commit after open finds both items unfingerprinted and decides them.
  await f.host.command({type:'personal.command',request_id:'touch',method:'conversations.select',params:{id:'chat:main'}})
  for(const id of ['proposal','checkin']){const a=f.host.snapshot().feed.find(i=>i.id===id)!.arbitration;assert.deepEqual([a?.tier,a?.reason],['now','user_cadence'],id)}
  assert.equal(f.host.snapshot().notifications.pending_intents,2,'both wrote a notification intent at once')
  // Snooze: a feed-tier item comes back on its own when the snooze ends, without being decided again.
  await f.suggest('Quiet matter',['conversation:q'],'feed');assert.equal(f.delivered('Quiet matter'),false)
  await f.host.action({id:f.item('Quiet matter').id,action:'snooze',snooze_until:new Date(start+3600_000).toISOString()})
  await f.host.flushNotifications();assert.equal(f.delivered('Quiet matter'),false,'not before the snooze ends')
  f.advance(3600_000+1000);await f.host.flushNotifications()
  assert.ok(f.delivered('Quiet matter'),'the snoozed item enters the conversation');assert.equal(f.item('Quiet matter').arbitration?.tier,'feed','its tier is never re-decided')
 }finally{await f.close()}
})

test('news defaults to digest and does not enter the conversation at once',async()=>{
 const now=new Date(start).toISOString(),article={id:'article-1',source_id:'bbc',title:'Voice model 1',summary:'Voice models improve latency',url:'https://example.com/n1',published_at:now,first_seen:now,content_hash:'h1',read:false,saved:false,ranking:null}
 const reason='与你关注的 Voice AI 相关'
 const f=await fixture({news:{version:1,profile_version:1,enabled:true,explore:false,interests:[{id:'voice',text:'Voice AI',weight:1}],blocked:[],sources:[],rank_error:null,items:[{...article,ranking:{id:article.id,matches:[{interest_id:'voice',score:1,quote:article.title}],reason,profile_version:1,ready_at:now}}]}})
 try{
  assert.equal(await f.host.admitNews(article,reason),'admitted');await f.host.flushNotifications();await f.settle()
  const item=f.host.snapshot().feed.find(i=>i.subject_key==='news:article-1')!
  assert.deepEqual([item.arbitration?.tier,item.arbitration?.reason],['digest','news_default'])
  assert.deepEqual(f.proactive(),[]);assert.deepEqual(f.pushes,[]);assert.equal(f.arbitration().pending_digest,1)
 }finally{await f.close()}
})

test('a second item on a matter already said is lowered to feed: same subject or shared evidence',async()=>{
 const f=await fixture()
 try{
  await f.suggest('First word',['conversation:x'],'now');assert.ok(f.delivered('First word'))
  // Same subject (a question this time, so the admission dedupe lets it in).
  await f.suggest('Same subject',['conversation:x'],'now','question')
  // Different subject (`conversation:w` sorts first), but one shared evidence id.
  await f.suggest('Shared evidence',['conversation:w','conversation:x'],'now')
  for(const t of ['Same subject','Shared evidence']){const a=f.item(t).arbitration;assert.deepEqual([a?.tier,a?.reason],['feed','covered'],t);assert.equal(f.delivered(t),false,t)}
  // Unrelated matter is unaffected.
  await f.suggest('Unrelated',['conversation:z'],'now');assert.ok(f.delivered('Unrelated'))
  // Coverage lasts a day.
  f.advance(25*3600_000);await f.suggest('Next day',['conversation:x','conversation:n'],'now');assert.equal(f.item('Next day').arbitration?.tier,'now')
 }finally{await f.close()}
})

test('a now suggestion waits while a reply to the user is pending, and goes out once the conversation is quiet',async()=>{
 const f=await fixture()
 try{
  const runtime=hangingRuntime(f)
  await f.host.submitConversationText('chat:main','Hello')
  f.advance(5*60_000)
  await f.suggest('During reply',['conversation:p'],'now');await f.host.flushNotifications()
  assert.equal(f.delivered('During reply'),false,'a pending reply means the user is talking')
  runtime.release();await f.host.waitConversation('chat:main')
  await f.host.flushNotifications();assert.ok(f.delivered('During reply'),'the reply finished and the user message is five minutes old')
 }finally{await f.close()}
})

test('conversation avoidance: recent user message and voice defer; now gives up waiting after ten minutes; exempt results never wait',async()=>{
 const f=await fixture()
 try{
  quickRuntime(f)
  await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
  await f.suggest('Right after',['conversation:r'],'now')
  assert.equal(f.delivered('Right after'),false,'the user wrote within two minutes')
  f.advance(60_000);await f.host.flushNotifications();assert.equal(f.delivered('Right after'),false)
  f.advance(61_000);await f.host.flushNotifications();assert.ok(f.delivered('Right after'),'quiet for more than two minutes')

  // Voice on: a now suggestion waits, and gives up waiting ten minutes after it was created.
  await f.host.syncConversations().edit(c=>{c.voice_id='chat:main'})
  await f.suggest('During voice',['conversation:v'],'now')
  f.advance(9*60_000);await f.host.flushNotifications();assert.equal(f.delivered('During voice'),false,'voice is on')
  f.advance(60_000+1000);await f.host.flushNotifications();assert.ok(f.delivered('During voice'),'a now message waits at most ten minutes')

  // A digest-tier message (once its slot releases it) waits for as long as the conversation lasts; not conversing, it is valid.
  await f.suggest('Waiting digest',['conversation:g'],'digest')
  const digest=feedNotification(f.item('Waiting digest'))
  f.advance(30*60_000);assert.equal(await f.host.notificationValidity(digest),'defer','voice still on, however long')
  await f.host.syncConversations().edit(c=>{c.voice_id=null})
  assert.equal(await f.host.notificationValidity(digest),'valid')
 }finally{await f.close()}
})

test('a scheduled result is exempt from conversation avoidance',async()=>{
 const f=await fixture()
 try{
  quickRuntime(f)
  const s=await f.host.schedules.create('create',{title:'Review',goal:'Prioritize',acceptance:['Suggest one action'],rule:{kind:'daily',timezone:'UTC',time:'10:00'},context},{user_scope:'u',source:'ui',origin_ref:'ui:create',source_refs:[],allowed_context:context})
  const run=await scheduledRun(f.host,'run',s.id,1),task=await f.host.tasks.delegate('scheduled:'+run.run_id,run.input),fence={task_id:task.id,control_revision:0,goal_revision:0}
  await f.host.schedules.bindTask(run.run_id,task.id);await f.host.schedules.markPrepared(run.run_id,'schedule-run:'+run.run_id)
  await f.host.readAppContext('todos',null,f.host.scheduledRunGrant(run.run_id,new AbortController().signal))
  await f.host.tasks.recordDelivery(fence,'reply','First, draft the proposal.')
  await f.host.tasks.applyDecision(fence,{kind:'complete',evidence_refs:['task-delivery:reply'],criteria:[{index:0,evidence_refs:['task-delivery:reply']}]})
  await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
  await f.host.publishScheduledResult(run.run_id);await f.host.flushNotifications();await f.settle()
  assert.ok(f.proactive().some(m=>m.id==='scheduled-result:'+run.run_id),'the scheduled result arrives while the user is talking')
  assert.ok(f.host.snapshot().feed.every(i=>i.arbitration===undefined),'scheduled results are never arbitrated')
 }finally{await f.close()}
})

test('feedback: three dismissals lower the class one tier, a like restores it, reset clears it, and old signals do not count',async()=>{
 const f=await fixture()
 try{
  for(const t of ['D1','D2','D3']){await f.suggest(t,['conversation:'+t]);f.advance(1000)}
  for(const t of ['D1','D2'])await f.host.action({id:f.item(t).id,action:'dismiss'})
  await f.suggest('Before streak',['conversation:b0'],'now');assert.equal(f.item('Before streak').arbitration?.tier,'now','two dismissals are not enough')
  f.advance(1000);await f.host.action({id:f.item('D3').id,action:'dismiss'})
  assert.deepEqual(f.arbitration().downgraded,[{class:'conversation:suggestion',since:f.item('D3').updated_at}],'since the third dismissal')
  await f.suggest('Lowered',['conversation:l'],'now');assert.deepEqual([f.item('Lowered').arbitration?.tier,f.item('Lowered').arbitration?.reason],['digest','feedback_downgrade'])
  assert.equal(f.delivered('Lowered'),false)
  await f.suggest('Lowered digest',['conversation:ld'],'digest');assert.deepEqual([f.item('Lowered digest').arbitration?.tier,f.item('Lowered digest').arbitration?.reason],['feed','feedback_downgrade'])
  assert.equal(f.item('Before streak').arbitration?.tier,'now','lowering affects new items only')
  // A like given now, from the phone, on a message delivered before the streak restores it: the signal is timed by when the like arrived.
  f.advance(1000)
  const liked=f.proactive().find(m=>m.text.startsWith('Before streak\n'))!
  assert.ok(Date.parse(liked.created_at)<Date.parse(f.item('D3').updated_at),'the message is older than the streak')
  const sync=new ConversationSyncModel(f.host.syncConversations(),null);await sync.changes()
  await sync.apply([{op:{type:'message.mark',session:'chat:main',message:liked.id,set:{feedback:'like'},n:1,at:new Date(f.now()).toISOString()},from:'phone',own:false}])
  const marked=f.proactive().find(m=>m.id===liked.id)!
  assert.deepEqual([marked.feedback,marked.created_at,marked.feedback_at],['like',liked.created_at,new Date(f.now()).toISOString()])
  assert.deepEqual(f.arbitration().downgraded,[])
  await f.suggest('Restored',['conversation:rs'],'now');assert.equal(f.item('Restored').arbitration?.tier,'now')
  // Reset: a fresh streak is cleared by the command; signals before it no longer count.
  f.advance(1000);for(const t of ['E1','E2','E3']){await f.suggest(t,['conversation:'+t]);await f.host.action({id:f.item(t).id,action:'dismiss'});f.advance(1000)}
  assert.equal(f.arbitration().downgraded.length,1)
  // Classes not held down are no-ops: they must not fill the 256 reset slots and block the real one.
  for(let i=0;i<300;i++)assert.equal((await f.host.command({type:'personal.command',request_id:'reset-junk-'+i,method:'proactive.arbitration.reset',params:{class:'junk:'+i}}) as {ok:boolean}).ok,true)
  assert.equal(f.arbitration().downgraded.length,1)
  const reset=await f.host.command({type:'personal.command',request_id:'reset',method:'proactive.arbitration.reset',params:{class:'conversation:suggestion'}}) as {ok:boolean;data:unknown}
  assert.equal(reset.ok,true);assert.deepEqual(reset.data,{downgraded:[],pending_digest:f.arbitration().pending_digest})
  assert.deepEqual(f.arbitration().downgraded,[])
  await f.suggest('After reset',['conversation:ar'],'now');assert.equal(f.item('After reset').arbitration?.tier,'now')
  const invalid=await f.host.command({type:'personal.command',request_id:'reset-bad',method:'proactive.arbitration.reset',params:{}}) as {ok:boolean}
  assert.equal(invalid.ok,false,'the class is required')
 }finally{await f.close()}
})

test('feedback: dislikes on delivered messages count as negative; signals older than fourteen days do not count',async()=>{
 const f=await fixture()
 try{
  for(const t of ['M1','M2','M3']){await f.suggest(t,['conversation:'+t],'now');f.advance(1000)}
  await f.settle()
  await f.host.syncConversations().edit(c=>{for(const m of c.items.find(i=>i.id==='chat:main')!.messages)if(m.origin==='proactive')m.feedback='dislike'})
  assert.deepEqual(f.arbitration().downgraded.map(d=>d.class),['conversation:suggestion'])
  await f.suggest('After dislikes',['conversation:ad'],'now');assert.equal(f.item('After dislikes').arbitration?.reason,'feedback_downgrade')
  f.advance(15*24*3600_000)
  assert.deepEqual(f.arbitration().downgraded,[],'the streak is outside the window')
  await f.suggest('Much later',['conversation:ml'],'now');assert.equal(f.item('Much later').arbitration?.tier,'now')
 }finally{await f.close()}
})

// WP4/WP5: digest slots release groups of separate messages. Slots (UTC here): morning 08:30, afternoon 13:30, evening 18:30. 2026-12-07 is a Monday.
const T=(hhmm:string,day='2026-12-07')=>Date.parse(`${day}T${hhmm}:00Z`)
const slotKey=(slot:'morning'|'afternoon'|'evening',day='2026-12-07')=>`digest:UTC:${day}:${slot}`
const slotAt=(slot:'morning'|'afternoon'|'evening',hhmm:string,day='2026-12-07')=>({slot,local_date:day,timezone:'UTC',scheduled_at:new Date(T(hhmm,day)).toISOString(),dedupe_key:slotKey(slot,day)})
/** Messages a digest slot released, in conversation order. */
const grouped=(f:Fixture)=>f.proactive().filter(m=>m.proactive?.group!==undefined)
const titles=(f:Fixture)=>grouped(f).map(m=>m.text.split('\n')[0])
const feedDelivery=(h:PersonalAgentHost,id:string)=>h.notifications.snapshot().deliveries.filter(d=>d.source.type==='feed'&&d.source.id===id).at(-1)
const quota=(h:PersonalAgentHost,at:number)=>({suggestion:h.notifications.deliveredToday(['brief','suggestion'],'UTC',at,true),news:h.notifications.deliveredToday(['news'],'UTC',at)})

test('digest slot: three unrelated items arrive as three messages of one group, in the order written, pushed once and counted once',async()=>{
 const f=await fixture({settings:{proactive_daily_cap:2}})
 try{
  f.at(T('07:00'))
  await f.suggest('Urgent',['conversation:u'],'now');assert.ok(f.delivered('Urgent'));f.advance(1000)
  await f.suggest('Alpha',['conversation:a'],'digest');f.advance(1000)
  await f.suggest('Bravo',['conversation:b']);f.advance(1000)
  await f.suggest('Charlie',['conversation:c'],'digest')
  await f.tick(T('08:29'));assert.deepEqual(grouped(f),[],'not before the slot')
  await f.tick(T('08:30'))
  const key=slotKey('morning'),messages=grouped(f)
  assert.deepEqual(messages.map(m=>m.id),['Charlie','Bravo','Alpha'].map(t=>'feed:'+f.item(t).id),'each its own feed message, newest first, as written')
  assert.deepEqual(messages.map(m=>m.text),['Charlie\nCharlie why','Bravo\nBravo why','Alpha\nAlpha why'])
  assert.ok(messages.every(m=>m.conversation_id==='chat:main'&&m.proactive?.group===key&&m.proactive.kind==='suggestion'&&proactiveEnvelopeSchema.safeParse(m.proactive).success),'one group, each a valid envelope')
  assert.equal(f.pushes.length,2,'the group is pushed once (after the urgent message)');assert.equal(f.pushes[1]!.title,'Charlie')
  assert.match(f.tags[1]!,/^[A-Za-z0-9_-]{1,64}$/u);assert.notEqual(f.tags[1],f.tags[0],'the group has its own notice tag')
  assert.ok(['Alpha','Bravo','Charlie'].every(t=>f.item(t).arbitration?.group===key&&f.item(t).arbitration?.covered_by===undefined&&f.item(t).arbitration?.said_at!==undefined&&f.item(t).lifecycle==='active'),'each said, in the group, and still on the Days feed')
  assert.equal(f.arbitration().pending_digest,0)
  assert.deepEqual(quota(f.host,f.now()),{suggestion:2,news:0},'with an allowance of two left one, the whole group fits in it')
  await f.tick(T('08:31'));await f.tick(T('09:00'))
  assert.equal(grouped(f).length,3,'a slot is released once');assert.equal(f.pushes.length,2)
 }finally{await f.close()}
})

test('digest slot: a matter goes once by its newest item and the rest of it is said with it; more than five wait for the next slot',async()=>{
 const f=await fixture()
 try{
  f.at(T('07:00'))
  for(const t of ['O1','O2','O3','O4']){await f.suggest(t,['conversation:'+t]);f.advance(1000)}
  // Same matter: the second shares one evidence id with the first.
  await f.suggest('X old',['conversation:x']);f.advance(1000)
  await f.suggest('X new',['conversation:w','conversation:x']);f.advance(1000)
  for(const t of ['O5','O6']){await f.suggest(t,['conversation:'+t]);f.advance(1000)}
  assert.equal(f.arbitration().pending_digest,8)
  await f.tick(T('08:30'))
  assert.deepEqual(titles(f),['O6','O5','X new','O4','O3'],'five matters, the shared one once by its newest item')
  assert.equal(f.item('X old').arbitration?.covered_by,f.item('X new').id)
  assert.equal(f.item('X old').arbitration?.said_at,f.item('X new').arbitration?.said_at,'said together with the message that said its matter')
  assert.ok(f.proactive().every(m=>!m.text.startsWith('X old\n')),'it has no message of its own')
  assert.equal(f.arbitration().pending_digest,2,'the older item of a matter already said no longer waits')
  await f.tick(T('13:30'))
  assert.deepEqual(titles(f).slice(5),['O2','O1'],'the rest go at the next slot')
  assert.ok(grouped(f).slice(5).every(m=>m.proactive?.group===slotKey('afternoon')))
  assert.equal(f.pushes.length,2,'one push per slot');assert.notEqual(f.tags[0],f.tags[1])
  assert.equal(f.arbitration().pending_digest,0)
  await f.tick(T('18:30'));assert.equal(grouped(f).length,7,'nothing left for the evening');assert.equal(f.item('X old').arbitration?.group,slotKey('morning'),'never taken again')
 }finally{await f.close()}
})

test('a leading item goes first in its slot and takes one of the five places',async()=>{
 const f=await fixture()
 try{
  f.at(T('07:00'))
  for(const t of ['L1','L2','L3','L4','L5']){await f.suggest(t,['conversation:'+t]);f.advance(1000)}
  await f.suggest('Lead',['conversation:lead'],'feed')
  f.at(T('08:30'));await f.host.runDigests([slotAt('morning','08:30')],{[slotKey('morning')]:f.item('Lead').id});await f.host.flushNotifications();await f.settle()
  assert.deepEqual(titles(f),['Lead','L5','L4','L3','L2'],'the lead first, then four groups')
  assert.equal(f.item('Lead').arbitration?.group,slotKey('morning'))
  assert.equal(f.pushes.length,1);assert.equal(f.pushes[0]!.title,'Lead','the group\'s push names its first message')
  assert.equal(f.arbitration().pending_digest,1,'the fifth group waits')
  await f.tick(T('13:30'));assert.deepEqual(titles(f).slice(5),['L1'])
 }finally{await f.close()}
})

test('a group\'s message dismissed or expired before it arrives lets the rest of its matter wait for the next slot',async()=>{
 for(const end of ['dismiss','expire'] as const){
  const f=await fixture()
  try{
   f.at(T('12:00'));await f.suggest('Old side',['conversation:m1']);f.advance(1000);await f.suggest('New side',['conversation:a2','conversation:m1'])
   if(end==='expire')await f.rewrite(state=>{state.feed.find(i=>i.title==='New side')!.expires_at=new Date(T('13:45')).toISOString()})
   quickRuntime(f)
   f.at(T('13:29'));await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
   await f.tick(T('13:30'));assert.deepEqual(grouped(f),[],end+': waiting for the conversation')
   assert.equal(f.item('Old side').arbitration?.covered_by,f.item('New side').id,end)
   if(end==='dismiss'){await f.host.action({id:f.item('New side').id,action:'dismiss'});assert.deepEqual([f.item('Old side').arbitration?.group,f.item('Old side').arbitration?.covered_by],[undefined,undefined],'dismiss: free again in the same commit')}
   else{await f.tick(T('13:50'));assert.equal(feedDelivery(f.host,f.item('New side').id)?.status,'expired')}
   assert.equal(f.item('Old side').arbitration?.said_at,undefined,end+': never said')
   await f.tick(T('18:30'))
   assert.deepEqual(titles(f),['Old side'],end+': the rest of the matter goes with the next slot')
   assert.equal(f.item('Old side').arbitration?.group,slotKey('evening'),end)
  }finally{await f.close()}
 }
})

test('within a group, a dismissal, withdrawal, snooze or purge affects only its own message; the rest arrive',async()=>{
 const f=await fixture({memory:reminderMemory})
 try{
  f.at(T('12:00'));for(const t of ['Kept','Dismissed','Withdrawn','Snoozed','Purged']){await f.suggest(t,['conversation:'+t]);f.advance(1000)}
  await citeReminder(f,'Purged');quickRuntime(f)
  f.at(T('13:29'));await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
  await f.tick(T('13:30'));assert.deepEqual(grouped(f),[]);assert.ok(['Kept','Dismissed','Withdrawn','Snoozed','Purged'].every(t=>f.item(t).arbitration?.group===slotKey('afternoon')))
  await f.host.action({id:f.item('Dismissed').id,action:'dismiss'})
  f.gone.add('conversation:Withdrawn');await f.host.revalidate();assert.equal(f.item('Withdrawn').lifecycle,'invalidated')
  await f.host.action({id:f.item('Snoozed').id,action:'snooze',snooze_until:new Date(T('18:00')).toISOString()})
  assert.equal((await purgeReminder(f)).ok,true);assert.equal(f.host.snapshot().feed.some(i=>i.title==='Purged'),false)
  await f.tick(T('13:32'))
  assert.deepEqual(titles(f),['Kept'],'only the untouched item arrives');assert.equal(f.pushes.length,1)
  await f.tick(T('18:00'));assert.ok(f.delivered('Snoozed'),'the snoozed item comes back on its own when its snooze ends')
  await f.tick(T('18:30'));assert.equal(f.proactive().length,2,'nothing else is said')
 }finally{await f.close()}
})

test('another member of a synced Space owns background work: no slot or brief here; once this desktop owns it, the slot goes once',async()=>{
 const material:PreparedMaterial={prepared:{trust:'untrusted_external',text:'Prepared brief',evidence_refs:['file:1']},memory_refs:[],action_label:'继续讨论'}
 const owner={all:false}
 const f=await fixture({owner,settings:{briefing_outlook_enabled:true},prepareBrief:()=>Promise.resolve(material)})
 try{
  f.at(T('07:00'));await f.suggest('Alpha',['conversation:a'],'digest')
  await f.tick(T('08:30'));await f.tick(T('08:36'))
  assert.deepEqual(grouped(f),[],'not the owner: the slot sends nothing');assert.equal(f.pushes.length,0)
  assert.ok(!f.host.snapshot().feed.some(i=>i.subject_key.startsWith('brief:')),'not the owner: no brief is written')
  owner.all=true
  await f.tick(T('08:40'));await f.tick(T('08:46'))
  assert.deepEqual(titles(f),['今日前瞻','Alpha'],'owner within the slot\'s window: the brief leads its group');assert.equal(f.pushes.length,1)
  await f.tick(T('09:00'));assert.equal(grouped(f).length,2,'a slot is released once')
 }finally{await f.close()}
})

test('discovery asks the model only on the owner, whether a tick or an event starts it',async()=>{
 let asked=0
 const owner={all:false}
 const f=await fixture({owner,settings:{discovery_enabled:true},discover:()=>{asked++;return Promise.resolve([])}})
 try{
  await f.host.discover();await f.host.discoverLatest();assert.equal(asked,0,'not the owner: an event does not discover')
  owner.all=true
  await f.host.discover();assert.equal(asked,1,'the owner discovers')
 }finally{await f.close()}
})

test('taking background work over within a slot\'s window: what the previous owner already released there is not said again',async()=>{
 const material:PreparedMaterial={prepared:{trust:'untrusted_external',text:'Prepared brief',evidence_refs:['file:1']},memory_refs:[],action_label:'继续讨论'}
 const owner={all:false}
 const f=await fixture({owner,settings:{briefing_outlook_enabled:true},prepareBrief:()=>Promise.resolve(material)})
 try{
  f.at(T('07:00'));await f.suggest('Alpha',['conversation:a'],'digest')
  await f.tick(T('08:30'))
  const envelope=(kind:string)=>({v:1,kind,source:{type:'memory',id:'remote-'+kind},admission:'gated',urgency:'normal',group:slotKey('morning')})
  await new ConversationSyncModel(f.host.syncConversations(),null).apply([
   {op:{type:'message.append',session:'chat:main',message:{id:'feed:remote-brief',role:'assistant',text:'今日前瞻\nremote',at:new Date(T('08:31')).toISOString(),proactive:envelope('brief')}},from:'other-desktop',own:false},
   {op:{type:'message.append',session:'chat:main',message:{id:'feed:remote-matter',role:'assistant',text:'Remote matter\nwhy',at:new Date(T('08:31')).toISOString(),proactive:envelope('suggestion')}},from:'other-desktop',own:false},
  ])
  owner.all=true
  await f.tick(T('08:40'));await f.tick(T('08:46'))
  assert.deepEqual(grouped(f).map(m=>m.id),['feed:remote-brief','feed:remote-matter'],'no second brief and no second release of the morning slot');assert.equal(f.pushes.length,0)
  assert.ok(!f.host.snapshot().feed.some(i=>i.subject_key.startsWith('brief:')),'the brief is not prepared again')
  await f.tick(T('13:30'));assert.deepEqual(titles(f).slice(2),['Alpha'],'what waited here goes with the next slot')
 }finally{await f.close()}
})

test('digest slot: a slot with nothing waiting is still claimed and sends nothing; a restart neither reopens nor repeats a slot',async()=>{
 const f=await fixture()
 try{
  await f.tick(T('08:30'));assert.equal(grouped(f).length,0)
  assert.ok(f.host.snapshot().feed.length===0);assert.ok(f.host.snapshot().conversations.items.length>0)
  await f.suggest('Late',['conversation:l'],'digest')
  await f.tick(T('08:45'));assert.equal(grouped(f).length,0,'the morning slot was claimed though nothing waited')
  await f.reopen();await f.tick(T('08:50'));assert.equal(grouped(f).length,0,'a restart does not reopen a claimed slot')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,1)
  await f.reopen();await f.tick(T('13:40'))
  assert.equal(grouped(f).length,1,'a restart does not release a slot twice');assert.equal(f.pushes.length,1)
 }finally{await f.close()}
})

test('digest slot: a slot inside quiet hours is skipped; a slot missed while asleep is released within an hour, not later',async()=>{
 const f=await fixture({settings:{quiet_start:'08:00',quiet_end:'09:00'}})
 try{
  f.at(T('07:00'));await f.suggest('Early',['conversation:e'],'digest')
  await f.tick(T('08:30'));await f.tick(T('09:00'));await f.tick(T('09:20'))
  assert.equal(grouped(f).length,0,'the morning slot falls in quiet hours')
  await f.tick(T('14:29'))
  assert.equal(grouped(f).length,1,'woken 59 minutes after the afternoon slot: released');assert.equal(grouped(f)[0]!.proactive?.group,slotKey('afternoon'))
  await f.suggest('Evening',['conversation:v'],'digest')
  await f.tick(T('19:31'));assert.equal(grouped(f).length,1,'61 minutes after the evening slot: not released');assert.equal(f.arbitration().pending_digest,1)
  await f.tick(T('13:30','2026-12-08'));assert.equal(grouped(f).length,2);assert.deepEqual(titles(f).slice(1),['Evening'],'the item waits for the next slot that is released')
 }finally{await f.close()}
})

test('digest slot: its messages wait while the user is talking and arrive together once it is quiet',async()=>{
 const f=await fixture()
 try{
  quickRuntime(f)
  f.at(T('12:00'));await f.suggest('Talk later',['conversation:t'],'digest');f.advance(1000);await f.suggest('Also later',['conversation:t2'],'digest')
  f.at(T('13:29'));await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,0,'the user wrote a minute ago')
  f.at(T('13:32'));await f.host.flushNotifications();await f.settle()
  assert.deepEqual(titles(f),['Also later','Talk later'],'quiet for two minutes: both arrive');assert.equal(f.pushes.length,1)
 }finally{await f.close()}
})

test('digest slot: a message the daily allowance holds back is given up three hours after its slot; a later slot takes its item again',async()=>{
 const f=await fixture({settings:{proactive_daily_cap:1}})
 try{
  f.at(T('12:00'));await f.suggest('Urgent',['conversation:u'],'now');assert.ok(f.delivered('Urgent'))
  await f.suggest('Capped',['conversation:ca'],'digest')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,0,'the allowance of one is used up')
  assert.notEqual(feedDelivery(f.host,f.item('Capped').id)?.status,'accepted')
  assert.equal(f.item('Capped').lifecycle,'active','the item stays on the Days feed');assert.equal(f.item('Capped').arbitration?.said_at,undefined,'claimed is not said')
  await f.tick(T('16:31'));assert.equal(f.item('Capped').arbitration?.group,undefined,'given up: it waits again')
  await f.tick(T('18:30'));assert.equal(grouped(f).length,0,'still capped today')
  assert.equal(f.item('Capped').arbitration?.group,slotKey('evening'))
  await f.tick(T('08:30','2026-12-08'))
  assert.equal(grouped(f).length,1,'a new day: it arrives');assert.equal(grouped(f)[0]!.proactive?.group,slotKey('morning','2026-12-08'))
  await f.tick(T('13:30','2026-12-08'));assert.equal(grouped(f).length,1,'said once');assert.equal(f.arbitration().pending_digest,0)
 }finally{await f.close()}
})

test('digest slot: discovery items timed digest or untimed are released; feed items never are',async()=>{
 const f=await fixture()
 try{
  f.at(T('12:00'))
  await f.suggest('Timed digest',['conversation:d'],'digest');f.advance(1000)
  await f.suggest('Untimed',['conversation:u']);f.advance(1000)
  await f.suggest('Feed only',['conversation:f'],'feed')
  await f.tick(T('13:30'))
  assert.deepEqual(titles(f),['Untimed','Timed digest'])
  for(const at of [T('18:30'),T('08:30','2026-12-08')])await f.tick(at)
  assert.equal(grouped(f).length,2);assert.ok(f.proactive().every(m=>!m.text.includes('Feed only')),'a feed item never enters the conversation')
  assert.equal(f.item('Feed only').arbitration?.group,undefined)
 }finally{await f.close()}
})

test('digest slot and the morning brief due at the same minute: one group led by the brief, one push',async()=>{
 const material:PreparedMaterial={prepared:{trust:'untrusted_external',text:'Prepared brief',evidence_refs:['file:1']},memory_refs:[],action_label:'继续讨论'}
 const f=await fixture({settings:{briefing_outlook_enabled:true},prepareBrief:()=>Promise.resolve(material)})
 try{
  f.at(T('07:00'));await f.suggest('Waiting',['conversation:wt'],'digest')
  await f.tick(T('08:30'))
  assert.equal(grouped(f).length,2,'both in the slot\'s group');assert.ok(f.delivered('今日前瞻'))
  assert.deepEqual(f.proactive().map(m=>[m.proactive?.kind,m.proactive?.group]),[['brief',slotKey('morning')],['suggestion',slotKey('morning')]],'the brief first, then the rest of the slot')
  assert.equal(f.pushes.length,1);assert.deepEqual(quota(f.host,f.now()),{suggestion:1,news:0},'the group counts once against the shared allowance')
 }finally{await f.close()}
})

// News through digest slots: what WP3 moved onto the snooze path is checked here on the real path.
const articleAt=(n:number,iso:string)=>({id:'article-'+n,source_id:'bbc',title:'Voice model '+n,summary:'Voice models '+n+' improve latency',url:'https://example.com/n'+n,published_at:iso,first_seen:iso,content_hash:'h'+n,read:false,saved:false,ranking:null})
const newsReason=(n:number)=>'与你关注的 Voice AI 相关（'+n+'）'
/** News state with one ranked article per score; below 0.85 an article is not push-eligible. */
const newsState=(articles:{n:number;score:number;iso:string}[])=>({version:1,profile_version:1,enabled:true,explore:false,interests:[{id:'voice',text:'Voice AI',weight:1}],blocked:[],sources:[],rank_error:null,items:articles.map(({n,score,iso})=>({...articleAt(n,iso),ranking:{id:'article-'+n,matches:[{interest_id:'voice',score,quote:'Voice model '+n}],reason:newsReason(n),profile_version:1,ready_at:iso}}))})

test('news reaches the main conversation through a digest slot with no action from the user; an ineligible article is left out; it counts as news',async()=>{
 const iso=new Date(T('10:00')).toISOString()
 const f=await fixture({news:newsState([{n:1,score:1,iso},{n:2,score:0.1,iso}])})
 try{
  f.at(T('10:00'))
  assert.equal(await f.host.admitNews(articleAt(1,iso),newsReason(1)),'admitted');assert.equal(await f.host.admitNews(articleAt(2,iso),newsReason(2)),'admitted')
  assert.equal(f.host.news.pushEligibility('article-2'),'ineligible')
  await f.tick(T('11:00'));assert.equal(f.proactive().length,0,'news does not interrupt')
  await f.tick(T('13:30'))
  assert.deepEqual(grouped(f).map(m=>[m.text.split('\n')[0],m.proactive?.kind]),[['Voice model 1','news']],'only the eligible article, as its own news message')
  assert.equal(f.pushes.length,1)
  assert.deepEqual(quota(f.host,f.now()),{suggestion:0,news:1},'news in a group counts against the news allowance, not the shared one')
  assert.equal(f.arbitration().pending_digest,1,'the ineligible article still waits on the Days feed')
 }finally{await f.close()}
})

test('news turned off, discovery turned off, or an article expired before the slot: the slot leaves it out',async()=>{
 for(const off of ['news','discovery','expired'] as const){
  const iso=new Date(off==='expired'?T('13:00','2026-12-06'):T('10:00')).toISOString()
  const f=await fixture({news:newsState([{n:1,score:1,iso}])})
  try{
   f.at(T('10:00'));assert.equal(await f.host.admitNews(articleAt(1,iso),newsReason(1)),'admitted',off)
   if(off==='news')await f.host.news.configure({enabled:false,interests:[],explore:false})
   if(off==='discovery')await f.host.command({type:'personal.command',request_id:'off',method:'discovery.configure',params:{enabled:false}})
   await f.tick(T('13:30'));assert.equal(grouped(f).length,0,off)
  }finally{await f.close()}
 }
})

test('an article released but still waiting when it stops being pushable is not sent; the rest of its group arrives',async()=>{
 const iso=new Date(T('10:00')).toISOString()
 const f=await fixture({news:newsState([{n:1,score:1,iso}])})
 try{
  quickRuntime(f)
  f.at(T('10:00'));assert.equal(await f.host.admitNews(articleAt(1,iso),newsReason(1)),'admitted');await f.suggest('Other',['conversation:o'],'digest')
  f.at(T('13:29'));await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,0,'waiting for the conversation');assert.equal(feedDelivery(f.host,f.item('Voice model 1').id)?.status,'pending')
  await f.host.news.action({action:'block',source_id:'bbc',value:true})
  await f.tick(T('13:40'))
  assert.deepEqual(titles(f),['Other'],'a blocked source does not leave with its group')
  assert.notEqual(feedDelivery(f.host,f.item('Voice model 1').id)?.status,'accepted')
 }finally{await f.close()}
})

test('news held through quiet hours goes out with the next morning slot, within the news allowance; the rest waits',async()=>{
 const night=new Date(T('23:00','2026-12-06')).toISOString(),morning=new Date(T('08:05')).toISOString()
 const f=await fixture({news:newsState([{n:1,score:1,iso:night},{n:2,score:1,iso:night},{n:3,score:1,iso:morning}]),settings:{quiet_start:'22:00',quiet_end:'08:00'}})
 try{
  f.at(T('23:00','2026-12-06'))
  for(const n of [1,2])assert.equal(await f.host.admitNews(articleAt(n,night),newsReason(n)),'admitted')
  await f.tick(T('23:30','2026-12-06'));assert.equal(f.proactive().length,0,'quiet hours')
  f.at(T('08:05'));assert.equal(await f.host.admitNews(articleAt(3,morning),newsReason(3)),'admitted','a new day has its own admission allowance')
  await f.tick(T('08:30'))
  assert.deepEqual(titles(f),['Voice model 3','Voice model 1'],'this morning\'s one and one of yesterday\'s: two news a day (NEWS_DAILY_CAP)')
  assert.deepEqual(quota(f.host,f.now()),{suggestion:0,news:2})
  assert.equal(f.item('Voice model 2').arbitration?.group,undefined,'the third waits')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,2,'the news allowance is spent for today')
 }finally{await f.close()}
})

// Review fixes: purge, claimed versus said, and each message of a group standing on its own.

test('permanent purge of one item\'s evidence removes only its own message from the main conversation, and the removal syncs',async()=>{
 const purgeMemory=(gone:Set<string>)=>({productSurfaces:true,get:()=>Promise.resolve(null),list:()=>Promise.resolve({entries:[],cursor:null}),purgeEntry:()=>{gone.add('conversation:secret');return Promise.resolve({status:'complete',operation_id:'p',removed_entries:0,removed_evidence:1,removed_entry_ids:[],removed_evidence_ids:['conversation:secret'],backup_cleanup:{status:'complete',unresolved:[]}})}})
 const f=await fixture({memory:purgeMemory})
 try{
  f.at(T('07:00'));await f.suggest('Secret matter',['conversation:secret'],'digest');f.advance(1000);await f.suggest('Plain matter',['conversation:plain'],'digest')
  await f.tick(T('08:30'))
  const secret=grouped(f).find(m=>m.text.startsWith('Secret matter\n'))!,plain=grouped(f).find(m=>m.text.startsWith('Plain matter\n'))!
  const sync=new ConversationSyncModel(f.host.syncConversations(),null);assert.ok((await sync.changes()).some(op=>op.type==='message.append'&&(op.message as {id:string}).id===secret.id),'the phone has the message')
  const result=await f.host.command({type:'personal.command',request_id:'purge',method:'memory.purge',params:{id:'gone',expected_version:1}}) as {ok:boolean}
  assert.equal(result.ok,true)
  assert.equal(f.host.snapshot().feed.some(i=>i.title==='Secret matter'),false)
  assert.deepEqual(grouped(f).map(m=>m.id),[plain.id],'only its own message is gone')
  assert.ok(f.host.conversationSnapshot().messages.every(m=>!m.text.includes('Secret matter')))
  assert.deepEqual(await sync.changes(),[{type:'message.mark',session:'chat:main',message:secret.id,set:{removed:true}}],'the removal goes to the phone')
  assert.equal(f.item('Plain matter').lifecycle,'active','the other item stays on the Days feed')
 }finally{await f.close()}
})

test('a dismissed article whose source is then blocked does not leave with its group; the other item arrives',async()=>{
 const iso=new Date(T('10:00')).toISOString()
 const f=await fixture({news:newsState([{n:1,score:1,iso}])})
 try{
  quickRuntime(f)
  f.at(T('10:00'));assert.equal(await f.host.admitNews(articleAt(1,iso),newsReason(1)),'admitted');await f.suggest('Other',['conversation:o'],'digest')
  f.at(T('13:29'));await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,0,'waiting for the conversation')
  await f.host.action({id:f.item('Voice model 1').id,action:'dismiss'})
  await f.host.news.action({action:'block',source_id:'bbc',value:true})
  await f.tick(T('13:40'));await f.settle()
  assert.deepEqual(titles(f),['Other']);assert.notEqual(feedDelivery(f.host,f.item('Voice model 1').id)?.status,'accepted')
 }finally{await f.close()}
})

test('claimed is not said: a now item on the evidence of a group member still waiting is not covered, and goes out',async()=>{
 const f=await fixture()
 try{
  quickRuntime(f)
  f.at(T('12:00'));await f.suggest('Held',['conversation:e'],'digest')
  f.at(T('13:29'));await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,0,'waiting for the conversation');assert.equal(f.item('Held').arbitration?.group,slotKey('afternoon'))
  f.advance(30_000);await f.suggest('Urgent on the same',['conversation:d','conversation:e'],'now')
  assert.deepEqual([f.item('Urgent on the same').arbitration?.tier,f.item('Urgent on the same').arbitration?.reason],['now','model'],'a group member that has not arrived covers nothing')
  f.at(T('13:35'));await f.host.flushNotifications();await f.settle()
  assert.ok(f.delivered('Urgent on the same'));assert.ok(f.delivered('Held'))
  assert.equal(f.item('Urgent on the same').arbitration?.said_at,new Date(T('13:35')).toISOString())
  await f.suggest('Third on the same',['conversation:e'],'now','question');assert.deepEqual([f.item('Third on the same').arbitration?.tier,f.item('Third on the same').arbitration?.reason],['feed','covered'],'what was said covers the matter')
 }finally{await f.close()}
})

test('snoozing one released item: it comes back alone when its snooze ends, the rest of the group arrives once quiet',async()=>{
 const f=await fixture()
 try{
  quickRuntime(f)
  f.at(T('12:00'));await f.suggest('Later',['conversation:l'],'digest');await f.suggest('Rest',['conversation:r'],'digest')
  f.at(T('13:29'));await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,0)
  await f.host.action({id:f.item('Later').id,action:'snooze',snooze_until:new Date(T('18:00')).toISOString()})
  // Opening it while snoozed leaves the snooze in place.
  await f.host.action({id:f.item('Later').id,action:'open'});assert.equal(f.item('Later').user_state,'seen')
  await f.tick(T('13:32'));await f.settle()
  assert.deepEqual(titles(f),['Rest'],'the snoozed item does not leave early with its group');assert.equal(f.delivered('Later'),false)
  await f.tick(T('18:00'));assert.ok(f.proactive().some(m=>m.text.startsWith('Later\n')),'the item comes back on its own at the end of its snooze')
  await f.tick(T('18:30'));assert.equal(f.proactive().length,2,'the snoozed item is said once, not again with a later slot')
 }finally{await f.close()}
})

test('an article that waits for its interests to be re-ranked, or that expired after it was released, is not sent',async()=>{
 for(const change of ['re-rank','expired'] as const){
  const iso=new Date(change==='expired'?T('13:31','2026-12-06'):T('10:00')).toISOString()
  const f=await fixture({news:newsState([{n:1,score:1,iso}])})
  try{
   quickRuntime(f)
   f.at(T('10:00'));assert.equal(await f.host.admitNews(articleAt(1,iso),newsReason(1)),'admitted',change)
   f.at(T('13:29'));await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
   await f.tick(T('13:30'));assert.equal(grouped(f).length,0,change);assert.equal(f.item('Voice model 1').arbitration?.group,slotKey('afternoon'),change)
   if(change==='re-rank'){await f.host.news.configure({enabled:true,interests:['Astronomy'],explore:false});assert.equal(f.host.news.pushEligibility('article-1'),'pending')}
   await f.tick(T('13:32'));await f.settle()
   assert.equal(grouped(f).length,0,change+': not sent');assert.notEqual(feedDelivery(f.host,f.item('Voice model 1').id)?.status,'accepted',change)
  }finally{await f.close()}
 }
})

test('a pending re-rank keeps an article out of a slot',async()=>{
 const iso=new Date(T('10:00')).toISOString()
 const f=await fixture({news:newsState([{n:1,score:1,iso}])})
 try{
  f.at(T('10:00'));assert.equal(await f.host.admitNews(articleAt(1,iso),newsReason(1)),'admitted')
  await f.host.news.configure({enabled:true,interests:['Astronomy'],explore:false});assert.equal(f.host.news.pushEligibility('article-1'),'pending')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,0);assert.equal(f.item('Voice model 1').arbitration?.group,undefined,'not chosen; it still waits')
 }finally{await f.close()}
})

/** An external channel that records what it got and answers with `outcome`. */
function imChannel(outcome:'accepted'|'unknown'){
 const received:string[]=[]
 const adapter:NotificationChannelAdapter={providerId:'test-im',inspect:()=>Promise.resolve(true),prepare:n=>Promise.resolve([{title:n.title,body:n.body}]),send:p=>{received.push(p.body);return Promise.resolve(outcome==='accepted'?{kind:'accepted',receipt:{message_id:String(received.length)}}:{kind:'unknown',reason:'lost'})}}
 return {adapter,received,async bind(f:Fixture){await f.host.notifications.bind({id:'im',provider:'test-im',user_scope:'u',identity:'self',generation:1,status:'ready'});await f.host.configureNotifications('im')}}
}

test('a group message is model input on its own item alone; one standing on what may not be used leaves the model input by itself',async()=>{
 const f=await fixture()
 try{
  f.at(T('07:00'));await f.suggest('Memory matter',['conversation:mem'],'digest');f.advance(1000);await f.suggest('Plain matter',['conversation:plain'],'digest')
  await f.tick(T('08:30'))
  const memory=grouped(f).find(m=>m.text.startsWith('Memory matter\n'))!,plain=grouped(f).find(m=>m.text.startsWith('Plain matter\n'))!
  const main=()=>f.host.syncConversations().state().items.find(c=>c.id==='chat:main')!
  const before=await f.host.productConversation(main());assert.ok([memory.id,plain.id].every(id=>before.messages.some(m=>m.id===id)),'while every item may be used, both are model input')
  const deps=f.host.messageContextDependencies(main().messages.find(m=>m.id===memory.id)!)
  assert.equal(deps.state,'tracked');assert.deepEqual(deps.state==='tracked'?deps.items.map(i=>i.kind==='feed'?i.id:''):[],[f.item('Memory matter').id],'it depends on its own item only')
  // The item now stands on something this runtime may not hand to a model.
  await f.rewrite(state=>{state.feed.find(i=>i.title==='Memory matter')!.memory_origin='non_product'})
  const input=await f.host.productConversation(main())
  assert.equal(input.messages.some(m=>m.id===memory.id),false,'its message is not model input');assert.ok(input.messages.some(m=>m.id===plain.id),'the other message still is')
  assert.ok(input.messages.every(m=>!m.text.includes('Memory matter')))
 }finally{await f.close()}
})

test('a member dismissed after the service checked its message but before it is written stops it in the write queue; the rest arrive',async()=>{
 const f=await fixture()
 try{
  f.at(T('12:00'));await f.suggest('Dismissed late',['conversation:dl'],'digest');f.advance(1000);await f.suggest('Stays',['conversation:st'],'digest')
  const late=f.item('Dismissed late').id
  // The service checks twice before it sends (before preparing, then right before claiming the send); the dismissal lands just after the last one.
  const original=f.host.notificationValidity.bind(f.host);let checks=0,raced=false
  f.host.notificationValidity=async message=>{const verdict=await original(message);if(message.source.type==='feed'&&message.source.id===late&&++checks===2){raced=true;await f.host.action({id:late,action:'dismiss'})}return verdict}
  await f.tick(T('13:30'))
  assert.ok(raced,'the dismissal landed between the check and the write')
  f.host.notificationValidity=original
  await f.tick(T('13:31'));await f.settle()
  assert.deepEqual(titles(f),['Stays'],'only the other message is written');assert.equal(f.pushes.length,1)
  assert.notEqual(feedDelivery(f.host,late)?.status,'accepted')
 }finally{await f.close()}
})

test('messages an external channel accepted are not sent again when one item is withdrawn; the rest are said at the receipt time',async()=>{
 const im=imChannel('accepted'),f=await fixture({adapters:[im.adapter]})
 try{
  await im.bind(f)
  f.at(T('07:00'));await f.suggest('Withdrawn',['conversation:wd'],'digest');f.advance(1000);await f.suggest('Delivered',['conversation:dv'],'digest')
  await f.tick(T('08:30'));assert.equal(im.received.length,2,'one per message');assert.ok(im.received.some(body=>body.includes('Delivered')))
  assert.equal(f.item('Delivered').arbitration?.said_at,new Date(T('08:30')).toISOString(),'another channel: said from the receipt')
  f.at(T('10:00'));f.gone.add('conversation:wd');await f.host.revalidate();await f.settle()
  assert.equal(f.item('Withdrawn').lifecycle,'invalidated')
  assert.equal(f.item('Delivered').arbitration?.group,slotKey('morning'),'not released')
  await f.tick(T('13:30'))
  assert.equal(f.item('Delivered').arbitration?.said_at,new Date(T('08:30')).toISOString(),'said when the channel took it')
  await f.tick(T('18:30'))
  assert.equal(im.received.length,2,'never sent again')
 }finally{await f.close()}
})

test('a message whose outcome on an external channel was lost is not sent again',async()=>{
 const im=imChannel('unknown'),f=await fixture({adapters:[im.adapter]})
 try{
  await im.bind(f)
  f.at(T('07:00'));await f.suggest('Maybe sent',['conversation:ms'],'digest')
  await f.tick(T('08:30'));assert.equal(im.received.length,1);assert.equal(feedDelivery(f.host,f.item('Maybe sent').id)?.status,'unknown')
  await f.reopen()
  await f.tick(T('13:30'));await f.tick(T('18:30'))
  assert.equal(im.received.length,1,'not sent again')
  assert.equal(f.item('Maybe sent').arbitration?.group,slotKey('morning'),'a later slot does not take it again')
 }finally{await f.close()}
})

test('a message already in the main conversation whose said state was lost counts as said when it was written, and is not written twice',async()=>{
 const f=await fixture()
 try{
  f.at(T('07:00'));await f.suggest('Written',['conversation:wr'],'digest')
  await f.tick(T('08:30'));const message=grouped(f)[0]!
  await f.rewrite(state=>{for(const item of state.feed)delete item.arbitration!.said_at},true)
  await f.tick(T('13:30'))
  assert.equal(f.proactive().length,1,'not written again');assert.equal(f.pushes.length,1,'nor pushed again')
  assert.equal(f.item('Written').arbitration?.said_at,message.created_at,'said when the message was written')
  await f.tick(T('18:30'));assert.equal(f.proactive().length,1)
 }finally{await f.close()}
})

test('a member whose evidence became unreadable before revalidation is not sent; the others arrive',async()=>{
 const f=await fixture()
 try{
  quickRuntime(f)
  f.at(T('12:00'));await f.suggest('Unreadable',['conversation:ur'],'digest');f.advance(1000);await f.suggest('Fine',['conversation:fi'],'digest')
  f.at(T('13:29'));await f.host.submitConversationText('chat:main','Hello');await f.host.waitConversation('chat:main')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,0);assert.equal(f.item('Fine').arbitration?.group,slotKey('afternoon'))
  f.gone.add('conversation:ur')
  assert.equal(await f.host.notificationValidity({...feedNotification(f.item('Unreadable')),group:slotKey('afternoon')}),'invalid')
  await f.tick(T('13:32'))
  assert.equal(f.item('Unreadable').lifecycle,'active','not yet revalidated')
  assert.deepEqual(titles(f),['Fine'])
 }finally{await f.close()}
})

test('an old dismissal is not a new signal when its item is later withdrawn',async()=>{
 const f=await fixture()
 try{
  for(const t of ['D1','D2','D3']){await f.suggest(t,['conversation:'+t],'now');await f.host.action({id:f.item(t).id,action:'dismiss'});f.advance(1000)}
  assert.equal(f.item('D1').arbitration?.dismissed_at,new Date(start).toISOString())
  assert.equal(f.arbitration().downgraded.length,1)
  f.advance(1000);await f.host.command({type:'personal.command',request_id:'reset',method:'proactive.arbitration.reset',params:{class:'conversation:suggestion'}})
  assert.equal(f.arbitration().downgraded.length,0)
  f.advance(1000);for(const t of ['D1','D2','D3'])f.gone.add('conversation:'+t);await f.host.revalidate()
  assert.ok(['D1','D2','D3'].every(t=>f.item(t).lifecycle==='invalidated'))
  assert.equal(f.arbitration().downgraded.length,0,'withdrawing dismissed items gives no new negative feedback')
 }finally{await f.close()}
})

// Third review: synced group messages, a purge racing a send already under way, and the stored text of a message that never went out.

/** Memory holding one reminder, `gone`, until it is purged; items cite it only through `memory_refs`, never through evidence. */
function reminderMemory(gone:Set<string>){return {productSurfaces:true,get:(id:string)=>Promise.resolve(id==='gone'&&!gone.has('entry:gone')?{id:'gone',status:'active',version:1}:null),list:()=>Promise.resolve({entries:[],cursor:null}),purgeEntry:()=>{gone.add('entry:gone');return Promise.resolve({status:'complete',operation_id:'p',removed_entries:1,removed_evidence:0,removed_entry_ids:[],removed_evidence_ids:[],backup_cleanup:{status:'complete',unresolved:[]}})}}}
function citeReminder(f:Fixture,title:string){return f.rewrite(state=>{state.feed.find(i=>i.title===title)!.memory_refs=[{entry_id:'gone',version:1}]})}
function purgeReminder(f:Fixture){return f.host.command({type:'personal.command',request_id:'purge-gone',method:'memory.purge',params:{id:'gone',expected_version:1}}) as Promise<{ok:boolean}>}

test('a group message synced from another desktop, whose item this desktop does not hold, is shown and treated like any synced feed message',async()=>{
 const f=await fixture()
 try{
  const main=()=>f.host.syncConversations().state().items.find(c=>c.id==='chat:main')!
  const sync=new ConversationSyncModel(f.host.syncConversations(),null)
  const envelope=(group?:string)=>({v:1,kind:'suggestion',source:{type:'mail',id:'mail-1'},admission:'gated',urgency:'normal',...(group?{group}:{})})
  await sync.apply([
   {op:{type:'message.append',session:'chat:main',message:{id:'u-1',role:'user',text:'Hello',at:new Date(T('08:00')).toISOString()}},from:'other-desktop',own:false},
   {op:{type:'message.append',session:'chat:main',message:{id:'feed:remote-grouped',role:'assistant',text:'Remote matter\nwhy',at:new Date(T('08:30')).toISOString(),proactive:envelope(slotKey('morning'))}},from:'other-desktop',own:false},
   {op:{type:'message.append',session:'chat:main',message:{id:'feed:remote-plain',role:'assistant',text:'Remote plain\nwhy',at:new Date(T('08:31')).toISOString(),proactive:envelope()}},from:'other-desktop',own:false},
  ])
  assert.ok(grouped(f).some(m=>m.id==='feed:remote-grouped'),'the chat shows it')
  const input=await f.host.productConversation(main())
  assert.ok(input.messages.some(m=>m.id==='u-1'),'the rest of the conversation is model input')
  assert.equal(input.messages.some(m=>m.id==='feed:remote-grouped'),input.messages.some(m=>m.id==='feed:remote-plain'),'a group makes no difference to the model input')
  assert.ok(input.messages.some(m=>m.id==='feed:remote-grouped'),'both are model input, as synced feed messages are')
  assert.ok(main().messages.some(m=>m.id==='feed:remote-grouped'),'and it is not deleted')
 }finally{await f.close()}
})

test('a purge that lands while a group message is already being sent stops the old text from being written; the rest of the group arrives',async()=>{
 const f=await fixture({memory:reminderMemory})
 try{
  f.at(T('07:00'));await f.suggest('Plain matter',['conversation:pm'],'digest');f.advance(1000);await f.suggest('Secret reminder',['conversation:sr'],'digest')
  await citeReminder(f,'Secret reminder')
  const secret=f.item('Secret reminder').id,service=f.host.notifications,invalidate=service.invalidate.bind(service),validity=f.host.notificationValidity.bind(f.host)
  const sending=async()=>{for(let i=0;i<2000&&feedDelivery(f.host,secret)?.status!=='sending';i++)await new Promise(resolve=>setTimeout(resolve,1))}
  let purge:Promise<{ok:boolean}>|undefined,purgeInQueue:()=>void=()=>undefined
  const reachedQueue=new Promise<void>(resolve=>{purgeInQueue=resolve})
  // The purge takes the write queue first and erases the delivery only once the service has marked it sending (the service already let it through).
  service.invalidate=async(type,id,notify,version)=>{if(type==='feed'&&id===secret){purgeInQueue();await sending();assert.equal(feedDelivery(f.host,secret)?.status,'sending')}return invalidate(type,id,notify,version)}
  let checks=0
  f.host.notificationValidity=async message=>{const verdict=await validity(message);if(message.source.type==='feed'&&message.source.id===secret&&++checks===2){purge=purgeReminder(f);await reachedQueue}return verdict}
  await f.tick(T('08:30'))
  assert.ok(purge,'the purge raced the send');assert.equal((await purge).ok,true)
  await f.settle()
  assert.equal(f.host.snapshot().feed.some(i=>i.title==='Secret reminder'),false,'purged')
  service.invalidate=invalidate;f.host.notificationValidity=validity
  await f.tick(T('08:31'));await f.settle()
  assert.deepEqual(titles(f),['Plain matter'],'the old text is not written; the other message is');assert.equal(f.pushes.length,1)
  assert.ok(f.host.conversationSnapshot().messages.every(m=>!m.text.includes('Secret reminder')))
  assert.notEqual(feedDelivery(f.host,secret)?.status,'accepted','the delivery ends invalid, not said')
  assert.ok(f.host.notifications.display().every(d=>!d.title.includes('Secret reminder')&&!d.body.includes('Secret reminder')))
 }finally{await f.close()}
})

test('a released message held back by the allowance has its stored text erased when its item is purged',async()=>{
 const f=await fixture({settings:{proactive_daily_cap:1},memory:reminderMemory})
 try{
  f.at(T('12:00'));await f.suggest('Urgent',['conversation:u'],'now');assert.ok(f.delivered('Urgent'))
  await f.suggest('Private reminder',['conversation:pr'],'digest')
  await citeReminder(f,'Private reminder')
  await f.tick(T('13:30'));assert.equal(grouped(f).length,0,'the allowance is used up')
  const id=f.item('Private reminder').id;assert.equal(feedDelivery(f.host,id)?.status,'pending')
  assert.equal((await purgeReminder(f)).ok,true)
  assert.equal(f.host.snapshot().feed.some(i=>i.title==='Private reminder'),false)
  const old=feedDelivery(f.host,id)!;assert.equal(old.status,'cancelled');assert.equal(old.title,'','its text is erased')
  assert.ok(f.host.notifications.display().every(d=>!d.title.includes('Private reminder')&&!d.body.includes('Private reminder')),'no stored notification names it')
  assert.equal((await readFile(join(f.dir,'personal.json.notifications.json'),'utf8')).includes('Private reminder'),false,'nor does the stored file')
  await f.tick(T('08:00','2026-12-08'));assert.equal(grouped(f).length,0)
 }finally{await f.close()}
})
