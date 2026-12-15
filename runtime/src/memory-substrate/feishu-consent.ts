import {z} from 'zod'
import type {LedgerDatabase} from '../memory-ledger/store.js'
import type {MemoryOperation} from './store.js'
import {canonicalJson} from '../text/canonical-json.js'
import {processingGrantSchema,type ProcessingGrant} from './source-state.js'

const request=z.object({action:z.literal('feishu_consent'),scope:z.string().regex(/^personal:[^:]+:feishu:$/u),mode:z.enum(['suspend','reconcile','apply','activate','rescope']),sources:z.array(z.string().min(1).max(512)).max(10000),grant:processingGrantSchema,pending:z.boolean().default(false),removed:z.array(z.string().min(1).max(512)).max(10000).default([]),fit:z.boolean().default(false)}).strict()
const revoked=(grant:ProcessingGrant):ProcessingGrant=>({...grant,extraction_provider:null,embedding_provider:null,conversation_providers:[]})
/**
 * One consent of the scope: its epoch (`scope_revision`) and models. A chat's `revision` is its own counter: a chat removed
 * or added back moves only its own, so the others keep their grant and with it every processing stamp of their messages.
 */
const same=(a:ProcessingGrant,b:ProcessingGrant)=>canonicalJson({...a,revision:0,conversation_providers:[...(a.conversation_providers??[])].sort()})===canonicalJson({...b,revision:0,conversation_providers:[...(b.conversation_providers??[])].sort()})
const active=(grant:ProcessingGrant)=>grant.extraction_provider!==null||grant.embedding_provider!==null||(grant.conversation_providers??[]).length>0

/** All mutations share the enclosing ledger transaction; the TEMP fence starts closed on every worker open. */
export function feishuConsentOperation(db:LedgerDatabase,input:unknown,run:(operation:MemoryOperation,input:unknown)=>unknown):ProcessingGrant{
 const q=request.parse(input),sources=new Set(q.sources)
 if([...q.sources,...q.removed].some(id=>!id.startsWith(q.scope)||id===q.scope))throw Error('STORE_INVALID_OPERATION')
 if(q.mode==='suspend'){db.prepare('DELETE FROM source_session_consents WHERE scope=?').run(q.scope);return q.grant}
 const rows=db.prepare('SELECT source_id,payload_json FROM source_grants WHERE substr(source_id,1,length(?))=?').all(q.scope,q.scope)
 const existing=new Map(rows.map(row=>[String(row.source_id),processingGrantSchema.parse(JSON.parse(String(row.payload_json)))]))
 const write=(id:string,grant:ProcessingGrant)=>run('source_grant',{source_id:id,expected_revision:existing.get(id)?.revision??0,grant})
 // A chat's own next revision, never below the consent's.
 const next=(id:string,grant:ProcessingGrant)=>({...grant,revision:Math.max(grant.revision,(existing.get(id)?.revision??0)+1)})
 const evidence=(id:string)=>!!db.prepare('SELECT 1 FROM memory_evidence WHERE source_id=? LIMIT 1').get(id)
 // syncChat records a selected source before fetching; an empty chat has neither a grant nor evidence.
 const consistent=[...sources].every(id=>{const grant=existing.get(id);return grant?same(grant,q.grant):!active(q.grant)||!evidence(id)})&&[...existing].every(([id,grant])=>sources.has(id)||!active(grant))
 const held=()=>active(q.grant)&&[...existing.values()].every(grant=>!active(grant)||same(grant,q.grant))
 /**
  * Added chats take the held consent and removed ones are withdrawn, each at its own next revision; every other chat is left
  * as it is. A chat named as removed is withdrawn above the consent even before its first grant (or under an older
  * withdrawal), so one written late (a message being read
  * when it was removed) is older and never admitted.
  */
 const fit=()=>{
  for(const id of sources){const grant=existing.get(id);if(grant?!same(grant,q.grant):evidence(id))write(id,next(id,q.grant))}
  for(const [id,grant] of existing)if(!sources.has(id)&&active(grant))write(id,next(id,revoked(grant)))
  for(const id of q.removed){const grant=existing.get(id);if(!sources.has(id)&&(!grant||!active(grant)&&grant.revision<=q.grant.revision))write(id,{...revoked(q.grant),revision:Math.max(q.grant.revision,grant?.revision??0)+1})}
 }
 if(q.mode==='rescope'){
  // A scope that does not hold this consent is refused: the caller consents anew.
  const session=db.prepare('SELECT payload_json FROM source_session_consents WHERE scope=?').get(q.scope)
  if(!session||!same(processingGrantSchema.parse(JSON.parse(String(session.payload_json))),q.grant)||!held())throw Error('STORE_STALE_REVISION')
  fit();return q.grant
 }
 if(q.mode==='activate'){
  if(!consistent||q.pending)throw Error('STORE_STALE_REVISION')
  db.prepare('INSERT INTO source_session_consents VALUES(?,?) ON CONFLICT(scope) DO UPDATE SET payload_json=excluded.payload_json').run(q.scope,canonicalJson(q.grant))
  // A scheduler may have scanned while startup admission was closed. Replay grant events without changing consent.
  db.prepare('UPDATE source_grants SET payload_json=payload_json WHERE substr(source_id,1,length(?))=?').run(q.scope,q.scope)
  return q.grant
 }
 db.prepare('DELETE FROM source_session_consents WHERE scope=?').run(q.scope)
 if(q.mode==='reconcile'&&!q.pending&&consistent)return q.grant
 // The grants and the saved choice disagree but hold one consent (the process stopped between fitting one and saving the
 // other, or after a chat's first messages and before its grant): while organizing is on, fit the grants to the choice
 // instead of withdrawing every chat.
 if(q.mode==='reconcile'&&!q.pending&&q.fit&&held()){fit();return q.grant}
 // A new consent is a new epoch: chats' own revisions may differ, so only the epoch tells one consent from the last.
 let maximum=0,epoch=0;for(const grant of existing.values()){maximum=Math.max(maximum,grant.revision);epoch=Math.max(epoch,grant.scope_revision)}
 const revision=q.mode==='reconcile'?Math.max(q.grant.revision,maximum)+1:Math.max(q.grant.revision,maximum+1)
 const grant=processingGrantSchema.parse({...q.grant,revision,scope_revision:existing.size?Math.max(q.grant.scope_revision,epoch+1):q.grant.scope_revision,...(q.mode==='reconcile'?{extraction_provider:null,embedding_provider:null,conversation_providers:[]}: {})})
 for(const id of new Set([...existing.keys(),...sources]))write(id,sources.has(id)?grant:revoked(grant))
 return grant
}
