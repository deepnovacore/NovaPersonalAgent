import {test} from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {createHash} from 'node:crypto'
import {initializeMemory,memoryOperation} from '../src/memory-substrate/store.js'
import {MAX_DIGEST_REFS,windowMessage,type DigestValue,type MessageWindowPage,type WindowMessage} from '../src/memory-substrate/message-window.js'
import {EvidenceRecordSchema} from '../src/memory-substrate/store.js'
import {batchMessages,conversationLabel,digestBatch,digestWindow,foldMessages,type DigestSource,type MessageDigester} from '../src/personal-agent/message-digest.js'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import type {PersonalMemoryResource} from '../src/memory/personal-memory.js'
import {appContextArguments} from '../src/core/schedule-tools.js'

const prefix='personal:msg:'
const grant=(conversation:string[])=>({revision:1,scope_revision:0,extraction_provider:null,embedding_provider:null,conversation_providers:conversation})
const iso=(minutes:number)=>new Date(Date.UTC(2026,11,1,9)+minutes*60000).toISOString()

test('the store reads a window oldest first in keyset pages, only what every recipient may read, and drops digests with their messages',()=>{
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 try{
  const add=(key:string,at:string,source='chat',kind='im',extra:Record<string,unknown>={})=>memoryOperation(db,'append_evidence',{id:prefix+'e:'+key,source_id:prefix+source,source_kind:kind,locator:key,raw_text:'Message '+key,hash:key,observed_at:at,recorded_at:iso(0),trust:'untrusted_external',source_metadata:{sender_id:'peer',recipient_id:'self',account_id:'acc',chat_id:source},...extra})
  memoryOperation(db,'source_grant',{source_id:prefix+'chat',expected_revision:0,grant:grant(['run','digest'])})
  memoryOperation(db,'source_grant',{source_id:prefix+'mail',expected_revision:0,grant:grant(['run','digest'])})
  memoryOperation(db,'source_grant',{source_id:prefix+'private',expected_revision:0,grant:grant(['run'])})
  for(let i=0;i<5;i++)add('m'+i,iso(i))
  add('same-time',iso(2));add('mail',iso(3),'mail','mail');add('private',iso(1),'private')
  add('before',iso(-1));add('after',iso(60));add('file',iso(1),'chat','file')
  const read=(after:{at:number;id:string}|null,providers=['run','digest'])=>memoryOperation(db,'message_window',{action:'read',source_prefix:prefix,providers,since:iso(0),before:iso(60),after,limit:3}) as MessageWindowPage
  const seen:string[]=[];let after:{at:number;id:string}|null=null,omitted=0,pages=0
  do{const page=read(after);seen.push(...page.records.map(r=>r.locator));omitted+=page.omitted;after=page.next;pages++}while(after)
  assert.deepEqual(seen,['m0','m1','m2','same-time','m3','mail','m4'],'time order, ties by id, window bounds exclusive at the end')
  assert.equal(omitted,1,'a message the digest model may not read is counted, not returned')
  assert.equal(pages,3)
  assert.deepEqual(read(null,['run']).records.map(r=>r.locator),['m0','m1','private'],'with one recipient the private chat is readable')
  const k1='1'.repeat(64),value:DigestValue={refs:[prefix+'e:m0',prefix+'e:m1'],points:[{text:'Shipped',refs:[prefix+'e:m0']}]}
  memoryOperation(db,'message_window',{action:'digest_put',source_prefix:prefix,key:k1,value})
  const get=(providers=['run','digest'])=>memoryOperation(db,'message_window',{action:'digest_get',source_prefix:prefix,providers,keys:[k1,'2'.repeat(64)]})
  assert.deepEqual(get(),{[k1]:value})
  const set=memoryOperation(db,'message_window',{action:'set_put',source_prefix:prefix,keys:[k1]}) as string
  const valid=(providers=['run'])=>memoryOperation(db,'message_window',{action:'set_valid',source_prefix:prefix,providers,sets:[set]})
  assert.equal(valid(),true);assert.equal(valid(['stranger']),false)
  assert.deepEqual(get(['stranger']),{},'a digest is withheld from a recipient who may not read its messages')
  memoryOperation(db,'source_grant',{source_id:prefix+'chat',expected_revision:1,grant:{...grant(['run']),revision:2}})
  assert.deepEqual(get(),{},'revoking the digest model hides the cached digest')
  memoryOperation(db,'source_grant',{source_id:prefix+'chat',expected_revision:2,grant:{...grant(['run','digest']),revision:3}})
  assert.deepEqual(get(),{[k1]:value})
  db.prepare('DELETE FROM memory_evidence WHERE id=?').run(prefix+'e:m1')
  assert.equal(db.prepare('SELECT count(*) n FROM schedule_digests').get()!.n,0,'deleting a source message erases digests built from it')
  assert.equal(valid(),false,'a page set whose digest is gone is no longer valid')
  assert.equal(db.prepare("SELECT count(*) n FROM processing_decisions").get()!.n,0,'nothing is written where the Profile pipeline reads')
 }finally{db.close()}
})

