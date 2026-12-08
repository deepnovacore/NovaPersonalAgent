import assert from 'node:assert/strict'
import {test} from 'node:test'
import {dueDigestSlots,fitText,pruneProactiveSaid,sourcesHoldOver,PROACTIVE_SAID_MAX,SOURCES_HOLD_MS,type DigestSlot} from '../src/personal-agent/arbitration.js'
import {feedItemSchema,type FeedItem,type PersonalSettings} from '../src/personal-agent/contracts.js'
import {proactiveEnvelopeSchema} from '../src/personal-agent/proactive-envelope.js'
import {composeTriage,deadlineCandidates,deadlineFeedItem,deadlineLine,deadlineSaidKey,deadlineTodosCurrent,discussedTodoIds,recentlySaidTodoIds,recentUserTexts,DEADLINE_MAX_LINES,type DeadlineCandidate,type DeadlineMemoryRef,type DeadlineTodo} from '../src/personal-agent/deadline-triage.js'
import {timelineCardCurrent,timelineFresh,timelineHighlights,timelineMessageOnly,timelineMessageRefs,timelineSaidKey,timelineSpokenRefs,TIMELINE_DIGEST_MAX,TIMELINE_MAX_EVIDENCE,type TimelineCardView} from '../src/personal-agent/timeline-digest.js'
import {linkedNewsReason,newsLifeLink,userCreatedLifeRow} from '../src/news/news-link.js'

const H=3600_000,D=24*H
const SH='Asia/Shanghai',LA='America/Los_Angeles'
const slot=(over:Partial<DigestSlot>={}):DigestSlot=>({slot:'morning',local_date:'2026-12-06',timezone:SH,scheduled_at:'2026-12-06T00:30:00.000Z',dedupe_key:`digest:${SH}:2026-12-06:morning`,...over})
const todo=(over:Partial<DeadlineTodo>&{id:string}):DeadlineTodo=>({version:1,title:'整理季度报表',note:'',status:'open',due:'2026-12-06',updated_at:'2026-12-01T00:00:00Z',...over})
/** Every todo has a checked memory mirror `m:<id>` at version 1 (only `get` is read). */
const mirrored={get:(id:string)=>({entry_id:'m:'+id,version:1})} as unknown as ReadonlyMap<string,DeadlineMemoryRef>
const base={local_date:'2026-12-06',timezone:SH,said:{},user_texts:[] as string[],discussed_todo_ids:new Set<string>(),memory_refs:mirrored}
const ids=(c:readonly DeadlineCandidate[])=>c.map(line=>line.todo_id)

// A: deadline triage

test('deadline state follows the local date: due today, overdue by local date difference, stale beyond 3 days, later and undated skipped',()=>{
 const c=deadlineCandidates({...base,todos:[todo({id:'today'}),todo({id:'d1',due:'2026-12-05'}),todo({id:'d3',due:'2026-12-03'}),todo({id:'d4',due:'2026-12-02'}),todo({id:'later',due:'2026-12-07'}),todo({id:'none',due:null})]})
 assert.deepEqual(c.map(line=>[line.todo_id,line.state,line.days_overdue]),[['d3','overdue',3],['d1','overdue',1],['today','due_today',0]])
 // across a month and year boundary
 assert.deepEqual(deadlineCandidates({...base,local_date:'2027-01-01',todos:[todo({id:'y',due:'2026-12-30'})]}).map(line=>line.days_overdue),[2])
})

test('done, cancelled, undated todos never take part; open, doing and waiting do',()=>{
 const c=deadlineCandidates({...base,todos:['open','doing','waiting','done','cancelled'].map(status=>todo({id:status,status}))})
 assert.deepEqual(ids(c).sort(),['doing','open','waiting'])
})

