import {test} from 'node:test'
import assert from 'node:assert/strict'
import {GatewayPersonalWriter,keywordShape} from '../src/model/personal-writer.js'
import type {ModelGateway} from '../src/model/model-gateway.js'
import {appendProfileEntries,assignProfileIds,mergeCompacted,normalizedEntryText,profileCompactionDue,visibleProfile,PROFILE_ENTRY_REFS,PROFILE_LIMITS,PROFILE_STORE_FACTOR} from '../src/personal-agent/profile-entries.js'
import {profileInterestSchema,type ProfileDraft,type ProfileInput} from '../src/personal-agent/profile-warmup.js'

test('a stored interest text is kept as is: ASCII colon, long unpunctuated text, and parsing twice never rewrite it',()=>{
 const r=[{entry_id:'a',version:1}]
 const colon=profileInterestSchema.parse({text:'Speech: codecs and models',refs:r})
 assert.equal(colon.text,'Speech: codecs and models');assert.ok(colon.label.length>0)
 const long='语音交互与边缘设备上的实时推理以及低功耗唤醒词检测和多语种识别'
 const unpunctuated=profileInterestSchema.parse({text:long,refs:r})
 assert.equal(unpunctuated.text,long,'a long text without punctuation is not truncated in the stored text')
 for(const value of [colon,unpunctuated,profileInterestSchema.parse({label:'Codecs',detail:'Reads codec papers.',refs:r})]){
  assert.deepEqual(profileInterestSchema.parse(value),value,'parsing a parsed interest is a fixed point')
 }
 assert.equal(profileInterestSchema.parse({label:'Codecs',detail:'Reads codec papers.',text:'Old one-line text',refs:r}).text,'Old one-line text','an existing text wins over the derived one')
})

const signal=new AbortController().signal
const profile=(value:ProfileDraft)=>value
const input=(id:string,content:string,observed_at='2026-10-10T09:00:00+08:00'):ProfileInput=>({id,version:1,content,origin:'stated',observed_at})
const gatewayOf=(reply:(request:{system:string;prompt:string})=>unknown,requests:{system:string;prompt:string;usage?:{operation?:string}}[]=[])=>({complete:(request:{system:string;prompt:string})=>{requests.push(request);return Promise.resolve({text:JSON.stringify(reply(request))})}}) as unknown as ModelGateway

test('observe is one call: it lists existing titles, scrubs credentials, drops invented refs and reports host dedup',async()=>{
 const requests:{system:string;prompt:string;usage?:{operation?:string}}[]=[]
 const gateway=gatewayOf(()=>({observations:[{kind:'work',relevance:'ongoing_work',text:'Develops Orchard',refs:['e0','not-supplied']},{kind:'work',relevance:'one_off_task',text:'Runs a check',refs:['e0']}],
  candidates:{work:[{title:'Orchard',text:'Keeps building Orchard.',refs:['e0']},{title:'Garden planner',text:'Plans a garden tool.',refs:['e0']},{title:'Ghost',text:'No source.',refs:['nope']}],
   interests:[{label:'Speech models',detail:'Reads about speech models.',refs:['e0']},{label:'speech  MODELS',detail:'Duplicate in one reply.',refs:['e0']}],
   keywords:[{text:'Web3',refs:['e0']},{text:'2026计划',refs:['e0']},{text:'v1.2',refs:['e0']}]}}),requests)
 const writer=new GatewayPersonalWriter({gateway,model:'fixture'})
 const existing:ProfileDraft={about:null,work:[{id:'w_1',title:'orchard',text:'Builds Orchard.',refs:[{entry_id:'old',version:1}]}],interests:[],keywords:[]}
 const result=await writer.observeProfile([input('m','I keep building Orchard\nExample!23Pass\ntskey-auth-abcdef0123456789ABCDEF')],signal,existing)
 assert.equal(requests.length,1,'one model call per batch')
 assert.doesNotMatch(requests[0]!.prompt,/Example!23Pass|tskey-auth-/)
 assert.deepEqual((JSON.parse(requests[0]!.prompt) as {existing:{work:string[]}}).existing.work,['orchard'],'the call sees existing titles, not bodies')
 assert.deepEqual(result.observations.map(item=>item.text),[],'an observation with an invented ref or a one-off task is not kept')
 assert.deepEqual(result.candidates.work.map(item=>item.title),['Garden planner'],'an existing title is deduplicated by the host; an unsupported candidate is dropped')
 assert.deepEqual(result.candidates.interests.map(item=>item.label),['Speech models'])
 assert.equal(result.candidates.interests[0]!.text,'Speech models：Reads about speech models.')
 assert.deepEqual(result.candidates.keywords.map(item=>item.text),['Web3'])
 assert.deepEqual(result.stats,{candidates:8,dedup_dropped:2})
 assert.match(requests[0]!.system,/只写画像里还没有的新条目/)
})