const message=(id:string,group:string,text:string,at:number,sender:'person'|'system'='person',self=false):WindowMessage=>({evidence_id:id,kind:'im',observed_at:iso(at),text,group,sender:sender==='system'?'bot':'Ann',sender_kind:sender,self})

test('alerts from apps fold per conversation even when their numbers differ; people never fold',()=>{
 const folded=foldMessages([
  message('a1','ops','CPU 91% on node-3 at 10:01',1,'system'),message('a2','ops','CPU 97% on node-7 at 10:05',5,'system'),message('a3','ops','CPU 99% on node-1 at 11:00',9,'system'),
  message('b1','other','CPU 91% on node-3 at 10:01',2,'system'),
  message('p1','ops','ok',3),message('p2','ops','ok',4),
  message('d1','ops','Disk full',6,'system'),
 ])
 assert.equal(folded.folded,2)
 const alert=folded.messages.find(m=>m.group==='ops'&&m.text.startsWith('CPU'))!
 assert.equal(alert.evidence_id,'a3','the newest copy is kept');assert.equal(alert.repeats,3);assert.equal(alert.first_at,iso(1))
 assert.deepEqual(folded.messages.map(m=>m.evidence_id),['b1','p1','p2','d1','a3'])
})

test('small chats share a batch, labelled per message',async()=>{
 const messages=foldMessages([message('q1','quiet1','hello there',0),message('q2','quiet2','status?',1),message('l1','loud','x'.repeat(2000),2),message('l2','loud','y'.repeat(2000),3)]).messages
 const batches=batchMessages(messages,'consumer',12000)
 assert.deepEqual(batches.map(b=>[b.group,b.messages.length]),[['loud',2],['mixed',2]])
 let prompt=''
 const value=await digestBatch(batches[1]!,{model:'m',consumer:'c',complete:request=>{prompt=request.prompt;return Promise.resolve('{"points":[{"text":"Asked for status","messages":[1]}]}')}})
 assert.deepEqual((JSON.parse(prompt) as {messages:{chat:string}[]}).messages.map(m=>m.chat),[conversationLabel('quiet1'),conversationLabel('quiet2')])
 assert.deepEqual(value.points,[{text:'Asked for status',refs:['q2']}])
 const wide=await digestBatch(batches[0]!,{model:'m',consumer:'c',complete:()=>Promise.resolve('Here it is: {"points":[{"text":"Long thread","messages":['+Array.from({length:30},(_,i)=>i%2).join(',')+']}]} done')})
 assert.deepEqual(wide.points,[{text:'Long thread',refs:['l1','l2']}],'prose around the object and long citation lists are tolerated')
 const chatty=await digestBatch(batches[0]!,{model:'m',consumer:'c',complete:()=>Promise.resolve(JSON.stringify({points:Array.from({length:30},(_,i)=>({text:'p'+i,messages:[0]}))}))})
 assert.equal(chatty.points.length,8,'more points than asked for are cut, not a failed batch')
})

test('batches stay within the size per conversation and conversations with people come first',()=>{
 const messages=foldMessages([
  ...Array.from({length:5},(_,i)=>message('p'+i,'team','x'.repeat(400),i)),
  message('s0','alerts','Deploy finished',1,'system'),
 ]).messages
 const batches=batchMessages(messages,'consumer',1000)
 assert.deepEqual(batches.map(b=>b.messages.map(m=>m.evidence_id)),[['p0','p1'],['p2','p3'],['p4'],['s0']])
 assert.ok(batches.slice(0,3).every(b=>b.people&&b.group==='team'))
 assert.notEqual(batchMessages(messages,'other-consumer',1000)[0]!.key,batches[0]!.key,'the cache key belongs to the digest model')
})

