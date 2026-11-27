import {test} from 'node:test';
import assert from 'node:assert/strict';
import type {PersonalAgentHost} from '../src/personal-agent/host.js';
import {displaySnapshot,PROFILE_PRIVATE_BYTES} from '../src/space-host/projection.js';
import {profileContract,profileEntryIds,timelineCardContract,timelineFeedContract} from '../src/personal-agent/display-contract.js';

const portrait=(text:string)=>({about:{text,refs:[{entry_id:'private-source',version:1}]},work:[{title:'Current work',text:'Work summary',refs:[{entry_id:'private-work',version:1}]}],interests:[{text:'Interest',refs:[{entry_id:'private-interest',version:1}]}]});
function project(profile:{about:string;version:number},preparation:Record<string,unknown>,extra:Record<string,unknown>={}){
 const host={options:{memory:()=>undefined},snapshot:()=>({revision:1,profile_preparation:{status:'ready',...preparation},timeline:{cards:[]},feed:[],...extra}),life:{snapshot:()=>({profile,goals:[],todos:[],ideas:[]})},notifications:{display:()=>[]},spaceChatMessages:()=>[]} as unknown as PersonalAgentHost;
 return displaySnapshot(host);
}
/** The structured profile as the display contract defines it: `interest_items` in the contract's `interests` slot. */
const contractView=(value:NonNullable<ReturnType<typeof project>['profile_presentation']>)=>{const {source:_source,interests:_lines,interest_items,about_author:_author,about_version:_version,...rest}=value;return {...rest,interests:interest_items}}
test('profile presentation uses the current portrait and keeps the legacy profile field readable',()=>{
 const original={about:'',version:0},snapshot=project(original,{draft:portrait('Current portrait'),last_success:{draft:portrait('Old portrait')}});
 assert.equal(snapshot.profile,original);
 assert.deepEqual(snapshot.profile_presentation,{about_author:'nova',about:'Current portrait',work:[{id:profileEntryIds('w',['Current work'])[0]!,title:'Current work',text:'Work summary'}],interests:['Interest'],interest_items:[{id:profileEntryIds('i',['Interest'])[0]!,label:'Interest',detail:''}],keywords:[],source:'current'});
 assert.ok(profileContract.safeParse(contractView(snapshot.profile_presentation)).success);
 assert.equal(JSON.stringify(snapshot).includes('private-'),false);
 assert.equal(JSON.stringify(snapshot).includes('refs'),false);
});
test('a parent-commit reader that keeps only string interests still sees every interest',()=>{
 // The parent commit read `interests` as strings and filtered out anything else; objects there would count as zero.
 const value=project({about:'',version:0},{draft:{...portrait('About'),interests:[{label:'Planning',detail:'weekly plans',refs:[{entry_id:'private-interest',version:1}]},{text:'Legacy one-liner',refs:[{entry_id:'private-interest',version:1}]}]}}).profile_presentation!
 const parentReading=(value.interests as unknown[]).filter((item):item is string=>typeof item==='string'&&item.trim().length>0).map(item=>item.slice(0,100))
 assert.deepEqual(parentReading,['Planning：weekly plans','Legacy one-liner'])
 assert.equal(value.interest_items.length,2)
});
test('a hand-written introduction no longer overrides the portrait; it only shows before a portrait exists',()=>{
 const legacy={about:'Manual introduction',version:2}
 const withPortrait=project(legacy,{draft:portrait('Current portrait'),last_success:{draft:portrait('Old portrait')}})
 assert.equal(withPortrait.profile,legacy,'the old field stays readable');assert.equal(withPortrait.profile_presentation?.about,'Current portrait');assert.equal(withPortrait.profile_presentation?.source,'current')
 const before=project(legacy,{draft:null})
 assert.deepEqual(before.profile_presentation,{about_author:'you',about:'Manual introduction',work:[],interests:[],interest_items:[],keywords:[],source:'empty'})
});
test('a stale successful portrait remains readable while an unavailable update has no current draft',()=>{
 const snapshot=project({about:'',version:0},{status:'failed',draft:null,last_success:{draft:portrait('Last good portrait'),sources:[{id:'private-source',label:'Private source'}]}});
 assert.equal(snapshot.profile_presentation?.about,'Last good portrait');
 assert.equal(snapshot.profile_presentation?.source,'last_success');
 assert.equal(JSON.stringify(snapshot).includes('private-'),false);
 assert.deepEqual(project({about:'',version:0},{draft:null}).profile_presentation,{about:'',work:[],interests:[],interest_items:[],keywords:[],source:'empty'});
});
test('profile presentation bounds every text and collection without copying extra inferred fields',()=>{
 const draft={about:{text:'a'.repeat(6000),refs:['secret']},work:Array.from({length:10},()=>({title:'t'.repeat(100),text:'w'.repeat(1000),private:'secret'})),interests:Array.from({length:12},()=>({text:'i'.repeat(200),private:'secret'})),private:'secret'};
 const value=project({about:'',version:0},{draft}).profile_presentation!;
 assert.equal(value.about.length,5000);assert.equal(value.work.length,6);assert.equal(value.work[0]!.title.length,80);assert.equal(value.work[0]!.text.length,500);assert.equal(value.interests.length,8);assert.equal(value.interests[0]!.length,100);assert.equal(value.interest_items[0]!.label.length,24);assert.equal(value.interest_items[0]!.detail.length,120);assert.equal(JSON.stringify(value).includes('secret'),false);
});


