import {understandingProductsSchema,projectCorrectionSchema} from '../personal-agent/understanding-products.js'
import {randomUUID} from 'node:crypto'
import {z} from 'zod'
import type {LedgerDatabase} from '../memory-ledger/store.js'
import {canonicalJson} from '../text/canonical-json.js'
import {sha256} from './source-state.js'
import {effectiveEvidence,evidenceForStamp,processingStamp,type EvidenceRecord} from './store.js'
import {type ProfileDraft,profileDraftSchema,PROFILE_GENERATION_VERSION} from '../personal-agent/profile-warmup.js'
import {appendProfileEntries,assignProfileIds,profileCompactionDue,profileEntryName,visibleProfile} from '../personal-agent/profile-entries.js'
import {profileEntryKey} from '../personal-agent/display-contract.js'
/** Keywords are optional: an empty list is stored as an absent key so older drafts and their hashes stay unchanged. */
const keywordsField=<T>(items:readonly T[])=>items.length?{keywords:[...items]}:{}

/** Profile entries the user forgot, as `section|key` under the shared entry-id fold. Stored per prefix, so a provider change keeps them. */
export const PROFILE_SUPPRESS_LIMIT=500
const profileSections=['about','work','interests','keywords'] as const
interface Suppressible {about:{text:string}|null;work:{title:string}[];interests:{label?:string;text?:string}[];keywords?:{text:string}[]|undefined}
const suppressKey=(section:typeof profileSections[number],name:string)=>section+'|'+profileEntryKey(name)
function suppressedProfileKeys(db:LedgerDatabase,prefix:string):Set<string>{return new Set(db.prepare("SELECT id FROM processing_decisions WHERE prefix=? AND kind='profile_suppress'").all(prefix).map(row=>String(row.id)))}
/** Drops forgotten entries; an empty keyword list is an absent key, as everywhere else. */
export function withoutSuppressedProfile<T extends Suppressible>(draft:T,hidden:ReadonlySet<string>):T{
 if(!hidden.size)return draft
 const {keywords,...rest}=draft
 return {...rest,about:draft.about&&!hidden.has(suppressKey('about',draft.about.text))?draft.about:null,work:draft.work.filter(item=>!hidden.has(suppressKey('work',profileEntryName('work',item)))),interests:draft.interests.filter(item=>!hidden.has(suppressKey('interests',profileEntryName('interests',item)))),...keywordsField((keywords??[]).filter(item=>!hidden.has(suppressKey('keywords',item.text))))} as T
}
const writtenAboutSchema=z.object({text:z.string().max(5000),version:z.number().int().nonnegative(),at:z.string()})
/** The introduction the user wrote themself; it shows in place of NearSide's while it is not empty. */
function writtenAbout(db:LedgerDatabase,prefix:string){const row=db.prepare("SELECT value FROM processing_decisions WHERE prefix=? AND kind='profile_about' AND id='about'").get(prefix);if(!row)return null;const parsed=writtenAboutSchema.safeParse(JSON.parse(String(row.value)));return parsed.success?parsed.data:null}

const id=z.string().min(1).max(512)
const cursorSchema=z.object({seq:z.number().int().nonnegative(),offset:z.number().int().nonnegative()}).strict()
export const processingRefSchema=z.object({evidence_id:id,stamp:id,start:z.number().int().nonnegative(),end:z.number().int().positive()}).strict().refine(r=>r.end>r.start&&r.end-r.start<=4000)
export type ProcessingRef=z.infer<typeof processingRefSchema>
export const processingObservationSchema=z.object({kind:z.enum(['people','work','style']),text:z.string().trim().min(1).max(400),refs:z.array(processingRefSchema).min(1).max(8)}).strict()
export type ProcessingObservation=z.infer<typeof processingObservationSchema>

/** Every prefix of this order covers its lane evenly; the newest quarter comes first so fresh input is never crowded out. */
export function profileLaneOrder<T>(lane:readonly T[]):T[]{
 const spread=(n:number,count:number)=>{let value=0;for(let width=1;width<count;width*=2){value=value*2+n%2;n=Math.floor(n/2)}return value}
 const newestCount=Math.max(1,Math.ceil(lane.length*0.25)),split=Math.max(0,lane.length-newestCount),rest=lane.slice(0,split)
 const sampled=rest.map((item,index)=>({item,order:spread(index,rest.length)})).sort((a,b)=>a.order-b.order).map(row=>row.item)
 return [...lane.slice(split).reverse(),...sampled]
}

const profileStatsSchema=z.record(z.string(),z.number().int().nonnegative())
const profileCacheSchema=z.object({about_parts:z.array(profileDraftSchema.shape.about.unwrap()).optional(),draft:profileDraftSchema,refs:z.array(processingRefSchema),products:understandingProductsSchema.optional(),generated_at:z.string().optional()}).extend({generation_version:z.string().optional(),fact_scopes:z.record(z.string(),z.array(processingRefSchema)).optional(),publication_key:z.string().optional(),synthesis_key:z.string().optional(),profile_pending:z.boolean().optional(),
 /** The local day of the last compaction and how many entries were appended since; together they schedule the daily compaction. */
 compacted_day:z.string().optional(),appended_since:z.number().int().nonnegative().optional(),
 /** Counts from the last profile step (append or compaction), for diagnostics. */
 profile_stats:profileStatsSchema.optional(),
 /**
  * The entries the last compaction left visible, by id. Appends wait behind it until the next compaction decides whether they
  * enter the top entries or merge into one. Absent until a profile was first compacted: until then the newest entries show.
  */
 shown_ids:z.array(z.string()).optional()})
const localDaySchema=z.string().regex(/^\d{4}-\d{2}-\d{2}$/u)
const storedIdentitySchema=z.object({id:z.string(),kind:z.string(),title:z.string(),project_id:z.string().nullable(),source_key:z.string()})
export const processingTopicSchema=z.object({title:z.string().trim().min(1).max(120),summary:z.string().trim().min(1).max(1500),refs:z.array(processingRefSchema).min(1).max(8)}).strict()
const batchSchema=z.object({profile_only:z.boolean().optional(),priority:z.boolean().optional(),correction_version:z.string().optional(),id,prefix:id,provider:id,items:z.array(processingRefSchema).min(1).max(8),end:cursorSchema,status:z.enum(['claimed','bound','completed','failed','invalidated']),task_id:id.nullable(),run_id:id.nullable(),created_at:z.string(),result_hash:id.nullable()}).strict()
export type ProcessingBatch=z.infer<typeof batchSchema>
const stateSchema=z.object({cursor:cursorSchema,completed_batches:z.number().int().nonnegative(),processed_chars:z.number().int().nonnegative(),last_success:z.string().nullable()}).strict()
export const SOURCE_PROCESSING_VERSION='source-processing-v5'
const base=z.object({prefix:z.string().regex(/^personal:[^:]+:$/u),provider:id,recipe:id.default(SOURCE_PROCESSING_VERSION),participants:z.boolean().default(false),correction_provider:z.string().max(256).default('')})
const owner={batch_id:id,task_id:id,run_id:id}
export const processingRequestSchema=z.discriminatedUnion('action',[
 z.object({action:z.literal('claim'),local_day:localDaySchema.optional()}).strict(),
 z.object({action:z.literal('status'),hold_below:z.number().int().positive().optional()}).strict(),
 z.object({action:z.literal('batch'),batch_id:id}).strict(),
 z.object({action:z.literal('bind'),...owner}).strict(),
 z.object({action:z.literal('read'),batch_id:id}).strict(),
 z.object({action:z.literal('commit'),...owner,topics:z.array(processingTopicSchema).max(8)}).strict(),
 z.object({action:z.literal('fail'),...owner}).strict(),
 // Host reconciliation only: caller must first verify the Task/Run ledger, never infer termination from a timeout.
 z.object({action:z.literal('retire'),batch_id:id,task_id:id.nullable(),run_id:id.nullable(),reason:z.enum(['task_terminal','no_task_dispatched'])}).strict(),
 z.object({action:z.literal('topics'),batch_id:id.optional(),after:z.number().int().nonnegative().default(0),limit:z.number().int().min(1).max(100).default(20),query:z.string().trim().max(200).default('')}).strict(),
 z.object({action:z.literal('evidence'),...owner,refs:z.array(processingRefSchema).min(1).max(8).refine(refs=>refs.reduce((sum,ref)=>sum+ref.end-ref.start,0)<=16000)}).strict(),
 z.object({action:z.literal('profile'),batch_id:id.optional()}).strict(),
 z.object({action:z.literal('profile.history'),account_scope:id.optional(),limit:z.number().int().min(1).max(20).default(10)}).strict(),
 z.object({action:z.literal('observe'),...owner,refs:z.array(processingRefSchema).min(1).max(8),observations:z.array(processingObservationSchema).max(24)}).strict(),
 z.object({action:z.literal('profile_context'),...owner,local_day:localDaySchema.optional()}).strict(),
 z.object({action:z.literal('identities'),...owner,refs:z.array(processingRefSchema).min(1).max(8)}).strict(),
 z.object({action:z.literal('products'),include_dismissed:z.boolean().optional(),presentation:z.boolean().optional(),account_scope:id.optional()}).strict(),
 z.object({action:z.literal('confirm_cleanup')}).strict(),
 z.object({action:z.literal('dismiss'),id}).strict(),
 z.object({action:z.literal('correct_project'),id,value:projectCorrectionSchema}).strict(),
 z.object({action:z.literal('refresh')}).strict(),
 z.object({action:z.literal('profile.suppress'),section:z.enum(profileSections),names:z.array(z.string().trim().min(1).max(5000)).min(1).max(20)}).strict(),
 z.object({action:z.literal('profile.about'),about:z.string().max(5000),expected_version:z.number().int().nonnegative()}).strict(),
 z.object({action:z.literal('project_state'),ids:z.array(id).min(1).max(512),fingerprint:id}).strict(),
 /**
  * `profile_mode:'append'` adds the draft's entries after the stored ones and never rewrites an existing entry; with
  * `profile_context_key` the draft is a compaction that replaces the stored profile (an empty one never does).
  */
 z.object({action:z.literal('publish'),...owner,expected_revision:z.number().int().nonnegative(),draft:profileDraftSchema,refs:z.array(processingRefSchema).max(128),profile_context_key:id.optional(),defer_profile:z.boolean().optional(),profile_mode:z.literal('append').optional(),local_day:localDaySchema.optional(),profile_stats:profileStatsSchema.optional(),product_refs:z.array(processingRefSchema).max(8).optional(),products:understandingProductsSchema.optional()}).strict(),
])
export type ProcessingRequest=z.input<typeof processingRequestSchema>