test('a todo updated on the local date (in the user time zone) is skipped, also across UTC midnight',()=>{
 // 2026-12-05T17:00Z is 01:00 on 12-06 in Shanghai: updated today
 const todos=[todo({id:'a',updated_at:'2026-12-05T17:00:00Z'}),todo({id:'b',updated_at:'2026-12-05T15:00:00Z'})]
 assert.deepEqual(ids(deadlineCandidates({...base,todos})),['b'])
 // In Los Angeles 2026-12-06T07:00Z is still 12-05 23:00; on local date 12-05 it counts as today
 const la=[todo({id:'c',due:'2026-12-05',updated_at:'2026-12-06T07:00:00Z'}),todo({id:'d',due:'2026-12-05',updated_at:'2026-12-06T09:00:00Z'})]
 assert.deepEqual(ids(deadlineCandidates({...base,timezone:LA,local_date:'2026-12-05',todos:la})),['d'])
 // an unreadable update time does not hide the todo
 assert.deepEqual(ids(deadlineCandidates({...base,todos:[todo({id:'e',updated_at:'bad'})]})),['e'])
})

test('said once per due date and state: no repeat, a moved due date or due-today turned overdue is said again',()=>{
 const said={[deadlineSaidKey('a','2026-12-06','due_today')]:'2026-12-06T00:30:00Z'}
 assert.deepEqual(ids(deadlineCandidates({...base,said,todos:[todo({id:'a'})]})),[])
 // the due date moved: a new key
 assert.deepEqual(ids(deadlineCandidates({...base,said,local_date:'2026-12-07',todos:[todo({id:'a',due:'2026-12-07'})]})),['a'])
 // the next day the same todo is overdue: said again, once
 const next=deadlineCandidates({...base,said,local_date:'2026-12-07',todos:[todo({id:'a'})]})
 assert.deepEqual(next.map(line=>line.state),['overdue'])
 const both={...said,...Object.fromEntries(next.map(line=>deadlineSaidKey(line.todo_id,line.due,line.state)).map(key=>[key,'2026-12-07T00:30:00Z']))}
 assert.deepEqual(ids(deadlineCandidates({...base,said:both,local_date:'2026-12-08',todos:[todo({id:'a'})]})),[])
 assert.equal(deadlineSaidKey('a:b','2026-12-06','overdue'),'deadline:a:b:2026-12-06:overdue')
})

test('a todo the user mentioned, or a feed item already points at, is skipped; short titles are not matched',()=>{
 const todos=[todo({id:'long',title:'Quarterly Report'}),todo({id:'short',title:' 报表 '}),todo({id:'other',title:'联系供应商'})]
 const c=deadlineCandidates({...base,todos,user_texts:['帮我看下 quarterly report 的进度','报表做好了吗']})
 assert.deepEqual(ids(c),['short','other'])
 assert.deepEqual(ids(deadlineCandidates({...base,todos,discussed_todo_ids:new Set(['other'])})),['long','short'])
})

test('recentUserTexts and discussedTodoIds read the last 24 hours only',()=>{
 const now=new Date('2026-12-06T04:00:00Z'),at=(ms:number)=>new Date(now.getTime()-ms).toISOString()
 const msg=(role:string,text:string,created_at:string)=>({role,text,created_at})
 const conversations={items:[{kind:'chat',messages:[msg('user','新的',at(H)),msg('user','旧的',at(25*H)),msg('assistant','助手',at(H)),msg('user','未来',at(-H))]},{kind:'schedule',messages:[msg('user','定时',at(H))]},{kind:'build',messages:[msg('user','构建',at(H))]}]}
 assert.deepEqual(recentUserTexts(conversations,now),['新的'])
 const feed=[{source:{type:'mail' as const,ref:'m'},lifecycle:'active' as const,created_at:at(H),memory_refs:[{entry_id:'e1',version:1},{entry_id:'e2',version:1}]},{source:{type:'deadline' as const,ref:'d'},lifecycle:'active' as const,created_at:at(H),memory_refs:[{entry_id:'e3',version:1}]},{source:{type:'mail' as const,ref:'m'},lifecycle:'invalidated' as const,created_at:at(H),memory_refs:[{entry_id:'e4',version:1}]},{source:{type:'mail' as const,ref:'m'},lifecycle:'active' as const,created_at:at(25*H),memory_refs:[{entry_id:'e5',version:1}]}]
 const life:Record<string,string>={e1:'t1',e3:'t3',e4:'t4',e5:'t5'}
 assert.deepEqual([...discussedTodoIds(feed,now,id=>life[id])],['t1'])
 const said={[deadlineSaidKey('t:1','2026-12-06','due_today')]:at(H),[deadlineSaidKey('t2','2026-12-04','overdue')]:at(25*H),'timeline:x':at(H)}
 assert.deepEqual([...recentlySaidTodoIds(said,now)],['t:1'])
})