test('shared mobile pages receive real timeline structure and conversation metadata without private sources or execution paths',()=>{
 const host={options:{memory:()=>undefined},snapshot:()=>({revision:1,profile_preparation:{status:'idle'},timeline:{updated_at:'2026-11-01T07:00:00Z',cards:[{id:'card',title:'A real progress card',kind:'progress',version:'v1',category:'Project',status_label:'In progress',why_now:'A new milestone',facts:[{label:'Progress',tone:'positive',text:'Done',quote:'PRIVATE_QUOTE',ref:'PRIVATE_REF'}],next_steps:[{title:'Review',detail:'Check output'}],actions:[{label:'Ask about it',kind:'discuss',prompt:'PRIVATE_PROMPT'},{label:'Bad',kind:'execute'}],time:{anchor_date:'2026-11-01',artifact_scope:'PRIVATE_SCOPE'},sources:['PRIVATE_SOURCE']}]},conversations:{items:[{id:'chat:1',kind:'chat',title:'Saved task',last_message:'Latest reply',created_at:'2026-11-01T07:00:00Z',updated_at:'2026-11-01T07:01:00Z',mode:'chat',build:{status:'paused',project:'PRIVATE_PATH',approval:{preview:'PRIVATE_COMMAND'}}}]},feed:[]}),life:{snapshot:()=>({profile:{about:'',version:0},goals:[],todos:[],ideas:[]})},notifications:{display:()=>[]},spaceChatMessages:()=>[]} as unknown as PersonalAgentHost;
 const value=displaySnapshot(host);
 assert.deepEqual(value.timeline_entries?.[0],{key:'card',kind:'timeline',text:'A real progress card',observed_at:'2026-11-01T07:00:00Z',time:{anchor_date:'2026-11-01'},evidence_ids:[],brief:{kind:'progress',title:'A real progress card',category:'Project',status_label:'In progress',facts:[{label:'Progress',tone:'positive',text:'Done'}],why_now:'A new milestone',next_steps:[{title:'Review',detail:'Check output'}],people:[],actions:[{label:'Ask about it',kind:'discuss'}],uncertainty:''}});
 assert.deepEqual(value.timeline_available_evidence_ids,[]);
 assert.equal(value.conversations?.[0]?.preview,'Latest reply');assert.equal(value.conversations?.[0]?.build_status,'paused');
 assert.equal(JSON.stringify(value).includes('PRIVATE_'),false);
});