/** Transactional outbox: only identifiers, never another copy of original text. */
export function initializeSourceProcessing(db:LedgerDatabase):void{
 db.exec('SAVEPOINT processing_initialize')
 try{
 db.exec(`CREATE TABLE IF NOT EXISTS processing_events(seq INTEGER PRIMARY KEY AUTOINCREMENT,prefix TEXT NOT NULL,evidence_id TEXT NOT NULL);
 CREATE INDEX IF NOT EXISTS processing_events_scope ON processing_events(prefix,seq);
 CREATE TABLE IF NOT EXISTS processing_meta(id INTEGER PRIMARY KEY);
 CREATE TABLE IF NOT EXISTS processing_state(prefix TEXT NOT NULL,provider TEXT NOT NULL,payload_json TEXT NOT NULL,PRIMARY KEY(prefix,provider));
 CREATE TABLE IF NOT EXISTS processing_batches(id TEXT PRIMARY KEY,prefix TEXT NOT NULL,provider TEXT NOT NULL,status TEXT NOT NULL,payload_json TEXT NOT NULL);
 CREATE UNIQUE INDEX IF NOT EXISTS processing_active ON processing_batches(prefix) WHERE status IN ('claimed','bound');
 CREATE TABLE IF NOT EXISTS processing_receipts(prefix TEXT NOT NULL,provider TEXT NOT NULL,ref_key TEXT NOT NULL,evidence_id TEXT NOT NULL,PRIMARY KEY(prefix,provider,ref_key));
 CREATE TABLE IF NOT EXISTS processing_topics(seq INTEGER PRIMARY KEY AUTOINCREMENT,prefix TEXT NOT NULL,provider TEXT NOT NULL,batch_id TEXT NOT NULL,payload_json TEXT NOT NULL);
 CREATE INDEX IF NOT EXISTS processing_topics_scope ON processing_topics(prefix,provider,seq);`)
 db.exec(`CREATE TABLE IF NOT EXISTS processing_observations(prefix TEXT NOT NULL,provider TEXT NOT NULL,key TEXT NOT NULL,payload_json TEXT NOT NULL,PRIMARY KEY(prefix,provider,key));
 CREATE TABLE IF NOT EXISTS processing_identities(prefix TEXT NOT NULL,id TEXT NOT NULL,evidence_id TEXT NOT NULL,source_key TEXT NOT NULL,payload_json TEXT NOT NULL,PRIMARY KEY(prefix,id));
 CREATE TABLE IF NOT EXISTS processing_decisions(prefix TEXT NOT NULL,kind TEXT NOT NULL,id TEXT NOT NULL,value TEXT NOT NULL,PRIMARY KEY(prefix,kind,id));
 CREATE TABLE IF NOT EXISTS processing_heads(key TEXT PRIMARY KEY,revision INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS processing_profiles(prefix TEXT NOT NULL,provider TEXT NOT NULL,revision INTEGER NOT NULL,payload_json TEXT NOT NULL,PRIMARY KEY(prefix,provider));
 CREATE TABLE IF NOT EXISTS processing_publications(prefix TEXT NOT NULL,provider TEXT NOT NULL,publication_key TEXT NOT NULL,scope_json TEXT NOT NULL,payload_json TEXT NOT NULL,PRIMARY KEY(prefix,provider,publication_key));
 CREATE TABLE IF NOT EXISTS processing_reads(batch_id TEXT NOT NULL,ref_key TEXT NOT NULL,PRIMARY KEY(batch_id,ref_key));
 CREATE TRIGGER IF NOT EXISTS processing_head_insert AFTER INSERT ON memory_message_heads BEGIN
 INSERT INTO processing_heads VALUES(NEW.key,1) ON CONFLICT(key) DO UPDATE SET revision=revision+1; END;
 CREATE TRIGGER IF NOT EXISTS processing_head_update AFTER UPDATE ON memory_message_heads WHEN OLD.evidence_id<>NEW.evidence_id BEGIN
 INSERT INTO processing_heads VALUES(NEW.key,1) ON CONFLICT(key) DO UPDATE SET revision=revision+1;
 INSERT INTO processing_events(prefix,evidence_id) SELECT substr(source_id,1,9+instr(substr(source_id,10),':')),id FROM memory_evidence WHERE id=NEW.evidence_id; END;`)
 if(!db.prepare('PRAGMA table_info(processing_reads)').all().some(column=>column.name==='payload_json'))db.exec('ALTER TABLE processing_reads ADD COLUMN payload_json TEXT')
 // Pre-release ledgers without evidence-linked receipts must conservatively reprocess their affected input.
 if(!db.prepare('PRAGMA table_info(processing_receipts)').all().some(column=>column.name==='evidence_id')){
  db.exec("ALTER TABLE processing_receipts ADD COLUMN evidence_id TEXT NOT NULL DEFAULT ''; DELETE FROM processing_receipts; DELETE FROM processing_state;")
 }
 for(const row of db.prepare("SELECT prefix,provider,payload_json FROM processing_profiles ORDER BY coalesce(json_extract(payload_json,'$.generated_at'),''),rowid").all())archivePublication(db,String(row.prefix),String(row.provider),String(row.payload_json))
 const affected=`SELECT json_extract(r.value,'$.evidence_id') FROM processing_topics t,json_each(t.payload_json,'$.refs') r WHERE EXISTS(SELECT 1 FROM json_each(t.payload_json,'$.refs') removed WHERE json_extract(removed.value,'$.evidence_id')=OLD.id)
 UNION SELECT json_extract(r.value,'$.evidence_id') FROM processing_profiles p,json_each(p.payload_json,'$.refs') r WHERE EXISTS(SELECT 1 FROM json_each(p.payload_json,'$.refs') removed WHERE json_extract(removed.value,'$.evidence_id')=OLD.id)`
 // Erase revoked clauses, retain unrelated profile clauses, and requeue surviving mixed-topic inputs.
 db.exec(`DROP TRIGGER IF EXISTS processing_erase_derived;
 CREATE TRIGGER processing_erase_derived AFTER DELETE ON memory_evidence BEGIN
 INSERT INTO processing_decisions(prefix,kind,id,value)
 SELECT prefix,'policy','cleanup','pending' FROM processing_profiles p WHERE EXISTS(
 SELECT 1 FROM json_each(p.payload_json,'$.draft.interests') interest,json_each(interest.value,'$.refs') r WHERE json_extract(r.value,'$.entry_id')=OLD.id
 UNION ALL SELECT 1 FROM json_each(p.payload_json,'$.draft.keywords') keyword,json_each(keyword.value,'$.refs') r WHERE json_extract(r.value,'$.entry_id')=OLD.id)
 ON CONFLICT(prefix,kind,id) DO UPDATE SET value='pending';
 DELETE FROM processing_identities WHERE evidence_id=OLD.id;
 DELETE FROM processing_observations WHERE EXISTS(SELECT 1 FROM json_each(payload_json,'$.refs') r WHERE json_extract(r.value,'$.evidence_id')=OLD.id);
 INSERT INTO processing_events(prefix,evidence_id) SELECT substr(source_id,1,9+instr(substr(source_id,10),':')),id FROM memory_evidence WHERE id IN (${affected}) AND id<>OLD.id;
 DELETE FROM processing_receipts WHERE evidence_id=OLD.id OR evidence_id IN (${affected});
 DELETE FROM processing_topics WHERE EXISTS(SELECT 1 FROM json_each(processing_topics.payload_json,'$.refs') r WHERE json_extract(r.value,'$.evidence_id')=OLD.id);
 UPDATE processing_profiles SET revision=revision+1,payload_json=json_set(payload_json,'$.draft',json_patch(json_object(
 'about',CASE WHEN EXISTS(SELECT 1 FROM json_each(payload_json,'$.draft.about.refs') r WHERE json_extract(r.value,'$.entry_id')=OLD.id) THEN NULL ELSE json_extract(payload_json,'$.draft.about') END,
 'work',json((SELECT json_group_array(json(item.value)) FROM json_each(payload_json,'$.draft.work') item WHERE NOT EXISTS(SELECT 1 FROM json_each(item.value,'$.refs') r WHERE json_extract(r.value,'$.entry_id')=OLD.id))),
 'interests',json((SELECT json_group_array(json(item.value)) FROM json_each(payload_json,'$.draft.interests') item WHERE NOT EXISTS(SELECT 1 FROM json_each(item.value,'$.refs') r WHERE json_extract(r.value,'$.entry_id')=OLD.id)))
 ),json_object('keywords',CASE WHEN json_type(payload_json,'$.draft.keywords') IS NULL THEN NULL ELSE json((SELECT json_group_array(json(item.value)) FROM json_each(payload_json,'$.draft.keywords') item WHERE NOT EXISTS(SELECT 1 FROM json_each(item.value,'$.refs') r WHERE json_extract(r.value,'$.entry_id')=OLD.id))) END)),
 '$.refs',json((SELECT json_group_array(json(r.value)) FROM json_each(payload_json,'$.refs') r WHERE json_extract(r.value,'$.evidence_id')<>OLD.id)),
 '$.about_parts',json((SELECT json_group_array(json(item.value)) FROM json_each(payload_json,'$.about_parts') item WHERE NOT EXISTS(SELECT 1 FROM json_each(item.value,'$.refs') r WHERE json_extract(r.value,'$.entry_id')=OLD.id))),
 '$.products.projects',json((SELECT json_group_array(json(item.value)) FROM json_each(payload_json,'$.products.projects') item WHERE NOT EXISTS(SELECT 1 FROM json_each(item.value,'$.refs') r WHERE json_extract(r.value,'$.entry_id')=OLD.id))),
 '$.products.suggestions',json((SELECT json_group_array(json(item.value)) FROM json_each(payload_json,'$.products.suggestions') item WHERE NOT EXISTS(SELECT 1 FROM json_each(item.value,'$.refs') r WHERE json_extract(r.value,'$.entry_id')=OLD.id))))
 WHERE EXISTS(SELECT 1 FROM json_each(processing_profiles.payload_json,'$.refs') r WHERE json_extract(r.value,'$.evidence_id')=OLD.id);
 END;`)
 const scope=(source:string)=>`substr(${source},1,9+instr(substr(${source},10),':'))`
 for(const [event,row] of [['INSERT','NEW'],['UPDATE','NEW']] as const){
  db.exec(`CREATE TRIGGER IF NOT EXISTS processing_evidence_${event.toLowerCase()} AFTER ${event} ON memory_evidence
   BEGIN INSERT INTO processing_events(prefix,evidence_id) VALUES(${scope(row+'.source_id')},${row}.id); END;`)
 }
 for(const [event,row] of [['INSERT','NEW'],['UPDATE','NEW'],['DELETE','OLD']] as const){
  db.exec(`CREATE TRIGGER IF NOT EXISTS processing_grant_${event.toLowerCase()} AFTER ${event} ON source_grants
   BEGIN INSERT INTO processing_events(prefix,evidence_id) SELECT ${scope('e.source_id')},e.id FROM memory_evidence e
   WHERE e.source_id=${row}.source_id OR e.source_id IN (SELECT json_extract(payload_json,'$.source_id') FROM source_objects WHERE connection_id=${row}.source_id); END;`)
 }
 for(const [table,key] of [['source_objects',"json_extract(NEW.payload_json,'$.source_id')"],['source_connections','NEW.id']] as const){
  const where=table==='source_objects'?`e.source_id=${key}`:`e.source_id IN (SELECT json_extract(payload_json,'$.source_id') FROM source_objects WHERE connection_id=${key})`
  const changed=table==='source_objects'?"json_extract(OLD.payload_json,'$.activation_revision') IS NOT json_extract(NEW.payload_json,'$.activation_revision')":"json_extract(OLD.payload_json,'$.fence') IS NOT json_extract(NEW.payload_json,'$.fence') OR json_extract(OLD.payload_json,'$.state') IS NOT json_extract(NEW.payload_json,'$.state')"
  db.exec(`CREATE TRIGGER IF NOT EXISTS processing_${table}_update AFTER UPDATE ON ${table} WHEN ${changed}
   BEGIN INSERT INTO processing_events(prefix,evidence_id) SELECT ${scope('e.source_id')},e.id FROM memory_evidence e WHERE ${where}; END;`)
 }
 db.exec(`CREATE TRIGGER IF NOT EXISTS processing_correction_insert AFTER INSERT ON memory_revisions WHEN json_extract(NEW.payload_json,'$.written_by')='user_correction' BEGIN INSERT INTO processing_events(prefix,evidence_id) SELECT substr(e.source_id,1,9+instr(substr(e.source_id,10),':')),e.id FROM memory_evidence e,json_each(NEW.payload_json,'$.evidence_refs') refs WHERE e.id=refs.value AND json_extract(e.payload_json,'$.source_kind')='user_correction'; END;`)
 // Ledger initialization runs in a transaction. Existing evidence is bootstrapped once.
 db.exec(`INSERT INTO processing_events(prefix,evidence_id) SELECT ${scope('source_id')},id FROM memory_evidence WHERE NOT EXISTS(SELECT 1 FROM processing_meta WHERE id=1);
 INSERT OR IGNORE INTO processing_meta VALUES(1);`)
 // A ledger with no rows has nothing to compact. One written while the queue was a change log keeps appending, with
 // its old delete trigger, until compactProcessingQueue has finished: opening must stay cheap whatever its size.
 if(!db.prepare('SELECT 1 FROM processing_events LIMIT 1').get())db.exec('INSERT OR IGNORE INTO processing_meta VALUES(2)')
 if(db.prepare('SELECT 1 FROM processing_meta WHERE id=2').get())installItemQueue(db)
 else db.exec(`CREATE TRIGGER IF NOT EXISTS processing_evidence_delete AFTER DELETE ON memory_evidence
  BEGIN INSERT INTO processing_events(prefix,evidence_id) VALUES(${scope('OLD.source_id')},OLD.id); END;`)
 db.exec('RELEASE processing_initialize')
 }catch(error){db.exec('ROLLBACK TO processing_initialize; RELEASE processing_initialize');throw error}
}


