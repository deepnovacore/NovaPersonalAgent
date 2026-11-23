import {test} from 'node:test';
import assert from 'node:assert/strict';
import type {PersonalAgentHost} from '../src/personal-agent/host.js';
import {displaySnapshot} from '../src/space-host/projection.js';
import {profileContract,profileEntryIds,timelineCardContract,timelineFeedContract} from '../src/personal-agent/display-contract.js';

const portrait=(text:string)=>({about:{text,refs:[{entry_id:'private-source',version:1}]},work:[{title:'Current work',text:'Work summary',refs:[{entry_id:'private-work',version:1}]}],interests:[{text:'Interest',refs:[{entry_id:'private-interest',version:1}]}]});
function project(profile:{about:string;version:number},preparation:Record<string,unknown>){
 const host={options:{memory:()=>undefined},snapshot:()=>({revision:1,profile_preparation:{status:'ready',...preparation},timeline:{cards:[]},feed:[]}),life:{snapshot:()=>({profile,goals:[],todos:[],ideas:[]})},notifications:{display:()=>[]},spaceChatMessages:()=>[]} as unknown as PersonalAgentHost;
 return displaySnapshot(host);
}
test('profile presentation uses the current portrait while preserving legacy editable manual state',()=>{
 const original={about:'',version:0},snapshot=project(original,{draft:portrait('Current portrait'),last_success:{draft:portrait('Old portrait')}});
 assert.equal(snapshot.profile,original);
 assert.deepEqual(snapshot.profile_presentation,{about:'Current portrait',work:[{id:profileEntryIds('w',['Current work'])[0]!,title:'Current work',text:'Work summary'}],interests:[{id:profileEntryIds('i',['Interest'])[0]!,label:'Interest',detail:''}],keywords:[],source:'current'});
 const {source:_source,...presented}=snapshot.profile_presentation;assert.ok(profileContract.safeParse(presented).success);
 assert.equal(JSON.stringify(snapshot).includes('private-'),false);
 assert.equal(JSON.stringify(snapshot).includes('refs'),false);
});
test('explicit manual text or clear wins over current and saved portraits',()=>{
 for(const about of ['Manual introduction','']){
  const original={about,version:2},snapshot=project(original,{draft:portrait('Current portrait'),last_success:{draft:portrait('Old portrait')}});
  assert.equal(snapshot.profile,original);
  assert.deepEqual(snapshot.profile_presentation,{about,work:[],interests:[],keywords:[],source:'manual'});
 }
});
test('a stale successful portrait remains readable while an unavailable update has no current draft',()=>{
 const snapshot=project({about:'',version:0},{status:'failed',draft:null,last_success:{draft:portrait('Last good portrait'),sources:[{id:'private-source',label:'Private source'}]}});
 assert.equal(snapshot.profile_presentation?.about,'Last good portrait');
 assert.equal(snapshot.profile_presentation?.source,'last_success');
 assert.equal(JSON.stringify(snapshot).includes('private-'),false);
 assert.deepEqual(project({about:'',version:0},{draft:null}).profile_presentation,{about:'',work:[],interests:[],keywords:[],source:'empty'});
});
test('profile presentation bounds every text and collection without copying extra inferred fields',()=>{
 const draft={about:{text:'a'.repeat(6000),refs:['secret']},work:Array.from({length:10},()=>({title:'t'.repeat(100),text:'w'.repeat(1000),private:'secret'})),interests:Array.from({length:12},()=>({text:'i'.repeat(200),private:'secret'})),private:'secret'};
 const value=project({about:'',version:0},{draft}).profile_presentation!;
 assert.equal(value.about.length,5000);assert.equal(value.work.length,6);assert.equal(value.work[0]!.title.length,80);assert.equal(value.work[0]!.text.length,500);assert.equal(value.interests.length,8);assert.equal(value.interests[0]!.label.length,24);assert.equal(value.interests[0]!.detail.length,120);assert.equal(JSON.stringify(value).includes('secret'),false);
});