test('shared timeline entries carry each card\'s historical and sources_available state, and omit it when the host has none',()=>{
 const base={kind:'progress',version:'v1',category:'Project',status_label:'',why_now:'A milestone',facts:[{text:'Done'}],next_steps:[],time:{anchor_date:'2026-11-01'}}
 const host={options:{memory:()=>undefined},snapshot:()=>({revision:1,profile_preparation:{status:'idle'},timeline:{updated_at:'2026-11-01T07:00:00Z',cards:[
  {...base,id:'archived',title:'Archived card',historical:true,sources_available:true},
  {...base,id:'withdrawn',title:'Withdrawn card',historical:false,sources_available:false},
  {...base,id:'plain',title:'Plain card',historical:'yes'},
 ]},conversations:{items:[]},feed:[]}),life:{snapshot:()=>({profile:{about:'',version:0},goals:[],todos:[],ideas:[]})},notifications:{display:()=>[]},spaceChatMessages:()=>[]} as unknown as PersonalAgentHost
 const briefs=new Map((displaySnapshot(host).timeline_entries as {key:string;brief:Record<string,unknown>}[]).map(entry=>[entry.key,entry.brief]))
 assert.equal(briefs.get('archived')!.historical,true);assert.equal(briefs.get('archived')!.sources_available,true)
 assert.equal(briefs.get('withdrawn')!.historical,false);assert.equal(briefs.get('withdrawn')!.sources_available,false)
 assert.ok(!('historical' in briefs.get('plain')!)&&!('sources_available' in briefs.get('plain')!),'a malformed or missing state is left out, never guessed')
});

test('timeline projection normalizes legacy future placement and carries temporal kind and basis',()=>{
 for(const kind of ['scheduled','deadline'] as const){
  const planned=kind==='scheduled'?'2026-12-11':'2026-11-24'
  const time={kind,anchor_basis:kind,anchor_date:planned,occurred_on:null,started_on:null,due_on:kind==='deadline'?planned:null,scheduled_on:kind==='scheduled'?planned:null,last_reported_on:'2026-10-28',evidence_from:'2026-10-28',evidence_to:'2026-10-28',as_of:'2026-11-02'}
  const host={options:{memory:()=>undefined},snapshot:()=>({revision:1,profile_preparation:{status:'idle'},timeline:{cards:[{id:'legacy',time}]},feed:[]}),life:{snapshot:()=>({profile:{about:'',version:0},goals:[],todos:[],ideas:[]})},notifications:{display:()=>[]},spaceChatMessages:()=>[]} as unknown as PersonalAgentHost
  const value=displaySnapshot(host)
  assert.equal(value.timeline[0]?.date,'2026-10-28')
  assert.deepEqual(value.timeline_entries?.[0]?.time,{...time,anchor_date:'2026-10-28',anchor_basis:'reported'})
  assert.equal(time.anchor_date,planned,'projection must not mutate saved history')
 }
})