/** Published prose belongs to the user independently of its original evidence.
 * This table never contains raw evidence and never feeds model input or adoption.
 * Legacy imports require every cited source's identity to still be provable. */
function archivePublication(db:LedgerDatabase,prefix:string,provider:string,payload:string){
 const parsed=profileCacheSchema.safeParse(JSON.parse(payload));if(!parsed.success)return
 // Only a compacted profile is archived, as it was shown: history never holds what waited for a compaction.
 if(!parsed.data.shown_ids)return
 const content={...parsed.data,draft:shownProfile(parsed.data)};if(content.profile_pending||!content.draft.about&&!content.draft.work.length&&!content.draft.interests.length)return
 const key=content.publication_key??sha256(payload)
 if(db.prepare('SELECT 1 FROM processing_publications WHERE prefix=? AND provider=? AND publication_key=?').get(prefix,provider,key))return
 // Initialization also imports the cache; it must not undo publish's prose deduplication.
 const latest=db.prepare('SELECT payload_json FROM processing_publications WHERE prefix=? AND provider=? ORDER BY rowid DESC LIMIT 1').get(prefix,provider)
 if(latest&&publicationShape((JSON.parse(String(latest.payload_json)) as {draft:unknown}).draft)===publicationShape(content.draft))return
 const refs=[...(content.draft.about?.refs??[]),...content.draft.work.flatMap(f=>f.refs),...content.draft.interests.flatMap(f=>f.refs),...(content.draft.keywords??[]).flatMap(f=>f.refs),...(content.products?.projects.flatMap(f=>f.refs)??[]),...(content.products?.suggestions.flatMap(f=>f.refs)??[])],accounts=new Set<string>(),sources=[]
 for(const ref of [...new Map(refs.map(ref=>[ref.entry_id,ref])).values()]){
  if(!ref.entry_id.startsWith(prefix))return
  const row=db.prepare('SELECT payload_json FROM memory_evidence WHERE id=?').get(ref.entry_id);if(!row)return
  const record=JSON.parse(String(row.payload_json)) as EvidenceRecord
  if(record.hash!==ref.version||!record.source_id.startsWith(prefix))return
  // A GitHub account is not one of the accounts presentation is scoped to, and must not hide prose that is.
  if(['im','mail'].includes(record.source_kind)&&record.source_metadata?.provider!=='github'){const account=record.source_metadata?.account_id;if(typeof account!=='string'||!account)return;accounts.add(account)}
  sources.push({id:ref.entry_id,version:String(ref.version),label:record.locator,observed_at:record.observed_at,type:record.source_kind})
 }
 if(!sources.length)return
 const published={draft:content.draft,projects:content.products?.projects??[],suggestions:(content.products?.suggestions??[]).map(suggestion=>{const item={...suggestion};delete item.anchor;delete item.date_evidence;return item}),generation_version:content.generation_version??null,generated_at:content.generated_at??null,sources}
 db.prepare('INSERT OR IGNORE INTO processing_publications VALUES(?,?,?,?,?)').run(prefix,provider,key,canonicalJson([...accounts].sort()),canonicalJson(published))
}
interface SavedPublication {draft:z.infer<typeof profileDraftSchema>;projects:unknown[];suggestions:unknown[];generation_version:string|null;generated_at:string|null;sources:{id:string;version:string;label:string;observed_at:string;type:string}[]}
/** Archived profile prose is display history: it is never current input and never evidence. */
export interface ProfileHistoryItem {generation_version:string|null;generated_at:string|null;draft:z.infer<typeof profileDraftSchema>;read_only:true;unavailable_sources:number;sources:{id:string;version:string;label:string;observed_at:string;type:string;available:boolean}[]}
/** Publications of one user scope, newest first. Account scoping matches lastPublication: offline history is read only when it is unambiguous. */
function publicationRows(db:LedgerDatabase,prefix:string,order:'discussion'|'recent'){
 const sql=order==='discussion'?"SELECT scope_json,payload_json FROM processing_publications WHERE prefix=? ORDER BY EXISTS(SELECT 1 FROM json_each(payload_json,'$.sources') WHERE json_extract(value,'$.type')='im') DESC,rowid DESC":"SELECT scope_json,payload_json FROM processing_publications WHERE prefix=? ORDER BY rowid DESC"
 return db.prepare(sql).all(prefix).map(row=>({accounts:JSON.parse(String(row.scope_json)) as string[],saved:JSON.parse(String(row.payload_json)) as SavedPublication}))
}
function visiblePublications(rows:ReturnType<typeof publicationRows>,accountScope:string|undefined){
 const savedAccounts=new Set(rows.flatMap(row=>row.accounts))
 return rows.filter(row=>!(row.accounts.length&&(accountScope===undefined?savedAccounts.size!==1:row.accounts.some(account=>account!==accountScope))))
}
function hydratePublication(db:LedgerDatabase,consumer:string,saved:SavedPublication):ProfileHistoryItem{
 const sources=saved.sources.map(item=>{const record=effectiveEvidence(db,item.id,{purpose:'extraction',provider:consumer});return {...item,available:!!record&&record.hash===item.version}})
 return {...saved,sources,read_only:true as const,unavailable_sources:sources.filter(source=>!source.available).length}
}
function lastPublication(db:LedgerDatabase,prefix:string,consumer:string,accountScope:string|undefined){
 const first=visiblePublications(publicationRows(db,prefix,'discussion'),accountScope)[0]
 return first?hydratePublication(db,consumer,first.saved):null
}
/** Recent published versions, newest first, read-only. Never consulted as generation evidence. */
function profileHistory(db:LedgerDatabase,prefix:string,consumer:string,accountScope:string|undefined,limit:number){
 return visiblePublications(publicationRows(db,prefix,'recent'),accountScope).slice(0,limit).map(row=>hydratePublication(db,consumer,row.saved))
}

/** What a stored profile shows: the entries of its last compaction, or, before any, the newest entries of each kind. */
function shownProfile<T extends ProfileDraft>(content:{draft:T;shown_ids?:string[]|undefined}):T{
 const draft=content.draft;if(!content.shown_ids)return visibleProfile(draft)
 const shown=new Set(content.shown_ids),pick=<E extends {id?:string|undefined}>(list:readonly E[])=>list.filter(entry=>!!entry.id&&shown.has(entry.id))
 return visibleProfile({...draft,work:pick(draft.work),interests:pick(draft.interests),...(draft.keywords?{keywords:pick(draft.keywords)}:{})})
}
const profileEntryIds=(draft:ProfileDraft)=>[...draft.work,...draft.interests,...(draft.keywords??[])].flatMap(entry=>entry.id?[entry.id]:[])
/** The display content of a draft, without persistent ids or first-seen times, read through the current schema. */
function publicationShape(draft:unknown):string{
 const parsed=profileDraftSchema.safeParse(draft);if(!parsed.success)return sha256(canonicalJson(draft))
 const strip=<T extends {id?:string|undefined;added_at?:string|undefined}>(items:readonly T[])=>items.map(({id:_,added_at:__,...item})=>item)
 return sha256(canonicalJson({about:parsed.data.about,work:strip(parsed.data.work),interests:strip(parsed.data.interests),keywords:strip(parsed.data.keywords??[])}))
}
function joinAbout(parts:z.infer<typeof profileDraftSchema>['about'][]){
 const selected:NonNullable<z.infer<typeof profileDraftSchema>['about']>[]=[];let length=0
 for(const part of parts){if(!part||length+part.text.length+2>2600)continue;selected.push(part);length+=part.text.length+2}
 return selected.length?{text:selected.map(p=>p.text).join('\n\n'),refs:[...new Map(selected.flatMap(p=>p.refs).map(ref=>[ref.entry_id,ref])).values()].slice(0,64)}:null
}
function source(db:LedgerDatabase,prefix:string,provider:string,evidenceId:string,recipe:string,participants=false):{record:EvidenceRecord;stamp:string}|null{
 const record=effectiveEvidence(db,evidenceId,{purpose:'extraction',provider})
 if(!record?.raw_text||!record.id.startsWith(prefix)||!record.source_id.startsWith(prefix)||!['file','mail','im','conversation','user_correction'].includes(record.source_kind))return null
 // A form of address is a display label, not a fact about the user to derive a profile from.
 if(record.source_kind==='user_correction'&&!db.prepare("SELECT 1 FROM memory_revisions r,json_each(r.payload_json,'$.evidence_refs') refs WHERE refs.value=? AND r.revision=(SELECT max(v.revision) FROM memory_revisions v WHERE v.entry_id=r.entry_id) AND json_extract(r.payload_json,'$.op')<>'tombstone' AND json_extract(r.payload_json,'$.kind') NOT IN ('todo','idea','goal','profile') AND json_extract(r.payload_json,'$.content.memory_slot') IS NOT 'preferred_name' LIMIT 1").get(record.id))return null
 // Content-addressed message versions retain history; only their current head is eligible.
 if(['mail','im'].includes(record.source_kind)){
  const head=db.prepare('SELECT evidence_id FROM memory_message_heads WHERE key=?').get(sha256(canonicalJson([record.source_id,record.locator])))
  if(head?.evidence_id!==undefined&&head.evidence_id!==record.id)return null
  if(!head&&db.prepare("SELECT 1 FROM memory_evidence WHERE source_id=? AND json_extract(payload_json,'$.locator')=? AND rowid>(SELECT rowid FROM memory_evidence WHERE id=?) LIMIT 1").get(record.source_id,record.locator,record.id))return null
  const m=record.source_metadata
  if(!m||(record.source_kind==='im'?m.sender_id!==m.recipient_id&&m.mention!=='direct'&&!participants:m.sender_id!==m.account_id))return null
 }
 const grant=processingStamp(db,[record.id],'extraction',provider)
 const headRevision=db.prepare('SELECT revision FROM processing_heads WHERE key=?').get(sha256(canonicalJson([record.source_id,record.locator])))?.revision??0
 const project=db.prepare("SELECT value FROM processing_decisions WHERE prefix=? AND kind='git' AND id=?").get(prefix,evidenceId)?.value??null
 return grant?{record,stamp:sha256(canonicalJson({record:evidenceForStamp(db,record),grant,headRevision,recipe,project,algorithm:SOURCE_PROCESSING_VERSION}))}:null
}
function readRefs(db:LedgerDatabase,prefix:string,provider:string,refs:ProcessingRef[],recipe:string,participants=false){
 const items=[]
 for(const ref of refs){const current=source(db,prefix,provider,ref.evidence_id,recipe,participants)
  if(current?.stamp!==ref.stamp||ref.end>current.record.raw_text!.length)return null
  items.push({...ref,source_key:sha256(canonicalJson([current.record.source_id,current.record.locator])),text:current.record.raw_text!.slice(ref.start,ref.end),version:current.record.hash,source_kind:current.record.source_kind,observed_at:current.record.observed_at,source_metadata:current.record.source_metadata??null,locator:current.record.locator})
 }
 return {items}
}
function saveBatch(db:LedgerDatabase,batch:ProcessingBatch){db.prepare('INSERT INTO processing_batches VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET status=excluded.status,payload_json=excluded.payload_json').run(batch.id,batch.prefix,batch.provider,batch.status,canonicalJson(batch))}
function saveState(db:LedgerDatabase,prefix:string,provider:string,state:z.infer<typeof stateSchema>){db.prepare('INSERT INTO processing_state VALUES(?,?,?) ON CONFLICT(prefix,provider) DO UPDATE SET payload_json=excluded.payload_json').run(prefix,provider,canonicalJson(state))}