test('compaction merges stored entries: the earliest id and added_at, the union of refs, and the caps',async()=>{
 const previous:ProfileDraft={about:{text:'Old about',refs:[{entry_id:'a',version:1}]},
  work:[{id:'w_late',added_at:'2026-10-05T09:00:00+08:00',title:'Orchard app',text:'Builds it.',refs:[{entry_id:'a',version:1}]},{id:'w_early',added_at:'2026-10-01T09:00:00+08:00',title:'Orchard',text:'Started it.',refs:[{entry_id:'b',version:1}]},{id:'w_gone',added_at:'2026-09-01T09:00:00+08:00',title:'Retired',text:'Ended.',refs:[{entry_id:'b',version:1}]}],
  interests:[],keywords:[]}
 const many=Array.from({length:PROFILE_LIMITS.interests+3},(_,i)=>({label:'Topic '+i,detail:'',refs:['e0']}))
 const gateway=gatewayOf(()=>({about:{text:'You build Orchard; it may grow into a garden planner.',refs:[]},work:[{title:'Orchard',text:'Builds Orchard.',refs:['e0'],from:['w_late','w_early','unknown']},{title:'Invented',text:'Nothing cites it.',refs:['zz'],from:[]}],interests:many,keywords:[{text:'3D渲染',refs:['e0'],from:[]},{text:'B2B',refs:['e0'],from:[]}]}))
 const writer=new GatewayPersonalWriter({gateway,model:'fixture'})
 const started=Date.now()-1000;const {draft:compacted,stats}=await writer.compactProfile([input('c','I build Orchard and render 3D scenes for B2B clients.','2026-10-12T09:00:00+08:00')],signal,[],previous)
 const draft=compacted as ProfileDraft
 assert.equal(draft.work.length,1,'a stale entry is retired and an unsupported new one dropped')
 const work=draft.work[0]!
 assert.equal(work.id,'w_early','the merged entry keeps the earliest id');assert.equal(work.added_at,'2026-10-01T09:00:00+08:00')
 assert.deepEqual(work.refs.map(ref=>ref.entry_id).sort(),['a','b','c'],'references are the union')
 assert.equal(draft.interests.length,PROFILE_LIMITS.interests,'each kind converges to its cap')
 assert.ok(Date.parse(draft.interests[0]!.added_at!)>=started,'a new entry is dated by the compaction that first adds it, not by its sources')
 assert.deepEqual(draft.keywords?.map(item=>item.text),['3D渲染','B2B'])
 assert.ok(draft.about&&draft.about.refs.length>0,'about cites the entries it summarizes when the model gave none')
 assert.deepEqual(stats,{entries_before:3,entries_after:1+PROFILE_LIMITS.interests+2})
})

test('a compaction with nothing to work from returns an empty draft instead of calling the model',async()=>{
 let calls=0
 const writer=new GatewayPersonalWriter({gateway:gatewayOf(()=>{calls++;return {}}),model:'fixture'})
 const {draft}=await writer.compactProfile([],signal,[],null)
 assert.equal(calls,0);assert.deepEqual(draft,{about:null,work:[],interests:[]})
})

test('keyword shape accepts digits inside a word and rejects dates, versions, counts and status words',()=>{
 for(const ok of ['Web3','B2B','3D渲染','语音交互','K8s'])assert.equal(keywordShape(ok),true,ok)
 for(const bad of ['2026','2026计划','v1.2','1.0.3','3个项目','42','两周已完成','shipped','语音，交互','这是一个很长很长的句子不是关键词啊'])assert.equal(keywordShape(bad),false,bad)
})

