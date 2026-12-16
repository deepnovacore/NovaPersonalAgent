import {initializeEngineOutbox,engineOutboxOperation} from './engine-outbox.js'
import {initializeSpaceSources,spaceSourceOperation} from './space-source-input.js'
import {diaryContentSchema,localDateFormatter} from './diary.js'
import {initializeExplicitMemory,explicitMemoryOperation} from './explicit-memory.js'
import {imMetadataSchema} from '../memory/provenance.js'
import {searchSourceEvidence} from './source-retrieval.js'
import {initializePurge,isPermanentlyPurged} from './purge.js'
import {normalizeWorkspaceContent,projectWorkspaceRevision} from './workspace-projections.js'
import {initializeLife,lifeOperation,normalizeLifeContent} from './life-operations.js'
import {queueMemoryFiles,flushMemoryFiles,readMemoryFiles,validateMemoryFiles} from './file-authority.js'
import {initializeRetrieval,memoryRetrieval} from './retrieval.js'
import {createHash} from 'node:crypto'
import {z} from 'zod'
import {canonicalJson} from '../text/canonical-json.js'
import {trustSchema} from '../core/events.js'
import type {LedgerDatabase} from '../memory-ledger/store.js'
import {initializeSourceState,correctionProcessingGrant,isCurrentEvidence,allowsProcessing,processingWithdrawn,readProcessingGrant,sourceObjectFor,readConnection,sha256} from './source-state.js'
import {sourceOperation} from './source-operations.js'
import {SensitiveContentPolicy} from '../memory/sensitivity.js'
import {initializeSourceProcessing,sourceProcessingOperation} from './source-processing.js'
import {initializeMessageWindow,messageWindowOperation} from './message-window.js'
import {initializeSpaceMirror,sendPending,spaceMirrorOperation} from './space-mirror.js'

const id = z.string().min(1).max(512)
const date = z.iso.datetime({offset:true})
const object = z.record(z.string(), z.json())
export const EvidenceRecordSchema = z.object({
  id, source_id:id, source_kind:z.enum(['conversation','file','mail','calendar','im','photo','task_result','user_correction']),
  consent:z.object({provider_fingerprint:id}).optional(),
  source_metadata:imMetadataSchema.optional(),
  locator:z.string().max(4096), cursor:z.string().max(4096).nullable().default(null),
  observed_at:date, recorded_at:date, raw_text:z.string().max(2_000_000).nullable(),
  extracted:object.default({}), hash:z.string().min(1).max(128),
  sensitivity:z.object({policy_version:z.string(),redactions:z.array(z.string())}).default({policy_version:'1',redactions:[]}),
  retention_until:date.nullable().default(null), trust:trustSchema,
}).strict()
export type EvidenceRecord = z.infer<typeof EvidenceRecordSchema>
export const timelineEvidenceVersion=(record:EvidenceRecord,stamp:unknown):string=>sha256(canonicalJson({hash:record.hash,metadata:record.source_metadata??null,stamp}))
export const CandidateSchema = z.object({
  entry_id:id, expected_revision:z.number().int().nonnegative().optional(),
  kind:z.enum(['fact','preference','plan','concern','commitment','entity','topic','LogicalWorkspace','WorkspaceInstance','RelationCard','todo','idea','goal','profile','memory_summary','soul','diary']),
  origin:z.enum(['stated','inferred']), written_by:z.enum(['merge','user_correction']),
  evidence_refs:z.array(id).min(1).max(256), entity_refs:z.array(id).max(256).default([]),
  content:object, valid_until:date.nullable().default(null),
  op:z.enum(['add','update','tombstone']).optional(), recorded_at:date,
}).strict().superRefine((value, ctx) => {
  if (value.kind === 'commitment' && value.op !== 'tombstone') {
    if ((typeof value.content.direction!=='string'||!['owed_by_me','owed_to_me'].includes(value.content.direction)) || (typeof value.content.status!=='string'||!['open','done','dropped'].includes(value.content.status)) || !(value.content.due === null || date.safeParse(value.content.due).success)) ctx.addIssue({code:'custom',message:'invalid commitment'})
  }
  if (value.written_by === 'user_correction' && value.origin !== 'stated') ctx.addIssue({code:'custom',message:'corrections must be stated'})
})
export type Candidate = z.infer<typeof CandidateSchema>
export const EntryRevisionSchema = z.object({
  entry_id:id,revision:z.number().int().positive(),supersedes:z.number().int().positive().nullable(),
  kind:z.string(),origin:z.enum(['stated','inferred']),written_by:z.enum(['merge','user_correction']),
  evidence_refs:z.array(id).min(1),entity_refs:z.array(id),content:object,valid_until:date.nullable(),
  op:z.enum(['add','update','tombstone']),recorded_at:date,
}).strict()
export type EntryRevision = z.infer<typeof EntryRevisionSchema>
export function contentHash(text:string):string {return createHash('sha256').update(text.normalize('NFKC').trim().replace(/\s+/gu,' ').toLowerCase()).digest('hex')}

function normalized(value:unknown):unknown {
  if(typeof value==='string')return value.normalize('NFKC').trim().replace(/\s+/gu,' ')
  if(Array.isArray(value))return value.map(normalized)
  if(value && typeof value==='object')return Object.fromEntries(Object.entries(value).map(([key,item])=>[key,normalized(item)]))
  return value
}

/** The sole revision decision; caller supplies persisted suppression and deletion state. */
export function merge(current:EntryRevision|null,candidate:Candidate,policy:{suppressed?:boolean;evidenceDeleted?:boolean}={}):EntryRevision|null {
  if (candidate.expected_revision !== undefined && candidate.expected_revision !== (current?.revision ?? 0)) throw new Error('STORE_STALE_REVISION')
  if (policy.suppressed && candidate.written_by !== 'user_correction') return null
  if (current?.origin==='stated' && candidate.origin==='inferred' && !policy.evidenceDeleted) return null
  if (current?.written_by === 'user_correction' && candidate.written_by !== 'user_correction' && !policy.evidenceDeleted) return null
  if (current?.op === 'tombstone' && candidate.op === 'tombstone') return null
  if (current && current.op !== 'tombstone' && candidate.op !== 'tombstone' && current.kind === candidate.kind && canonicalJson(normalized(current.content)) === canonicalJson(normalized(candidate.content)) && current.origin === candidate.origin && current.valid_until === candidate.valid_until && canonicalJson(current.evidence_refs) === canonicalJson(candidate.evidence_refs) && canonicalJson(current.entity_refs) === canonicalJson(candidate.entity_refs)) return null
  const fields={...candidate};delete fields.expected_revision
  return EntryRevisionSchema.parse({...fields,revision:(current?.revision??0)+1,supersedes:current?.revision??null,op:candidate.op === 'tombstone'?'tombstone':current?'update':'add'})
}