/** Runs exclusively inside the memory worker transaction. No timers or model calls. */
const QUEUE_COMPACTION_SPAN=50000
/**
 * The queue is a view of items, not a log of changes: one row per item, holding the sequence of its latest change. A
 * newer change replaces the item's row and a deleted item leaves none, so the queue never outgrows the evidence it
 * points at. Every provider cursor stays valid: a changed item always moves behind all of them. Whether a slice is
 * actually reprocessed is decided by its stamp and receipts, never by how many times it was queued.
 */
function installItemQueue(db:LedgerDatabase){
 db.exec(`CREATE INDEX IF NOT EXISTS processing_events_item ON processing_events(prefix,evidence_id);
 DROP TRIGGER IF EXISTS processing_evidence_delete;
 CREATE TRIGGER processing_evidence_delete AFTER DELETE ON memory_evidence
  BEGIN DELETE FROM processing_events WHERE prefix=substr(OLD.source_id,1,9+instr(substr(OLD.source_id,10),':')) AND evidence_id=OLD.id; END;
 CREATE TRIGGER IF NOT EXISTS processing_events_latest AFTER INSERT ON processing_events
  BEGIN DELETE FROM processing_events WHERE prefix=NEW.prefix AND evidence_id=NEW.evidence_id AND seq<NEW.seq; END;`)
}
/**
 * Ledgers written while the queue was a change log can hold sixty rows for every item that still exists. One span of
 * the sequence is read per claim, never while the ledger opens, and the latest row of each surviving
 * item is noted in a small side table; progress is stored, so an interruption resumes. When the whole log has been
 * read, the queue is replaced by those rows in one step and becomes a view of items. The sequence counter is
 * untouched, so new changes still sort behind every cursor.
 */