const ref=(id:string)=>[{entry_id:id,version:1}]
const at=(day:number)=>`2026-10-${String(day).padStart(2,'0')}T09:00:00+08:00`
test('append never rewrites stored entries, deduplicates by name or by body with a shared source, and dates new entries by the append',()=>{
 const previous=assignProfileIds(profile({about:null,work:[{title:'Orchard',text:'Builds Orchard.',refs:ref('a'),added_at:at(1)}],interests:[{label:'Speech',detail:'Reads papers.',text:'Speech：Reads papers.',refs:ref('a'),added_at:at(1)}]}))
 const {draft,stats}=appendProfileEntries(previous,{work:[{title:' orchard ',text:'Different body.',refs:ref('b')},{title:'Planner',text:'builds orchard',refs:ref('a')},{title:'Release',text:'builds orchard',refs:ref('b')},{title:'Garden',text:'Plans a garden.',refs:ref('b')}],interests:[{label:'Codecs',detail:'',text:'Codecs',refs:ref('b')}],keywords:[{text:'Web3',refs:ref('b')}]},at(9))
 assert.deepEqual(draft.work[0],previous.work[0],'the stored entry is untouched')
 assert.deepEqual(draft.work.map(item=>item.title),['Orchard','Release','Garden'],'a body match from another source and title is a different entry')
 assert.equal(draft.work[2]!.added_at,at(9));assert.match(draft.work[2]!.id!,/^w_[0-9a-f]{12}$/)
 assert.deepEqual(draft.keywords?.map(item=>item.text),['Web3'])
 assert.deepEqual(stats,{candidates:6,dedup_dropped:2,appended:4,overflow:0})
})

test('append stops at the store bound and counts the overflow',()=>{
 const full=assignProfileIds(profile({about:null,work:Array.from({length:PROFILE_LIMITS.work*PROFILE_STORE_FACTOR},(_,i)=>({title:'W'+i,text:'t'+i,refs:ref('a')})),interests:[]}))
 const {stats}=appendProfileEntries(full,{work:[{title:'New',text:'new',refs:ref('b')}],interests:[]},undefined)
 assert.deepEqual(stats,{candidates:1,dedup_dropped:0,appended:0,overflow:1})
})

test('persistent ids survive reorder and deleting a same-name item, and a duplicated stored id is reassigned once',()=>{
 const first=assignProfileIds(profile({about:null,work:[{title:'Orchard',text:'one',refs:ref('a')},{title:'Orchard',text:'two',refs:ref('b')},{title:'Garden',text:'three',refs:ref('c')}],interests:[]}))
 const ids=first.work.map(item=>item.id!)
 assert.equal(new Set(ids).size,3,'same-name entries get distinct ids');assert.equal(ids[1],ids[0]+'-2')
 const reordered=assignProfileIds({...first,work:[first.work[2]!,first.work[1]!,first.work[0]!]})
 assert.deepEqual(reordered.work.map(item=>item.id),[ids[2],ids[1],ids[0]],'reordering never recomputes ids')
 const deleted=assignProfileIds({...first,work:[first.work[1]!,first.work[2]!]})
 assert.deepEqual(deleted.work.map(item=>item.id),[ids[1],ids[2]],'deleting the first same-name item keeps the second id')
 const duplicated=assignProfileIds(profile({about:null,work:[{id:'w_x',title:'A',text:'a',refs:ref('a')},{id:'w_x',title:'B',text:'b',refs:ref('b')}],interests:[{id:'w_x',label:'C',detail:'',text:'C',refs:ref('c')}]}))
 assert.equal(duplicated.work[0]!.id,'w_x');assert.notEqual(duplicated.work[1]!.id,'w_x');assert.notEqual(duplicated.interests[0]!.id,'w_x')
 assert.equal(new Set([...duplicated.work,...duplicated.interests].map(item=>item.id)).size,3)
 assert.deepEqual(assignProfileIds(duplicated),duplicated,'assignment is stable once unique')
})