export function initializeMemory(database:LedgerDatabase):void {
  initializeSpaceSources(database)
  initializeExplicitMemory(database)
  initializePurge(database)
  initializeLife(database)
  initializeSourceState(database)
  initializeRetrieval(database)
  database.exec(`CREATE TABLE IF NOT EXISTS memory_evidence(id TEXT PRIMARY KEY,source_id TEXT NOT NULL,hash TEXT NOT NULL,payload_json TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS memory_message_heads(key TEXT PRIMARY KEY,evidence_id TEXT NOT NULL REFERENCES memory_evidence(id) ON DELETE CASCADE);
    CREATE TABLE IF NOT EXISTS memory_evidence_first_retention(evidence_id TEXT PRIMARY KEY REFERENCES memory_evidence(id) ON DELETE CASCADE,retention_until TEXT NOT NULL);
    CREATE TRIGGER IF NOT EXISTS memory_evidence_first_retention_delete AFTER DELETE ON memory_evidence BEGIN DELETE FROM memory_evidence_first_retention WHERE evidence_id=OLD.id; END;
    CREATE INDEX IF NOT EXISTS memory_evidence_source ON memory_evidence(source_id);
    CREATE INDEX IF NOT EXISTS memory_evidence_profile_time ON memory_evidence(json_extract(payload_json,'$.observed_at') DESC,id DESC) WHERE json_extract(payload_json,'$.source_kind') IN ('im','mail');
    CREATE INDEX IF NOT EXISTS memory_evidence_conversation_time ON memory_evidence(json_extract(payload_json,'$.observed_at') DESC) WHERE json_extract(payload_json,'$.source_kind')='conversation';
    CREATE TABLE IF NOT EXISTS memory_revisions(entry_id TEXT NOT NULL,revision INTEGER NOT NULL,payload_json TEXT NOT NULL,PRIMARY KEY(entry_id,revision));
    CREATE TABLE IF NOT EXISTS memory_suppressed(hash TEXT PRIMARY KEY);
    CREATE TABLE IF NOT EXISTS memory_deleted_sources(source_id TEXT PRIMARY KEY);
    CREATE TABLE IF NOT EXISTS memory_legacy_suppressed(scope TEXT NOT NULL,hash TEXT NOT NULL,PRIMARY KEY(scope,hash));
    CREATE TABLE IF NOT EXISTS memory_file_outbox(slot INTEGER PRIMARY KEY CHECK(slot=1),payload_json TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS memory_extractions(evidence_id TEXT NOT NULL,attempt_id TEXT NOT NULL,payload_json TEXT NOT NULL,PRIMARY KEY(evidence_id,attempt_id));`)
  initializeSourceProcessing(database)
  initializeMessageWindow(database)
  initializeEngineOutbox(database)
  initializeSpaceMirror(database)
}
const DIARY_EVIDENCE_PER_DAY=64
/** What per-message extraction wrote: these, and the contacts it made for commitments. */
const EXTERNAL_EXPIRY_KINDS=new Set(['fact','preference','plan','concern','commitment','entity'])
const scrubber = new SensitiveContentPolicy()
function scrub(value:unknown, redactions:string[],path='content'):unknown {
  if (typeof value === 'string') {const result=scrubber.scrub(path,value);if(result.kind==='clean')return value;redactions.push(path);return result.kind==='redacted'?result.value:null}
  if (Array.isArray(value))return value.map((item,index)=>scrub(item,redactions,`${path}.${index}`))
  if (value && typeof value==='object')return Object.fromEntries(Object.entries(value).map(([key,item])=>[key,scrub(item,redactions,`${path}.${key}`)]))
  return value
}
function rows(db:LedgerDatabase,sql:string,...args:string[]):unknown[] {return db.prepare(sql).all(...args).map(row=>JSON.parse(String(row.payload_json)) as unknown)}
function current(db:LedgerDatabase,entryId:string):EntryRevision|null {const row=db.prepare('SELECT payload_json FROM memory_revisions WHERE entry_id=? ORDER BY revision DESC LIMIT 1').get(entryId);return row?EntryRevisionSchema.parse(JSON.parse(String(row.payload_json))):null}
function all(db:LedgerDatabase):EntryRevision[]{return rows(db,'SELECT r.payload_json FROM memory_revisions r JOIN (SELECT entry_id,MAX(revision) revision FROM memory_revisions GROUP BY entry_id) latest USING(entry_id,revision) ORDER BY r.entry_id').map(row=>EntryRevisionSchema.parse(row))}
export function fileDerivedInference(db:LedgerDatabase,row:EntryRevision):boolean{
  return row.origin==='inferred'&&row.written_by!=='user_correction'&&row.evidence_refs.some(ref=>evidence(db,ref)?.source_kind==='file')
}
function evidence(db:LedgerDatabase,evidenceId:string):EvidenceRecord|null {const row=db.prepare('SELECT payload_json FROM memory_evidence WHERE id=?').get(evidenceId);return row?EvidenceRecordSchema.parse(JSON.parse(String(row.payload_json))):null}
export function effectiveEvidence(db:LedgerDatabase,evidenceId:string,options:{purpose:'local'|'extraction'|'embedding'|'conversation';provider?:string}={purpose:'local'}):EvidenceRecord|null {
  const ref=evidence(db,evidenceId);if(!ref)return null
  if(!isCurrentEvidence(db,ref.id,ref.source_id))return null
  if(ref.source_kind==='im'||ref.source_kind==='mail'){
    const head=db.prepare('SELECT evidence_id FROM memory_message_heads WHERE key=?').get(sha256(canonicalJson([ref.source_id,ref.locator])))
    if(head&&head.evidence_id!==ref.id)return null
  }
  if(ref.retention_until!==null&&Date.parse(ref.retention_until)<=Date.now())return null
  if(options.purpose!=='local'&&(!options.provider||!allowsProcessing(db,ref.source_id,options.purpose,options.provider)))return null
  if(db.prepare('SELECT hash FROM memory_suppressed WHERE hash=?').get(ref.hash))return null
  if(ref.raw_text!==null&&db.prepare('SELECT hash FROM memory_legacy_suppressed WHERE hash=? AND substr(?,1,length(scope))=scope').get(createHash('sha256').update(ref.raw_text.normalize('NFKC').trim().toLowerCase()).digest('hex'),ref.source_id))return null
  return ref
}
export function processingStamp(db:LedgerDatabase,ids:readonly string[],purpose:'extraction'|'embedding'|'conversation',provider:string):string|null{
  const records=ids.map(id=>effectiveEvidence(db,id,{purpose,provider}));if(!records.length||records.some(e=>e===null))return null
  return sha256(canonicalJson(records.map(e=>{const object=sourceObjectFor(db,e!.source_id);return {id:e!.id,grant:readProcessingGrant(db,e!.source_id),activation:object?.activation_revision??null,fence:object?readConnection(db,object.connection_id)?.fence:null}})))
}
export const retrievalEvidence=(db:LedgerDatabase,id:string):EvidenceRecord|null=>effectiveEvidence(db,id)
/** The record as derived work is keyed to it: a retention later extended by reading the text again reads as the first one. */
export function evidenceForStamp(db:LedgerDatabase,record:EvidenceRecord):EvidenceRecord{
  const first=db.prepare('SELECT retention_until FROM memory_evidence_first_retention WHERE evidence_id=?').get(record.id)?.retention_until
  return typeof first==='string'?{...record,retention_until:first}:record
}
function write(db:LedgerDatabase,candidate:Candidate,deleted=false):EntryRevision|null {
  if(isPermanentlyPurged(db,candidate.entry_id))throw Error('STORE_PURGED_ID')
  const previous=current(db,candidate.entry_id)
  if(candidate.expected_revision!==undefined&&candidate.expected_revision!==(previous?.revision??0))throw Error('STORE_STALE_REVISION')
  const refs=candidate.evidence_refs.map(ref=>evidence(db,ref))
  if(!deleted&&candidate.written_by!=='user_correction'&&refs.some(ref=>ref&&db.prepare('SELECT 1 FROM memory_suppressed WHERE hash=?').get(ref.hash)))return previous
  if(!deleted&&refs.some(ref=>ref!==null&&!retrievalEvidence(db,ref.id)))throw Error('STORE_NOT_FOUND')
  if (!deleted && (refs.every(ref=>ref===null)||refs.some((ref,index)=>ref===null&&!previous?.evidence_refs.includes(candidate.evidence_refs[index]!)))) throw new Error('STORE_NOT_FOUND')
  if (candidate.origin==='stated' && refs.every(ref=>ref?.trust!=='trusted_user')) throw new Error('STORE_STATED_EVIDENCE_REQUIRED')
  const redactions:string[]=[]
  candidate=CandidateSchema.parse({...candidate,content:candidate.op==='tombstone'?scrub(candidate.content,redactions):normalizeWorkspaceContent(candidate.kind,normalizeLifeContent(candidate.kind,scrub(candidate.content,redactions) as Candidate['content'],previous?.content),previous?.content,candidate.written_by==='user_correction')})
  const next=merge(previous,candidate,{suppressed:refs.some(ref=>ref && (db.prepare('SELECT hash FROM memory_suppressed WHERE hash=?').get(ref.hash)!==undefined || (ref.raw_text!==null && db.prepare('SELECT hash FROM memory_legacy_suppressed WHERE hash=? AND substr(?,1,length(scope))=scope').get(createHash('sha256').update(ref.raw_text.normalize('NFKC').trim().toLowerCase()).digest('hex'),ref.source_id)!==undefined))),evidenceDeleted:deleted})
  if(next){
    db.prepare('INSERT INTO memory_revisions VALUES(?,?,?)').run(next.entry_id,next.revision,canonicalJson(next))
    db.prepare('DELETE FROM memory_vectors WHERE entry_id=?').run(next.entry_id)
    projectWorkspaceRevision(db,next,previous)
    queueMemoryFiles(db)
    if(previous && previous.kind!=='diary' && candidate.written_by==='user_correction'){
      for(const ref of previous.evidence_refs){const old=evidence(db,ref);if(old&&!candidate.evidence_refs.includes(ref))db.prepare('INSERT OR IGNORE INTO memory_suppressed VALUES(?)').run(old.hash)}
      db.exec("DELETE FROM memory_vectors WHERE entry_id IN (SELECT r.entry_id FROM memory_revisions r,json_each(r.payload_json,'$.evidence_refs') refs JOIN memory_evidence e ON e.id=refs.value JOIN memory_suppressed s ON s.hash=e.hash)")
    }
  }
  return next??current(db,candidate.entry_id)
}
/**
 * An issue or pull request is timeline and brief input only while it waits on the user and only from consent onwards.
 * The stored flag was set when the item was read, so it is checked again against what the connection allows now.
 */