export function compactProcessingQueue(db:LedgerDatabase,span=QUEUE_COMPACTION_SPAN):boolean{
 if(db.prepare('SELECT 1 FROM processing_meta WHERE id=2').get())return true
 db.exec('CREATE TABLE IF NOT EXISTS processing_events_keep(prefix TEXT NOT NULL,evidence_id TEXT NOT NULL,seq INTEGER NOT NULL,PRIMARY KEY(prefix,evidence_id))')
 const from=Number(db.prepare("SELECT value FROM processing_decisions WHERE prefix='' AND kind='queue' AND id='compacted'").get()?.value??0),high=Number(db.prepare('SELECT max(seq) AS seq FROM processing_events').get()?.seq??0),to=Math.min(high,from+span)
 db.prepare(`INSERT INTO processing_events_keep(prefix,evidence_id,seq) SELECT q.prefix,q.evidence_id,max(q.seq) FROM processing_events q
  WHERE q.seq>? AND q.seq<=? AND EXISTS(SELECT 1 FROM memory_evidence e WHERE e.id=q.evidence_id) GROUP BY q.prefix,q.evidence_id
  ON CONFLICT(prefix,evidence_id) DO UPDATE SET seq=max(seq,excluded.seq)`).run(from,to)
 if(to<high){db.prepare("INSERT INTO processing_decisions(prefix,kind,id,value) VALUES('','queue','compacted',?) ON CONFLICT(prefix,kind,id) DO UPDATE SET value=excluded.value").run(String(to));return false}
 // The last span and the replacement happen together, so no change can fall between them.
 db.exec('SAVEPOINT processing_queue_replace')
 try{
  db.exec(`DELETE FROM processing_events_keep WHERE NOT EXISTS(SELECT 1 FROM memory_evidence e WHERE e.id=processing_events_keep.evidence_id);
  DELETE FROM processing_events;
  INSERT INTO processing_events(seq,prefix,evidence_id) SELECT seq,prefix,evidence_id FROM processing_events_keep ORDER BY seq;
  DROP TABLE processing_events_keep;
  DELETE FROM processing_decisions WHERE prefix='' AND kind='queue' AND id='compacted';
  INSERT OR IGNORE INTO processing_meta VALUES(2);`)
  installItemQueue(db)
  db.exec('RELEASE processing_queue_replace')
 }catch(error){db.exec('ROLLBACK TO processing_queue_replace;RELEASE processing_queue_replace');throw error}
 return true
}
export function sourceProcessingOperation(db:LedgerDatabase,input:unknown):unknown{
 const fields=z.record(z.string(),z.unknown()).parse(input),{prefix,provider:consumer,recipe,participants}=base.parse(fields)
 const provider=sha256(canonicalJson({consumer,recipe,participants,algorithm:SOURCE_PROCESSING_VERSION}))
 const {prefix:ignoredPrefix,provider:ignoredProvider,recipe:ignoredRecipe,participants:ignoredParticipants,correction_provider:ignoredCorrectionProvider,...request}=fields
 void ignoredPrefix;void ignoredProvider;void ignoredRecipe;void ignoredParticipants;void ignoredCorrectionProvider
 const q=processingRequestSchema.parse(request)
 // Manual profile corrections were removed: `correction_provider` is still accepted from older callers and ignored.
 const decision=(kind:string,key:string,value:string)=>db.prepare('INSERT INTO processing_decisions VALUES(?,?,?,?) ON CONFLICT(prefix,kind,id) DO UPDATE SET value=excluded.value').run(prefix,kind,key,value)
 const priorRecipe=db.prepare("SELECT value FROM processing_decisions WHERE prefix=? AND kind='policy' AND id='active_recipe'").get(prefix)
 if(priorRecipe?priorRecipe.value!==provider:!!db.prepare('SELECT 1 FROM processing_profiles WHERE prefix=? AND provider<>? LIMIT 1').get(prefix,provider))decision('policy','cleanup','pending')
 decision('policy','active_recipe',provider)
 const priorPolicy=db.prepare("SELECT value FROM processing_decisions WHERE prefix=? AND kind='policy' AND id='participants'").get(prefix)
 if(priorPolicy?.value==='true'&&!participants){
  decision('policy','cleanup','pending')
  db.prepare('DELETE FROM processing_profiles WHERE prefix=?').run(prefix)
  db.prepare('DELETE FROM processing_observations WHERE prefix=?').run(prefix)
 }
 decision('policy','participants',String(participants))
 if(q.action==='project_state'){
  for(const id of q.ids){if(!source(db,prefix,consumer,id,recipe,participants))continue;const prior=db.prepare("SELECT value FROM processing_decisions WHERE prefix=? AND kind='git' AND id=?").get(prefix,id);if(prior?.value===q.fingerprint)continue;decision('git',id,q.fingerprint);db.prepare('INSERT INTO processing_events(prefix,evidence_id) VALUES(?,?)').run(prefix,id)}
  return {ok:true}
 }
 if(q.action==='confirm_cleanup'){decision('policy','cleanup','done');return {ok:true}}

 const saved=db.prepare('SELECT payload_json FROM processing_state WHERE prefix=? AND provider=?').get(prefix,provider)
 let state=saved?stateSchema.parse(JSON.parse(String(saved.payload_json))):{cursor:{seq:0,offset:0},completed_batches:0,processed_chars:0,last_success:null}
 const correctionVersion=()=>sha256(canonicalJson({projects:db.prepare("SELECT id,value FROM processing_decisions WHERE prefix=? AND kind='project' ORDER BY id").all(prefix)}))
 const active=()=>{const row=db.prepare("SELECT payload_json FROM processing_batches WHERE prefix=? AND provider=? AND status IN ('claimed','bound')").get(prefix,provider);return row?batchSchema.parse(JSON.parse(String(row.payload_json))):null}
 // Only with a claim: the scheduler claims when no foreground conversation is busy, and the last span holds the
 // ledger for about a second on a large queue.
 if(q.action==='claim')compactProcessingQueue(db)
 if(q.action==='retire'){
  const row=db.prepare('SELECT payload_json FROM processing_batches WHERE id=? AND prefix=?').get(q.batch_id,prefix)
  if(!row)throw Error('STORE_NOT_FOUND')
  const prior=batchSchema.parse(JSON.parse(String(row.payload_json)))
  if(prior.task_id!==q.task_id||prior.run_id!==q.run_id)throw Error('STORE_IDEMPOTENCY_CONFLICT')
  if(q.reason==='no_task_dispatched'?(prior.task_id!==null||prior.run_id!==null):(prior.task_id===null||prior.run_id===null))throw Error('STORE_INVALID_OPERATION')
  if(['claimed','bound'].includes(prior.status)){prior.status='failed';saveBatch(db,prior)}
  return {applied:true}
 }
 if(q.action==='status'){
  const row=db.prepare('SELECT count(*) count,max(seq) high FROM processing_events WHERE prefix=? AND seq>=?').get(prefix,state.cursor.seq+Number(state.cursor.offset===0))!
  const prior=db.prepare("SELECT payload_json FROM processing_batches WHERE prefix=? AND status IN ('claimed','bound')").get(prefix)
  const blocking=prior?batchSchema.parse(JSON.parse(String(prior.payload_json))):null
  // Work the host must not hold back for a quiet stretch: anything the user asked for (a refresh, a compaction), a recipe
  // change, the warmup, or a pending change to a source other than an incoming message (a file, the conversation, a correction).
  const from=state.cursor.seq+Number(state.cursor.offset===0),pendingDecision=(kind:string)=>!!db.prepare("SELECT 1 FROM processing_decisions WHERE prefix=? AND kind=? AND id=? AND value='pending'").get(prefix,kind,provider)
  const stored=db.prepare('SELECT json_extract(payload_json,\'$.synthesis_key\') AS synthesis,json_extract(payload_json,\'$.generation_version\') AS generation FROM processing_profiles WHERE prefix=? AND provider=?').get(prefix,provider)
  const immediate=pendingDecision('refresh')||pendingDecision('compact')||!db.prepare("SELECT 1 FROM processing_decisions WHERE prefix=? AND kind='warmup' AND id=? AND value='done'").get(prefix,provider)
   ||!!stored?.synthesis&&stored.generation!==PROFILE_GENERATION_VERSION
   // Only asked when the host would otherwise hold a short queue (`hold_below`): a long backlog is admitted anyway, and
   // scanning it on every status read would cost a pass over the whole backlog each time.
   ||q.hold_below!==undefined&&Number(row.count)>0&&Number(row.count)<q.hold_below&&!!db.prepare("SELECT 1 FROM processing_events q JOIN memory_evidence e ON e.id=q.evidence_id WHERE q.prefix=? AND q.seq>=? AND json_extract(e.payload_json,'$.source_kind') NOT IN ('im','mail') LIMIT 1").get(prefix,from)
  return {...state,recipe:provider,active_batch:blocking,reconciliation_required:!!blocking&&blocking.provider!==provider,pending_changes:Number(row.count),high_watermark:Number(row.high??state.cursor.seq),immediate}
 }
 if(q.action==='claim'){
  const existing=active();if(existing)return existing
  if(db.prepare("SELECT 1 FROM processing_decisions WHERE prefix=? AND kind='refresh' AND id=? AND value='pending'").get(prefix,provider)){
   db.prepare('DELETE FROM processing_receipts WHERE prefix=? AND provider=?').run(prefix,provider);db.prepare('DELETE FROM processing_state WHERE prefix=? AND provider=?').run(prefix,provider)
   state={cursor:{seq:0,offset:0},completed_batches:0,processed_chars:0,last_success:null};decision('refresh',provider,'done');decision('warmup',provider,'pending')
  }
  if(db.prepare("SELECT 1 FROM processing_batches WHERE prefix=? AND status IN ('claimed','bound')").get(prefix))throw Error('STORE_OPERATION_CONFLICT')
  // A first/explicit refresh starts with recent authorized statements. Its cursor stays
  // put: ordinary receipts then deduplicate these slices without skipping older files.
  if(!db.prepare("SELECT 1 FROM processing_decisions WHERE prefix=? AND kind='warmup' AND id=? AND value='done'").get(prefix,provider)){
   const rows=db.prepare("SELECT id FROM memory_evidence WHERE substr(source_id,1,?)=? AND json_extract(payload_json,'$.source_kind') IN ('conversation','user_correction','im','mail') ORDER BY json_extract(payload_json,'$.observed_at') DESC,id DESC LIMIT 64").all(prefix.length,prefix)
   const items:ProcessingRef[]=[];let size=0
   for(const row of rows){const current=source(db,prefix,consumer,String(row.id),recipe,participants);if(!current)continue;const end=Math.min(4000,current.record.raw_text!.length),ref={evidence_id:current.record.id,stamp:current.stamp,start:0,end};if(!end||db.prepare('SELECT 1 FROM processing_receipts WHERE prefix=? AND provider=? AND ref_key=?').get(prefix,provider,sha256(canonicalJson(ref))))continue;if(items.length>=8||size+end>16000)break;items.push(ref);size+=end}
   if(items.length){const batch:ProcessingBatch={priority:true,correction_version:correctionVersion(),id:randomUUID(),prefix,provider,items,end:{...state.cursor},status:'claimed',task_id:null,run_id:null,created_at:new Date().toISOString(),result_hash:null};saveBatch(db,batch);return batch}
   decision('warmup',provider,'done')
  }
  // A generation-rule change is work even when the source event queue is empty.
  // Keep observation receipts; one authorized seed batch rehydrates the whole selection.
  const stored=db.prepare('SELECT payload_json FROM processing_profiles WHERE prefix=? AND provider=?').get(prefix,provider),cached=stored?profileCacheSchema.parse(JSON.parse(String(stored.payload_json))):null
  const seedProfile=()=>{
   if(!cached)return null
   const items:ProcessingRef[]=[];let chars=0
   for(const ref of cached.refs){if(!readRefs(db,prefix,consumer,[ref],recipe,participants))continue;if(items.length>=8||chars+ref.end-ref.start>16000)break;items.push(ref);chars+=ref.end-ref.start}
   if(!items.length)return null
   const batch:ProcessingBatch={profile_only:true,correction_version:correctionVersion(),id:randomUUID(),prefix,provider,items,end:{...state.cursor},status:'claimed',task_id:null,run_id:null,created_at:new Date().toISOString(),result_hash:null};saveBatch(db,batch);return batch
  }
  if(cached?.synthesis_key&&cached.generation_version!==PROFILE_GENERATION_VERSION){const batch=seedProfile();if(batch)return batch}
  let events=db.prepare('SELECT seq,evidence_id FROM processing_events WHERE prefix=? AND seq>=? ORDER BY seq LIMIT 200').all(prefix,state.cursor.seq+Number(state.cursor.offset===0))
  if(!events.length){
   // A due daily, oversized or manual compaction is work of its own: without new source events it still gets a batch.
   // A first or rebuild compaction waits for inputs (above, or the next source event) instead.
   if(!cached||!q.local_day)return null
   const hasProfile=!!cached.draft.about||cached.draft.work.length>0||cached.draft.interests.length>0
   const due=profileCompactionDue({draft:hasProfile?cached.draft:null,generation_current:!!cached.synthesis_key&&cached.generation_version===PROFILE_GENERATION_VERSION,manual:!!db.prepare("SELECT 1 FROM processing_decisions WHERE prefix=? AND kind='compact' AND id=? AND value='pending'").get(prefix,provider),compacted_day:cached.compacted_day,appended_since:cached.appended_since??0,local_day:q.local_day})
   return due==='daily'||due==='oversize'||due==='manual'?seedProfile():null
  }
  const end={...state.cursor},items:ProcessingRef[]=[],seen=new Set<string>();let chars=0
  // A stretch of items this provider may not process (other providers' sources, other people's messages) must not cost
  // one claim per page: keep reading until a batch has content, the queue ends, or a bounded number of pages is spent.
  for(let page=0;page<25&&events.length;page++){
  let full=false
  for(const event of events){
   const seq=Number(event.seq),current=source(db,prefix,consumer,String(event.evidence_id),recipe,participants)
   if(!current){end.seq=seq;end.offset=0;continue}
   const text=current.record.raw_text!;let start=seq===end.seq?end.offset:0
   while(start<text.length){
    const stop=Math.min(start+4000,text.length),ref={evidence_id:current.record.id,stamp:current.stamp,start,end:stop},key=sha256(canonicalJson(ref))
    if(!seen.has(key)&&!db.prepare('SELECT 1 FROM processing_receipts WHERE prefix=? AND provider=? AND ref_key=?').get(prefix,provider,key)){
     if(items.length>=8||chars+stop-start>16000)break
     items.push(ref);seen.add(key);chars+=stop-start
    }
    start=stop
   }
   if(start===0&&text.length>0&&(items.length>=8||chars+Math.min(4000,text.length)>16000)){full=true;break}
   end.seq=seq;end.offset=start===text.length?0:start
   if(start<text.length){full=true;break}
  }
  if(items.length||full)break
  events=db.prepare('SELECT seq,evidence_id FROM processing_events WHERE prefix=? AND seq>=? ORDER BY seq LIMIT 200').all(prefix,end.seq+Number(end.offset===0))
  }
  if(!items.length){state.cursor=end;saveState(db,prefix,provider,state);return null}
  const batch:ProcessingBatch={correction_version:correctionVersion(),id:randomUUID(),prefix,provider,items,end,status:'claimed',task_id:null,run_id:null,created_at:new Date().toISOString(),result_hash:null}
  saveBatch(db,batch);return batch
 }
 const track=(batchId:string,refs:ProcessingRef[])=>{for(const ref of refs)db.prepare('INSERT INTO processing_reads(batch_id,ref_key,payload_json) VALUES(?,?,?) ON CONFLICT(batch_id,ref_key) DO UPDATE SET payload_json=excluded.payload_json').run(batchId,sha256(canonicalJson(ref)),canonicalJson(ref))}
 if(q.action==='topics'){
  const rows=db.prepare("SELECT seq,payload_json FROM processing_topics WHERE prefix=? AND provider=? AND seq>? AND (?='' OR instr(lower(json_extract(payload_json,'$.title')||' '||json_extract(payload_json,'$.summary')),lower(?))>0) ORDER BY seq LIMIT ?").all(prefix,provider,q.after,q.query,q.query,q.limit+1)
  const page=rows.slice(0,q.limit)
  return {items:page.flatMap(row=>{const topic=processingTopicSchema.parse(JSON.parse(String(row.payload_json)));if(!readRefs(db,prefix,consumer,topic.refs,recipe,participants))return [];if(q.batch_id)track(q.batch_id,topic.refs);return [{id:Number(row.seq),...topic}]}),next:rows.length>q.limit?Number(page.at(-1)!.seq):null}
 }
 if(q.action==='dismiss'||q.action==='correct_project'){
  const kind=q.action==='dismiss'?'dismiss':'project',value=q.action==='dismiss'?'dismissed':q.value
  db.prepare('INSERT INTO processing_decisions VALUES(?,?,?,?) ON CONFLICT(prefix,kind,id) DO UPDATE SET value=excluded.value').run(prefix,kind,q.id,value)
  return {ok:true}
 }
 if(q.action==='profile.suppress'){
  const at=new Date().toISOString(),keys=new Set(q.names.map(name=>suppressKey(q.section,name)))
  // The introduction is read from parts: forgetting it forgets every part it is made of now.
  if(q.section==='about')for(const row of db.prepare('SELECT payload_json FROM processing_profiles WHERE prefix=?').all(prefix)){const cache=profileCacheSchema.safeParse(JSON.parse(String(row.payload_json)));if(!cache.success)continue;for(const part of [...(cache.data.about_parts??[]),cache.data.draft.about])if(part)keys.add(suppressKey('about',part.text))}
  for(const key of keys)decision('profile_suppress',key,at)
  db.prepare("DELETE FROM processing_decisions WHERE prefix=? AND kind='profile_suppress' AND id NOT IN (SELECT id FROM processing_decisions WHERE prefix=? AND kind='profile_suppress' ORDER BY value DESC,id LIMIT ?)").run(prefix,prefix,PROFILE_SUPPRESS_LIMIT)
  return {ok:true}
 }
 if(q.action==='profile.about'){
  const current=writtenAbout(db,prefix),version=current?.version??0
  if(version!==q.expected_version)throw Error('version_conflict')
  const next={text:q.about.trim(),version:version+1,at:new Date().toISOString()}
  decision('profile_about','about',canonicalJson(next))
  return {version:next.version}
 }
 if(q.action==='refresh'){
  // A manual refresh also asks the next profile step to compact.
  decision('refresh',provider,'pending');decision('compact',provider,'pending')
  return {queued:true}
 }
 if(q.action==='profile.history')return {items:profileHistory(db,prefix,consumer,q.account_scope,q.limit)}
 if(q.action==='profile'||q.action==='products'){
  const saved=db.prepare('SELECT revision,payload_json FROM processing_profiles WHERE prefix=? AND provider=?').get(prefix,provider)
  if(!saved&&q.action==='profile')return {revision:0,draft:null}
  const content=profileCacheSchema.parse(saved?JSON.parse(String(saved.payload_json)):{draft:{about:null,work:[],interests:[]},refs:[]})
  const valid=(fact:{refs:{entry_id:string;version:unknown}[]})=>fact.refs.every(ref=>{
   const refs=content.refs.filter(item=>item.evidence_id===ref.entry_id)
   return refs.length>0&&readRefs(db,prefix,consumer,refs,recipe,participants)!==null
  })
  const invalidInterests=content.draft.interests.filter(fact=>!valid(fact))
  if(invalidInterests.length){
   const invalidKey=sha256(canonicalJson({invalidInterests,refs:content.refs}))
   if(db.prepare("SELECT value FROM processing_decisions WHERE prefix=? AND kind='policy' AND id='invalid_interests'").get(prefix)?.value!==invalidKey){decision('policy','cleanup','pending');decision('policy','invalid_interests',invalidKey)}
  }
  if(q.action==='profile'&&q.batch_id)track(q.batch_id,content.refs.filter(ref=>readRefs(db,prefix,consumer,[ref],recipe,participants)!==null))
  const {keywords:cachedKeywords,...cachedDraft}=content.draft
  // Entries forgotten since this was published stay hidden on read; the next publication drops them for good.
  const hidden=suppressedProfileKeys(db,prefix),shownPart=(part:{text:string;refs:{entry_id:string;version:unknown}[]})=>valid(part)&&!hidden.has(suppressKey('about',part.text))
  const readable=withoutSuppressedProfile(assignProfileIds({...cachedDraft,about:content.about_parts?.length?joinAbout(content.about_parts.filter(shownPart)):content.draft.about&&valid(content.draft.about)?content.draft.about:null,work:content.draft.work.filter(valid),interests:content.draft.interests.filter(valid),...keywordsField((cachedKeywords??[]).filter(valid))}),hidden)
  // Presentation shows the last compacted profile; the profile step and other readers see every stored entry. Withdrawn and
  // forgotten entries are dropped first, so a profile never compacted fills its caps from what is still readable.
  const draft=q.action==='products'&&q.presentation?shownProfile({draft:readable,shown_ids:content.shown_ids}):readable
  const result={revision:Number(saved?.revision??0),draft:draft.about||draft.work.length||draft.interests.length||draft.keywords?.length?draft:null}
  if(q.action==='profile')return result
  const decisions=db.prepare('SELECT kind,id,value FROM processing_decisions WHERE prefix=?').all(prefix)
  const corrections=Object.fromEntries(decisions.filter(row=>row.kind==='project').map(row=>[String(row.id),String(row.value)]))
  const dismissed=new Set(decisions.filter(row=>row.kind==='dismiss').map(row=>row.id))
  const projects=(content.products?.projects??[]).filter(valid).map(project=>({...project,...(corrections[project.id]==='reference'?{relation:'reference' as const}:corrections[project.id]==='historical'?{status:'historical' as const}:corrections[project.id]==='participating'?{relation:'participating' as const,status:'current' as const}:{})}))
  const changedProjects=(content.products?.projects??[]).filter(p=>corrections[p.id]&&corrections[p.id]!=='automatic'&&(({current})=>!current||canonicalJson(current)!==canonicalJson(p))({current:projects.find(current=>current.id===p.id)})),changedIds=new Set(changedProjects.flatMap(p=>p.refs.map(r=>r.entry_id)))
  const unchanged=(fact:{refs:{entry_id:string}[]})=>!fact.refs.some(r=>changedIds.has(r.entry_id))
  if(result.draft){const {keywords,...priorDraft}=result.draft;result.draft={...priorDraft,about:result.draft.about&&unchanged(result.draft.about)?result.draft.about:null,work:result.draft.work.filter(unchanged),interests:result.draft.interests.filter(unchanged),...keywordsField((keywords??[]).filter(unchanged))}}
  const suggestions=(content.products?.suggestions??[]).filter(item=>valid(item)&&(q.include_dismissed===true||!dismissed.has(item.id))&&(!item.project_id||projects.some(project=>project.id===item.project_id&&project.relation==='participating'&&project.status==='current')))
  const originals=content.refs.flatMap(ref=>readRefs(db,prefix,consumer,[ref],recipe,participants)?.items??[])
  const profile_needs_update=!result.draft&&!!db.prepare("SELECT 1 FROM processing_profiles WHERE prefix=? AND provider<>? AND (json_type(payload_json,'$.draft.about')='object' OR json_array_length(payload_json,'$.draft.work')>0 OR json_array_length(payload_json,'$.draft.interests')>0) LIMIT 1").get(prefix,provider)
  const refresh_pending=!!db.prepare("SELECT 1 FROM processing_decisions WHERE prefix=? AND kind='refresh' AND value='pending'").get(prefix)
  const last=q.presentation?lastPublication(db,prefix,consumer,q.account_scope):null
  // What each shown entry was read from, for the detail view: up to five slices, newest first.
  const sourceType=(kind:string)=>kind==='user_correction'?'conversation':kind==='task_result'?'task':kind
  const slices=(refs:readonly {entry_id:string}[])=>[...new Map(refs.flatMap(ref=>originals.filter(item=>item.evidence_id===ref.entry_id)).map(item=>[item.evidence_id+':'+item.start,item])).values()].sort((a,b)=>b.observed_at.localeCompare(a.observed_at)).slice(0,5).map(item=>({observed_at:item.observed_at,type:sourceType(item.source_kind),...(item.source_metadata?.provider?{provider:item.source_metadata.provider.slice(0,80)}:{}),text:item.text.slice(0,2000)}))
  const item_sources=q.presentation&&result.draft?Object.fromEntries([...(result.draft.about?[['about',result.draft.about.refs] as const]:[]),...[...result.draft.work,...result.draft.interests,...(result.draft.keywords??[])].flatMap(item=>item.id?[[item.id,item.refs] as const]:[])].map(([id,refs])=>[id,slices(refs)] as const).filter(([,rows])=>rows.length>0)):undefined
  return {...result,projects,suggestions,corrections,written_about:writtenAbout(db,prefix),...(item_sources?{item_sources}:{}),...(q.presentation?{last_success:last?{...last,draft:withoutSuppressedProfile(last.draft,hidden)}:null,history:profileHistory(db,prefix,consumer,q.account_scope,10)}:{}),profile_needs_update,profile_pending:content.profile_pending===true,refresh_pending,...(content.profile_stats?{profile_stats:content.profile_stats}:{}),news_cleanup_pending:decisions.some(row=>row.kind==='policy'&&row.id==='cleanup'&&row.value==='pending'),generated_at:content.generated_at??null,sources:[...new Map(originals.map(item=>[item.evidence_id,{id:item.evidence_id,version:item.version,label:item.locator,observed_at:item.observed_at,type:item.source_kind==='user_correction'?'conversation':item.source_kind==='task_result'?'task':item.source_kind,...(item.source_metadata?.provider?{provider:item.source_metadata.provider.slice(0,80)}:{}),...(item.source_metadata?.source_url?{url:item.source_metadata.source_url}:{})}])).values()]}

 }
 const row=db.prepare('SELECT payload_json FROM processing_batches WHERE id=? AND prefix=? AND provider=?').get(q.batch_id,prefix,provider)
 if(!row)throw Error('STORE_NOT_FOUND')
 const batch=batchSchema.parse(JSON.parse(String(row.payload_json)))
 const read=(refs:ProcessingRef[])=>{
  const result=readRefs(db,prefix,consumer,refs,recipe,participants)
  if(result)track(batch.id,refs)
  return result
 }
const profileContext=(localDay?:string)=>{
  // Unreadable observations are dropped before any sampling, and repeats of the same observation merge their refs: recurrence across batches is itself the evidence.
  type Readable=NonNullable<ReturnType<typeof readRefs>>
  const merged=new Map<string,{observation:ProcessingObservation;originals:Readable;at:string}>(),refKey=(ref:ProcessingRef)=>canonicalJson({evidence_id:ref.evidence_id,stamp:ref.stamp,start:ref.start,end:ref.end})
  for(const row of db.prepare('SELECT payload_json FROM processing_observations WHERE prefix=? AND provider=? ORDER BY rowid').all(prefix,provider)){
   const observation=processingObservationSchema.parse(JSON.parse(String(row.payload_json))),originals=readRefs(db,prefix,consumer,observation.refs,recipe,participants);if(!originals)continue
   const at=originals.items.map(i=>i.observed_at).sort()[0]??'',textKey=observation.kind+':'+observation.text.normalize('NFKC').toLowerCase().replace(/[\s\p{P}\p{S}]+/gu,''),existing=merged.get(textKey)
   if(!existing){merged.set(textKey,{observation,originals,at});continue}
   const seenRefs=new Set(existing.observation.refs.map(refKey))
   for(const [index,ref] of observation.refs.entries())if(!seenRefs.has(refKey(ref))){seenRefs.add(refKey(ref));existing.observation.refs.push(ref);existing.originals.items.push(originals.items[index]!)}
   if(at&&(!existing.at||at<existing.at))existing.at=at
  }
  // A heavily repeated observation keeps an evenly spread sample of its history plus its newest ref, so a newer repeat changes the selection (and the synthesis key).
  for(const entry of merged.values()){
   if(entry.observation.refs.length<=24)continue
   const order=entry.originals.items.map((item,index)=>({index,at:item.observed_at})).sort((a,b)=>a.at.localeCompare(b.at)||a.index-b.index).map(item=>item.index)
   const picked=new Set<number>([order[order.length-1]!])
   for(let slot=0;picked.size<24&&slot<23;slot++)picked.add(order[Math.floor(slot*(order.length-1)/22)]!)
   for(let i=order.length-1;picked.size<24&&i>=0;i--)picked.add(order[i]!)
   const keep=[...picked].sort((a,b)=>a-b)
   entry.observation={...entry.observation,refs:keep.map(i=>entry.observation.refs[i]!)};entry.originals={...entry.originals,items:keep.map(i=>entry.originals.items[i]!)}
  }
  const available=[...merged.values()].sort((a,b)=>a.at.localeCompare(b.at)||canonicalJson(a.observation).localeCompare(canonicalJson(b.observation)))
  // Every prefix samples the entire history, with separate lanes for relationships,
  // recurring work and working style. A high-volume recent topic cannot take all slots.
  const lanes=(['people','style','work'] as const).map(kind=>profileLaneOrder(available.filter(item=>item.observation.kind===kind)))
  const refs:ProcessingRef[]=[],observations:ProcessingObservation[]=[],items:Readable['items']=[],chosen=new Set<string>();let chars=0
  for(let round=0;round<Math.max(0,...lanes.map(lane=>lane.length));round++)for(const lane of lanes){
   const item=lane[round];if(!item)continue
   // Newest slices first: take as many as fit the budgets instead of skipping the whole observation.
   const additions=item.originals.items.filter(i=>!chosen.has(refKey(i))).sort((a,b)=>b.observed_at.localeCompare(a.observed_at))
   for(const original of additions){
    if(refs.length>=120||chars+original.text.length>48000)continue
    const ref={evidence_id:original.evidence_id,stamp:original.stamp,start:original.start,end:original.end};refs.push(ref);items.push(original);chosen.add(refKey(ref));chars+=original.text.length
   }
   const included=item.observation.refs.filter(ref=>chosen.has(refKey(ref)))
   if(included.length)observations.push({...item.observation,refs:included})
  }
  const key=sha256(canonicalJson({provider,generation_version:PROFILE_GENERATION_VERSION,corrections:correctionVersion(),observations,refs}))
  const current=new Set(batch.items.map(ref=>canonicalJson(ref)))
  const pending=batch.priority?db.prepare("SELECT id FROM memory_evidence WHERE substr(source_id,1,?)=? AND json_extract(payload_json,'$.source_kind') IN ('conversation','user_correction','im','mail') ORDER BY json_extract(payload_json,'$.observed_at') DESC,id DESC LIMIT 64").all(prefix.length,prefix).some(row=>{
   const value=source(db,prefix,consumer,String(row.id),recipe,participants);if(!value)return false
   const ref={evidence_id:value.record.id,stamp:value.stamp,start:0,end:Math.min(4000,value.record.raw_text!.length)}
   return ref.end>0&&!current.has(canonicalJson(ref))&&!db.prepare('SELECT 1 FROM processing_receipts WHERE prefix=? AND provider=? AND ref_key=?').get(prefix,provider,sha256(canonicalJson(ref)))
  }):false
  const prior=db.prepare('SELECT payload_json FROM processing_profiles WHERE prefix=? AND provider=?').get(prefix,provider),cached=prior?profileCacheSchema.parse(JSON.parse(String(prior.payload_json))):null
  const hasProfile=!!cached&&(!!cached.draft.about||cached.draft.work.length>0||cached.draft.interests.length>0)
  const compaction=profileCompactionDue({draft:hasProfile?cached.draft:null,generation_current:!!cached?.synthesis_key&&cached.generation_version===PROFILE_GENERATION_VERSION,manual:!!db.prepare("SELECT 1 FROM processing_decisions WHERE prefix=? AND kind='compact' AND id=? AND value='pending'").get(prefix,provider),compacted_day:cached?.compacted_day,appended_since:cached?.appended_since??0,local_day:localDay,
   // Source events after this batch: the build is not done yet.
   backlog:!!db.prepare('SELECT 1 FROM processing_events WHERE prefix=? AND seq>=? LIMIT 1').get(prefix,batch.end.seq+Number(batch.end.offset===0))})
  return {refs,items,observations,key,ready:!pending,unchanged:cached?.generation_version===PROFILE_GENERATION_VERSION&&cached.synthesis_key===key,compaction}

 }
 if(q.action==='observe'){
  if(batch.status!=='bound'||!read(q.refs))throw Error('STORE_STALE_REVISION')
  const supplied=new Set(q.refs.map(ref=>canonicalJson(ref)))
  if(batch.items.some(ref=>!supplied.has(canonicalJson(ref))))throw Error('STORE_INVALID_OPERATION')
  if(q.observations.some(observation=>observation.refs.some(ref=>!supplied.has(canonicalJson(ref)))))throw Error('STORE_INVALID_OPERATION')
  // Re-observing a slice replaces even an empty result, rather than retaining a stale inference.
  for(const row of db.prepare('SELECT key,payload_json FROM processing_observations WHERE prefix=? AND provider=?').all(prefix,provider)){
   const prior=processingObservationSchema.parse(JSON.parse(String(row.payload_json)))
   if(prior.refs.some(ref=>q.refs.some(next=>next.evidence_id===ref.evidence_id&&next.start<ref.end&&ref.start<next.end)))db.prepare('DELETE FROM processing_observations WHERE prefix=? AND provider=? AND key=?').run(prefix,provider,String(row.key))
  }
  for(const observation of q.observations){const payload=canonicalJson(observation);db.prepare('INSERT OR REPLACE INTO processing_observations VALUES(?,?,?,?)').run(prefix,provider,sha256(payload),payload)}
  decision('observed',batch.id,'done')
  return {applied:true}
 }
 if(q.action==='profile_context'){
  if(batch.status!=='bound')throw Error('STORE_INVALID_OPERATION')
  const context=profileContext(q.local_day);track(batch.id,context.refs);return context
 }
 if(q.action==='batch'){const reads=db.prepare('SELECT payload_json FROM processing_reads WHERE batch_id=?').all(batch.id);return {batch,published:!!db.prepare("SELECT 1 FROM processing_decisions WHERE prefix=? AND kind='published' AND id=? AND value='done'").get(prefix,batch.id),observed:!!db.prepare("SELECT 1 FROM processing_decisions WHERE prefix=? AND kind='observed' AND id=? AND value='done'").get(prefix,batch.id),valid:(!batch.correction_version||batch.correction_version===correctionVersion())&&readRefs(db,prefix,consumer,batch.items,recipe,participants)!==null&&reads.every(row=>row.payload_json&&readRefs(db,prefix,consumer,[processingRefSchema.parse(JSON.parse(String(row.payload_json)))],recipe,participants)!==null)}}
 if(q.action==='read')return ['claimed','bound'].includes(batch.status)?read(batch.items):null
 if(q.action==='bind'){
  if(batch.task_id===q.task_id&&batch.run_id===q.run_id)return batch
  if(batch.task_id||batch.status!=='claimed')throw Error('STORE_IDEMPOTENCY_CONFLICT')
  batch.task_id=q.task_id;batch.run_id=q.run_id;batch.status='bound';saveBatch(db,batch);return batch
 }
 if(batch.task_id!==q.task_id||batch.run_id!==q.run_id)throw Error('STORE_IDEMPOTENCY_CONFLICT')
 if(q.action==='identities'){
  if(!['bound','completed'].includes(batch.status))throw Error('STORE_INVALID_OPERATION');const current=read(q.refs);if(!current)throw Error('STORE_STALE_REVISION')
  const keys=new Set(current.items.map(item=>item.source_key)),items=db.prepare('SELECT source_key,payload_json FROM processing_identities WHERE prefix=? ORDER BY rowid DESC LIMIT 1000').all(prefix).filter(row=>keys.has(String(row.source_key))).map(row=>storedIdentitySchema.parse(JSON.parse(String(row.payload_json))))
  return {items:items.slice(0,64)}
 }
 if(q.action==='evidence'){
  if(!['bound','completed'].includes(batch.status))throw Error('STORE_INVALID_OPERATION')
  return read(q.refs)
 }
 if(q.action==='publish'){
  if(batch.correction_version&&batch.correction_version!==correctionVersion())throw Error('STORE_STALE_REVISION')
  if(!['bound','completed'].includes(batch.status))throw Error('STORE_INVALID_OPERATION')
  const saved=db.prepare('SELECT revision,payload_json FROM processing_profiles WHERE prefix=? AND provider=?').get(prefix,provider)
  const revision=Number(saved?.revision??0),publicationKey=sha256(canonicalJson(q)),old=saved?profileCacheSchema.parse(JSON.parse(String(saved.payload_json))):null
  if(revision===q.expected_revision+1&&old?.publication_key===publicationKey){decision('published',batch.id,'done');return {applied:true,revision}}
  if(revision!==q.expected_revision)throw Error('STORE_STALE_REVISION')
  if(q.profile_context_key){const context=profileContext();if(context.key!==q.profile_context_key||!context.ready&&!q.defer_profile)throw Error('STORE_STALE_REVISION')}
  if(q.product_refs?.some(ref=>!q.refs.some(value=>canonicalJson(value)===canonicalJson(ref))))throw Error('STORE_INVALID_OPERATION')
  const originals=readRefs(db,prefix,consumer,q.refs,recipe,participants);if(!originals)return {applied:false,revision}
  if(q.refs.some(ref=>!db.prepare('SELECT 1 FROM processing_reads WHERE batch_id=? AND ref_key=?').get(batch.id,sha256(canonicalJson(ref)))))throw Error('STORE_INVALID_OPERATION')
  const cited=[...(q.products?.projects.flatMap(item=>item.refs)??[]),...(q.products?.suggestions.flatMap(item=>item.refs)??[]),...(q.defer_profile?[]:[...(q.draft.about?.refs??[]),...q.draft.work.flatMap(item=>item.refs),...q.draft.interests.flatMap(item=>item.refs),...(q.draft.keywords??[]).flatMap(item=>item.refs)])]
  // A compaction may carry a stored entry forward with its own references, which are still authorized but outside this batch.
  const compaction=!!q.profile_context_key&&!q.defer_profile
  const storedRef=(ref:{entry_id:string;version:unknown})=>compaction&&(old?.refs??[]).some((r:ProcessingRef)=>r.evidence_id===ref.entry_id&&readRefs(db,prefix,consumer,[r],recipe,participants)?.items[0]?.version===ref.version)
  if(cited.some(ref=>!originals.items.some(item=>item.evidence_id===ref.entry_id&&item.version===ref.version)&&!storedRef(ref)))throw Error('STORE_INVALID_OPERATION')
  // Scope keys follow the entry's persistent id. Records written before ids existed are migrated on read: their key was the
  // canonical JSON of the stored item, so each stored item maps its old scope onto its id.
  const rawOld=saved?(JSON.parse(String(saved.payload_json)) as {draft?:Record<string,unknown>}).draft:undefined
  const oldDraft=old?assignProfileIds(old.draft):null
  const factKey=(fact:unknown,kind?:'work'|'interests'|'keywords')=>{const id=kind&&fact&&typeof fact==='object'?(fact as {id?:unknown}).id:undefined;return typeof id==='string'?sha256(canonicalJson(['entry',kind,id])):sha256(canonicalJson(fact))}
  const oldScopes=new Map<string,ProcessingRef[]>(Object.entries(old?.fact_scopes??{}))
  for(const kind of ['work','interests','keywords'] as const){
   const raw=Array.isArray(rawOld?.[kind])?rawOld[kind] as unknown[]:[],parsed=oldDraft?.[kind]??[]
   raw.forEach((item,index)=>{const legacy=old?.fact_scopes?.[sha256(canonicalJson(item))],entry=parsed[index];if(legacy&&entry&&!oldScopes.has(factKey(entry,kind)))oldScopes.set(factKey(entry,kind),legacy)})
  }
  const authorizedFact=(fact:{refs:{entry_id:string;version:unknown}[]})=>fact.refs.every(ref=>{const refs=(old?.refs??[]).filter((r:ProcessingRef)=>r.evidence_id===ref.entry_id);return refs.length>0&&readRefs(db,prefix,consumer,refs,recipe,participants)!==null})
  const retain=(fact:{refs:{entry_id:string;version:unknown}[]},kind?:'work'|'interests'|'keywords')=>!(oldScopes.get(factKey(fact,kind))??(old?.refs??[]).filter((r:ProcessingRef)=>fact.refs.some(ref=>ref.entry_id===r.evidence_id))).some((prior:ProcessingRef)=>(q.product_refs??q.refs).some(next=>next.evidence_id===prior.evidence_id&&next.start<prior.end&&prior.start<next.end))&&authorizedFact(fact)
  const merge=<T>(fresh:T[],prior:T[],key:(item:T)=>string,limit:number)=>[...new Map([...fresh,...prior].map(item=>[key(item),item] as const).reverse()).values()].reverse().slice(0,limit)
  const empty=(draft:ProfileDraft)=>!draft.about&&!draft.work.length&&!draft.interests.length&&!(draft.keywords??[]).length
  const kept=(oldDraft?{about:oldDraft.about&&authorizedFact(oldDraft.about)?oldDraft.about:null,work:oldDraft.work.filter(authorizedFact),interests:oldDraft.interests.filter(authorizedFact),...keywordsField((oldDraft.keywords??[]).filter(authorizedFact))}:{about:null,work:[],interests:[]}) as ProfileDraft
  // added_at is the moment an entry first enters the profile (this append), not a source-message time.
  const addedAt=new Date().toISOString()
  let appended=0
  let aboutParts=q.defer_profile||q.profile_mode==='append'?(old?.about_parts??(old?.draft.about?[old.draft.about]:[])).filter(authorizedFact):q.profile_context_key?(q.draft.about?[q.draft.about]:[]):[...(q.draft.about?[q.draft.about]:[]),...(old?.about_parts??(old?.draft.about?[old.draft.about]:[])).filter(fact=>retain(fact))].slice(0,6)
  let draft:ProfileDraft
  if(q.defer_profile)draft=kept
  else if(q.profile_mode==='append'){
   // Appending never rewrites an existing entry: new candidates go after the stored ones, duplicates are dropped.
   const result=appendProfileEntries(kept,q.draft,addedAt);draft=result.draft;appended=result.stats.appended
  }else if(q.profile_context_key){
   // An empty compaction keeps the stored profile, including the about parts it is read from.
   if(empty(q.draft)&&!empty(kept)){draft=kept;aboutParts=(old?.about_parts??(old?.draft.about?[old.draft.about]:[])).filter(authorizedFact)}
   else draft=assignProfileIds(q.draft)
  }
  else draft=assignProfileIds(profileDraftSchema.parse({...q.draft,about:joinAbout(aboutParts),work:merge(q.draft.work,(oldDraft?.work??[]).filter(fact=>retain(fact,'work')),(item)=>item.title,6),interests:merge(q.draft.interests,(oldDraft?.interests??[]).filter(fact=>retain(fact,'interests')),(item)=>item.text,8),...keywordsField(merge(q.draft.keywords??[],(oldDraft?.keywords??[]).filter(fact=>retain(fact,'keywords')),(item)=>item.text.toLowerCase(),6))}))
  draft=profileDraftSchema.parse(draft)
  // Forgotten entries never come back, whether a compaction rewrote them or an append found them again.
  const forgotten=suppressedProfileKeys(db,prefix)
  draft=withoutSuppressedProfile(draft,forgotten);aboutParts=aboutParts.filter(part=>!part||!forgotten.has(suppressKey('about',part.text)))
  // A publication that does not mention products leaves the stored ones alone, minus any whose sources were withdrawn.
  const products=q.products?understandingProductsSchema.parse({projects:merge(q.products.projects,(old?.products?.projects??[]).filter(fact=>retain(fact)),(item)=>item.id,24),suggestions:merge(q.products.suggestions,(old?.products?.suggestions??[]).filter(fact=>retain(fact)),(item)=>item.id,24)}):old?.products?{projects:old.products.projects.filter(authorizedFact),suggestions:old.products.suggestions.filter(authorizedFact)}:undefined
  const entryFacts=[...draft.work.map(fact=>({fact,kind:'work' as const})),...draft.interests.map(fact=>({fact,kind:'interests' as const})),...(draft.keywords??[]).map(fact=>({fact,kind:'keywords' as const}))]
  const facts=[...(draft.about?[draft.about]:[]),...entryFacts.map(item=>item.fact),...(products?.projects??[]),...(products?.suggestions??[])],ids=new Set(facts.flatMap(f=>f.refs.map(r=>r.entry_id)))
  const refs=[...new Map([...q.refs,...(old?.refs??[])].filter((r:ProcessingRef)=>ids.has(r.evidence_id)&&readRefs(db,prefix,consumer,[r],recipe,participants)!==null).map((r:ProcessingRef)=>[canonicalJson(r),r])).values()]
  // A compaction may merge stored entries under one surviving id: its scope is rebuilt from the slices of every evidence it now
  // cites (old and new), so rescanning any merged source still refreshes it.
  const citedSlices=(fact:{refs:{entry_id:string}[]})=>[...q.refs,...(old?.refs??[])].filter((ref:ProcessingRef)=>fact.refs.some(r=>r.entry_id===ref.evidence_id))
  const scopeOf=(fact:{refs:{entry_id:string}[]},key:string)=>compaction?[...new Map([...(oldScopes.get(key)??[]),...citedSlices(fact)].map((ref:ProcessingRef)=>[canonicalJson(ref),ref])).values()]:oldScopes.get(key)??q.refs.filter(ref=>fact.refs.some(r=>r.entry_id===ref.evidence_id))
  const fact_scopes:Record<string,ProcessingRef[]>={}
  for(const {fact,kind} of entryFacts)fact_scopes[factKey(fact,kind)]=scopeOf(fact,factKey(fact,kind))
  for(const fact of [...(draft.about?[draft.about]:[]),...(products?.projects??[]),...(products?.suggestions??[]),...aboutParts])fact_scopes[factKey(fact)]=scopeOf(fact,factKey(fact))
  const compacted=compaction&&!q.defer_profile
  // An append or a deferred compaction leaves the shown entries as they were; a profile that was never compacted keeps showing
  // its newest entries until its first compaction. Any other publication shows what it wrote, within the caps.
  // Only ids still held by a stored entry carry over: an entry whose sources were withdrawn frees its id, and an appended entry
  // of the same name that takes it must not count as shown.
  const keptIds=new Set(profileEntryIds(kept))
  const shownIds=q.defer_profile||q.profile_mode==='append'?old?.shown_ids?.filter(id=>keptIds.has(id))??(old?.synthesis_key?profileEntryIds(visibleProfile(kept)):undefined):profileEntryIds(visibleProfile(draft))
  const profileState={...(compacted?{compacted_day:q.local_day??old?.compacted_day,appended_since:0}:{compacted_day:old?.compacted_day,appended_since:(old?.appended_since??0)+appended}),...(q.profile_stats||q.profile_mode==='append'?{profile_stats:{...(q.profile_stats??{}),...(q.profile_mode==='append'?{appended}:{})}}:old?.profile_stats?{profile_stats:old.profile_stats}:{})}
  // Publication identity is prose, not the optimistic cache revision or batch timestamp.
  // This also covers unchangedProfile/deferred synthesis without trusting a caller flag.
  const latest=db.prepare('SELECT payload_json FROM processing_publications WHERE prefix=? AND provider=? ORDER BY rowid DESC LIMIT 1').get(prefix,provider)
  const archived=latest?JSON.parse(String(latest.payload_json)) as {draft:unknown;generated_at?:string}:null
  // Compare display shape only: ids, first-seen times and a legacy interest's derived fields are not a new publication.
  const reused=!!archived&&publicationShape(archived.draft)===publicationShape(shownProfile({draft,shown_ids:shownIds}))
  const payload=canonicalJson({draft,...(shownIds?{shown_ids:shownIds}:{}),refs,about_parts:aboutParts,fact_scopes,publication_key:publicationKey,profile_pending:q.defer_profile===true,...Object.fromEntries(Object.entries(profileState).filter(([,value])=>value!==undefined)),...(q.profile_context_key&&!q.defer_profile?{synthesis_key:q.profile_context_key,generation_version:PROFILE_GENERATION_VERSION}:old?.synthesis_key&&old.generation_version?{synthesis_key:old.synthesis_key,generation_version:old.generation_version}:{}),...(products?{products,generated_at:reused?archived?.generated_at??old?.generated_at:batch.profile_only?old?.generated_at:batch.created_at}:{})})
  for(const item of products?.suggestions??[]){const original=readRefs(db,prefix,consumer,refs.filter((ref:ProcessingRef)=>item.refs.some(r=>r.entry_id===ref.evidence_id)),recipe,participants)?.items[0];if(!original)continue;const identity={id:item.id,kind:item.kind,title:item.title,project_id:item.project_id,source_key:original.source_key};db.prepare('INSERT INTO processing_identities VALUES(?,?,?,?,?) ON CONFLICT(prefix,id) DO UPDATE SET evidence_id=excluded.evidence_id,source_key=excluded.source_key,payload_json=excluded.payload_json').run(prefix,item.id,original.evidence_id,original.source_key,canonicalJson(identity))}
  db.prepare('DELETE FROM processing_identities WHERE prefix=? AND rowid NOT IN (SELECT rowid FROM processing_identities WHERE prefix=? ORDER BY rowid DESC LIMIT 1000)').run(prefix,prefix)
  db.prepare('INSERT INTO processing_profiles VALUES(?,?,?,?) ON CONFLICT(prefix,provider) DO UPDATE SET revision=excluded.revision,payload_json=excluded.payload_json').run(prefix,provider,revision+1,payload)
  if(!reused)archivePublication(db,prefix,provider,payload)
  decision('published',batch.id,'done')
  if(batch.profile_only&&(q.profile_mode==='append'||q.profile_context_key&&!q.defer_profile))decision('observed',batch.id,'done')
  if(compacted)decision('compact',provider,'done')
  return {applied:true,revision:revision+1}
 }
 if(q.action==='fail'){
  if(batch.status==='failed')return {applied:true}
  if(batch.status!=='bound')throw Error('STORE_INVALID_OPERATION')
  batch.status='failed';saveBatch(db,batch);return {applied:true}
 }
 const resultHash=sha256(canonicalJson(q.topics))
 if(batch.status==='completed'){if(batch.result_hash!==resultHash)throw Error('STORE_IDEMPOTENCY_CONFLICT');return {applied:true}}
 if(batch.status!=='bound')throw Error('STORE_INVALID_OPERATION')
 const available=new Set(batch.items.map(ref=>canonicalJson(ref)))
 if(q.topics.some(topic=>topic.refs.some(ref=>!available.has(canonicalJson(ref)))))throw Error('STORE_INVALID_OPERATION')
 if(!readRefs(db,prefix,consumer,batch.items,recipe,participants)){batch.status='invalidated';saveBatch(db,batch);return {applied:false}}
 for(const topic of q.topics)db.prepare('INSERT INTO processing_topics(prefix,provider,batch_id,payload_json) VALUES(?,?,?,?)').run(prefix,provider,batch.id,canonicalJson(topic))
 for(const ref of batch.items)db.prepare('INSERT OR IGNORE INTO processing_receipts VALUES(?,?,?,?)').run(prefix,provider,sha256(canonicalJson(ref)),ref.evidence_id)
 state.cursor=batch.end;state.completed_batches++;state.processed_chars+=batch.items.reduce((sum,ref)=>sum+ref.end-ref.start,0);state.last_success=new Date().toISOString()
 batch.status='completed';batch.result_hash=resultHash;saveBatch(db,batch);saveState(db,prefix,provider,state)
 return {applied:true}
}