test('between compactions the visible profile is the newest cap entries by added_at, in stored order',()=>{
 const work=Array.from({length:PROFILE_LIMITS.work+2},(_,i)=>({id:'w'+i,title:'W'+i,text:'t',refs:ref('a'),added_at:at(10-i)}))
 const visible=visibleProfile({about:null,work,interests:[]})
 assert.deepEqual(visible.work.map(item=>item.id),work.slice(0,PROFILE_LIMITS.work).map(item=>item.id))
 const undated=visibleProfile({about:null,work:[...work.slice(0,PROFILE_LIMITS.work),{id:'old',title:'Old',text:'t',refs:ref('a')}],interests:[]})
 assert.equal(undated.work.some(item=>item.id==='old'),false,'an entry without a known time counts as oldest')
})

test('compaction triggers: first, rebuild, manual, oversize, and at most once per local day after appends',()=>{
 const draft={about:null,work:[],interests:[]}
 const base={draft,generation_current:true,manual:false,compacted_day:'2026-11-22',appended_since:0,local_day:'2026-11-23'}
 assert.equal(profileCompactionDue({...base,draft:null}),'first')
 assert.equal(profileCompactionDue({...base,generation_current:false}),'rebuild')
 assert.equal(profileCompactionDue({...base,manual:true}),'manual')
 assert.equal(profileCompactionDue({...base,appended_since:1,draft:{...draft,work:Array.from({length:PROFILE_LIMITS.work*2+1},(_,i)=>({title:'W'+i,text:'t',refs:ref('a')}))}}),'oversize')
 assert.equal(profileCompactionDue({...base,compacted_day:'2026-11-23',draft:{...draft,work:Array.from({length:PROFILE_LIMITS.work*2+1},(_,i)=>({title:'W'+i,text:'t',refs:ref('a')}))}}),null,'a compaction that could not shrink is not retried until something is appended')
 assert.equal(profileCompactionDue({...base,appended_since:2}),'daily')
 assert.equal(profileCompactionDue({...base,appended_since:2,compacted_day:'2026-11-23'}),null,'already compacted today')
 assert.equal(profileCompactionDue(base),null,'nothing appended since the last compaction')
})

test('a build with a backlog appends first and compacts once it is drained, unless a kind reached the store bound',()=>{
 const work=(n:number)=>Array.from({length:n},(_,i)=>({title:'W'+i,text:'t',refs:ref('a')}))
 const base={draft:{about:null,work:work(PROFILE_LIMITS.work*2+1),interests:[]},generation_current:true,manual:false,compacted_day:'2026-11-23',appended_since:3,local_day:'2026-11-23'}
 assert.equal(profileCompactionDue({...base,backlog:true}),null,'more source events follow: keep appending')
 assert.equal(profileCompactionDue({...base,backlog:false}),'oversize','the backlog is drained: one compaction over everything')
 assert.equal(profileCompactionDue({...base,backlog:true,draft:{...base.draft,work:work(PROFILE_LIMITS.work*PROFILE_STORE_FACTOR)}}),'oversize','a full store compacts so nothing overflows')
})

test('dedup keeps symbols that carry meaning inside a word: C, C++ and C#, .NET and NET stay distinct',()=>{
 // The loose body key keeps meaningful symbols too.
 for(const [a,b] of [['C','C++'],['C','C#'],['C++','C#'],['.NET','NET'],['Node.js','Nodejs']] as const)assert.notEqual(normalizedEntryText(a),normalizedEntryText(b),a+' vs '+b)
 for(const [a,b] of [['Ｃ＋＋','c++'],['产品设计！','产品设计'],['  Web3 ','web3'],['维护发布流程。','维护发布流程']] as const)assert.equal(normalizedEntryText(a),normalizedEntryText(b),a+' vs '+b)
 // Names dedup by the full id key (case and width fold, every symbol stays), the same rule as the mobile client.
 const {draft}=appendProfileEntries(profile({about:null,work:[],interests:[{id:'i_p',label:'产品设计',detail:'',text:'产品设计',refs:ref('a')}],keywords:[{id:'k_c',text:'C',refs:ref('a')}]}),{work:[],interests:[{label:'产品设计！',detail:'',text:'产品设计！',refs:ref('b')}],keywords:[{text:'C++',refs:ref('b')},{text:'C#',refs:ref('b')},{text:'.NET',refs:ref('b')},{text:'c++',refs:ref('b')},{text:'Ｃ＋＋',refs:ref('b')},{text:'c',refs:ref('b')}]},at(9))
 assert.deepEqual(draft.keywords?.map(item=>item.text),['C','C++','C#','.NET'])
 assert.deepEqual(draft.interests.map(item=>item.label),['产品设计','产品设计！'])
})