test('shared mobile pages receive real timeline structure and conversation metadata without private sources or execution paths',()=>{
 const host={options:{memory:()=>undefined},snapshot:()=>({revision:1,profile_preparation:{status:'idle'},timeline:{updated_at:'2026-11-01T07:00:00Z',cards:[{id:'card',title:'A real progress card',kind:'progress',version:'v1',category:'Project',status_label:'In progress',why_now:'A new milestone',facts:[{label:'Progress',tone:'positive',text:'Done',quote:'PRIVATE_QUOTE',ref:'PRIVATE_REF'}],next_steps:[{title:'Review',detail:'Check output'}],actions:[{label:'Ask about it',kind:'discuss',prompt:'PRIVATE_PROMPT'},{label:'Bad',kind:'execute'}],time:{anchor_date:'2026-11-01',artifact_scope:'PRIVATE_SCOPE'},sources:['PRIVATE_SOURCE']}]},conversations:{items:[{id:'chat:1',kind:'chat',title:'Saved task',last_message:'Latest reply',created_at:'2026-11-01T07:00:00Z',updated_at:'2026-11-01T07:01:00Z',mode:'chat',build:{status:'paused',project:'PRIVATE_PATH',approval:{preview:'PRIVATE_COMMAND'}}}]},feed:[]}),life:{snapshot:()=>({profile:{about:'',version:0},goals:[],todos:[],ideas:[]})},notifications:{display:()=>[]},spaceChatMessages:()=>[]} as unknown as PersonalAgentHost;
 const value=displaySnapshot(host);
 assert.deepEqual(value.timeline_entries?.[0],{key:'card',kind:'timeline',text:'A real progress card',observed_at:'2026-11-01T07:00:00Z',time:{anchor_date:'2026-11-01'},evidence_ids:[],brief:{kind:'progress',title:'A real progress card',category:'Project',status_label:'In progress',facts:[{label:'Progress',tone:'positive',text:'Done'}],why_now:'A new milestone',next_steps:[{title:'Review',detail:'Check output'}],people:[],actions:[{label:'Ask about it',kind:'discuss'}],uncertainty:''}});
 assert.deepEqual(value.timeline_available_evidence_ids,[]);
 assert.equal(value.conversations?.[0]?.preview,'Latest reply');assert.equal(value.conversations?.[0]?.build_status,'paused');
 assert.equal(JSON.stringify(value).includes('PRIVATE_'),false);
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
 const draft={about:{text:'About',refs},work:[{title:'Report',text:'Drafting',refs,added_at:'2026-03-02T08:00:00Z'}],interests:[{text:'Planning：weekly plans',label:'Planning',detail:'weekly plans',refs,added_at:'not a time'},{text:'Legacy one-liner',refs}],keywords:[{text:'Reports',refs,added_at:'2026-03-09T12:00:00+08:00'},{text:'B2B',refs,id:'k_stored'},{text:'x',refs}]}
 const first=project({about:'',version:0},{draft}).profile_presentation!,second=project({about:'',version:0},{draft}).profile_presentation!
 assert.deepEqual(first,second,'ids are deterministic')
 assert.deepEqual(first.work[0],{id:profileEntryIds('w',['Report'])[0]!,title:'Report',text:'Drafting',added_at:'2026-03-02T08:00:00Z'})
 assert.deepEqual(first.interests,[{id:profileEntryIds('i',['Planning','Legacy one-liner'])[0]!,label:'Planning',detail:'weekly plans'},{id:profileEntryIds('i',['Planning','Legacy one-liner'])[1]!,label:'Legacy one-liner',detail:''}])
 assert.deepEqual(first.keywords.map(item=>[item.id,item.text,item.added_at]),[[profileEntryIds('k',['Reports','B2B'])[0]!,'Reports','2026-03-09T12:00:00+08:00'],['k_stored','B2B',undefined]])
 assert.equal('added_at' in first.keywords[1]!,false,'an unknown time is omitted, never replaced with now')
 const {source:_source,...presented}=first;const result=profileContract.safeParse(presented);assert.ok(result.success,result.error?.message)
 assert.equal(JSON.stringify(first).includes('private-'),false)
})