const fullTime=(day:string)=>({kind:'event',anchor_date:day,anchor_basis:'occurred',occurred_on:day,started_on:null,due_on:null,scheduled_on:null,last_reported_on:day,evidence_from:day,evidence_to:day,as_of:'2026-03-11'})
const source=(at:string)=>({evidence_id:'PRIVATE_EVIDENCE',type:'im',observed_at:at})
test('timeline entries carry kind, people, companion fields and their own newest source time, and satisfy the display contract',()=>{
 const cards=[
  {id:'a',kind:'attention',title:'Sample review waits',category:'Sample',status_label:'Waiting',why_now:'Asked today',facts:[{label:'Ask',tone:'risk',text:'A reply is due',quote:'PRIVATE_QUOTE',ref:'PRIVATE_REF'}],next_steps:[],uncertainty:'Owner unclear',actions:[],people:[{name:'Alex',quote:'PRIVATE_QUOTE',ref:'PRIVATE_REF'},{name:'Alex',quote:'PRIVATE_QUOTE',ref:'PRIVATE_REF'},{name:'Sam',quote:'PRIVATE_QUOTE',ref:'PRIVATE_REF'}],question:{text:'Who owns it?',options:[{label:'Me'},{label:'Alex'}]},closing:'Wrapped up.',time:fullTime('2026-03-10'),sources:[source('2026-03-09T08:00:00Z'),source('2026-03-10T06:30:00+08:00'),source('not a time')]},
  {id:'b',title:'Legacy card without kind',category:'',status_label:'',why_now:'Seen again',facts:[{text:'Recurring'}],next_steps:[],uncertainty:'',question:{text:'One option only',options:[{label:'A'}]},closing:'x'.repeat(61),time:fullTime('2026-03-08'),sources:[source('2026-03-08T01:00:00Z')]},
  {id:'c',kind:'progress',title:'No sources',category:'Sample',status_label:'',why_now:'Moved on',facts:[{text:'Step two'}],next_steps:[],uncertainty:'',time:fullTime('2026-03-07')},
 ]
 const host={options:{memory:()=>undefined},snapshot:()=>({revision:1,profile_preparation:{status:'idle'},timeline:{updated_at:'2026-03-11T00:00:00Z',opening:'A calm week with one open review.',cards},feed:[]}),life:{snapshot:()=>({profile:{about:'',version:0},goals:[],todos:[],ideas:[]})},notifications:{display:()=>[]},spaceChatMessages:()=>[]} as unknown as PersonalAgentHost
 const value=displaySnapshot(host),entries=value.timeline_entries as {observed_at:string;time:unknown;brief:Record<string,unknown>}[]
 assert.deepEqual(entries.map(entry=>entry.observed_at),['2026-03-10T06:30:00+08:00','2026-03-08T01:00:00Z','2026-03-11T00:00:00Z'],'each card uses its newest real source time; only a card without one falls back')
 assert.notEqual(new Set(entries.map(entry=>entry.observed_at)).size,1)
 assert.deepEqual(entries.map(entry=>entry.brief.kind),['attention','insight','progress'])
 assert.deepEqual(entries[0]!.brief.people,[{name:'Alex'},{name:'Sam'}])
 assert.deepEqual(entries[0]!.brief.question,{text:'Who owns it?',options:[{label:'Me'},{label:'Alex'}]});assert.equal(entries[0]!.brief.closing,'Wrapped up.')
 assert.equal('question' in entries[1]!.brief,false,'an out-of-contract question is left out');assert.equal('closing' in entries[1]!.brief,false)
 assert.equal('question' in entries[2]!.brief,false)
 assert.equal(value.timeline_opening,'A calm week with one open review.')
 const contractCards=entries.map(entry=>({...entry.brief,time:entry.time,observed_at:entry.observed_at}))
 for(const card of contractCards){const result=timelineCardContract.safeParse(card);assert.ok(result.success,result.error?.message)}
 assert.ok(timelineFeedContract.safeParse({opening:value.timeline_opening,cards:contractCards}).success)
 assert.equal(JSON.stringify(value).includes('PRIVATE_'),false)
})
test('an out-of-contract opening is left out of the snapshot',()=>{
 for(const opening of ['x'.repeat(81),'',7]){
  const host={options:{memory:()=>undefined},snapshot:()=>({revision:1,profile_preparation:{status:'idle'},timeline:{opening,cards:[]},feed:[]}),life:{snapshot:()=>({profile:{about:'',version:0},goals:[],todos:[],ideas:[]})},notifications:{display:()=>[]},spaceChatMessages:()=>[]} as unknown as PersonalAgentHost
  assert.equal('timeline_opening' in displaySnapshot(host),false)
 }
})
test('profile presentation adds keywords, structured interests, stable ids and only known added_at times',()=>{
 const refs=[{entry_id:'private-source',version:1}]
 const draft={about:{text:'About',refs},work:[{title:'Report',text:'Drafting',refs,added_at:'2026-03-02T08:00:00Z'}],interests:[{text:'Planning：weekly plans',label:'Planning',detail:'weekly plans',refs,added_at:'not a time'},{text:'Legacy one-liner',refs}],keywords:[{text:'Reports',refs,id:'   ',added_at:'2026-03-09T12:00:00+08:00'},{text:'B2B',refs,id:' k_stored '},{text:'x',refs}]}
 const first=project({about:'',version:0},{draft}).profile_presentation!,second=project({about:'',version:0},{draft}).profile_presentation!
 assert.deepEqual(first,second,'ids are deterministic')
 assert.deepEqual(first.work[0],{id:profileEntryIds('w',['Report'])[0]!,title:'Report',text:'Drafting',added_at:'2026-03-02T08:00:00Z'})
 assert.deepEqual(first.interest_items,[{id:profileEntryIds('i',['Planning','Legacy one-liner'])[0]!,label:'Planning',detail:'weekly plans'},{id:profileEntryIds('i',['Planning','Legacy one-liner'])[1]!,label:'Legacy one-liner',detail:''}])
 assert.deepEqual(first.interests,['Planning：weekly plans','Legacy one-liner'],'the stored one-line text is kept as is')
 assert.deepEqual(first.keywords.map(item=>[item.id,item.text,item.added_at]),[[profileEntryIds('k',['Reports','B2B'])[0]!,'Reports','2026-03-09T12:00:00+08:00'],['k_stored','B2B',undefined]])
 // A whitespace-only stored id falls back to the derived one; a padded one is trimmed.
 assert.equal('added_at' in first.keywords[1]!,false,'an unknown time is omitted, never replaced with now')
 const result=profileContract.safeParse(contractView(first));assert.ok(result.success,result.error?.message)
 assert.equal(JSON.stringify(first).includes('private-'),false)
})
test('card observed_at prefers the stored generation time, validates each fallback alone and accepts a date-only anchor',()=>{
 const run=(timeline:Record<string,unknown>)=>{
  const host={options:{memory:()=>undefined},snapshot:()=>({revision:1,profile_preparation:{status:'idle'},timeline,feed:[]}),life:{snapshot:()=>({profile:{about:'',version:0},goals:[],todos:[],ideas:[]})},notifications:{display:()=>[]},spaceChatMessages:()=>[]} as unknown as PersonalAgentHost
  return (displaySnapshot(host).timeline_entries as {observed_at:string}[]).map(entry=>entry.observed_at)
 }
 const base={kind:'progress',title:'T',category:'',status_label:'',why_now:'W',facts:[{text:'F'}],next_steps:[],uncertainty:'',time:fullTime('2026-03-07')}
 assert.deepEqual(run({updated_at:'2026-03-11T00:00:00Z',cards:[{...base,id:'stored',observed_at:'2026-03-07T09:00:00+08:00',sources:[source('2026-03-09T08:00:00Z')]}]}),['2026-03-07T09:00:00+08:00'],'the generation-time value wins')
 assert.deepEqual(run({updated_at:'not a time',checkpoint:{last_success_at:'2026-03-10T00:00:00Z'},cards:[{...base,id:'fallback',observed_at:'2026-02-30T00:00:00Z'}]}),['2026-03-10T00:00:00Z'],'an invalid stored value and an invalid updated_at do not block the checkpoint')
 assert.deepEqual(run({updated_at:7,cards:[{...base,id:'date-only'}]}),['2026-03-11T00:00:00Z'],'a date-only as_of becomes an explicit midnight UTC time')
 for(const at of run({cards:[{...base,id:'date-only'}]}))assert.ok(timelineCardContract.shape.observed_at.safeParse(at).success)
})
test('the persona remark reaches paired devices only once it is written',()=>{
 assert.equal('profile_remark' in project({about:'',version:0},{},{profile_remark:null}),false);
 assert.equal(project({about:'',version:0},{},{profile_remark:'你把周报当作品打磨。'}).profile_remark,'你把周报当作品打磨。');
});

