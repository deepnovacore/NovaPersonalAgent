import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm,readFile,realpath,readdir,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js'
import {SubstrateMemoryResource} from '../src/memory-substrate/resource.js'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {DatabaseSync} from 'node:sqlite'
import {LifeService,emptyLifeState} from '../src/personal-agent/life.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import type {EntryRevision} from '../src/memory-substrate/store.js'

// Real host -> LifeService -> resource -> worker/SQLite/Markdown. Only the public feed is synthetic.
test('a purged legacy Profile and its migrated statement stay absent across Life and news commands and cannot be rewritten',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-life-purge-')),path=join(root,'memory.sqlite');let client=new MemoryLedgerClient(path)
 const makeResource=()=>new SubstrateMemoryResource({client,userId:'life-purge',model:'unused',gateway:{stream(){throw Error('unexpected model call')},complete(){return Promise.reject(Error('unexpected model call'))}}})
 let resource=makeResource()
 const make=()=>{const host=new PersonalAgentHost({path:join(root,'personal.json'),userScope:'life-purge',memory:()=>resource,pool:new SuggestionPool(),evidence:()=>null});host.news.options.firstRefreshMs=null;host.news.options.fetcher=()=>Promise.resolve(new Response('<rss><channel><item><title>Synthetic news</title><link>https://example.com/synthetic</link><description>Public article</description></item></channel></rss>'));return host}
 let host=make()
 const rows=async()=>await client.memory('list',{include_history:true}) as EntryRevision[]
 const command=async(method:string,params:Record<string,unknown>,request_id:string)=>{const result=await host.command({type:'personal.command',method,params,request_id}) as {ok:boolean;data:unknown;error?:string};assert.equal(result.ok,true,JSON.stringify(result));return result}
 try{
  // A hand-written profile can no longer be written; one only exists as legacy state.
  await writeFile(join(root,'personal.json.life.json'),JSON.stringify({...emptyLifeState(),profile:{about:'FIRST PRIVATE PROFILE',version:1}}))
  await resource.open();await host.open()
  const first=(await rows()).find(row=>row.kind==='profile')!
  assert.equal((await host.command({type:'personal.command',method:'life.mutate',params:{op:'profile',expected_version:1,about:'SECOND PRIVATE PROFILE'},request_id:'edit-profile'}) as {ok:boolean}).ok,false,'the legacy profile is read-only')
  const statements=()=>{const db=new DatabaseSync(path,{readOnly:true});try{return (db.prepare("SELECT count(*) n FROM memory_evidence WHERE source_id LIKE '%profile-statement'").get() as {n:number}).n}finally{db.close()}}
  assert.equal(statements(),1,'the legacy introduction was migrated into one statement')
  // A stale revision or an id that does not exist is rejected before anything, the migrated statement included, is removed.
  for(const [id,expected_version] of [[first.entry_id,first.revision+1],[first.entry_id.replace(/[^:]+$/,'missing'),first.revision]] as const){
   const result=await host.command({type:'personal.command',method:'memory.purge',params:{id,expected_version},request_id:'bad-purge-'+expected_version+id.length}) as {ok:boolean}
   assert.equal(result.ok,false);assert.equal(statements(),1,'a rejected purge deletes nothing')
  }
  await command('memory.purge',{id:first.entry_id,expected_version:first.revision},'first-purge')
  assert.equal(statements(),0,'the purge removed the migrated statement in the same transaction')
  assert.deepEqual(host.life.snapshot().profile,{about:'',version:0})
  await host.close();await resource.close();client=new MemoryLedgerClient(path);resource=makeResource();await resource.open();host=make();await host.open()
  for(const kind of ['todo','idea','goal']){
   const input={op:'create',kind,title:'Retained '+kind};await command('life.mutate',input,'create-'+kind);await command('life.mutate',input,'create-'+kind)
  }
  await host.news.refresh();const article=host.news.snapshot().items[0]!
  const conversion={id:article.id,content_hash:article.content_hash,kind:'idea',title:'News idea'}
  await command('news.convert',conversion,'convert-news');await command('news.convert',conversion,'convert-news');await command('news.convert',conversion,'convert-news-again')
  assert.equal((await rows()).filter(row=>row.kind==='profile').length,0)
  assert.equal(host.life.snapshot().ideas.length,2)
  assert.equal(host.life.snapshot().ideas.find(row=>row.title==='News idea')!.news_source!.article_id,article.id)
  await host.close();await resource.close()
  const files=[path,join(root,'personal.json.life.json'),...(await readdir(path+'.memory',{recursive:true,withFileTypes:true})).filter(entry=>entry.isFile()).map(entry=>join(entry.parentPath,entry.name))]
  for(const suffix of ['-wal','-journal'])if((await readdir(root)).includes('memory.sqlite'+suffix))files.push(path+suffix)
  for(const file of files){const bytes=await readFile(file);for(const secret of ['FIRST PRIVATE PROFILE','SECOND PRIVATE PROFILE','SECOND EDITED PROFILE'])assert.equal(bytes.includes(Buffer.from(secret)),false,file+' retains '+secret)}
 }finally{await host.close();await resource.close();await rm(root,{recursive:true,force:true})}
})