function gitHubCaptured(db:LedgerDatabase,record:EvidenceRecord):boolean{
  if(record.source_metadata?.provider!=='github')return true
  if(record.source_metadata.auto_capture!==true)return false
  const object=sourceObjectFor(db,record.source_id);if(!object)return true
  const scope=readConnection(db,object.connection_id)?.scope as {selection?:{captureAfter?:unknown}|null}|null|undefined,after=scope?.selection?.captureAfter
  return typeof after==='string'&&Date.parse(record.observed_at)>=Date.parse(after)
}
export type MemoryOperation = 'engine_outbox'|'space_ledger'|'flush_files'|'space_source_input'|'space_source_inputs'|'space_source_forget_sender'|'space_source_snapshot'|'space_source_refs'|'explicit_begin'|'explicit_write'|'explicit_lookup'|'timeline_evidence'|'timeline_retired'|'message_window'|'source_search'|'source_processing'|'append_evidence_batch'|'invalidate_message'|'profile_evidence'|'purge_index_complete'|'purge'|'purge_status'|'conversation_snapshot'|'enable_files'|'commit_diary'|'diary_evidence'|'diary_withheld'|'diary_closed'|'commit_consolidation'|'life_load'|'life_mutate'|'life_capture_im'|'daily_evidence'|'im_context'|'append_evidence'|'merge'|'list'|'history'|'evidence'|'delete_source'|'expire'|'expire_external'|'restore_external'|'forget'|'record_extraction'|'record_evidence_batch'|'migrate_legacy'|'pending_evidence'|'extraction_done'|'pending_vectors'|'write_vectors'|'search'|'retrieval_evidence'|'source_connection'|'source_apply_page'|'source_pending'|'source_revision'|'invalidate_evidence'|'source_grant'|'processing_evidence'|'extraction_ticket'|'commit_extraction'|'processing_stamp'|'source_events'
export function memoryOperation(db:LedgerDatabase,operation:MemoryOperation,input:unknown,transaction=true):unknown {
  const value=z.record(z.string(),z.unknown()).parse(input)
  const deferFiles=operation==='explicit_write'&&z.boolean().parse(value.defer_files??false)
  const skipFileReconcile=operation==='list'&&z.boolean().parse(value.skip_file_reconcile??false)
  // These ledger reads may observe committed state while its mirror is pending. With
  // no outbox, retain normal reconciliation (including admission of hand edits).
  const pendingRead=(operation==='explicit_begin'||operation==='explicit_lookup'||skipFileReconcile)
    &&db.prepare('SELECT 1 FROM memory_file_outbox WHERE slot=1').get()!==undefined
  const ledgerOnly=isLedgerOnlyOperation(operation,value)||pendingRead
  if(transaction&&!ledgerOnly)reconcileMemoryFiles(db)
  // Local writes and purges made while a sync round was out reach the ledger before the inbound pass, so its
  // conflict rules decide them and the Space's older version is not written over them (or a purge undone).
  if(transaction&&operation==='space_ledger')sendPending(db)
  if(transaction)db.exec('BEGIN IMMEDIATE')
  let committed=false
  try {
    let result:unknown=null
    switch(operation){
      case 'engine_outbox':result=engineOutboxOperation(db,input);break
      case 'space_ledger':result=spaceMirrorOperation(db,input);break
      case 'explicit_begin':case 'explicit_write':case 'explicit_lookup':result=explicitMemoryOperation(db,operation,input,(op,v)=>memoryOperation(db,op,v,false));break
      case 'space_source_input':case 'space_source_inputs':case 'space_source_forget_sender':case 'space_source_snapshot':result=spaceSourceOperation(db,operation,input,(op,v)=>memoryOperation(db,op,v,false));break
      case 'source_search':result=searchSourceEvidence(db,input);break;
      case 'source_processing':result=sourceProcessingOperation(db,input);break;
      case 'message_window':result=messageWindowOperation(db,input);break;
      case 'life_load':case 'life_mutate':case 'life_capture_im':result=lifeOperation(db,operation,input,(op,v)=>memoryOperation(db,op,v,false));break
      case 'source_connection':case 'source_apply_page':case 'source_pending':case 'source_revision':case 'source_grant':case 'extraction_ticket':case 'commit_extraction':case 'source_events':result=sourceOperation(db,operation,input,(op,v)=>memoryOperation(db,op,v,false));break
      case 'conversation_snapshot': {
        const q=z.object({entry_prefix:id,consumer:id}).strict().parse(value)
        const now=Date.now()
        // Range-scan the prefix instead of materialising every entry revision in the ledger.
        const rows=db.prepare(`SELECT r.payload_json FROM memory_revisions r JOIN (
          SELECT entry_id,MAX(revision) revision FROM memory_revisions
          WHERE entry_id>=? AND entry_id<? GROUP BY entry_id) latest USING(entry_id,revision)
          ORDER BY r.entry_id`).all(q.entry_prefix,q.entry_prefix+'\u{10ffff}')
        result=rows.map(row=>EntryRevisionSchema.parse(JSON.parse(String(row.payload_json))))
          .filter(row=>row.entry_id.startsWith(q.entry_prefix)&&row.op!=='tombstone'&&!fileDerivedInference(db,row)&&(row.valid_until===null||Date.parse(row.valid_until)>now)&&row.evidence_refs.every(ref=>effectiveEvidence(db,ref,{purpose:'conversation',provider:q.consumer})!==null))
        break
      }
      case 'processing_stamp':{
        const purpose=z.enum(['extraction','embedding','conversation']).parse(value.purpose),provider=id.parse(value.provider),refs=z.array(id).min(1).max(256)
        result=value.groups===undefined?processingStamp(db,refs.parse(value.ids),purpose,provider):z.array(refs).max(256).parse(value.groups).map(ids=>processingStamp(db,ids,purpose,provider))
        break
      }
      case 'profile_evidence':{
        const q=z.object({source_prefix:z.string().min(1).startsWith('personal:').endsWith(':'),provider:id,ids:z.array(id).max(256).optional(),participants:z.boolean().optional()}).strict().parse(input)
        const records:EvidenceRecord[]=[],buckets=new Map<string,EvidenceRecord[]>()
        if(q.ids?.some(value=>!value.startsWith(q.source_prefix)))throw Error('STORE_INVALID_OPERATION')
        const candidates=q.ids?q.ids.map(id=>({id})):db.prepare(`SELECT id FROM memory_evidence WHERE substr(source_id,1,?)=? AND json_extract(payload_json,'$.source_kind') IN ('im','mail') AND (
          (json_extract(payload_json,'$.source_kind')='im' AND (json_extract(payload_json,'$.source_metadata.sender_id')=json_extract(payload_json,'$.source_metadata.recipient_id') OR json_extract(payload_json,'$.source_metadata.mention')='direct')) OR
          (json_extract(payload_json,'$.source_kind')='mail' AND json_extract(payload_json,'$.source_metadata.sender_id')=json_extract(payload_json,'$.source_metadata.account_id')))
          ORDER BY json_extract(payload_json,'$.observed_at') DESC,id DESC LIMIT 4096`).all(q.source_prefix.length,q.source_prefix)
        // Other people's messages are read only when the user switched that on, and from their own query so they never crowd out the user's messages.
        const others=q.participants&&!q.ids?db.prepare(`SELECT id FROM memory_evidence WHERE substr(source_id,1,?)=? AND json_extract(payload_json,'$.source_kind')='im' AND json_extract(payload_json,'$.source_metadata.sender_id') IS NOT json_extract(payload_json,'$.source_metadata.recipient_id') AND json_extract(payload_json,'$.source_metadata.mention') IS NOT 'direct' ORDER BY json_extract(payload_json,'$.observed_at') DESC,id DESC LIMIT 4096`).all(q.source_prefix.length,q.source_prefix):[]
        for(const row of [...candidates,...others]){
          const record=effectiveEvidence(db,String(row.id),{purpose:'extraction',provider:q.provider})
          const metadata=record?.source_metadata
          const own=record?.source_kind==='im'?metadata?.sender_id===metadata?.recipient_id:record?.source_kind==='mail'&&metadata?.sender_id===metadata?.account_id
          const direct=record?.source_kind==='im'&&metadata?.mention==='direct'
          const bucket=record?.source_kind+':'+(own?'self':direct||record?.source_kind==='mail'?'addressed':'participant')
          const head=record&&db.prepare('SELECT evidence_id FROM memory_message_heads WHERE key=?').get(createHash('sha256').update(canonicalJson([record.source_id,record.locator])).digest('hex'))
          const superseded=head?head.evidence_id!==record?.id:record&&db.prepare("SELECT 1 FROM memory_evidence WHERE source_id=? AND json_extract(payload_json,'$.locator')=? AND rowid>(SELECT rowid FROM memory_evidence WHERE id=?) LIMIT 1").get(record.source_id,record.locator,record.id)
          if(superseded||!record?.raw_text||!metadata||(!own&&!direct&&!(q.participants&&record.source_kind==='im'))||Date.parse(record.observed_at)>Date.now())continue
          if(q.ids)records.push(record)
          else{const list=buckets.get(bucket)??[];list.push(record);buckets.set(bucket,list)}
        }
        // Each kind keeps 32 messages spread over its whole window rather than only its newest 32: a profile is about what lasts,
        // and the latest day alone would stand for a month. Each calendar day (UTC) keeps the message whose id hashes lowest,
        // newest days first; places left over go to the next-lowest of the busiest days. Days never move, so a new message
        // changes at most the pick of its own day, and the sample (and the profile inputs keyed on it) stays put.
        if(!q.ids)for(const list of buckets.values()){
          if(list.length<=32){records.push(...list);continue}
          const rank=(record:EvidenceRecord)=>createHash('sha256').update(record.id).digest('hex')
          const spans=new Map<number,EvidenceRecord[]>()
          for(const record of list){const slot=Math.floor(Date.parse(record.observed_at)/86400000);const group=spans.get(slot)??[];group.push(record);spans.set(slot,group)}
          for(const group of spans.values())group.sort((a,b)=>rank(a).localeCompare(rank(b)))
          const picked:EvidenceRecord[]=[]
          for(let depth=0;picked.length<32;depth++){
           const next=[...spans.entries()].filter(([,group])=>group.length>depth).sort((a,b)=>depth?b[1].length-a[1].length||b[0]-a[0]:b[0]-a[0])
           if(!next.length)break
           for(const [,group] of next){if(picked.length===32)break;picked.push(group[depth]!)}
          }
          records.push(...picked)
        }
        result=q.ids?records:records.sort((a,b)=>b.observed_at.localeCompare(a.observed_at)||b.id.localeCompare(a.id));break
      }
      case 'im_context':{
        const q=z.object({source_prefix:z.string().min(1).startsWith('personal:').endsWith(':'),provider:id,account_id:id,chat_id:id}).strict().parse(input)
        const context:EvidenceRecord[]=[],now=Date.now()
        const candidates=db.prepare("SELECT id FROM memory_evidence WHERE substr(source_id,1,?)=? AND json_extract(payload_json,'$.source_kind')='im' AND json_extract(payload_json,'$.source_metadata.account_id')=? AND json_extract(payload_json,'$.source_metadata.chat_id')=? ORDER BY json_extract(payload_json,'$.observed_at') DESC,id DESC").all(q.source_prefix.length,q.source_prefix,q.account_id,q.chat_id)
        for(const row of candidates){
          const ref=effectiveEvidence(db,String(row.id),{purpose:'extraction',provider:q.provider})
          if(!ref||Date.parse(ref.observed_at)>now)continue
          context.push(ref);if(context.length===12)break
        }
        result=context;break
      }
      case 'space_source_refs':{
        // docs/specs/space-source-sync.md Phase 3: what a derived result may cite on a phone. Evidence a member phone sent
        // maps to its own evidence id (the locator), a Feishu message to its message id; anything else is only counted.
        const q=z.object({source_prefix:z.string().regex(/^personal:[^:]+:$/u),ids:z.array(id).max(20000)}).strict().parse(input)
        const phone:Record<string,string>={},feishu:Record<string,string>={}
        for(const evidenceId of new Set(q.ids)){
          if(!evidenceId.startsWith(q.source_prefix))continue
          const record=evidence(db,evidenceId)
          if(!record)continue
          if(record.source_id.startsWith(q.source_prefix+'space-source:')&&record.source_metadata?.provider==='nova_phone'&&record.locator)phone[evidenceId]=record.locator
          else if(record.source_metadata?.provider==='feishu'&&record.source_metadata.message_id)feishu[evidenceId]=record.source_metadata.message_id
        }
        result={phone,feishu};break
      }
      case 'timeline_retired':{
        // Read-only: which cited messages are really gone (deleted, replaced generation or expired), as opposed to merely
        // not processable right now because a source is paused or its authorization changed. A body dropped in place
        // (raw_text null: a phone's deleted or replaced fact, a deleted Feishu message) is gone as well.
        const q=z.object({ids:z.array(id).max(20000)}).strict().parse(input)
        result=q.ids.filter(evidenceId=>{
          const record=evidence(db,evidenceId)
          return !record||record.raw_text===null||!isCurrentEvidence(db,record.id,record.source_id)||(record.retention_until!==null&&Date.parse(record.retention_until)<=Date.now())
        })
        break
      }
      case 'timeline_evidence':{
        const q=z.object({source_prefix:z.string().regex(/^personal:[^:]+:$/u),provider:id,limit:z.number().int().min(1).optional(),since:z.string().datetime().optional(),retained_ids:z.array(id).max(20000).default([])}).strict().parse(input)
        const resultRows:EvidenceRecord[]=[]
        const since=q.since??new Date(Date.now()-14*86400000).toISOString()
        const candidates=db.prepare(`SELECT id FROM (SELECT id,json_extract(payload_json,'$.observed_at') at,
          row_number() OVER (PARTITION BY coalesce(json_extract(payload_json,'$.source_metadata.chat_id'),source_id) ORDER BY json_extract(payload_json,'$.observed_at') DESC,rowid DESC) rank
          FROM memory_evidence WHERE substr(source_id,1,?)=? AND json_extract(payload_json,'$.source_kind') IN ('calendar','im','mail','photo') AND json_extract(payload_json,'$.observed_at')>=?
          AND (coalesce(json_extract(payload_json,'$.source_metadata.provider'),'')<>'github' OR json_extract(payload_json,'$.source_metadata.auto_capture')=1))
          ORDER BY rank,at DESC`).all(q.source_prefix.length,q.source_prefix,since)
        const retained=new Set(q.retained_ids),seen=new Set<string>();let recentCount=0
        for(const candidate of [...candidates,...q.retained_ids.map(id=>({id}))]){
          if(seen.has(String(candidate.id)))continue
          seen.add(String(candidate.id))
          // The two-week window bounds the pool; an explicit limit is only for callers that ask for one.
          if(q.limit!==undefined&&recentCount>=q.limit&&!retained.has(String(candidate.id)))continue
          const record=effectiveEvidence(db,String(candidate.id),{purpose:'extraction',provider:q.provider})
          if(!record?.raw_text||!record.source_id.startsWith(q.source_prefix)||!['calendar','im','mail','photo'].includes(record.source_kind)||Date.parse(record.observed_at)>Date.now()||!gitHubCaptured(db,record))continue
          const head=db.prepare('SELECT evidence_id FROM memory_message_heads WHERE key=?').get(sha256(canonicalJson([record.source_id,record.locator])))
          if(head&&head.evidence_id!==record.id)continue
          if(!head&&db.prepare("SELECT 1 FROM memory_evidence WHERE source_id=? AND json_extract(payload_json,'$.locator')=? AND rowid>(SELECT rowid FROM memory_evidence WHERE id=?) LIMIT 1").get(record.source_id,record.locator,record.id))continue
          resultRows.push({...record,hash:timelineEvidenceVersion(record,processingStamp(db,[record.id],'extraction',q.provider))});if(record.observed_at>=since)recentCount++
        }
        result=resultRows;break
      }
      case 'daily_evidence':{
        const q=z.object({source_prefix:z.string().min(1).startsWith('personal:').endsWith(':'),provider:id}).strict().parse(input)
        result=db.prepare("SELECT id FROM memory_evidence WHERE substr(source_id,1,?)=? AND json_extract(payload_json,'$.source_kind') IN ('calendar','im')").all(q.source_prefix.length,q.source_prefix).flatMap(row=>{
          const ref=effectiveEvidence(db,String(row.id),{purpose:'extraction',provider:q.provider})
          if(!ref||(ref.source_kind!=='calendar'&&(ref.source_kind!=='im'||ref.source_metadata?.mention!=='direct')))return []
          if(!gitHubCaptured(db,ref))return []
          if(ref.source_kind==='im'){
            const metadata=ref.source_metadata
            if(metadata?.chat_id&&metadata.message_id){
              const messageKey=sha256(canonicalJson([metadata.account_id,metadata.chat_id,metadata.message_id]))
              if(db.prepare('SELECT 1 FROM memory_life_im_receipts WHERE namespace=? AND message_key=?').get(q.source_prefix+'life:',messageKey))return []
            }
          }
          const calendar=ref.source_kind==='calendar'?sourceObjectFor(db,ref.source_id)?.metadata:undefined
          return [{...ref,...(calendar?{extracted:{...ref.extracted,calendar}}:{})}]
        });break
      }
      case 'processing_evidence':{
        const access={purpose:z.enum(['extraction','embedding','conversation']).parse(value.purpose),provider:id.parse(value.provider)}
        result=value.ids===undefined?effectiveEvidence(db,id.parse(value.id),access):[...new Set(z.array(id).max(256).parse(value.ids))].flatMap(ref=>{const evidence=effectiveEvidence(db,ref,access);return evidence?[evidence]:[]})
        break
      }
      case 'invalidate_message': {
        const q=z.object({source_id:id,locator:z.string().min(1).max(4096)}).strict().parse(input)
        const records=rows(db,"SELECT payload_json FROM memory_evidence WHERE source_id=? AND json_extract(payload_json,'$.source_kind')='im' AND json_extract(payload_json,'$.locator')=?",q.source_id,q.locator).map(row=>EvidenceRecordSchema.parse(row))
        for(let offset=0;offset<records.length;offset+=256)memoryOperation(db,'invalidate_evidence',{ids:records.slice(offset,offset+256).map(record=>record.id)},false)
        for(const record of records)db.prepare('UPDATE memory_evidence SET payload_json=? WHERE id=?').run(JSON.stringify({...record,raw_text:null}),record.id)
        break
      }
      case 'invalidate_evidence': {
        const ids=z.array(id).max(256).parse(value.ids)
        for(const entry of all(db))if(entry.op!=='tombstone'&&entry.origin==='inferred'&&entry.evidence_refs.some(ref=>ids.includes(ref))){
          const fields={...entry};Reflect.deleteProperty(fields,'revision');Reflect.deleteProperty(fields,'supersedes')
          write(db,CandidateSchema.parse({...fields,op:'tombstone',content:{reason:'evidence_superseded'},recorded_at:new Date().toISOString()}),true)
          for(const ref of entry.evidence_refs)if(retrievalEvidence(db,ref)){db.prepare('DELETE FROM memory_extractions WHERE evidence_id=?').run(ref);db.prepare("DELETE FROM source_extractions WHERE json_extract(payload_json,'$.ticket.evidence_id')=?").run(ref)}
        }
        break
      }
      case 'pending_vectors':case 'write_vectors':case 'search':result=memoryRetrieval(db,operation,input);break
      case 'append_evidence': {
        const parsed=EvidenceRecordSchema.parse(value)
        if(isPermanentlyPurged(db,parsed.id))throw Error('STORE_PURGED_ID')
        if(db.prepare('SELECT source_id FROM memory_deleted_sources WHERE source_id=?').get(parsed.source_id))throw new Error('STORE_INVALID_OPERATION')
        if (['file','mail','calendar','im','photo'].includes(parsed.source_kind) && parsed.trust!=='untrusted_external')throw new Error('STORE_INVALID_OPERATION')
        const redactions=[...parsed.sensitivity.redactions]
        const safe=EvidenceRecordSchema.parse({...parsed,raw_text:scrub(parsed.raw_text,redactions,'raw_text'),locator:scrub(parsed.locator,redactions,'locator')??'[redacted]',extracted:scrub(parsed.extracted,redactions,'extracted'),sensitivity:{policy_version:'1',redactions},retention_until:parsed.retention_until??(parsed.source_kind==='im'?new Date(Date.parse(parsed.recorded_at)+30*86400000).toISOString():null)})
        const existing=evidence(db,safe.id)
        if(existing && (existing.hash!==safe.hash || existing.source_id!==safe.source_id || existing.locator!==safe.locator))throw new Error('STORE_IDEMPOTENCY_CONFLICT')
        const refreshed=existing?.retention_until!=null&&safe.retention_until!==null
          && Date.parse(safe.retention_until)>Date.parse(existing.retention_until)
          ? {...existing,retention_until:safe.retention_until}:existing
        if(!existing)db.prepare('INSERT INTO memory_evidence VALUES(?,?,?,?)').run(safe.id,safe.source_id,safe.hash,canonicalJson(safe))
        else if(refreshed!==existing){
          // Read again: only how long the text is kept moves. What was derived from it is keyed to the retention it was
          // first processed under (evidenceForStamp), so it stays valid and is not processed again. Text that had
          // already lapsed comes back as new.
          if(Date.parse(existing.retention_until!)>Date.now())db.prepare('INSERT OR IGNORE INTO memory_evidence_first_retention VALUES(?,?)').run(safe.id,existing.retention_until)
          else db.prepare('DELETE FROM memory_evidence_first_retention WHERE evidence_id=?').run(safe.id)
          db.prepare('UPDATE memory_evidence SET payload_json=? WHERE id=?').run(canonicalJson(refreshed),safe.id)
        }
        if(['im','mail'].includes(safe.source_kind))db.prepare('INSERT INTO memory_message_heads VALUES(?,?) ON CONFLICT(key) DO UPDATE SET evidence_id=excluded.evidence_id').run(createHash('sha256').update(canonicalJson([safe.source_id,safe.locator])).digest('hex'),safe.id)
        result=refreshed??safe;break
      }
      case 'diary_evidence':{
        const q=z.object({source_prefix:z.string().min(1).startsWith('personal:').endsWith(':'),from:date,to:date,days:z.array(z.string().date()).min(1).max(8),timezone:z.string().min(1).max(64),provider:id.optional()}).strict().parse(input)
        const formatter=localDateFormatter(q.timezone),kept=new Map(q.days.map(day=>[day,0])),rows:EvidenceRecord[]=[]
        // The bound is per day and counts only what may be used: a busy day never hides another.
        for(const row of db.prepare("SELECT id,json_extract(payload_json,'$.observed_at') AS observed_at FROM memory_evidence WHERE json_extract(payload_json,'$.source_kind')='conversation' AND json_extract(payload_json,'$.observed_at')>=? AND json_extract(payload_json,'$.observed_at')<? AND substr(source_id,1,?)=? ORDER BY json_extract(payload_json,'$.observed_at') DESC").all(q.from,q.to,q.source_prefix.length,q.source_prefix)){
          const day=formatter.format(new Date(String(row.observed_at))),count=kept.get(day)
          if(count===undefined||count>=DIARY_EVIDENCE_PER_DAY)continue
          const ref=effectiveEvidence(db,String(row.id),q.provider?{purpose:'extraction',provider:q.provider}:{purpose:'local'})
          if(ref?.raw_text?.trim()){rows.push(ref);kept.set(day,count+1)}
        }
        result=rows;break
      }
      // Written, deleted or permanently purged: none of these days may be written again.
      case 'diary_closed':result=z.array(id).max(16).parse(value.ids).filter(entry=>current(db,entry)!==null||isPermanentlyPurged(db,entry));break
      // Forgetting or withdrawing any cited source hides the prose written from it, whichever model wrote it.
      case 'diary_withheld':{
        const prefix=z.object({entry_prefix:id}).strict().parse(value).entry_prefix
        result=all(db).filter(entry=>entry.kind==='diary'&&entry.op!=='tombstone'&&entry.entry_id.startsWith(prefix)&&entry.evidence_refs.some(ref=>{
          const source=evidence(db,ref)
          return !source||db.prepare('SELECT 1 FROM memory_suppressed WHERE hash=?').get(source.hash)!==undefined||processingWithdrawn(db,source.source_id)
        })).map(entry=>entry.entry_id);break
      }
      case 'commit_diary':
      case 'commit_consolidation': {
        const q=z.object({entry_prefix:id,provider:id,candidate:CandidateSchema,contexts:z.array(z.object({entry_id:id,revision:z.number().int().positive(),stamp:z.string().min(1)}).strict()).max(32),sources:z.array(z.object({id,stamp:z.string().min(1)}).strict()).min(1).max(16).optional(),soul:z.object({entry_id:id,revision:z.number().int().positive(),stamp:z.string().min(1)}).strict().optional()}).strict().parse(value)
        const c=q.candidate,sources=q.sources??[]
        if(q.contexts.length+sources.length===0||((sources.length>0||q.soul)&&operation!=='commit_diary'))throw Error('STORE_INVALID_OPERATION')
        if(operation==='commit_diary'){const content=diaryContentSchema.parse(c.content);if(c.entry_id!==q.entry_prefix+'diary:'+content.day||c.expected_revision!==0||canonicalJson(content.sources??[])!==canonicalJson(sources.map(source=>source.id)))throw Error('STORE_INVALID_OPERATION')}
        if(c.kind!==(operation==='commit_diary'?'diary':'memory_summary')||c.origin!=='inferred'||c.written_by!=='merge'||c.op==='tombstone'||c.expected_revision===undefined||!c.entry_id.startsWith(q.entry_prefix)||new Set(q.contexts.map(r=>r.entry_id)).size!==q.contexts.length)throw Error('STORE_INVALID_OPERATION')
        const basis=z.array(z.object({id,revision:z.number().int().positive()}).strict()).parse(c.content.basis)
        const expected=q.contexts.map(r=>({id:r.entry_id,revision:r.revision})).sort((a,b)=>a.id.localeCompare(b.id))
        if(canonicalJson([...basis].sort((a,b)=>a.id.localeCompare(b.id)))!==canonicalJson(expected))throw Error('STORE_INVALID_OPERATION')
        const refs=new Set<string>();let valid=true
        for(const context of q.contexts){
          const row=current(db,context.entry_id)
          if(!row||!row.entry_id.startsWith(q.entry_prefix)||(row.kind==='memory_summary'||row.kind==='diary')||row.op==='tombstone'||row.revision!==context.revision||(row.valid_until!==null&&Date.parse(row.valid_until)<=Date.now())||processingStamp(db,row.evidence_refs,'extraction',q.provider)!==context.stamp){valid=false;break}
          for(const ref of row.evidence_refs)refs.add(ref)
        }
        for(const source of sources){if(!source.id.startsWith(q.entry_prefix)||processingStamp(db,[source.id],'extraction',q.provider)!==source.stamp){valid=false;break}refs.add(source.id)}
        // The role shaped the prose without being cited by it.
        if(q.soul){const row=current(db,q.soul.entry_id);if(row?.kind!=='soul'||!row.entry_id.startsWith(q.entry_prefix)||row.op==='tombstone'||row.revision!==q.soul.revision||processingStamp(db,row.evidence_refs,'extraction',q.provider)!==q.soul.stamp)valid=false}
        if(!valid){result={applied:false};break}
        if(canonicalJson([...refs].sort())!==canonicalJson([...new Set(c.evidence_refs)].sort()))throw Error('STORE_INVALID_OPERATION')
        if((current(db,c.entry_id)?.revision??0)!==c.expected_revision){result={applied:false};break}
        result={applied:write(db,c)!==null};break
      }
      case 'merge':result=write(db,CandidateSchema.parse(value));break
      case 'list': {
        const now=date.parse(value.now??new Date().toISOString());const includeHistory=z.boolean().parse(value.include_history??false),excludeFileInferences=z.boolean().parse(value.exclude_file_inferences??false)
        result=all(db).filter(entry=>(includeHistory || (entry.op!=='tombstone' && (entry.valid_until===null || Date.parse(entry.valid_until)>Date.parse(now))))&&(!excludeFileInferences||!fileDerivedInference(db,entry)));break
      }
      case 'history':result=rows(db,'SELECT payload_json FROM memory_revisions WHERE entry_id=? ORDER BY revision',id.parse(value.entry_id));break
      case 'evidence':result=value.ids===undefined?evidence(db,id.parse(value.id)):[...new Set(z.array(id).max(256).parse(value.ids))].flatMap(ref=>{const row=evidence(db,ref);return row?[row]:[]});break
      case 'retrieval_evidence':result=retrievalEvidence(db,id.parse(value.id));break
      case 'extraction_done':result=db.prepare('SELECT 1 FROM memory_extractions WHERE evidence_id=? LIMIT 1').get(id.parse(value.id))!==undefined;break
      case 'pending_evidence': {
        const prefix=id.parse(value.source_prefix);const provider=value.provider===undefined?'':id.parse(value.provider);const limit=z.number().int().min(1).max(100).parse(value.limit??100)
        result=rows(db,`SELECT e.payload_json FROM memory_evidence e WHERE substr(e.source_id,1,length(?))=?
          AND json_extract(e.payload_json,'$.raw_text') IS NOT NULL AND json_extract(e.payload_json,'$.source_kind') NOT IN ('user_correction','file')
          AND (json_extract(e.payload_json,'$.retention_until') IS NULL OR julianday(json_extract(e.payload_json,'$.retention_until'))>julianday('now'))
          AND (?='' OR EXISTS (SELECT 1 FROM source_grants g WHERE g.source_id=e.source_id AND json_extract(g.payload_json,'$.extraction_provider')=?))
          AND (?='' OR NOT EXISTS (SELECT 1 FROM source_objects o JOIN source_connections c ON c.id=o.connection_id JOIN source_grants g ON g.source_id=e.source_id WHERE json_extract(o.payload_json,'$.source_id')=e.source_id AND (json_extract(c.payload_json,'$.state')<>'connected' OR json_extract(c.payload_json,'$.fence.scope_revision')<>json_extract(g.payload_json,'$.scope_revision'))))
          AND (?='' OR NOT EXISTS (SELECT 1 FROM source_objects o JOIN source_connections c ON c.id=o.connection_id JOIN source_grants g ON g.source_id=e.source_id JOIN source_grants cg ON cg.source_id=c.id WHERE json_extract(o.payload_json,'$.source_id')=e.source_id AND (json_extract(cg.payload_json,'$.revision') IS NOT json_extract(g.payload_json,'$.revision') OR json_extract(cg.payload_json,'$.scope_revision') IS NOT json_extract(g.payload_json,'$.scope_revision') OR json_extract(cg.payload_json,'$.extraction_provider') IS NOT json_extract(g.payload_json,'$.extraction_provider'))))
          AND NOT EXISTS (SELECT 1 FROM memory_suppressed s WHERE s.hash=e.hash)
          AND NOT EXISTS (SELECT 1 FROM memory_extractions x WHERE x.evidence_id=e.id)
          AND NOT EXISTS (SELECT 1 FROM source_objects o JOIN source_connections c ON c.id=o.connection_id WHERE json_extract(o.payload_json,'$.source_id')=e.source_id AND
            (o.generation<>json_extract(c.payload_json,'$.fence.generation') OR NOT EXISTS (SELECT 1 FROM json_each(o.payload_json,'$.current_evidence_ids') r WHERE r.value=e.id)))
          ORDER BY CASE WHEN json_extract(e.payload_json,'$.source_metadata.mention')='direct' THEN 0 ELSE 1 END, json_extract(e.payload_json,'$.observed_at') DESC, e.id LIMIT ?`,prefix,prefix,provider,provider,provider,provider,String(limit)).map(row=>EvidenceRecordSchema.parse(row)).filter(row=>retrievalEvidence(db,row.id)!==null&&(!provider||allowsProcessing(db,row.source_id,'extraction',provider)));break
      }
      case 'append_evidence_batch': {
        const q=z.object({items:z.array(EvidenceRecordSchema).min(1).max(256)}).strict().parse(value)
        let changed=false
        const records=q.items.map(read=>{
          const head=['im','mail'].includes(read.source_kind)?db.prepare('SELECT evidence_id FROM memory_message_heads WHERE key=?').get(createHash('sha256').update(canonicalJson([read.source_id,read.locator])).digest('hex')) as {evidence_id:string}|undefined:undefined
          // A message read again under another id (a source account rewritten, an older id rule) whose current text is the
          // same is the same evidence: it keeps the id it was first recorded under instead of a duplicate row (12-15: 5074).
          const current=head&&head.evidence_id!==read.id&&!evidence(db,read.id)?evidence(db,head.evidence_id):null
          // Only a head whose text is still kept: a lapsed or cleared one is not revived under its old id, the read is new.
          const live=current?.raw_text!=null&&(current.retention_until===null||Date.parse(current.retention_until)>Date.now())
          const item=live&&current.hash===read.hash&&current.source_id===read.source_id&&current.locator===read.locator?{...read,id:current.id}:read
          if(!evidence(db,item.id)||(['im','mail'].includes(item.source_kind)&&head?.evidence_id!==item.id))changed=true
          return memoryOperation(db,'append_evidence',item,false)
        })
        result={records,changed};break
      }
      case 'record_evidence_batch': {
        // One transaction for a document's chunks: each is admitted, then marked as already extracted.
        const q=z.object({items:z.array(z.object({evidence:z.unknown(),attempt_id:id}).strict()).min(1).max(256)}).strict().parse(value)
        result=q.items.map(item=>{const saved=EvidenceRecordSchema.parse(memoryOperation(db,'append_evidence',item.evidence,false));memoryOperation(db,'record_extraction',{evidence_id:saved.id,attempt_id:item.attempt_id,extracted:{}},false);return saved})
        break
      }
      case 'record_extraction': {
        const evidenceId=id.parse(value.evidence_id);if(!evidence(db,evidenceId))throw new Error('STORE_NOT_FOUND')
        const attempt=id.parse(value.attempt_id);const redactions:string[]=[];const payload=canonicalJson(scrub(object.parse(value.extracted),redactions))
        db.prepare('INSERT OR IGNORE INTO memory_extractions VALUES(?,?,?)').run(evidenceId,attempt,payload);break
      }
      case 'forget': {
        const entry=current(db,id.parse(value.entry_id));if(!entry)throw new Error('STORE_NOT_FOUND')
        const correction=CandidateSchema.parse(value.candidate)
        if(correction.entry_id!==entry.entry_id || correction.written_by!=='user_correction' || correction.op!=='tombstone')throw new Error('STORE_INVALID_OPERATION')
        result=write(db,correction)
        for(const ref of entry.kind==='diary'?[]:entry.evidence_refs){const source=evidence(db,ref);if(source)db.prepare('INSERT OR IGNORE INTO memory_suppressed VALUES(?)').run(source.hash)}
        break
      }
      case 'delete_source': {
        const source=id.parse(value.source_id);const affected=rows(db,'SELECT payload_json FROM memory_evidence WHERE source_id=?',source).map(row=>EvidenceRecordSchema.parse(row).id)
        for(const ref of affected){db.prepare('DELETE FROM memory_extractions WHERE evidence_id=?').run(ref);db.prepare("DELETE FROM source_extractions WHERE json_extract(payload_json,'$.ticket.evidence_id')=?").run(ref)}
        for(const entry of all(db))if(entry.evidence_refs.some(ref=>affected.includes(ref)))db.prepare('DELETE FROM memory_vectors WHERE entry_id=?').run(entry.entry_id)
        db.prepare('INSERT OR IGNORE INTO memory_deleted_sources VALUES(?)').run(source)
        db.prepare('DELETE FROM memory_evidence WHERE source_id=?').run(source)
        result=[]
        for(const entry of all(db)){if(entry.op!=='tombstone' && (entry.kind==='diary'?entry.evidence_refs.some(ref=>affected.includes(ref)):entry.evidence_refs.every(ref=>evidence(db,ref)===null))){
          const fields={...entry};Reflect.deleteProperty(fields,'revision');Reflect.deleteProperty(fields,'supersedes')
          const candidate=CandidateSchema.parse({...fields,op:'tombstone',origin:'inferred',written_by:'merge',content:{reason:'evidence_deleted'},recorded_at:new Date().toISOString()})
          ;(result as EntryRevision[]).push(write(db,candidate,true)!)
        }}break
      }
      // 12-13 option A: automatic memories that came only from Feishu or mail and were never confirmed are marked
      // expired once (a new revision, valid until now); restoring writes them back as they were.
      case 'expire_external': case 'restore_external': {
        const q=z.object({entry_prefix:z.string().min(1).max(200),now:date.optional()}).strict().parse(value),at=q.now??new Date().toISOString()
        db.exec('CREATE TABLE IF NOT EXISTS memory_external_expiry(prefix TEXT NOT NULL,entry_id TEXT NOT NULL,revision INTEGER NOT NULL,PRIMARY KEY(prefix,entry_id)); CREATE TABLE IF NOT EXISTS memory_external_expiry_runs(prefix TEXT PRIMARY KEY,at TEXT NOT NULL,restored INTEGER NOT NULL DEFAULT 0)')
        // Only the validity changes, so the revision is written as is: evidence that has since aged out or been
        // superseded must not stop the rest, and the memory files are queued once for the whole pass.
        const revalidate=(row:EntryRevision,validUntil:string|null):EntryRevision=>{
          const next=EntryRevisionSchema.parse({...row,revision:row.revision+1,supersedes:row.revision,op:'update',recorded_at:at,valid_until:validUntil})
          db.prepare('INSERT INTO memory_revisions VALUES(?,?,?)').run(next.entry_id,next.revision,canonicalJson(next));db.prepare('DELETE FROM memory_vectors WHERE entry_id=?').run(next.entry_id)
          projectWorkspaceRevision(db,next,row);return next
        }
        let count=0
        if(operation==='expire_external'){
          if(db.prepare('SELECT 1 FROM memory_external_expiry_runs WHERE prefix=?').get(q.entry_prefix)){result=0;break}
          for(const row of all(db)){
            if(!row.entry_id.startsWith(q.entry_prefix)||row.op==='tombstone'||row.origin!=='inferred'||row.written_by!=='merge'||!EXTERNAL_EXPIRY_KINDS.has(row.kind)||(row.valid_until!==null&&Date.parse(row.valid_until)<=Date.parse(at)))continue
            const kinds=row.evidence_refs.map(ref=>evidence(db,ref)?.source_kind)
            if(!kinds.length||!kinds.every(kind=>kind==='im'||kind==='mail'))continue
            const next=revalidate(row,at)
            db.prepare('INSERT OR REPLACE INTO memory_external_expiry(prefix,entry_id,revision) VALUES(?,?,?)').run(q.entry_prefix,row.entry_id,next.revision);count++
          }
          db.prepare('INSERT INTO memory_external_expiry_runs(prefix,at) VALUES(?,?)').run(q.entry_prefix,at)
        }else{
          for(const marked of db.prepare('SELECT entry_id,revision FROM memory_external_expiry WHERE prefix=?').all(q.entry_prefix)){
            const row=current(db,String(marked.entry_id))
            // Changed since (corrected, forgotten, written again): the user's later state stands.
            if(!row||row.revision!==Number(marked.revision)||row.op==='tombstone'||isPermanentlyPurged(db,row.entry_id))continue
            // Evidence the user has since corrected away or forgotten stays out, as the merge path would keep it.
            if(row.evidence_refs.some(ref=>{const record=evidence(db,ref);return !record||db.prepare('SELECT 1 FROM memory_suppressed WHERE hash=?').get(record.hash)!==undefined}))continue
            const prior=db.prepare('SELECT payload_json FROM memory_revisions WHERE entry_id=? AND revision=?').get(row.entry_id,row.revision-1)
            revalidate(row,prior?EntryRevisionSchema.parse(JSON.parse(String(prior.payload_json))).valid_until:null);count++
          }
          db.prepare('DELETE FROM memory_external_expiry WHERE prefix=?').run(q.entry_prefix)
          db.prepare('UPDATE memory_external_expiry_runs SET restored=1 WHERE prefix=?').run(q.entry_prefix)
        }
        if(count)queueMemoryFiles(db)
        result=count;break
      }
      case 'expire': {
        const now=Date.parse(date.parse(value.now??new Date().toISOString()));let count=0
        for(const raw of rows(db,'SELECT payload_json FROM memory_evidence')){const record=EvidenceRecordSchema.parse(raw);if(record.raw_text!==null && record.retention_until!==null && Date.parse(record.retention_until)<=now){db.prepare('UPDATE memory_evidence SET payload_json=? WHERE id=?').run(canonicalJson({...record,raw_text:null}),record.id);count++}}
        result=count;break
      }
      default:throw new Error('STORE_INVALID_OPERATION')
    }
    // 13-desktop-spec §3.1: local revisions reach the Space ledger once they committed (pending until then).
    if(transaction){validateMemoryFiles(db);db.exec('COMMIT');committed=true;if(!ledgerOnly)sendPending(db);if(!ledgerOnly&&!deferFiles)flushMemoryFiles(db)}
    return result
  }catch(error){if(transaction&&!committed)db.exec('ROLLBACK');throw error}
}

