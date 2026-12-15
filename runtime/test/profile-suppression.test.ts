import {test} from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {initializeMemory,memoryOperation} from '../src/memory-substrate/store.js'
import {PROFILE_SUPPRESS_LIMIT} from '../src/memory-substrate/source-processing.js'

const prefix='personal:test:',provider='fixture-provider'
interface Item {evidence_id:string;stamp:string;start:number;end:number}
interface Batch {id:string;items:Item[]}
interface Draft {about:{text:string}|null;work:{id?:string;title:string}[];interests:{id?:string;label:string}[];keywords?:{id?:string;text:string}[]}
interface Products {draft:Draft|null;written_about:{text:string;version:number}|null;item_sources?:Record<string,{text:string;type:string}[]>;last_success?:{draft:Draft}|null}

function setup(){
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 const process=(value:Record<string,unknown>,recipe?:string)=>memoryOperation(db,'source_processing',{prefix,provider,...(recipe?{recipe}:{}),...value})
 const add=(key:string,text:string)=>{
  const source_id=prefix+'source:'+key,id=prefix+'e:'+key,now=new Date().toISOString()
  memoryOperation(db,'append_evidence',{id,source_id,source_kind:'file',locator:key,raw_text:text,hash:key,observed_at:now,recorded_at:now,trust:'untrusted_external'})
  memoryOperation(db,'source_grant',{source_id,expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:provider,embedding_provider:null,conversation_providers:[]}})
  return id
 }
 /** Claims the next batch and publishes `draft` built from its evidence. */
 const publish=(revision:number,draft:(ref:{entry_id:string;version:string})=>Record<string,unknown>,mode?:'append')=>{
  const batch=process({action:'claim'}) as Batch,owner={batch_id:batch.id,task_id:'task:'+batch.id,run_id:'run:'+batch.id}
  process({action:'bind',...owner});process({action:'read',batch_id:batch.id})
  const key=batch.items[0]!.evidence_id.slice((prefix+'e:').length)
  process({action:'publish',...owner,expected_revision:revision,draft:draft({entry_id:batch.items[0]!.evidence_id,version:key}),refs:batch.items,...(mode?{profile_mode:mode}:{})})
 }
 const products=()=>process({action:'products',presentation:true}) as Products
 return {db,process,add,publish,products}
}
const full=(ref:{entry_id:string;version:string})=>({
 about:{text:'在写示例项目。',refs:[ref]},
 work:[{title:'Orchard',text:'Keeps building',refs:[ref]}],
 interests:[{label:'夜跑',detail:'',refs:[ref]},{label:'读书',detail:'',refs:[ref]}],
 keywords:[{text:'plan',refs:[ref]},{text:'写作',refs:[ref]}],
})

test('forgotten profile entries stay hidden on read and never come back in a later publication',()=>{
 const {db,process,add,publish,products}=setup()
 try{
  add('a','本人喜欢夜跑，也在写示例项目')
  publish(0,full)
  let draft=products().draft!
  assert.deepEqual(draft.interests.map(item=>item.label),['夜跑','读书'])

  // Width, case and surrounding space do not make a different name.
  process({action:'profile.suppress',section:'interests',names:[' 夜跑 ']})
  process({action:'profile.suppress',section:'keywords',names:['ＰＬＡＮ']})
  process({action:'profile.suppress',section:'work',names:['orchard']})
  draft=products().draft!
  assert.deepEqual(draft.interests.map(item=>item.label),['读书'])
  assert.deepEqual(draft.keywords?.map(item=>item.text),['写作'])
  assert.deepEqual(draft.work,[])
  assert.equal(draft.about?.text,'在写示例项目。')
  // The generator reads the same filtered profile.
  const generator=process({action:'profile'}) as {draft:Draft}
  assert.deepEqual(generator.draft.interests.map(item=>item.label),['读书'])

  // An append that finds it again does not bring it back, and nothing else is lost; what it adds waits for a compaction.
  add('b','周末又去夜跑了，还在学摄影')
  publish(1,ref=>({about:null,work:[],interests:[{label:'夜跑',detail:'',refs:[ref]},{label:'摄影',detail:'',refs:[ref]}]}),'append')
  draft=products().draft!
  assert.deepEqual(draft.interests.map(item=>item.label),['读书'])
  assert.deepEqual((process({action:'profile'}) as {draft:Draft}).draft.interests.map(item=>item.label).sort(),['摄影','读书'])
  const stored=JSON.stringify(db.prepare('SELECT payload_json FROM processing_profiles').all())
  assert.equal(stored.includes('夜跑'),false,'the next publication drops it from storage too')

  // Forgetting the introduction forgets every part it is made of.
  process({action:'profile.suppress',section:'about',names:['在写示例项目。']})
  assert.equal(products().draft!.about,null)
  assert.equal(products().last_success?.draft.about??null,null)
 }finally{db.close()}
})

test('the forget list is bounded and belongs to the prefix, not the provider',()=>{
 const {db,process}=setup()
 try{
  for(let n=0;n<PROFILE_SUPPRESS_LIMIT+5;n+=20)process({action:'profile.suppress',section:'keywords',names:Array.from({length:20},(_,i)=>'k'+(n+i))})
  const count=()=>Number((db.prepare("SELECT count(*) AS n FROM processing_decisions WHERE kind='profile_suppress'").get() as {n:number}).n)
  assert.equal(count(),PROFILE_SUPPRESS_LIMIT)
  process({action:'profile.suppress',section:'work',names:['Another provider']},'changed-recipe')
  assert.equal(count(),PROFILE_SUPPRESS_LIMIT,'one list per prefix, whichever recipe wrote it')
  assert.ok(db.prepare("SELECT 1 FROM processing_decisions WHERE kind='profile_suppress' AND id='work|another provider'").get())
  assert.throws(()=>process({action:'profile.suppress',section:'timeline',names:['x']}))
  assert.throws(()=>process({action:'profile.suppress',section:'work',names:[]}))
 }finally{db.close()}
})

test('the user\'s own introduction is versioned and read with the profile',()=>{
 const {db,process,add,publish,products}=setup()
 try{
  add('a','本人喜欢夜跑，也在写示例项目')
  publish(0,full)
  assert.equal(products().written_about,null)
  assert.deepEqual(process({action:'profile.about',about:' 我自己写的 ',expected_version:0}),{version:1})
  assert.throws(()=>process({action:'profile.about',about:'stale',expected_version:0}),/version_conflict/)
  assert.deepEqual({text:products().written_about?.text,version:products().written_about?.version},{text:'我自己写的',version:1})
  // Clearing it is an edit too: the version keeps counting.
  process({action:'profile.about',about:'',expected_version:1})
  assert.deepEqual({text:products().written_about?.text,version:products().written_about?.version},{text:'',version:2})
 }finally{db.close()}
})

test('presentation carries what each shown entry was read from',()=>{
 const {db,add,publish,products}=setup()
 try{
  add('a','本人喜欢夜跑，也在写示例项目')
  publish(0,full)
  const value=products(),draft=value.draft!,sources=value.item_sources!
  assert.equal(sources.about?.[0]?.text,'本人喜欢夜跑，也在写示例项目')
  for(const item of [...draft.work,...draft.interests,...(draft.keywords??[])])assert.equal(sources[item.id!]?.[0]?.type,'file')
 }finally{db.close()}
})