test('a todo without a checked memory mirror is left out: nothing is said that cannot be re-checked and purged',()=>{
 const c=deadlineCandidates({...base,memory_refs:new Map([['a',{entry_id:'m:a',version:'r7'}]]),todos:[todo({id:'a'}),todo({id:'b'})]})
 assert.deepEqual(c.map(line=>[line.todo_id,line.version,line.memory_ref]),[['a',1,{entry_id:'m:a',version:'r7'}]])
})

test('deadlineTodosCurrent: present, same status and due date, still open, doing or waiting',()=>{
 const ref={todo_id:'a',version:1,due:'2026-12-06',status:'open' as const,state:'due_today' as const}
 const row=(over:Partial<DeadlineTodo>={})=>todo({id:'a',...over})
 assert.equal(deadlineTodosCurrent([ref],[row()]),true)
 assert.equal(deadlineTodosCurrent([ref],[row({note:'edited'})]),true,'a note edit alone does not void it here')
 assert.equal(deadlineTodosCurrent([ref],[]),false,'deleted')
 assert.equal(deadlineTodosCurrent([ref],[row({status:'done'})]),false,'done')
 assert.equal(deadlineTodosCurrent([ref],[row({status:'cancelled'})]),false,'cancelled')
 assert.equal(deadlineTodosCurrent([ref],[row({status:'doing'})]),false,'another status: the line says something else')
 assert.equal(deadlineTodosCurrent([ref],[row({due:'2026-12-07'})]),false,'moved')
 assert.equal(deadlineTodosCurrent([ref],[row({due:null})]),false,'undated')
 assert.equal(deadlineTodosCurrent([ref,{...ref,todo_id:'b'}],[row()]),false,'every todo counts')
})

test('order: overdue first, most days first, then due today; at most 5 lines',()=>{
 const todos=[todo({id:'t1'}),todo({id:'o1',due:'2026-12-05'}),todo({id:'t2'}),todo({id:'o3',due:'2026-12-03'}),todo({id:'o2',due:'2026-12-04'}),todo({id:'o1b',due:'2026-12-05'}),todo({id:'t3'})]
 const c=deadlineCandidates({...base,todos})
 assert.equal(DEADLINE_MAX_LINES,5)
 assert.deepEqual(ids(c),['o3','o2','o1','o1b','t1'])
})

const cand=(over:Partial<DeadlineCandidate>):DeadlineCandidate=>({todo_id:'x',version:1,memory_ref:{entry_id:'m:x',version:1},title:'交报表',due:'2026-12-06',status:'open',state:'due_today',days_overdue:0,note:'',...over})

test('each line: four next steps and two kinds of where it is stuck, from the todo alone',()=>{
 assert.equal(deadlineLine(cand({state:'overdue',days_overdue:2,due:'2026-12-04',status:'waiting'})),'· 「交报表」已逾期 2 天（截止 12月4日） · 卡在：在等别人 → 建议：跟进一下，或改期')
 assert.equal(deadlineLine(cand({state:'overdue',days_overdue:1,due:'2026-12-05',status:'doing'})),'· 「交报表」已逾期 1 天（截止 12月5日） · 卡在：进行中 → 建议：今天处理掉，或改期/取消')
 assert.equal(deadlineLine(cand({status:'waiting'})),'· 「交报表」今天到期 · 卡在：在等别人 → 建议：今天催一下')
 assert.equal(deadlineLine(cand({})),'· 「交报表」今天到期 → 建议：今天收尾，或改到明天')
 const note='一二三四五六七八九十'.repeat(4)
 assert.equal(deadlineLine(cand({status:'doing',note})),`· 「交报表」今天到期 · 卡在：进行中，${note.slice(0,29)}… → 建议：今天收尾，或改到明天`)
 // note whitespace is collapsed; the line names nothing outside the todo (no goal: its title has its own source)
 const [c]=deadlineCandidates({...base,todos:[{...todo({id:'n',note:'  第一行\n第二行 '}),goal_id:'g1'} as DeadlineTodo]})
 assert.equal(c!.note,'第一行 第二行');assert.equal('goal_title' in c!,false)
 assert.equal(deadlineLine(c!),'· 「整理季度报表」今天到期 · 卡在：第一行 第二行 → 建议：今天收尾，或改到明天')
})