/** Hand edits become normal user corrections, never an untracked authoritative override. */
export function reconcileMemoryFiles(db:LedgerDatabase):void {
 const snapshot=readMemoryFiles(db);if(!snapshot?.edits.length)return
 db.exec('BEGIN IMMEDIATE');let committed=false
 try{
  for(const edit of snapshot.edits){
   const previous=current(db,edit.entry_id)
   if(previous?.revision!==edit.expected_revision)throw Error('STORE_STALE_REVISION')
   const prefix=previous.entry_id.startsWith('personal:')?previous.entry_id.split(':').slice(0,2).join(':')+':':'workspace:'
   const evidenceId=prefix+'e:'+contentHash(edit.entry_id+':'+edit.expected_revision+':'+edit.hash)
   const now=new Date().toISOString(),text=typeof edit.content.text==='string'?edit.content.text:canonicalJson(edit.content)
   memoryOperation(db,'append_evidence',{id:evidenceId,source_id:prefix+'manual:'+contentHash(edit.entry_id),source_kind:'user_correction',locator:'markdown:'+edit.path,observed_at:now,recorded_at:now,raw_text:text,hash:contentHash(evidenceId+text),trust:'trusted_user'},false)
   const originalSources=previous.evidence_refs.map(ref=>evidence(db,ref)?.source_id)
   const inheritedGrant=originalSources.some(source=>source===undefined)?null:correctionProcessingGrant(db,originalSources as string[])
   if(inheritedGrant){const sourceId=prefix+'manual:'+contentHash(edit.entry_id),revision=readProcessingGrant(db,sourceId)?.revision??0;memoryOperation(db,'source_grant',{source_id:sourceId,expected_revision:revision,grant:{...inheritedGrant,revision:revision+1}},false)}
   write(db,CandidateSchema.parse({entry_id:edit.entry_id,expected_revision:edit.expected_revision,kind:previous.kind,origin:'stated',written_by:'user_correction',evidence_refs:[evidenceId],entity_refs:previous.entity_refs,content:edit.content,valid_until:previous.valid_until,recorded_at:now}))
  }
  validateMemoryFiles(db);db.exec('COMMIT');committed=true
  // Hand edits reach the Space ledger as the user's own ops (13 §3.4).
  sendPending(db);flushMemoryFiles(db)
 }catch(error){if(!committed)db.exec('ROLLBACK');throw error}
}

/** Raw admission and permission fences remain usable when editable documents need repair. */
export function isLedgerOnlyOperation(operation:MemoryOperation,value:Record<string,unknown>):boolean {
 if(['engine_outbox','flush_files','timeline_evidence','timeline_retired','space_source_refs','message_window','source_search','source_processing','append_evidence_batch','profile_evidence','append_evidence','evidence','retrieval_evidence','processing_evidence','processing_stamp','diary_evidence','source_grant','expire','source_revision','extraction_ticket','source_pending','source_events'].includes(operation))return true
 // An extraction marker only records that an attempt ran; it never writes entries.
 if(operation==='record_extraction'||operation==='record_evidence_batch')return true
 return operation==='source_connection'&&['get','list','create','fence','sync_status','reset_sync','scope_detail'].includes(String(value.action))
}
