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