test('title and why_now: counts, overdue-only title, zero counts left out, 200 limit',()=>{
 const o=cand({todo_id:'o',title:'A',state:'overdue',days_overdue:1,due:'2026-12-05'}),t=cand({todo_id:'t',title:'B'})
 assert.deepEqual(composeTriage([o,t]),{title:'有 2 件事到期',why_now:'逾期 1 件、今天到期 1 件：「A」「B」',text:deadlineLine(o)+'\n'+deadlineLine(t)})
 assert.equal(composeTriage([o]).title,'有 1 件事逾期了')
 assert.equal(composeTriage([o]).why_now,'逾期 1 件：「A」')
 assert.equal(composeTriage([t]).why_now,'今天到期 1 件：「B」')
 const long=composeTriage(Array.from({length:5},(_,i)=>cand({todo_id:String(i),title:'很长的标题'.repeat(10)}))).why_now
 assert.ok(long.length<=200&&long.endsWith('…'))
})

test('deadline feed item passes the feed schema, has no timing, cites each todo\'s memory and records each todo, and is null when empty',()=>{
 const s=slot(),now=new Date('2026-12-06T00:31:00Z')
 assert.equal(deadlineFeedItem([],s,now,'f1'),null)
 const item=deadlineFeedItem([cand({}),cand({todo_id:'y',version:3,memory_ref:{entry_id:'m:y',version:'r2'},status:'waiting',state:'overdue',due:'2026-12-05',days_overdue:1})],s,now,'f1')!
 feedItemSchema.parse(item)
 assert.equal('timing' in item,false)
 assert.deepEqual([item.source,item.subject_key,item.priority,item.expires_at,item.evidence_refs,item.prepared?.evidence_refs],[{type:'deadline',ref:s.dedupe_key},'deadline:'+s.dedupe_key,40,'2026-12-06T12:30:00.000Z',[],[]])
 assert.deepEqual(item.memory_refs,[{entry_id:'m:x',version:1},{entry_id:'m:y',version:'r2'}])
 assert.deepEqual(item.deadline_todos,[{todo_id:'x',version:1,due:'2026-12-06',status:'open',state:'due_today'},{todo_id:'y',version:3,due:'2026-12-05',status:'waiting',state:'overdue'}])
})

// B: timeline digest

let cardSeq=0
const card=(over:Partial<TimelineCardView>={}):TimelineCardView=>({id:`c${++cardSeq}`,version:'v1',kind:'attention',title:'卡片'+cardSeq,why_now:'原因'+cardSeq,status_label:'待回复',next_steps:[{title:'回个消息'}],time:{due_on:null,scheduled_on:null},refs:[`im:${cardSeq}`],sources_available:true,historical:false,...over})
const none={said:{},spoken_refs:new Set<string>()}

test('freshness: succeeded today in the user time zone, not yesterday, not never',()=>{
 assert.equal(timelineFresh('2026-12-05T17:00:00Z','2026-12-06',SH),true)
 assert.equal(timelineFresh('2026-12-05T15:00:00Z','2026-12-06',SH),false)
 assert.equal(timelineFresh(null,'2026-12-06',SH),false)
 assert.equal(timelineFresh('bad','2026-12-06',SH),false)
 assert.equal(timelineFresh('2026-12-06T07:00:00Z','2026-12-05',LA),true)
})

test('insight, closing, historical and unavailable cards, and cards citing anything but messages, are excluded',()=>{
 const keep=card({refs:['im:keep','mail:keep']})
 const cards=[card({kind:'insight'}),card({closing:'已经结束'}),card({historical:true}),card({sources_available:false}),card({refs:['memory:m2']}),card({refs:['source:s2']}),card({refs:[]}),card({refs:['im:m','memory:m1']}),card({refs:['im:s','source:s1']}),keep]
 assert.deepEqual(timelineHighlights(cards,none),[keep])
 assert.deepEqual([['im:1'],['im:1','im:1'],['im:1','memory:m'],['im:1','source:s'],[]].map(refs=>timelineMessageOnly({refs})),[true,true,false,false,false])
})