function fakeSource(messages:WindowMessage[],pageSize=2){
 const cache=new Map<string,DigestValue>(),reads:unknown[]=[]
 const source:DigestSource={
  messageWindow:query=>{reads.push(query.after);const start=query.after?messages.findIndex(m=>m.evidence_id===query.after!.id)+1:0,page=messages.slice(start,start+pageSize),last=page[page.length-1];return Promise.resolve({messages:page,next:start+pageSize<messages.length&&last?{at:Date.parse(last.observed_at),id:last.evidence_id}:null,omitted:start===0?1:0})},
  messageDigests:keys=>Promise.resolve(Object.fromEntries(keys.flatMap(key=>cache.has(key)?[[key,cache.get(key)!]]:[]))),
  storeMessageDigest:(key,value)=>{cache.set(key,value);return Promise.resolve()},
 }
 return {source,cache,reads}
}
function fakeDigester(fail=new Set<string>()){
 const calls:string[][]=[]
 const digester:MessageDigester={model:'m',consumer:'digest',complete:({prompt})=>{const batch=(JSON.parse(prompt) as {messages:{n:number;text:string}[]}).messages;calls.push(batch.map(m=>m.text.split('|')[0]!));if(batch.some(m=>fail.has(m.text.split('|')[0]!)))return Promise.reject(Error('provider down'));return Promise.resolve(JSON.stringify({points:[{text:'Did '+batch[0]!.text.split('|')[0],messages:[0,99]},{text:'Uncited',messages:[42]}]}))}}
 return {digester,calls}
}

test('a window digest pages through the source, spends at most the call limit, and a rerun hits the cache for free',async()=>{
 // Two full-size messages per chat keep each chat in a batch of its own.
 const big=(id:string,group:string,text:string,at:number)=>message(id,group,text+'|'+'.'.repeat(2500),at)
 const messages=['a','b','c','d'].flatMap((group,i)=>[big(group+'1',group,'work '+group,2*i),big(group+'2',group,'more '+group,2*i+1)])
 const {source,reads}=fakeSource(messages),{digester,calls}=fakeDigester()
 const budget={used:0,limit:3}
 const first=await digestWindow({source,digester,recipients:['run'],since:iso(0),before:iso(60),budget})
 assert.equal(reads.length,4,'four pages of two');assert.equal(calls.length,3);assert.equal(budget.used,3)
 assert.equal(first.items.length,3);assert.equal(first.skipped.length,1);assert.equal(first.skipped[0]!.reason,'call_limit')
 assert.deepEqual(first.stats,{messages:8,folded:0,batches:4,cached:0,called:3,omitted:1})
 assert.deepEqual(first.items[0]!.points,[{text:'Did work a',refs:['a1']}],'points citing no message of the batch are dropped; out-of-range numbers are ignored')
 const again=await digestWindow({source,digester,recipients:['run'],since:iso(0),before:iso(60),budget:{used:0,limit:3}})
 assert.equal(calls.length,4,'only the one batch left uncached is called');assert.equal(again.stats.cached,3);assert.equal(again.stats.called,1)
 const third=await digestWindow({source,digester,recipients:['run'],since:iso(0),before:iso(60),budget:{used:0,limit:0}})
 assert.equal(calls.length,4,'a full cache spends nothing even with no budget');assert.equal(third.items.length,4);assert.equal(third.skipped.length,0)
})

test('a failed batch is reported and not cached',async()=>{
 const pad='|'+'.'.repeat(2500),{source,cache}=fakeSource([message('x1','x','boom'+pad,0),message('x2','x','boom'+pad,1),message('y1','y','fine'+pad,2),message('y2','y','fine'+pad,3)]),{digester}=fakeDigester(new Set(['boom']))
 const result=await digestWindow({source,digester,recipients:['run'],since:iso(0),before:iso(60),budget:{used:0,limit:10}})
 assert.deepEqual(result.skipped.map(s=>s.reason),['failed']);assert.equal(result.items.length,1);assert.equal(cache.size,1)
})

