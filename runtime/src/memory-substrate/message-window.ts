// Read-only time windows of connected messages (IM, mail) for scheduled runs, plus their cached batch digests.
// Digests and page sets live in their own tables, so the Timeline and Profile pipelines never read or erase them.
import {createHash} from 'node:crypto'
import {z} from 'zod'
import type {LedgerDatabase} from '../memory-ledger/store.js'
import {effectiveEvidence,type EvidenceRecord} from './store.js'
import {profileSourceInput} from './profile-source-input.js'

const id=z.string().min(1).max(512)
const prefix=z.string().regex(/^personal:[^:]+:$/u)
const key=z.string().regex(/^[a-f0-9]{64}$/u)
/** Every provider in the list must be allowed to read a message: the run's model and the digest model. */
const providers=z.array(id).min(1).max(4)
/** Keyset position: the message time as a Julian day (timezone and precision independent) and its id. */
const position=z.object({at:z.number().finite(),id}).strict()
/** A digest may cite every message folded into its batch, so its source list is longer than the batch itself. */
export const MAX_DIGEST_REFS=5000
export const digestValueSchema=z.object({refs:z.array(id).min(1).max(MAX_DIGEST_REFS),points:z.array(z.object({text:z.string().min(1).max(600),refs:z.array(id).max(16)}).strict()).max(12)}).strict()
export type DigestValue=z.infer<typeof digestValueSchema>
/** Cached digests and page sets older than this are dropped; a weekly or daily window never reaches back that far. */
const RETENTION_MS=60*86400000
const requestSchema=z.discriminatedUnion('action',[
 z.object({action:z.literal('read'),source_prefix:prefix,providers,since:z.iso.datetime({offset:true}),before:z.iso.datetime({offset:true}),after:position.nullable().default(null),limit:z.number().int().min(1).max(500).default(500),origin:z.enum(['feishu','phone']).optional()}).strict(),
 z.object({action:z.literal('digest_get'),source_prefix:prefix,providers,keys:z.array(key).max(256)}).strict(),
 z.object({action:z.literal('digest_put'),source_prefix:prefix,key,value:digestValueSchema}).strict(),
 /** A page of digests is cited by one ref; it stays valid only while every digest in it does. */
 z.object({action:z.literal('set_put'),source_prefix:prefix,keys:z.array(key).min(1).max(256)}).strict(),
 z.object({action:z.literal('set_valid'),source_prefix:prefix,providers,sets:z.array(key).min(1).max(128)}).strict(),
])
export type MessageWindowRequest=z.input<typeof requestSchema>
export interface MessageWindowPage {records:EvidenceRecord[];next:{at:number;id:string}|null;omitted:number}
/** One message as a scheduled run's digest sees it; `group` is an opaque conversation key. */
export interface WindowMessage {evidence_id:string;kind:'im'|'mail';observed_at:string;text:string;group:string;sender:string;sender_kind:'person'|'system'|'unknown';self:boolean}
/** How a scheduled run's digest sees one stored message. Mail is one stream: a thread is usually a single message. */
export function windowMessage(e:EvidenceRecord):WindowMessage{
 const attribution=profileSourceInput(e).source!,system=e.source_metadata?.sender_type==='app'
 return {evidence_id:e.id,kind:e.source_kind as 'im'|'mail',observed_at:new Date(e.observed_at).toISOString(),text:e.raw_text??'',group:e.source_kind==='mail'?'mail':attribution.thread_id??e.source_id,sender:attribution.sender_name??attribution.sender_id??'unknown',sender_kind:system?'system':e.source_metadata?.sender_type==='user'?'person':'unknown',self:attribution.relation==='self'}
}
/** Where a message came from: a Feishu connection, or a phone's synced chats with NearSide. Absent: every source. */
export type MessageOrigin='feishu'|'phone'
export interface WindowQuery {providers:readonly string[];since:string;before:string;after:{at:number;id:string}|null;origin?:MessageOrigin;/** Rows per page (default 500). */limit?:number}
export interface WindowResult {messages:WindowMessage[];next:{at:number;id:string}|null;omitted:number}
/** The id of a page set: the digests it holds, in order. */
export const digestSetKey=(keys:readonly string[])=>createHash('sha256').update(JSON.stringify(keys)).digest('hex')

