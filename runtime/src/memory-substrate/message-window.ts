// Read-only time windows of connected messages (IM, mail) for scheduled runs, plus their cached batch digests.
import {z} from 'zod'
import type {LedgerDatabase} from '../memory-ledger/store.js'
import {effectiveEvidence,type EvidenceRecord} from './store.js'
import {profileSourceInput} from './profile-source-input.js'

const id=z.string().min(1).max(512)
const prefix=z.string().regex(/^personal:[^:]+:$/u)
/** Every provider in the list must be allowed to read a message: the run's model and the digest model. */
const providers=z.array(id).min(1).max(4)
const position=z.object({at:z.string(),id}).strict()
export const DIGEST_KIND='schedule_digest'
export const digestValueSchema=z.object({refs:z.array(id).min(1).max(2000),points:z.array(z.object({text:z.string().min(1).max(600),refs:z.array(id).max(16)}).strict()).max(12)}).strict()
export type DigestValue=z.infer<typeof digestValueSchema>
const requestSchema=z.discriminatedUnion('action',[
 z.object({action:z.literal('read'),source_prefix:prefix,providers,since:z.iso.datetime({offset:true}),before:z.iso.datetime({offset:true}),after:position.nullable().default(null),limit:z.number().int().min(1).max(500).default(500)}).strict(),
 z.object({action:z.literal('digest_get'),source_prefix:prefix,providers,keys:z.array(id).max(256)}).strict(),
 z.object({action:z.literal('digest_put'),source_prefix:prefix,key:id,value:digestValueSchema}).strict(),
])
export type MessageWindowRequest=z.input<typeof requestSchema>
export interface MessageWindowPage {records:EvidenceRecord[];next:{at:string;id:string}|null;omitted:number}
/** One message as a scheduled run's digest sees it; `group` is an opaque conversation key. */
export interface WindowMessage {evidence_id:string;kind:'im'|'mail';observed_at:string;text:string;group:string;sender:string;sender_kind:'person'|'system'|'unknown';self:boolean}
/** How a scheduled run's digest sees one stored message. Mail is one stream: a thread is usually a single message. */
export function windowMessage(e:EvidenceRecord):WindowMessage{
 const attribution=profileSourceInput(e).source!,system=e.source_metadata?.sender_type==='app'
 return {evidence_id:e.id,kind:e.source_kind as 'im'|'mail',observed_at:e.observed_at,text:e.raw_text??'',group:e.source_kind==='mail'?'mail':attribution.thread_id??e.source_id,sender:attribution.sender_name??attribution.sender_id??'unknown',sender_kind:system?'system':e.source_metadata?.sender_type==='user'?'person':'unknown',self:attribution.relation==='self'}
}
export interface WindowQuery {providers:readonly string[];since:string;before:string;after:{at:string;id:string}|null}
export interface WindowResult {messages:WindowMessage[];next:{at:string;id:string}|null;omitted:number}

/** A cached digest goes with any message it was built from. */
export function initializeMessageWindow(db:LedgerDatabase):void{
 db.exec(`DROP TRIGGER IF EXISTS schedule_digest_erase;
 CREATE TRIGGER schedule_digest_erase AFTER DELETE ON memory_evidence BEGIN
 DELETE FROM processing_decisions WHERE kind='${DIGEST_KIND}' AND EXISTS(SELECT 1 FROM json_each(processing_decisions.value,'$.refs') r WHERE r.value=OLD.id); END;`)
}

const readable=(db:LedgerDatabase,evidenceId:string,list:readonly string[])=>{
 let record:EvidenceRecord|null=null
 for(const provider of list){record=effectiveEvidence(db,evidenceId,{purpose:'conversation',provider});if(!record)return null}
 return record?.raw_text?record:null
}

export function messageWindowOperation(db:LedgerDatabase,input:unknown):unknown{
 const q=requestSchema.parse(input)
 if(q.action==='digest_put'){
  db.prepare('INSERT INTO processing_decisions(prefix,kind,id,value) VALUES(?,?,?,?) ON CONFLICT(prefix,kind,id) DO UPDATE SET value=excluded.value').run(q.source_prefix,DIGEST_KIND,q.key,JSON.stringify(q.value))
  return null
 }
 if(q.action==='digest_get'){
  const found:Record<string,DigestValue>={}
  for(const key of q.keys){
   const row=db.prepare('SELECT value FROM processing_decisions WHERE prefix=? AND kind=? AND id=?').get(q.source_prefix,DIGEST_KIND,key)
   if(!row)continue
   const parsed=digestValueSchema.safeParse(JSON.parse(String(row.value)))
   // A digest is usable only while every message it came from is still readable by every recipient.
   if(parsed.success&&parsed.data.refs.every(ref=>readable(db,ref,q.providers)))found[key]=parsed.data
  }
  return found
 }
 const since=new Date(q.since).toISOString(),before=new Date(q.before).toISOString()
 // Oldest first, keyed on (observed_at,id) so later pages never skip or repeat a message.
 const rows=db.prepare(`SELECT id,json_extract(payload_json,'$.observed_at') at FROM memory_evidence
  WHERE substr(source_id,1,?)=? AND json_extract(payload_json,'$.source_kind') IN ('im','mail')
  AND json_extract(payload_json,'$.observed_at')>=? AND json_extract(payload_json,'$.observed_at')<?
  AND (json_extract(payload_json,'$.observed_at')>? OR (json_extract(payload_json,'$.observed_at')=? AND id>?))
  ORDER BY at,id LIMIT ?`).all(q.source_prefix.length,q.source_prefix,since,before,q.after?.at??'',q.after?.at??'',q.after?.id??'',q.limit+1)
 const records:EvidenceRecord[]=[];let omitted=0
 for(const row of rows.slice(0,q.limit)){
  const record=readable(db,String(row.id),q.providers)
  if(record){records.push(record);continue}
  // Superseded versions and deleted text are not messages; only a present but unauthorized one is reported.
  const local=effectiveEvidence(db,String(row.id))
  if(local?.raw_text)omitted++
 }
 const last=rows[Math.min(rows.length,q.limit)-1]
 return {records,next:rows.length>q.limit&&last?{at:String(last.at),id:String(last.id)}:null,omitted} satisfies MessageWindowPage
}