test('message refs add up across cards: a card that would pass the limit is skipped, never cut',()=>{
 const refs=(prefix:string,n:number)=>Array.from({length:n},(_,i)=>`im:${prefix}${i}`)
 const a=card({refs:refs('a',10)}),big=card({refs:refs('b',7)}),small=card({refs:refs('c',6)}),shared=card({refs:[...refs('a',3),'im:z']})
 assert.equal(TIMELINE_MAX_EVIDENCE,16)
 const picked=timelineHighlights([a,big,small,shared],none)
 assert.deepEqual(picked.map(c=>c.id),[a.id,small.id],'10+7 would be 17: the second card is skipped; 10+6 fits; the fourth would add one more')
 assert.ok(timelineMessageRefs(picked).length<=16)
 assert.deepEqual(timelineHighlights([card({refs:refs('d',17)})],none),[],'one card over the limit alone')
})

test('a said card is not repeated; a new status label or date makes it new; spoken refs filter it',()=>{
 const c=card({time:{due_on:'2026-12-08',scheduled_on:null}})
 const said={[timelineSaidKey(c)]:'2026-12-06T00:30:00Z'}
 assert.deepEqual(timelineHighlights([c],{...none,said}),[])
 assert.equal(timelineHighlights([{...c,status_label:'已回复'}],{...none,said}).length,1)
 assert.equal(timelineHighlights([{...c,time:{due_on:'2026-12-09',scheduled_on:null}}],{...none,said}).length,1)
 assert.equal(timelineHighlights([{...c,time:{due_on:'2026-12-08',scheduled_on:'2026-12-07'}}],{...none,said}).length,1)
 assert.equal(timelineHighlights([{...c,title:'改了标题'}],{...none,said}).length,0)
 assert.match(timelineSaidKey(c),/^timeline:[a-f0-9]{32}$/u)
 assert.deepEqual(timelineHighlights([c],{said:{},spoken_refs:new Set(c.refs)}),[])
})

test('timelineSpokenRefs: now, released in a slot\'s group or said within a day, not withdrawn',()=>{
 const now=new Date('2026-12-06T04:00:00Z'),at=(ms:number)=>new Date(now.getTime()-ms).toISOString()
 const row=(refs:string[],arbitration:FeedItem['arbitration'],lifecycle:FeedItem['lifecycle']='active')=>({evidence_refs:refs,arbitration,lifecycle})
 const feed=[row(['a'],{tier:'now',reason:'model',decided_at:at(H)}),row(['b'],{tier:'digest',reason:'default',decided_at:at(H),group:'k'}),row(['c'],{tier:'digest',reason:'default',decided_at:at(H)}),row(['d'],{tier:'digest',reason:'default',decided_at:at(30*H),said_at:at(H)}),row(['e'],{tier:'now',reason:'model',decided_at:at(25*H)}),row(['f'],{tier:'now',reason:'model',decided_at:at(H)},'invalidated'),row(['g'],undefined)]
 assert.deepEqual([...timelineSpokenRefs(feed,now)].sort(),['a','b','d'])
})

test('order attention > deadline > progress, earlier due first, at most 4; empty in, empty out',()=>{
 const p=card({kind:'progress'}),d2=card({kind:'deadline',time:{due_on:'2026-12-09',scheduled_on:null}}),d1=card({kind:'deadline',time:{due_on:'2026-12-07',scheduled_on:null}}),dn=card({kind:'deadline'}),a=card({kind:'attention'})
 assert.equal(TIMELINE_DIGEST_MAX,4)
 assert.deepEqual(timelineHighlights([p,d2,dn,d1,a],none).map(c=>c.id),[a.id,d1.id,d2.id,dn.id])
 assert.deepEqual(timelineHighlights([],none),[])
})

