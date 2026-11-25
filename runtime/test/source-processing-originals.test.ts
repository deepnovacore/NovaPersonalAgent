import test from 'node:test'
import assert from 'node:assert/strict'
import {SourceProcessingAgent} from '../src/personal-agent/source-processing-agent.js'
import {emptyUnderstanding} from '../src/personal-agent/understanding-products.js'
import type {PersonalAgentHost} from '../src/personal-agent/host.js'
import type {ScheduledRunGrant} from '../src/personal-agent/scheduled-run-authority.js'
import {DatabaseSync} from 'node:sqlite'
import {initializeMemory,memoryOperation} from '../src/memory-substrate/store.js'
import type {ProfileInput} from '../src/personal-agent/profile-warmup.js'

for(const mode of ['direct','observed','profile_only','foreground','revoked','statement','github','github_only'] as const)test(`compose preserves original factual text despite generated project judgments (${mode})`,async()=>{
 const text='Orchard is a reference project; my role and its current status are unknown.'
 const ref={evidence_id:'message',stamp:'stamp',start:0,end:text.length}
 const original={...ref,source_key:'source',text,version:'v1',source_kind:'conversation',observed_at:'2026-10-18T01:00:00Z',locator:mode==='statement'?'profile-statement:v1':'conversation',source_metadata:null}
 // What a stranger wrote on GitHub may describe the user's work, but must not become a Workbench suggestion.
 const issue={...original,evidence_id:'issue',source_kind:'im',locator:'https://github.com/o/r/issues/1',source_metadata:{provider:'github',account_id:'7',recipient_id:'7',sender_id:'9',mention:'direct'}}
 const github=mode==='github'||mode==='github_only',originals=mode==='github'?[original,issue]:mode==='github_only'?[issue]:[original],refs=originals.map(({evidence_id,stamp,start,end})=>({evidence_id,stamp,start,end})),offered:string[][]=[]
 const project={id:'orchard',name:'Orchard',relation:'participating' as const,status:'current' as const,summary:'Derived project judgment',as_of:null,refs:[{entry_id:'message',version:'v1'}]}
 const products={...emptyUnderstanding(),projects:[project]}
 const batch={items:refs,provider:'provider',run_id:'run',task_id:'task',status:'bound',profile_only:mode==='profile_only'}
 const run={run_id:'run',task_id:'task',processing:{batch_id:'batch',recipe:'provider',calls:[]}}
 const generated:ProfileInput[][]=[],observed:ProfileInput[][]=[]
 let publication:Record<string,unknown>|undefined
 let foregroundBusy=false,consumer='provider'
 const memory={
  sourceProcessingConsumer:()=>consumer,
  sourceProcessing:(request:{action:string;[key:string]:unknown})=>{try{
   if(request.action==='batch')return Promise.resolve({batch,valid:true});
   if(request.action==='evidence')return Promise.resolve({items:originals});
   if(request.action==='profile')return Promise.resolve({revision:0,draft:null});
   if(request.action==='identities')return Promise.resolve({items:[]});
   if(request.action==='products')return Promise.resolve(products);
   if(request.action==='observe')return Promise.resolve({applied:true});
   if(request.action==='profile_context')return Promise.resolve({items:[original],observations:[],refs:[ref],key:'context',ready:true,unchanged:false,compaction:'first'});
   if(request.action==='publish'){publication=request;return Promise.resolve({applied:true});}
   throw Error('unexpected operation '+request.action)
  }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},
  sourceProcessingProducts:(entries:ProfileInput[])=>{try{offered.push(entries.map(entry=>entry.id));return Promise.resolve(({projects:[project],suggestions:[]}))}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},
  ...(mode!=='direct'?{sourceProcessingObserve:(entries:ProfileInput[])=>{try{observed.push(structuredClone(entries));return Promise.resolve({observations:[],candidates:{work:[],interests:[],keywords:[]},stats:{candidates:0,dedup_dropped:0}});}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}}:{}),
  sourceProcessingProfile:(entries:ProfileInput[])=>{try{generated.push(structuredClone(entries));if(mode==='foreground')foregroundBusy=true;if(mode==='revoked')consumer='changed';return Promise.resolve({about:null,work:[],interests:[]});}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}},
 }
 const host={options:{memory:()=>memory},
  scheduledAuthority:{assert:()=>{/* This fixture deliberately has no side effects. */},signal:()=>new AbortController().signal},
  schedules:{getRun:()=>run,reserveSourceProcessingCall:()=>{try{return Promise.resolve(run)}catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}},
  sourceProcessingForegroundBusy:()=>foregroundBusy,sourceProjectRoots:()=>[],
  snapshot:()=>({settings:{timezone:'UTC'}}),understandingProductsChanged:()=>{/* This fixture deliberately has no side effects. */},
 } as unknown as PersonalAgentHost
 const grant={run_id:'run',task_id:'task',consumer:'provider',fence:{task_id:'task'}} as ScheduledRunGrant
 const composing=new SourceProcessingAgent(host).call(grant,'compose',{action:'compose',refs})
 if(mode==='revoked'){
  await assert.rejects(composing,/processing_context_unavailable/)
  assert.equal(publication,undefined,'a changed model authorization must still prevent publication')
  return
 }
 await composing
 if(github){
  assert.deepEqual(offered,mode==='github'?[['message']]:[]);assert.deepEqual(observed[0]!.map(entry=>entry.id),originals.map(item=>item.evidence_id),'Profile still reads all of it')
  if(mode==='github_only')assert.deepEqual(publication?.products,{projects:[],suggestions:[]});return
 }
 assert.equal(generated.length,1)
 assert.equal(observed.length,mode==='observed'||mode==='foreground'||mode==='statement'?1:0)
 // A migrated hand-written introduction is the user's own statement, not an inference.
 for(const inputs of [...generated,...observed])assert.equal(inputs[0]!.origin,mode==='statement'?'stated':'inferred')
 for(const inputs of [...generated,...observed]){
  assert.deepEqual(inputs.map(input=>input.content),[text])
  assert.doesNotMatch(inputs[0]!.content,/项目判断|参与=participating|状态=current/)
 }
 if(mode!=='profile_only')assert.deepEqual((publication?.products as {projects:unknown[]}).projects,[project],'derived judgments remain available as products')
})