test('the user\'s own introduction wins, every device sees memory, and only the owner sees sources',()=>{
 const memory=[
  {id:'m1',version:3,kind:'preference',content:'喜欢安静的咖啡馆',status:'active',observed_at:'2026-11-02T00:00:00Z',editable:true},
  {id:'m2',version:1,kind:'goal',content:'年底跑完半马',status:'active',observed_at:'2026-11-05T00:00:00Z'},
  {id:'m3',version:2,kind:'fact',content:'已经忘掉的',status:'forgotten',observed_at:'2026-11-06T00:00:00Z'},
  {id:'m4',version:null,kind:'fact',content:'没有版本',status:'active',observed_at:'2026-11-07T00:00:00Z'},
 ]
 const preparation={draft:portrait('Nova portrait'),written_about:{text:'我自己写的',version:4,at:'2026-11-20T00:00:00Z'},item_sources:{about:[{observed_at:'2026-11-01T00:00:00Z',type:'im',text:'原文'}]}}
 const host=(owner:boolean)=>displaySnapshot({options:{memory:()=>undefined},snapshot:()=>({revision:1,profile_preparation:{status:'ready',...preparation},memory:{entries:memory},settings:{timezone:'UTC'},capabilities:{schedules:false},timeline:{cards:[]},feed:[]}),schedules:{list:()=>[],history:()=>[]},life:{snapshot:()=>({profile:{about:'',version:0},goals:[],todos:[],ideas:[]})},notifications:{display:()=>[]},spaceChatMessages:()=>[]} as unknown as PersonalAgentHost,undefined,[],owner)
 const shared=host(false)
 assert.equal(shared.profile_presentation?.about,'我自己写的');assert.equal(shared.profile_presentation?.about_author,'you');assert.equal(shared.profile_presentation?.about_version,4)
 assert.deepEqual(shared.profile_memory,[{id:'m2',version:1,kind:'goal',text:'年底跑完半马',created_at:'2026-11-05T00:00:00Z',editable:true},{id:'m1',version:3,kind:'preference',text:'喜欢安静的咖啡馆',created_at:'2026-11-02T00:00:00Z',editable:true}])
 assert.equal(shared.profile_sources,undefined,'sources are private prose')
 assert.deepEqual(host(true).profile_sources,preparation.item_sources)
 // Cleared: Nova's introduction is back.
 preparation.written_about={text:'',version:5,at:'2026-11-21T00:00:00Z'}
 assert.equal(host(false).profile_presentation?.about,'Nova portrait');assert.equal(host(false).profile_presentation?.about_author,'nova')
 assert.equal(host(true).profile_truncated,undefined)
 // Past 256 KiB, sources go first, then the oldest memories.
 preparation.item_sources=Object.fromEntries(Array.from({length:60},(_,n)=>['i_'+n,Array.from({length:5},()=>({observed_at:'2026-11-01T00:00:00Z',type:'im',text:'原'.repeat(2000)}))])) as typeof preparation.item_sources
 const cut=host(true),bytes=Buffer.byteLength(JSON.stringify({memory:cut.profile_memory,sources:cut.profile_sources}))
 assert.equal(cut.profile_truncated,true);assert.ok(bytes<=PROFILE_PRIVATE_BYTES,String(bytes));assert.ok(Object.keys(cut.profile_sources!).length>0&&Object.keys(cut.profile_sources!).length<60)
 assert.equal(cut.profile_memory?.length,2,'memory is kept while cutting sources is enough')
 assert.ok('i_0' in cut.profile_sources!,'the first entries are kept')
 assert.equal(host(false).profile_truncated,undefined,'a device without sources is not cut')
})
