import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readdirSync,readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {addressUser,displayContractJsonSchemas,legacyInterestParts,profileContract,profileEntryIds,TIMELINE_CARD_KINDS,TIMELINE_FACT_TONES,timelineCardContract,timelineFeedContract} from '../src/personal-agent/display-contract.js'
import {profileDraftSchema} from '../src/personal-agent/profile-warmup.js'
import {assignProfileIds} from '../src/personal-agent/profile-entries.js'
import {timelineReplySchema} from '../src/personal-agent/timeline-brief.js'

const root=resolve(import.meta.dirname,'../../../tests/fixtures/personal-agent/v1/contract')
const read=(path:string)=>JSON.parse(readFileSync(resolve(root,path),'utf8')) as unknown
/** Fixture names start with the contract they exercise: card-, feed- or profile-. */
const contractFor=(name:string)=>name.startsWith('card-')?timelineCardContract:name.startsWith('feed-')?timelineFeedContract:name.startsWith('profile-')?profileContract:undefined
const fixtures=(dir:'valid'|'invalid')=>readdirSync(resolve(root,dir)).filter(name=>name.endsWith('.json')).sort()

test('checked-in JSON Schemas match the Zod display contract',()=>{
 for(const [name,schema] of Object.entries(displayContractJsonSchemas()))assert.deepEqual(read(name),JSON.parse(JSON.stringify(schema)),`${name} drifted; run runtime/scripts/export-display-contract.mjs`)
})
test('every valid fixture satisfies its contract and every invalid one is rejected',()=>{
 const valid=fixtures('valid'),invalid=fixtures('invalid')
 assert.ok(valid.length>=11&&invalid.length>=7)
 for(const name of valid){const contract=contractFor(name);assert.ok(contract,name);const result=contract.safeParse(read('valid/'+name));assert.ok(result.success,`${name}: ${result.error?.message}`)}
 for(const name of invalid){const contract=contractFor(name);assert.ok(contract,name);assert.equal(contract.safeParse(read('invalid/'+name)).success,false,name)}
 for(const kind of TIMELINE_CARD_KINDS)assert.ok(valid.includes(`card-kind-${kind}.json`),kind)
})
test('the kind and tone palette covers exactly the contract enums',()=>{
 const palette=read('kind-tone-palette.json') as {kind:Record<string,{light:{accent:string};dark:{accent:string}}>;tone:Record<string,unknown>}
 assert.deepEqual(Object.keys(palette.kind).sort(),[...TIMELINE_CARD_KINDS].sort())
 assert.deepEqual(Object.keys(palette.tone).sort(),[...TIMELINE_FACT_TONES].sort())
 for(const value of Object.values(palette.kind))assert.match(value.light.accent+value.dark.accent,/^#[0-9a-f]{6}#[0-9a-f]{6}$/u)
})
test('profile drafts read structured and legacy interests and re-read their own output',()=>{
 const refs=[{entry_id:'e1',version:1}]
 const draft=profileDraftSchema.parse({about:null,work:[],interests:[{text:'主题甲：长期关注它的变化',refs},{text:'Short topic',refs},{label:'Planning',detail:'Keeps weekly plans',refs},{label:'Notes',refs}]})
 assert.deepEqual(draft.interests.map(({text,label,detail})=>({text,label,detail})),[
  {text:'主题甲：长期关注它的变化',label:'主题甲',detail:'长期关注它的变化'},
  {text:'Short topic',label:'Short topic',detail:''},
  {text:'Planning：Keeps weekly plans',label:'Planning',detail:'Keeps weekly plans'},
  {text:'Notes',label:'Notes',detail:''}])
 assert.deepEqual(profileDraftSchema.parse(JSON.parse(JSON.stringify(draft))),draft,'the stored superset parses back unchanged')
 assert.throws(()=>profileDraftSchema.parse({about:null,work:[],interests:[{detail:'no label',refs}]}))
 assert.throws(()=>profileDraftSchema.parse({about:null,work:[],interests:[{text:'x'.repeat(101),refs}]}),'the legacy one-line bound is unchanged')
 const long=legacyInterestParts('一个相当长的关注点描述，后面还有更多细节说明它为什么重要以及持续了多久')
 assert.equal(long.label,'一个相当长的关注点描述');assert.ok(long.detail.startsWith('一个相当长'))
})
test('profile entry ids are stable, keyed on the naming field and unique within a section',()=>{
 const [a,b,c]=profileEntryIds('i',['Planning',' planning ','Notes'])
 assert.match(a!,/^i_[0-9a-f]{12}$/u);assert.equal(b,a+'-2');assert.notEqual(c,a)
 assert.deepEqual(profileEntryIds('i',['Planning']),[a])
})
test('profile entry ids follow the vectors shared with the Dart client',()=>{
 const vectors=read('profile-entry-ids.json') as {prefixes:Record<string,string>;cases:{name:string;kind:'work'|'interests'|'keywords';names:string[];ids:string[]}[]}
 assert.ok(vectors.cases.length>=6)
 for(const item of vectors.cases){
  assert.deepEqual(profileEntryIds(vectors.prefixes[item.kind]!,item.names),item.ids,item.name)
  // Stored profiles assign ids through profile-entries with the same derivation.
  const field=item.kind==='work'?'title':item.kind==='interests'?'label':'text'
  const draft=assignProfileIds({work:[],interests:[],keywords:[],[item.kind]:item.names.map(name=>({[field]:name,text:name,detail:'',refs:[]}))} as never) as unknown as Record<string,{id:string}[]>
  assert.deepEqual(draft[item.kind]!.map(entry=>entry.id),item.ids,item.name)
 }
})
test('timeline replies accept the optional question and closing without requiring them',()=>{
 const card={kind:'insight',status_label:'',category:'Sample',title:'T',why_now:'W',facts:[{text:'F',quote:'q',ref:'e0'}],uncertainty:'',actions:[],refs:['e0']}
 assert.ok(timelineReplySchema.safeParse({cards:[card]}).success)
 assert.ok(timelineReplySchema.safeParse({cards:[{...card,question:{text:'Q?',options:[{label:'A'},{label:'B'}]},closing:'Done.'}]}).success)
 const malformed=timelineReplySchema.safeParse({cards:[{...card,question:{text:'Q?',options:[{label:'A'}]},closing:'x'.repeat(61)}]})
 assert.ok(malformed.success,'a malformed companion field never rejects its card');assert.equal(malformed.data.cards[0]!.question,undefined);assert.equal(malformed.data.cards[0]!.closing,undefined)
})
test('the contract strips unknown keys, rejects blank ids and nonexistent dates',()=>{
 const card=read('valid/card-mobile-minimal.json') as Record<string,unknown>
 const parsed=timelineCardContract.parse({...card,future_field:1})
 assert.equal('future_field' in parsed,false)
 assert.equal(timelineCardContract.safeParse({...card,observed_at:'2026-02-30T01:00:00Z'}).success,false)
 const profile=read('valid/profile-full.json') as {work:{id:string}[]}
 assert.equal(profileContract.safeParse({...profile,work:[{...profile.work[0],id:' \t '}]}).success,false)
 assert.equal(profileContract.parse({...profile,work:[{...profile.work[0],id:' w_1 '}]}).work[0]!.id,'w_1')
})

test('owner token takes the form of address, else 你, and leaves other text alone',()=>{
 const card={title:'{user}要在周五前回复评审',facts:[{text:'用户反馈集中在登录',quote:'{user}原文'}],n:3}
 assert.deepEqual(addressUser(card,' 小雨 '),{title:'小雨要在周五前回复评审',facts:[{text:'用户反馈集中在登录',quote:'小雨原文'}],n:3})
 assert.equal(addressUser('{user}这周在收尾',undefined),'你这周在收尾')
 assert.equal(addressUser('{user}这周在收尾',''),'你这周在收尾')
})