test('a batch that only read GitHub keeps the Workbench items other sources already produced',async()=>{
 const prefix='personal:test:',provider='provider',db=new DatabaseSync(':memory:');initializeMemory(db)
 interface Batch {id:string;provider:string;items:unknown[];created_at:string}
 const operation=(request:Record<string,unknown>)=>memoryOperation(db,'source_processing',{prefix,provider,...request})
 const add=(name:string,github=false)=>{
  const now=new Date().toISOString(),source_id=prefix+'source:'+name
  memoryOperation(db,'append_evidence',{id:prefix+name,source_id,source_kind:github?'im':'file',locator:name,raw_text:'Orchard work in '+name,hash:name,observed_at:now,recorded_at:now,trust:'untrusted_external',...(github?{source_metadata:{provider:'github',account_id:'7',recipient_id:'7',sender_id:'9',mention:'direct'}}:{})})
  memoryOperation(db,'source_grant',{source_id,expected_revision:0,grant:{revision:1,scope_revision:0,extraction_provider:provider,embedding_provider:null,conversation_providers:[]}})
  return [{entry_id:prefix+name,version:name}]
 }
 const claim=()=>{const batch=operation({action:'claim'}) as Batch,owner={batch_id:batch.id,task_id:'task',run_id:'run'};operation({action:'bind',...owner});operation({action:'read',batch_id:batch.id});return {batch,owner}}
 const read=()=>operation({action:'products'}) as {projects:{id:string}[];suggestions:{id:string}[];draft:{work:{title:string}[]};generated_at:string|null}
 const compose=async(generated:unknown)=>{
  const {batch,owner}=claim(),run={run_id:'run',task_id:'task',processing:{batch_id:batch.id,recipe:batch.provider,calls:[]}},empty={about:null,work:[],interests:[]}
  const memory={
   sourceProcessingConsumer:()=>provider,sourceProcessing:(request:Record<string,unknown>)=>Promise.resolve().then(()=>operation(request)),
   sourceProcessingProducts:()=>Promise.resolve(generated??{projects:[],suggestions:[]}),
   sourceProcessingObserve:(entries:ProfileInput[])=>Promise.resolve({observations:[],candidates:{work:entries.map(entry=>({title:entry.id,text:entry.content,refs:[{entry_id:entry.id,version:entry.version}]})),interests:[],keywords:[]},stats:{}}),
   sourceProcessingProfile:(_entries:unknown,_signal:unknown,_authorize:unknown,_call:unknown,_observations:unknown,base:unknown)=>Promise.resolve(base??empty),
  }
  const host={options:{memory:()=>memory},scheduledAuthority:{assert:()=>{/* This fixture deliberately has no side effects. */},signal:()=>new AbortController().signal},
   schedules:{getRun:()=>run,reserveSourceProcessingCall:()=>Promise.resolve(run)},sourceProcessingForegroundBusy:()=>false,sourceProjectRoots:()=>[],
   snapshot:()=>({settings:{timezone:'UTC'}}),understandingProductsChanged:()=>{/* This fixture deliberately has no side effects. */}} as unknown as PersonalAgentHost
  await new SourceProcessingAgent(host).call({run_id:'run',task_id:'task',consumer:provider,fence:{task_id:'task'}} as ScheduledRunGrant,'compose',{action:'compose',refs:batch.items})
  operation({action:'commit',...owner,topics:[{title:'Orchard',summary:'Index',refs:batch.items}]})
  return batch
 }
 try{
  const refs=add('notes')
  await compose({projects:[{id:'orchard',name:'Orchard',relation:'participating',status:'current',summary:'Orchard',as_of:null,refs}],suggestions:[{id:'review',kind:'action',title:'Review Orchard',body:'Review',project_id:'orchard',todo_id:null,due:null,refs}]})
  assert.deepEqual(read().suggestions.map(item=>item.id),['review'])
  add('issue',true);const batch=await compose(undefined),after=read()
  assert.deepEqual(after.projects.map(item=>item.id),['orchard']);assert.deepEqual(after.suggestions.map(item=>item.id),['review'])
  assert.ok(after.draft.work.some(item=>item.title===prefix+'issue'),'Profile still learns from GitHub')
  assert.equal(after.generated_at,batch.created_at)
 }finally{db.close()}
})