/** A cached digest goes with any message it was built from, within the same user's prefix. */
export function initializeMessageWindow(db:LedgerDatabase):void{
 db.exec(`CREATE TABLE IF NOT EXISTS schedule_digests(prefix TEXT NOT NULL,key TEXT NOT NULL,at INTEGER NOT NULL,value TEXT NOT NULL,PRIMARY KEY(prefix,key));
 CREATE TABLE IF NOT EXISTS schedule_digest_sets(prefix TEXT NOT NULL,key TEXT NOT NULL,at INTEGER NOT NULL,keys TEXT NOT NULL,PRIMARY KEY(prefix,key));
 DROP TRIGGER IF EXISTS schedule_digest_erase;
 CREATE TRIGGER schedule_digest_erase AFTER DELETE ON memory_evidence BEGIN
 DELETE FROM schedule_digests WHERE prefix=substr(OLD.source_id,1,9+instr(substr(OLD.source_id,10),':'))
  AND EXISTS(SELECT 1 FROM json_each(schedule_digests.value,'$.refs') r WHERE r.value=OLD.id); END;`)
}

const readable=(db:LedgerDatabase,evidenceId:string,list:readonly string[])=>{
 let record:EvidenceRecord|null=null
 for(const provider of list){record=effectiveEvidence(db,evidenceId,{purpose:'conversation',provider});if(!record)return null}
 return record?.raw_text?record:null
}
/** A digest is usable only while every message it came from (folded copies included) is readable by every recipient. */
function digest(db:LedgerDatabase,source:string,digestKey:string,list:readonly string[]):DigestValue|null{
 const row=db.prepare('SELECT value FROM schedule_digests WHERE prefix=? AND key=?').get(source,digestKey)
 if(!row)return null
 const parsed=digestValueSchema.safeParse(JSON.parse(String(row.value)))
 return parsed.success&&parsed.data.refs.every(ref=>readable(db,ref,list))?parsed.data:null
}

export function messageWindowOperation(db:LedgerDatabase,input:unknown):unknown{
 const q=requestSchema.parse(input),now=Date.now()
 if(q.action==='digest_put'||q.action==='set_put'){
  db.prepare('DELETE FROM schedule_digests WHERE prefix=? AND at<?').run(q.source_prefix,now-RETENTION_MS)
  db.prepare('DELETE FROM schedule_digest_sets WHERE prefix=? AND at<?').run(q.source_prefix,now-RETENTION_MS)
  if(q.action==='digest_put')db.prepare('INSERT INTO schedule_digests VALUES(?,?,?,?) ON CONFLICT(prefix,key) DO UPDATE SET at=excluded.at,value=excluded.value').run(q.source_prefix,q.key,now,JSON.stringify(q.value))
  else db.prepare('INSERT INTO schedule_digest_sets VALUES(?,?,?,?) ON CONFLICT(prefix,key) DO UPDATE SET at=excluded.at').run(q.source_prefix,digestSetKey(q.keys),now,JSON.stringify(q.keys))
  return q.action==='set_put'?digestSetKey(q.keys):null
 }
 if(q.action==='digest_get'){
  const found:Record<string,DigestValue>={}
  for(const digestKey of q.keys){const value=digest(db,q.source_prefix,digestKey,q.providers);if(value)found[digestKey]=value}
  return found
 }
 if(q.action==='set_valid'){
  return q.sets.every(set=>{
   const row=db.prepare('SELECT keys FROM schedule_digest_sets WHERE prefix=? AND key=?').get(q.source_prefix,set)
   const keys=row?z.array(key).safeParse(JSON.parse(String(row.keys))):null
   return !!keys?.success&&keys.data.every(digestKey=>digest(db,q.source_prefix,digestKey,q.providers)!==null)
  })
 }
 // Oldest first, keyed on (time, id) so later pages never skip or repeat a message. Times compare as instants,
 // whatever offset or precision a connector wrote them with.
 const originPrefix=q.source_prefix+(q.origin==='feishu'?'feishu:':q.origin==='phone'?'space-source:':'')
 const rows=db.prepare(`SELECT id,at FROM (SELECT id,julianday(json_extract(payload_json,'$.observed_at')) at FROM memory_evidence
  WHERE substr(source_id,1,?)=? AND json_extract(payload_json,'$.source_kind') IN ('im','mail') AND (? IS NULL OR substr(source_id,1,?)=?))
  WHERE at>=julianday(?) AND at<julianday(?) AND (at>? OR (at=? AND id>?))
  ORDER BY at,id LIMIT ?`).all(q.source_prefix.length,q.source_prefix,q.origin??null,originPrefix.length,originPrefix,q.since,q.before,q.after?.at??0,q.after?.at??0,q.after?.id??'',q.limit+1)
 const records:EvidenceRecord[]=[];let omitted=0
 for(const row of rows.slice(0,q.limit)){
  const record=readable(db,String(row.id),q.providers)
  if(record){records.push(record);continue}
  // Superseded versions and deleted text are not messages; only a present but unauthorized one is reported.
  const local=effectiveEvidence(db,String(row.id))
  if(local?.raw_text)omitted++
 }
 const last=rows[Math.min(rows.length,q.limit)-1]
 return {records,next:rows.length>q.limit&&last?{at:Number(last.at),id:String(last.id)}:null,omitted} satisfies MessageWindowPage
}
