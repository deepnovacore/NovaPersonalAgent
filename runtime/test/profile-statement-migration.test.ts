import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {DatabaseSync} from 'node:sqlite'
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js'
import {SubstrateMemoryResource} from '../src/memory-substrate/resource.js'

test('a legacy hand-written introduction becomes one user-statement input, idempotently and without losing a later edit',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'profile-statement-')),path=join(root,'memory.sqlite')
 const memory=new SubstrateMemoryResource({client:new MemoryLedgerClient(path),userId:'fixture',model:'fixture',inputConsent:true,personalMemoryEnabled:false,gateway:{async *stream(){/* unused */},complete(){return Promise.reject(Error('must not call model'))}}})
 try{
  await memory.open({deferBackground:true})
  assert.equal(await memory.migrateProfileStatement('',3),false,'nothing to move')
  assert.equal(await memory.migrateProfileStatement('I coordinate a small sample team.',3),true)
  assert.equal(await memory.migrateProfileStatement('I coordinate a small sample team.',3),false,'a second start adds nothing')
  assert.equal(await memory.migrateProfileStatement('I coordinate a small sample team and its notes.',4),true,'a newer version is not lost')
  await memory.close()
  const db=new DatabaseSync(path,{readOnly:true})
  try{
   const rows=db.prepare("SELECT json_extract(payload_json,'$.raw_text') text,json_extract(payload_json,'$.source_kind') kind FROM memory_evidence WHERE json_extract(payload_json,'$.raw_text') LIKE '用户陈述%'").all() as {text:string;kind:string}[]
   assert.equal(rows.length,2);assert.ok(rows.every(row=>row.kind==='conversation'))
   assert.ok(rows.some(row=>row.text.endsWith('I coordinate a small sample team.')))
  }finally{db.close()}
 }finally{await memory.close().catch(()=>{/* already closed */});await rm(root,{recursive:true,force:true})}
})

test('an interrupted migration resumes its grant under current consent, and a later revocation is never overwritten',async()=>{
 const root=await mkdtemp(join(await realpath(tmpdir()),'profile-statement-resume-')),path=join(root,'memory.sqlite')
 const make=(inputConsent:boolean)=>new SubstrateMemoryResource({client:new MemoryLedgerClient(path),userId:'fixture',model:'fixture',inputConsent,personalMemoryEnabled:false,gateway:{async *stream(){/* unused */},complete(){return Promise.reject(Error('must not call model'))}}})
 const grant=()=>{const db=new DatabaseSync(path,{readOnly:true});try{return db.prepare("SELECT payload_json FROM source_grants WHERE source_id LIKE '%profile-statement'").get() as {payload_json:string}|undefined}finally{db.close()}}
 let memory=make(false)
 try{
  // The evidence lands but no grant is written: the same state as a crash between the two steps.
  await memory.open({deferBackground:true});assert.equal(await memory.migrateProfileStatement('I keep sample notes.',2),true);await memory.close()
  assert.equal(grant(),undefined)
  memory=make(true);await memory.open({deferBackground:true})
  assert.equal(await memory.migrateProfileStatement('I keep sample notes.',2),true,'the missing grant is completed')
  await memory.close();assert.ok(grant(),'resumed under the consent in effect now')
  memory=make(true);await memory.open({deferBackground:true})
  await memory.setProcessingConsent('profile-statement',memory.processingGrant(false,2))
  assert.equal(await memory.migrateProfileStatement('I keep sample notes.',2),false,'a revocation is respected')
  await memory.close()
  assert.equal((JSON.parse(grant()!.payload_json) as {extraction_provider:string|null}).extraction_provider,null)
 }finally{await memory.close().catch(()=>{/* already closed */});await rm(root,{recursive:true,force:true})}
})
