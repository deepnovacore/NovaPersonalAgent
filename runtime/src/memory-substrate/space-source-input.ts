import {z} from 'zod';
import type {LedgerDatabase} from '../memory-ledger/store.js';
import {canonicalJson} from '../text/canonical-json.js';
import {sha256,readProcessingGrant} from './source-state.js';
import type {MemoryOperation} from './store.js';
// docs/specs/space-source-sync.md: a phone's raw inputs (chat, calendar, photo day summaries) arrive through the Space's
// `sources` log and become evidence here. Syncing is the consent: the desktop processes them with its own model.
const id=z.string().min(1).max(200).regex(/^[A-Za-z0-9_-]+$/),revision=z.number().int().positive().max(Number.MAX_SAFE_INTEGER),at=z.iso.datetime({offset:true});
export const spaceSourceInputSchema=z.discriminatedUnion('kind',[
 /** `provider` is what the phone ran when it granted; ignored, since the desktop processes with its own model. */
 z.object({kind:z.literal('grant'),source_id:id,revision,provider:z.string().min(1).max(256).optional(),allow_upload:z.boolean(),allow_processing:z.boolean()}).strict(),
 z.object({kind:z.literal('source_fact'),source_id:id,grant_revision:revision,resource_id:z.string().min(1).max(200),source_version:z.string().min(1).max(100),source_kind:z.enum(['im','calendar','photo']),group:z.string().min(1).max(200).optional(),text:z.string().min(1).max(16000),relation:z.enum(['self','participant','unknown']),occurred_at:at,fetched_at:at.optional(),event_at:at.optional()}).strict(),
 z.object({kind:z.literal('delete_fact'),source_id:id,resource_id:z.string().min(1).max(200)}).strict(),
 z.object({kind:z.literal('delete_source'),source_id:id}).strict(),
 /** Accepted only so older clients keep working; ignored, since manual profile corrections were removed. */
 z.object({kind:z.literal('correction'),key:z.enum(['about','work','interests']),value:z.string().max(4000),provider:z.string().min(1).max(256).optional()}).strict(),
]);
export interface SpaceSourceScope {space:string;sender:string;opId:string}
const DAY=86400000,RECEIPT_DAYS=31;
/** Items one `space_source_inputs` call takes at most; callers slice larger pages to SPACE_SOURCE_INPUT_PAGE. */
export const SPACE_SOURCE_INPUT_MAX=1000,SPACE_SOURCE_INPUT_PAGE=500;
/**
 * Live receipts one sender may hold: a guard against a runaway member, far above what a phone sends in the 31 days they
 * live (each op one, a busy chat a few hundred a day). Past it an op is rejected, skipped and lost, so it must never bind.
 */
export const SPACE_SOURCE_RECEIPT_CAP=200000;
export function initializeSpaceSources(db:LedgerDatabase){db.exec(`
 CREATE TABLE IF NOT EXISTS space_source_inputs(scope TEXT PRIMARY KEY,prefix TEXT NOT NULL,value TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS space_source_receipts(scope TEXT NOT NULL,op_id TEXT NOT NULL,hash TEXT NOT NULL,result TEXT NOT NULL,at INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(scope,op_id));
 CREATE TABLE IF NOT EXISTS space_source_facts(key TEXT NOT NULL,resource_id TEXT NOT NULL,evidence_id TEXT,arrival INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(key,resource_id));
 CREATE TABLE IF NOT EXISTS space_source_corrections(prefix TEXT NOT NULL,provider TEXT NOT NULL,key TEXT NOT NULL,value TEXT NOT NULL,PRIMARY KEY(prefix,provider,key));
 CREATE TABLE IF NOT EXISTS space_source_clock(prefix TEXT PRIMARY KEY,revision INTEGER NOT NULL);`)
 // Receipts written before they carried a time read as expired at the next input.
 if(!db.prepare('PRAGMA table_info(space_source_receipts)').all().some(c=>c.name==='at'))db.exec('ALTER TABLE space_source_receipts ADD COLUMN at INTEGER NOT NULL DEFAULT 0')}