test('a brief names at most four cards by id, state key and version; the single card field is gone',()=>{
 const s=slot(),item=deadlineFeedItem([cand({})],s,new Date('2026-12-06T00:31:00Z'),'a')!,refs=Array.from({length:5},()=>{const c=card();return {id:c.id,said_key:timelineSaidKey(c),version:c.version}})
 feedItemSchema.parse({...item,timeline_cards:refs.slice(0,4)})
 assert.equal(feedItemSchema.safeParse({...item,timeline_cards:refs}).success,false,'at most four')
 assert.equal(feedItemSchema.safeParse({...item,timeline_cards:[]}).success,false,'none is left out, not empty')
 assert.equal(feedItemSchema.safeParse({...item,timeline_card:refs[0]}).success,false,'the single card field is gone')
})

test('message refs leave out memory: and source: refs, deduplicated',()=>{
 assert.deepEqual(timelineMessageRefs([{refs:['im:1','memory:m1','source:s1','mail:2']},{refs:['im:1','file:3']}]),['im:1','mail:2','file:3'])
})

test('timelineCardCurrent: the card is still there, current, in the state it was said in and not rewritten',()=>{
 const c=card({refs:['im:x']}),ref={id:c.id,said_key:timelineSaidKey(c),version:c.version}
 assert.equal(timelineCardCurrent(ref,[c]),true)
 assert.equal(timelineCardCurrent(ref,[]),false,'gone')
 assert.equal(timelineCardCurrent(ref,[{...c,closing:'已收尾'}]),false,'closing')
 assert.equal(timelineCardCurrent(ref,[{...c,historical:true}]),false,'historical')
 assert.equal(timelineCardCurrent(ref,[{...c,sources_available:false}]),false,'sources gone')
 assert.equal(timelineCardCurrent(ref,[{...c,status_label:'已回复'}]),false,'another state')
 assert.equal(timelineCardCurrent(ref,[{...c,version:'v2',title:'改写后'}]),false,'rewritten under the same id and state')
})

// C: news linked to life

const life={goals:[{title:'学习 Rust 语言',status:'active'},{title:'Kubernetes 迁移',status:'paused'}],todos:[{title:'写 rust 周报',status:'open'},{title:'Kubernetes 升级',status:'done'},{title:'研究大模型推理',status:'waiting'},{title:'招聘 Golang 工程师',status:'open',auto_recorded:true,provenance_refs:['ev:1']}]}
const interest=(id:string,text:string,seeded?:boolean)=>({id,text,...(seeded===undefined?{}:{seeded})})

test('only goals and todos the user wrote themselves count: recorded from a message, a suggestion, a source or an article they do not',()=>{
 const m=[{interest_id:'i',score:0.9}],i=[interest('i','Golang')]
 assert.equal(newsLifeLink(m,i,life),null,'auto-recorded from a message')
 assert.equal(newsLifeLink(m,i,{goals:[],todos:[{title:'Golang 面试',status:'open'}]}),'todo')
 for(const extra of [{auto_recorded:true},{provenance_refs:['ev:1']},{sources:[{evidence_id:'ev:1'}]},{source_suggestion_id:'s1'},{suggestion_source:{candidate_id:'c',refs:[]}},{workbench_source:{candidate_id:'c',refs:[]}},{context_source:{candidate_id:'c',refs:[]}},{news_source:{article_id:'a'}}]){
  assert.equal(userCreatedLifeRow({title:'x',status:'open',...extra}),false,JSON.stringify(extra))
  assert.equal(newsLifeLink(m,i,{goals:[{title:'Golang 目标',status:'active',...extra}],todos:[]}),null,'goal '+JSON.stringify(extra))
 }
 assert.equal(userCreatedLifeRow({title:'x',status:'open',auto_recorded:false,provenance_refs:[],sources:[]}),true)
})