test('worker distinguishes purged identifiers, stated evidence trust and stale revisions without leaking content',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-life-errors-')),client=new MemoryLedgerClient(join(root,'memory.sqlite')),prefix='personal:errors:',now=new Date().toISOString()
 const evidence={id:prefix+'e',source_id:prefix+'source',source_kind:'task_result',locator:'fixture',observed_at:now,recorded_at:now,raw_text:'PRIVATE DIAGNOSTIC TEXT',hash:'fixture',trust:'trusted_system'}
 const candidate={entry_id:prefix+'profile',expected_revision:0,kind:'profile',origin:'stated',written_by:'merge',evidence_refs:[evidence.id],content:{text:'PRIVATE DIAGNOSTIC TEXT'},recorded_at:now}
 const code=(expected:string)=>(error:unknown)=>{assert.equal((error as {code:string}).code,expected);assert.doesNotMatch(String(error),/PRIVATE DIAGNOSTIC TEXT/);return true}
 try{
  await client.open();await client.memory('enable_files',{});await client.memory('append_evidence',evidence)
  await assert.rejects(client.memory('merge',candidate),code('STORE_STATED_EVIDENCE_REQUIRED'))
  await client.memory('merge',{...candidate,origin:'inferred'})
  await assert.rejects(client.memory('merge',{...candidate,origin:'inferred'}),code('STORE_STALE_REVISION'))
  await client.memory('purge',{request_id:'purge',entry_prefix:prefix,selection:{kind:'entry',id:candidate.entry_id,expected_revision:1}})
  await assert.rejects(client.memory('merge',candidate),code('STORE_PURGED_ID'))
  await assert.rejects(client.memory('append_evidence',evidence),code('STORE_PURGED_ID'))
 }finally{await client.close();await rm(root,{recursive:true,force:true})}
})


test('a legacy Profile purged before Life load with old metadata stays empty after restart and cannot be recreated',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'nova-life-legacy-version-')),path=join(root,'memory.sqlite'),legacyPath=join(root,'life.json')
 let client=new MemoryLedgerClient(path)
 const makeResource=()=>new SubstrateMemoryResource({client,userId:'legacy-version',model:'unused',gateway:{stream(){throw Error('unexpected model call')},complete(){return Promise.reject(Error('unexpected model call'))}}})
 let resource=makeResource(),life=new LifeService(legacyPath,()=>undefined,resource.lifeBackend())
 const restart=async()=>{await life.close();await resource.close();client=new MemoryLedgerClient(path);resource=makeResource();life=new LifeService(legacyPath,()=>undefined,resource.lifeBackend());await resource.open()}
 try{
  await writeFile(legacyPath,JSON.stringify({...emptyLifeState(),profile:{about:'LEGACY PROFILE',version:41}}))
  await resource.open();await life.open();assert.equal(life.snapshot().profile.version,41)
  await life.close();await resource.close()
  const db=new DatabaseSync(path)
  try{db.exec("UPDATE memory_life_meta SET payload_json=json_remove(payload_json,'$.profile_version')")}finally{db.close()}
  client=new MemoryLedgerClient(path);resource=makeResource();life=new LifeService(legacyPath,()=>undefined,resource.lifeBackend());await resource.open()
  // No Life peek/load occurs after the old-metadata fixture opens and before purge.
  const old=(await resource.list()).entries.find(row=>row.kind==='profile')!
  assert.equal((await resource.purgeEntry(old.id,old.version,'purge-legacy')).status,'complete')
  await restart();await life.open();assert.deepEqual(life.snapshot().profile,{about:'',version:0})
  await assert.rejects(async()=>life.mutate({op:'profile',expected_version:0,about:'NEW LEGACY SUCCESSOR'},'recreate-legacy'));assert.deepEqual(life.snapshot().profile,{about:'',version:0})
 }finally{await life.close();await resource.close();await rm(root,{recursive:true,force:true})}
})