interface Source {actor?:string;revision:number;deleted:boolean;grant:{allow_upload:boolean;allow_processing:boolean}|null;active_source:string|null}
type Run=(operation:MemoryOperation,input:unknown)=>unknown;
interface Base {prefix:string;space:string;sender:string;consumer:string}
const prefixSchema=z.string().regex(/^personal:[^:]+:$/),opId=z.string().min(1).max(128);
const baseSchema={prefix:prefixSchema,space:id,sender:id,provider:z.string().max(256),consumer:z.string().max(256)};
/** Inputs a sender may legitimately repeat or race (a stale grant, a fact for a deleted source): skipped, not retried. */
const REJECTED=new Set(['STORE_IDEMPOTENCY_CONFLICT','STORE_INVALID_OPERATION','STORE_STALE_REVISION','STORE_PURGED_ID']);
export const spaceSourceRejection=(error:unknown):string|null=>error instanceof z.ZodError?'STORE_INVALID_INPUT':error instanceof Error&&REJECTED.has(error.message)?error.message:null;
export function spaceSourceOperation(db:LedgerDatabase,operation:string,input:unknown,run:Run):unknown{
 if(operation==='space_source_snapshot'){
  const q=z.object({prefix:prefixSchema,provider:z.string().max(256)}).strict().parse(input);
  // Profile corrections were removed: stored ones are no longer read into any model context.
  return {revision:Number(db.prepare('SELECT revision FROM space_source_clock WHERE prefix=?').get(q.prefix)?.revision??0),corrections:{}};
 }
 if(operation==='space_source_forget_sender'){
  // A member left the Space: everything it sent goes, as if it had deleted each of its sources.
  const q=z.object({prefix:prefixSchema,space:id,sender:id}).strict().parse(input),actor=sha256(canonicalJson([q.prefix,q.space,q.sender]));let forgotten=0;
  for(const row of db.prepare('SELECT scope,value FROM space_source_inputs WHERE prefix=?').all(q.prefix)){
   const state=JSON.parse(String(row.value)) as Source;if(state.actor!==actor||state.deleted)continue;
   dropSource(db,String(row.scope),state,run);forgotten++;
   db.prepare('UPDATE space_source_inputs SET value=? WHERE scope=?').run(canonicalJson(state),String(row.scope));
  }
  if(forgotten)bump(db,q.prefix);return {forgotten};
 }
 if(operation==='space_source_inputs'){
  // One page of a sender's ops in one transaction; each op is all or nothing, and a rejected one is reported, not thrown.
  const q=z.object({...baseSchema,items:z.array(z.object({op_id:opId,input:z.unknown()}).strict()).max(SPACE_SOURCE_INPUT_MAX)}).strict().parse(input);
  // Expired receipts go once a page, whatever its ops (a page of deletes too); the receipt cap is counted once a page
  // that needs it, not once an op (a full table scan each).
  if(q.items.length>0)pruneReceipts(db,actorOf(q),Date.now());
  const ctx:Batch={};
  return q.items.map(item=>{
   db.exec('SAVEPOINT space_source_item');
   try{const result=applyInput(db,q,item.op_id,item.input,run,ctx);db.exec('RELEASE space_source_item');return {op_id:item.op_id,result}}
   catch(error){db.exec('ROLLBACK TO space_source_item');db.exec('RELEASE space_source_item');const code=spaceSourceRejection(error);if(code===null)throw error;return {op_id:item.op_id,error:code}}
  });
 }
 const q=z.object({...baseSchema,op_id:opId,input:z.unknown()}).strict().parse(input);
 return applyInput(db,q,q.op_id,q.input,run);
}
function bump(db:LedgerDatabase,prefix:string){db.prepare('INSERT INTO space_source_clock VALUES(?,1) ON CONFLICT(prefix) DO UPDATE SET revision=revision+1').run(prefix)}
/** An older version of a resource, or a deleted one: its inferences go and its text is dropped. */
function retire(db:LedgerDatabase,evidenceId:string,run:Run){
 run('invalidate_evidence',{ids:[evidenceId]});
 const row=db.prepare('SELECT payload_json FROM memory_evidence WHERE id=?').get(evidenceId);
 if(row)db.prepare('UPDATE memory_evidence SET payload_json=? WHERE id=?').run(canonicalJson({...JSON.parse(String(row.payload_json)) as object,raw_text:null}),evidenceId);
}
function dropSource(db:LedgerDatabase,key:string,state:Source,run:Run){
 if(state.active_source)run('delete_source',{source_id:state.active_source});
 db.prepare('DELETE FROM space_source_facts WHERE key=?').run(key);state.deleted=true;state.grant=null;state.active_source=null;
}
/** A page's live receipt count, taken at its first op that may add one and kept up as it adds them. */
interface Batch {live?:number}
const actorOf=(q:Base)=>sha256(canonicalJson([q.prefix,q.space,q.sender]));
function pruneReceipts(db:LedgerDatabase,actor:string,now:number){db.prepare('DELETE FROM space_source_receipts WHERE scope=? AND at<?').run(actor,now-RECEIPT_DAYS*DAY)}
function applyInput(db:LedgerDatabase,q:Base,op:string,input:unknown,run:Run,batch?:Batch):unknown{
 const actor=actorOf(q),value=spaceSourceInputSchema.parse(input),digest=sha256(canonicalJson(value)),now=Date.now();
 const prior=db.prepare('SELECT hash,result FROM space_source_receipts WHERE scope=? AND op_id=?').get(actor,op);
 if(prior){if(prior.hash!==digest)throw Error('STORE_IDEMPOTENCY_CONFLICT');return JSON.parse(String(prior.result)) as unknown}
 // Receipts outlive the 30-day retention of what they admitted by a day; the cap counts live ones only, and neither
 // stops a delete nor counts one (deletes cannot grow what is stored).
 const counted=value.kind!=='delete_fact'&&value.kind!=='delete_source',cutoff=now-RECEIPT_DAYS*DAY;
 const live=()=>Number(db.prepare("SELECT count(*) n FROM space_source_receipts WHERE scope=? AND at>=? AND json_extract(result,'$.deleted') IS NULL").get(actor,cutoff)!.n);
 if(!batch){pruneReceipts(db,actor,now);if(counted&&live()>=SPACE_SOURCE_RECEIPT_CAP)throw Error('STORE_INVALID_OPERATION')}
 else if(counted&&(batch.live??=live())>=SPACE_SOURCE_RECEIPT_CAP)throw Error('STORE_INVALID_OPERATION');
 let result:Record<string,unknown>;
 if(value.kind==='correction'){
  // An older client may still send a profile correction; it is acknowledged and ignored, never stored or applied.
  result={ignored:'correction'};
 }else{
  const key=sha256(canonicalJson([actor,value.source_id]));
  const row=db.prepare('SELECT value FROM space_source_inputs WHERE scope=?').get(key);
  const state:Source=row?JSON.parse(String(row.value)) as Source:{revision:0,deleted:false,grant:null,active_source:null};
  state.actor=actor;
  if(state.deleted)throw Error('STORE_INVALID_OPERATION');
  if(value.kind==='grant'){
   if(value.revision<=state.revision)throw Error('STORE_STALE_REVISION');
   state.revision=value.revision;state.grant={allow_upload:value.allow_upload,allow_processing:value.allow_processing};
   if(!value.allow_upload&&state.active_source){run('delete_source',{source_id:state.active_source});db.prepare('DELETE FROM space_source_facts WHERE key=?').run(key);state.active_source=null}
   if(value.allow_upload){
    state.active_source??=q.prefix+'space-source:'+key+':'+value.revision;
    const old=readProcessingGrant(db,state.active_source);
    // Syncing is the consent: the grant names whatever model this desktop runs now, and survives a model switch (source-state allowsProcessing).
    run('source_grant',{source_id:state.active_source,expected_revision:old?.revision??0,grant:{revision:value.revision,scope_revision:0,extraction_provider:value.allow_processing?q.consumer:null,embedding_provider:null,conversation_providers:[]}});
   }
   result={source_id:value.source_id,revision:state.revision};
  }else if(value.kind==='delete_source'){
   dropSource(db,key,state,run);result={source_id:value.source_id,deleted:true};
  }else if(value.kind==='delete_fact'){
   if(!state.active_source)throw Error('STORE_INVALID_OPERATION');
   const fact=db.prepare('SELECT evidence_id FROM space_source_facts WHERE key=? AND resource_id=?').get(key,value.resource_id),live=typeof fact?.evidence_id==='string';
   // The row stays as a tombstone with the next arrival: the same version sent again (access restored) is new evidence, not the retired one.
   if(live){retire(db,String(fact.evidence_id),run);db.prepare('UPDATE space_source_facts SET evidence_id=NULL,arrival=arrival+1 WHERE key=? AND resource_id=?').run(key,value.resource_id)}
   result={resource_id:value.resource_id,deleted:live};
  }else{
   if(!state.grant?.allow_upload||!state.active_source||value.grant_revision!==state.revision)throw Error('STORE_INVALID_OPERATION');
   // A future event's own time is in `event_at`; the fact itself happened no later than now.
   // A phone clock ahead of this one is not an error (rejected, the fact would be lost for good): its times count as now.
   const occurred=Math.min(Date.parse(value.occurred_at),now),access=Math.min(value.fetched_at?Date.parse(value.fetched_at):occurred,now);
   if(access<occurred-300000)throw Error('STORE_INVALID_OPERATION');
   if(access<=now-30*DAY)result={retained:false};else{
    const before=db.prepare('SELECT evidence_id,arrival FROM space_source_facts WHERE key=? AND resource_id=?').get(key,value.resource_id);let arrival=Number(before?.arrival??0);
    const evidenceId=(n:number)=>q.prefix+'e:space:'+sha256(canonicalJson(n?[state.active_source,value.resource_id,value.source_version,n]:[state.active_source,value.resource_id,value.source_version]));
    // An earlier version sent again after its delete was compacted away (a desktop restoring a snapshot never saw the
    // delete): the retired evidence of that version is not this one.
    let evidence_id=evidenceId(arrival);
    while(evidence_id!==before?.evidence_id&&db.prepare('SELECT 1 FROM memory_evidence WHERE id=?').get(evidence_id))evidence_id=evidenceId(++arrival);
    const self=value.relation==='self';
    run('append_evidence',{id:evidence_id,source_id:state.active_source,source_kind:value.source_kind,locator:value.resource_id,observed_at:new Date(occurred).toISOString(),recorded_at:new Date(now).toISOString(),raw_text:value.text,hash:sha256(canonicalJson([value.resource_id,value.source_version,value.text])),retention_until:new Date(access+30*DAY).toISOString(),trust:'untrusted_external',source_metadata:{provider:'nova_phone',sender_id:self?'self':'external',recipient_id:'self',account_id:actor,message_id:value.resource_id,chat_id:value.group??key}});
    if(typeof before?.evidence_id==='string'&&before.evidence_id!==evidence_id)retire(db,before.evidence_id,run);
    db.prepare('INSERT INTO space_source_facts(key,resource_id,evidence_id,arrival) VALUES(?,?,?,?) ON CONFLICT(key,resource_id) DO UPDATE SET evidence_id=excluded.evidence_id,arrival=excluded.arrival').run(key,value.resource_id,evidence_id,arrival);
    result={evidence_id,retained:true};
   }
  }
  db.prepare('INSERT INTO space_source_inputs VALUES(?,?,?) ON CONFLICT(scope) DO UPDATE SET value=excluded.value').run(key,q.prefix,canonicalJson(state));
 }
 bump(db,q.prefix);
 db.prepare('INSERT INTO space_source_receipts(scope,op_id,hash,result,at) VALUES(?,?,?,?,?)').run(actor,op,digest,canonicalJson(result),now);
 if(batch&&counted&&result.deleted===undefined)batch.live!++;return result;
}