test('only a task with the knowledge scope reads the messages section; it keeps its window and projection across pages and stops when a digest loses authorization',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-scheduled-messages-'))
 const groups=Array.from({length:25},(_,i)=>'g'+i),messages=groups.flatMap((group,i)=>[message(group+'m',group,'note '+i+'|'+'.'.repeat(2500),2*i),message(group+'n',group,'more '+i+'|'+'.'.repeat(2500),2*i+1)])
 const {source,cache}=fakeSource(messages,10),windows:{since:string;before:string}[]=[],pageSets=new Map<string,string[]>()
 const memory:PersonalMemoryResource={open:()=>Promise.resolve(),close:()=>Promise.resolve(),recall:()=>Promise.reject(Error('unused')),canReadConversationEvidence:()=>Promise.resolve(true),
  messageWindow:query=>{windows.push({since:query.since,before:query.before});return source.messageWindow(query)},messageDigests:(keys,providers)=>providers.includes('run')?source.messageDigests(keys,providers):Promise.resolve({}),storeMessageDigest:source.storeMessageDigest,
  storeDigestSet:keys=>{const id=createHash('sha256').update(JSON.stringify(keys)).digest('hex');pageSets.set(id,[...keys]);return Promise.resolve(id)},
  digestSetsValid:(ids,providers)=>Promise.resolve(providers.includes('run')&&ids.every(id=>pageSets.get(id)?.every(key=>cache.has(key))===true))}
 const host=new PersonalAgentHost({path:join(dir,'p.json'),userScope:'test',memory:()=>memory,pool:new SuggestionPool(),evidence:()=>null})
 const {digester,calls}=fakeDigester()
 let runs=0
 const start=async(knowledge:boolean)=>{
  const context={todos:false,goals:false,tasks:false,memory:false,knowledge,search:false}
  const n=String(++runs),s=await host.schedules.create('create:'+knowledge+n,{title:'Weekly',goal:'Summarize my week from my messages',acceptance:['Summary'],rule:{kind:'weekly',timezone:'UTC',time:'17:00',weekdays:[5]},context},{user_scope:'test',source:'ui',origin_ref:'ui:'+knowledge+n,source_refs:[],allowed_context:context})
  const run=await host.schedules.runNow('run:'+knowledge+n,s.id,1),task=await host.tasks.delegate('scheduled:'+run.run_id,run.input)
  await host.schedules.bindTask(run.run_id,task.id);await host.schedules.markPrepared(run.run_id,'schedule-run:'+run.run_id)
  return {grant:host.scheduledRunGrant(run.run_id,new AbortController().signal,'run'),task,run}
 }
 try{await host.open()
  // Messages need the knowledge scope, as recent summaries and memory__evidence do.
  const plain=await start(false)
  await assert.rejects(host.readAppContext('messages',null,plain.grant,{digester}),/context_not_authorized/,'no knowledge scope, no messages')
  assert.equal(calls.length,0)
  const {grant,task,run}=await start(true)
  await assert.rejects(host.readAppContext('messages',null,grant),/messages_unavailable/,'no digest model, no messages')
  const first=await host.readAppContext('messages',null,grant,{digester,last_days:7})
  assert.equal(first.items.length,20);assert.ok(first.next_cursor);assert.equal(first.coverage.complete,false)
  assert.equal(Date.parse(first.window!.before)-Date.parse(first.window!.since),7*86400000)
  assert.equal(first.window!.stats.omitted,1);assert.equal(calls.length,25)
  assert.equal(first.evidence_refs.length,1,'a page of digests is cited by one ref');assert.match(first.evidence_refs[0]!,/^app:messages:[a-f0-9]{64}$/u)
  assert.ok(first.items.every(item=>item.trust==='untrusted_external'))
  // A cursor is opaque and signed: an edited window, a forged cursor or one from another run is refused before any read.
  const reads=windows.length,decoded=JSON.parse(Buffer.from(first.next_cursor!,'base64url').toString('utf8')) as {p:string;m:string}
  const widened=JSON.stringify({...JSON.parse(decoded.p) as object,window:{since:'1970-01-01T00:00:00.000Z',before:'2099-01-01T00:00:00.000Z'}})
  for(const forged of [Buffer.from(JSON.stringify({p:widened,m:decoded.m})).toString('base64url'),Buffer.from(JSON.stringify({section:'messages',version:'v',offset:20,window:{since:'1970-01-01T00:00:00.000Z',before:'2099-01-01T00:00:00.000Z'}})).toString('base64url')])
   await assert.rejects(host.readAppContext('messages',forged,grant,{digester}),/context_cursor_invalid/)
  assert.equal(windows.length,reads,'a refused cursor reads nothing and spends nothing')
  // A message arriving between pages (a pull still running) does not shift the second page.
  messages.push(message('late','g0','late '+'|'+'.'.repeat(2500),3))
  const second=await host.readAppContext('messages',first.next_cursor,grant,{digester,last_days:1})
  assert.equal(second.items.length,5);assert.equal(second.next_cursor,null);assert.equal(calls.length,25,'the second page is served from the first page\'s projection')
  assert.equal(second.coverage.complete,false,'one message was not readable by the digest model')
  assert.ok(host.appContext.personalRead(run.run_id),'reading messages fences outbound tools for the rest of the run')
  messages.pop()
  assert.equal(windows.length,reads,'later pages read the first page\'s projection, not the store again')
  assert.equal(host.appContext.digestCalls(run.run_id),25)
  assert.equal(await host.appContext.validateTask(task.id,'run'),true)
  cache.delete(first.items[0]!.id)
  assert.equal(await host.appContext.validateTask(task.id,'run'),false,'a digest that disappeared (message revoked or deleted) invalidates the run\'s context')
  assert.equal(appContextArguments.safeParse({section:'messages',last_days:40,cursor:null}).success,false)
  const other=await start(true)
  await assert.rejects(host.readAppContext('messages',first.next_cursor,other.grant,{digester}),/context_cursor_invalid/,'a cursor belongs to the run it was issued to')
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('stored messages map to digest inputs: mail is one stream, app senders are system, own messages are marked',()=>{
 const base={source_kind:'im',locator:'l',hash:'h',observed_at:iso(0),recorded_at:iso(0),trust:'untrusted_external',raw_text:'hi'}
 const im=(sender_id:string,sender_type:'user'|'app')=>windowMessage(EvidenceRecordSchema.parse({...base,id:prefix+'e:'+sender_id,source_id:prefix+'chat',source_metadata:{sender_id,sender_type,recipient_id:'me',account_id:'acc',chat_id:'room'}}))
 const own=im('me','user'),bot=im('bot','app')
 assert.equal(own.self,true);assert.equal(own.sender_kind,'person');assert.equal(bot.sender_kind,'system');assert.equal(own.group,bot.group)
 const mail=(n:string)=>windowMessage(EvidenceRecordSchema.parse({...base,source_kind:'mail',id:prefix+'e:mail'+n,source_id:prefix+'mail'+n}))
 assert.equal(mail('1').group,'mail');assert.equal(mail('2').group,'mail');assert.equal(mail('1').sender_kind,'unknown')
})

test('folded copies stay behind the digest: their ids are its sources and part of the cache key',async()=>{
 const folded=foldMessages([message('a1','ops','Job 12 done',0,'system'),message('a2','ops','Job 13 done',1,'system'),message('p1','ops','thanks',2)])
 const alert=folded.messages.find(m=>m.evidence_id==='a2')!
 assert.deepEqual(alert.folded_ids,['a1','a2'])
 const batch=batchMessages(folded.messages,'consumer')[0]!
 const value=await digestBatch(batch,{model:'m',consumer:'c',complete:()=>Promise.resolve('{"points":[]}')})
 assert.deepEqual([...value.refs].sort(),['a1','a2','p1'],'withdrawing a folded copy invalidates the digest')
 const fewer=batchMessages(foldMessages([message('a2','ops','Job 13 done',1,'system'),message('p1','ops','thanks',2)]).messages,'consumer')[0]!
 assert.notEqual(fewer.key,batch.key)
})

test('mail is read in full, batches are capped by message count, and a mixed batch spans its earliest to latest message',async()=>{
 const mail=(id:string,at:number):WindowMessage=>({evidence_id:id,kind:'mail',observed_at:iso(at),text:'Subject: plan\nFrom: a@example.org\n'+'body '.repeat(300),group:'mail',sender:'unknown',sender_kind:'unknown',self:false})
 let prompt=''
 await digestBatch(batchMessages(foldMessages([mail('m1',0)]).messages,'c')[0]!,{model:'m',consumer:'c',complete:request=>{prompt=request.prompt;return Promise.resolve('{"points":[]}')}})
 assert.ok((JSON.parse(prompt) as {messages:{text:string}[]}).messages[0]!.text.length>1000,'mail is not cut to a notice headline')
 const many=Array.from({length:450},(_,i)=>message('s'+i,'chat'+(i%3),'ok '+i,i))
 const batches=batchMessages(foldMessages(many).messages,'c',1_000_000)
 assert.ok(batches.every(b=>b.messages.length<=200));assert.equal(batches.reduce((n,b)=>n+b.messages.length,0),450)
 const {source}=fakeSource([message('x1','late',"hi",50),message('y1','early','yo',1)],10)
 const result=await digestWindow({source,digester:fakeDigester().digester,recipients:['run'],since:iso(0),before:iso(60),budget:{used:0,limit:5}})
 assert.equal(result.items[0]!.from,iso(1));assert.equal(result.items[0]!.to,iso(50))
})

test('mail never folds and ranks with people; a folded alert stands for at most MAX_DIGEST_REFS copies',()=>{
 const mail=(id:string,at:number):WindowMessage=>({evidence_id:id,kind:'mail',observed_at:iso(at),text:'Your bill for 12 is ready',group:'mail',sender:'unknown',sender_kind:'unknown',self:false})
 const folded=foldMessages([mail('m1',0),mail('m2',1),message('a1','ops','Job 1 done',2,'system'),message('a2','ops','Job 2 done',3,'system')])
 assert.deepEqual(folded.messages.map(m=>m.evidence_id),['m1','m2','a2'],'same-template mail keeps every copy')
 const big=Array.from({length:20},(_,i)=>message('s'+i,'loud',String.fromCharCode(97+i).repeat(2000),i,'system'))
 const order=batchMessages(foldMessages([...big,mail('m9',50)]).messages,'c',12000)
 assert.equal(order[0]!.kind,'mail','mail goes before a busier app-only conversation');assert.ok(order[0]!.people)
 const noisy=Array.from({length:MAX_DIGEST_REFS*2+1},(_,i)=>message('n'+i,'ops','Job '+i+' done',i,'system'))
 const copies=foldMessages(noisy).messages
 assert.deepEqual(copies.map(m=>m.folded_ids.length),[MAX_DIGEST_REFS,MAX_DIGEST_REFS,1])
 assert.ok(batchMessages(copies,'c').every(b=>b.messages.reduce((n,m)=>n+m.folded_ids.length,0)<=MAX_DIGEST_REFS),'every batch can be cached')
})

test('window bounds compare as instants, whatever offset or precision a connector wrote',()=>{
 const db=new DatabaseSync(':memory:');initializeMemory(db)
 try{
  memoryOperation(db,'source_grant',{source_id:prefix+'chat',expected_revision:0,grant:grant(['run'])})
  const add=(key:string,at:string)=>memoryOperation(db,'append_evidence',{id:prefix+'e:'+key,source_id:prefix+'chat',source_kind:'im',locator:key,raw_text:key,hash:key,observed_at:at,recorded_at:iso(0),trust:'untrusted_external'})
  // 09:30Z written three ways, plus 08:59Z written in +08:00 (outside the window).
  add('offset','2026-12-01T17:30:00+08:00');add('millis','2026-12-01T09:30:00.500Z');add('plain','2026-12-01T09:30:00Z');add('early','2026-12-01T16:59:00+08:00')
  const page=memoryOperation(db,'message_window',{action:'read',source_prefix:prefix,providers:['run'],since:'2026-12-01T09:00:00Z',before:'2026-12-01T10:00:00Z',after:null}) as MessageWindowPage
  assert.deepEqual(page.records.map(r=>r.locator),['offset','plain','millis'])
 }finally{db.close()}
})