test('a merge whose complete references cannot be kept leaves the stored entries as they are',()=>{
 const many=(prefix:string)=>Array.from({length:PROFILE_ENTRY_REFS/2+1},(_,i)=>({entry_id:prefix+i,version:1}))
 const previous=[{id:'w_a',title:'A',text:'a',refs:many('a'),added_at:at(1)},{id:'w_b',title:'B',text:'b',refs:many('b'),added_at:at(2)}]
 const merged=mergeCompacted('work',previous,[{title:'AB',text:'ab',refs:[],from:['w_a','w_b']}],at(9))
 assert.deepEqual(merged.map(item=>item.id),['w_a','w_b'],'the union would exceed the bound, so nothing is merged')
 const fits=mergeCompacted('work',previous.map(item=>({...item,refs:item.refs.slice(0,3)})),[{title:'AB',text:'ab',refs:[],from:['w_a','w_b']}],at(9))
 assert.equal(fits.length,1);assert.equal(fits[0]!.refs.length,6,'every reference is kept');assert.equal(fits[0]!.added_at,at(1))
})

test('a compaction that leaves a section out keeps it; only an explicit [] retires it',async()=>{
 const previous:ProfileDraft={about:{text:'Old about',refs:[{entry_id:'a',version:1}]},work:[{id:'w_keep',added_at:at(1),title:'Orchard',text:'Builds it.',refs:[{entry_id:'a',version:1}]}],interests:[{id:'i_keep',added_at:at(1),label:'Speech',detail:'',text:'Speech',refs:[{entry_id:'a',version:1}]}],keywords:[]}
 const onlyAbout=new GatewayPersonalWriter({gateway:gatewayOf(()=>({about:{text:'You build Orchard.',refs:['e0']}})),model:'fixture'})
 const kept=(await onlyAbout.compactProfile([input('c','I build Orchard.')],signal,[],previous)).draft as ProfileDraft
 assert.equal(kept.about?.text,'You build Orchard.');assert.deepEqual(kept.work.map(item=>item.id),['w_keep']);assert.deepEqual(kept.interests.map(item=>item.id),['i_keep'])
 const retired=new GatewayPersonalWriter({gateway:gatewayOf(()=>({work:[],interests:[],keywords:[]})),model:'fixture'})
 const cleared=(await retired.compactProfile([input('c','I build Orchard.')],signal,[],previous)).draft as ProfileDraft
 assert.equal(cleared.about?.text,'Old about','a missing about is kept');assert.deepEqual(cleared.work,[]);assert.deepEqual(cleared.interests,[])
})

test('a style observation cites only the user own words, and an unknown kind drops one observation, not the batch',async()=>{
 const im=(id:string,relation:'self'|'participant'):ProfileInput=>({...input(id,relation==='self'?'Try it small first, then scale':'Have a look at this plan'),source:{project:'IM',document:'chat',kind:'im',relation}})
 const writer=new GatewayPersonalWriter({gateway:gatewayOf(()=>({observations:[
  {kind:'style',relevance:'repeated_pattern',text:'Tries things small before scaling',refs:['e0','e2']},
  {kind:'style',relevance:'repeated_pattern',text:'Follows the plans others send',refs:['e0','e1']},
  {kind:'mood',relevance:'identity',text:'Not a kind',refs:['e0']},
  {kind:'work',relevance:'ongoing_work',text:'Builds Orchard',refs:['e0']},
 ],candidates:{work:[],interests:[],keywords:[]}})),model:'fixture'})
 const result=await writer.observeProfile([im('own1','self'),im('other','participant'),im('own2','self')],signal,null)
 assert.deepEqual(result.observations.map(item=>item.text),['Tries things small before scaling','Builds Orchard'])
})