test('newsLifeLink: confirmed interests only, score threshold, length thresholds, case, goal first; only the kind, never a title',()=>{
 assert.equal(newsLifeLink([{interest_id:'i',score:0.9}],[interest('i','rust',true)],life),null)
 assert.deepEqual(newsLifeLink([{interest_id:'i',score:0.9}],[interest('i','RUST',false)],life),'goal')
 assert.equal(newsLifeLink([{interest_id:'i',score:0.84}],[interest('i','Rust')],life),null)
 assert.deepEqual(newsLifeLink([{interest_id:'i',score:0.85}],[interest('i','Rust')],life),'goal')
 // CJK needs 2 characters, Latin 4 letters
 assert.deepEqual(newsLifeLink([{interest_id:'i',score:0.9}],[interest('i','模型')],life),'todo')
 assert.equal(newsLifeLink([{interest_id:'i',score:0.9}],[interest('i','模')],life),null)
 // two CJK characters, not two characters
 assert.equal(newsLifeLink([{interest_id:'i',score:0.9}],[interest('i','中!')],{goals:[],todos:[{title:'中!项目',status:'open'}]}),null)
 assert.equal(newsLifeLink([{interest_id:'i',score:0.9}],[interest('i','模a')],{goals:[],todos:[{title:'模a项目',status:'open'}]}),null)
 assert.equal(newsLifeLink([{interest_id:'i',score:0.9}],[interest('i','Ru5t')],{goals:[],todos:[{title:'ru5t',status:'open'}]}),null)
 assert.equal(newsLifeLink([{interest_id:'i',score:0.9}],[interest('i',' 周报 ')],life),'todo')
 // goal first, even when a lower match names it
 assert.deepEqual(newsLifeLink([{interest_id:'a',score:0.99},{interest_id:'b',score:0.9}],[interest('a','周报'),interest('b','rust')],life),'goal')
 // a paused goal or a done todo does not count
 assert.equal(newsLifeLink([{interest_id:'i',score:0.9}],[interest('i','kubernetes')],life),null)
 assert.equal(newsLifeLink([{interest_id:'i',score:0.9}],[interest('i','无关话题')],life),null)
 assert.equal(newsLifeLink([{interest_id:'missing',score:0.9}],[],life),null)
})

test('linkedNewsReason adds a fixed prefix naming no goal or todo and clips to 200',()=>{
 assert.equal(linkedNewsReason(' Rust 2.0 发布 '),'和你手上在办的事有关。Rust 2.0 发布')
 const long=linkedNewsReason('长'.repeat(300))
 assert.equal(long.length,200);assert.ok(long.endsWith('…'))
 assert.equal(fitText('😀'.repeat(150),200).length<=200,true)
})

// state and protocol

test('proactive_said is pruned to 30 days and capped to the newest',()=>{
 const now=new Date('2026-12-06T00:00:00Z'),at=(ms:number)=>new Date(now.getTime()-ms).toISOString()
 assert.deepEqual(pruneProactiveSaid({a:at(D),b:at(29*D),c:at(31*D),d:'bad',e:at(-2*D)},now),{a:at(D),b:at(29*D)})
 const many=Object.fromEntries(Array.from({length:PROACTIVE_SAID_MAX+5},(_,i)=>[`k${i}`,at(i*60_000)]))
 const pruned=pruneProactiveSaid(many,now)
 assert.equal(Object.keys(pruned).length,PROACTIVE_SAID_MAX)
 assert.ok('k0' in pruned&&!(`k${PROACTIVE_SAID_MAX}` in pruned))
})

test('envelopes from the new sources pass the envelope schema; the slot from dueDigestSlots feeds the triage item',()=>{
 proactiveEnvelopeSchema.parse({v:1,kind:'suggestion',source:{type:'deadline',id:'x'},admission:'gated',urgency:'normal'})
 const settings:PersonalSettings={discovery_enabled:true,discovery_interval_minutes:30,proactive_daily_cap:5,timezone:SH}
 const [s]=dueDigestSlots(settings,new Date('2026-12-06T00:31:00Z'),[])
 assert.equal(s!.local_date,'2026-12-06')
 feedItemSchema.parse(deadlineFeedItem([cand({})],s!,new Date('2026-12-06T00:31:00Z'),'a'))
})

test('a slot waits for its sources at most SOURCES_HOLD_MS after its time',()=>{
 assert.equal(SOURCES_HOLD_MS,5*60*1000)
 const s=slot(),at=(ms:number)=>new Date(Date.parse(s.scheduled_at)+ms)
 assert.equal(sourcesHoldOver(s,at(0)),false)
 assert.equal(sourcesHoldOver(s,at(SOURCES_HOLD_MS-1)),false)
 assert.equal(sourcesHoldOver(s,at(SOURCES_HOLD_MS)),true)
})
