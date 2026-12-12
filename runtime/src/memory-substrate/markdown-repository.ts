import {memoryDocuments,memoryDocumentEdits,semanticPath,EMPTY_MEMORY_DOCUMENT,MAX_MEMORY_DOCUMENT_BYTES} from './memory-documents.js'
import {createHash,randomUUID} from 'node:crypto'
import {execFileSync} from 'node:child_process'
import {chmodSync,closeSync,constants,fstatSync,fsyncSync,linkSync,lstatSync,mkdirSync,openSync,readFileSync,readdirSync,renameSync,unlinkSync,writeFileSync} from 'node:fs'
import {dirname,join,parse,resolve} from 'node:path'
import {z} from 'zod'
import {EntryRevisionSchema,type EntryRevision} from './store.js'
import {canonicalJson} from '../text/canonical-json.js'

const MAX_FILE=MAX_MEMORY_DOCUMENT_BYTES
const MAX_BATCH=64*1024*1024
const MAX_ENTRIES=10_000
const MARKER='.nova-memory.json'
const LOCK_POLL_MS=25
const RECLAIM_MARKER='.nova-memory.lock.reclaim'
const LOCK_OWNER=z.object({pid:z.number().int().positive(),token:z.string().min(1).max(128)}).strict()
const LOCK_SLEEP=new Int32Array(new SharedArrayBuffer(4))
const JOURNAL='.nova-memory-batch.json'
const legacyMarkerText='{"format":"nova-understanding","version":1}\n'
const markerText='{"format":"nova-understanding","version":2}\n'
const hasPath=(path:string)=>lstatSync(path,{throwIfNoEntry:false})!==undefined
const digest=(text:string)=>createHash('sha256').update(text).digest('hex')
const entryPath=(id:string)=>`entries/${digest(id)}.md`
const failure=(code:string)=>new Error(`MEMORY_MARKDOWN_${code}`)
const journalSchema=z.object({version:z.literal(1),operationId:z.string().regex(/^[A-Za-z0-9_-]{1,128}$/),baseCommit:z.string().regex(/^[a-f0-9]{40,64}$/).nullable(),files:z.array(z.object({path:z.string().refine(path=>path===MARKER||/^entries\/[a-f0-9]{64}\.md$/u.test(path)||semanticPath.test(path)),beforeHash:z.string().regex(/^[a-f0-9]{64}$/).nullable(),after:z.string().refine(text=>Buffer.byteLength(text)<=MAX_FILE)}).strict()).max(MAX_ENTRIES*3+3)}).strict()
type Journal=z.infer<typeof journalSchema>
/** `owner` is null for empty or torn content, which only a crash before the bytes reached disk leaves behind. */
interface LockOwner {owner:{pid:number;token:string}|null;bytes:string;ino:number;dev:number}
export interface MarkdownEdit {entry_id:string;expected_revision:number;content:EntryRevision['content'];path:string;hash:string}
export type ApprovedMarkdownEdit=Pick<MarkdownEdit,'entry_id'|'expected_revision'|'path'|'hash'>
export interface MarkdownSnapshot {revisions:EntryRevision[];edits:MarkdownEdit[];baselines:Record<string,string>}

function history(revisions:readonly EntryRevision[],validated=false):Map<string,EntryRevision[]> {
 if(revisions.length>100_000)throw failure('LIMIT')
 const result=new Map<string,EntryRevision[]>()
 for(const value of revisions){const revision=validated?value:EntryRevisionSchema.parse(value);const list=result.get(revision.entry_id)??[];list.push(revision);result.set(revision.entry_id,list)}
 if(result.size>MAX_ENTRIES)throw failure('LIMIT')
 for(const list of result.values()){
  list.sort((a,b)=>a.revision-b.revision)
  for(let i=0;i<list.length;i++)if(list[i]!.revision!==i+1||list[i]!.supersedes!==(i===0?null:i))throw failure('HISTORY')
 }
 return result
}
function body(current:EntryRevision):string {return typeof current.content.text==='string'?current.content.text:JSON.stringify(current.content,null,2)}
function render(list:EntryRevision[]):string {
 const current=list.at(-1)!
 // The header is immutable revision history. Only text below the divider is editable.
 const metadata=canonicalJson({format:1,revisions:list}).replace(/-->/g,'--\\u003e')
 const text=`<!-- nova-memory-v1\n${metadata}\n-->\n# ${current.kind}\n\n<!-- editable-current -->\n${body(current)}\n`
 if(Buffer.byteLength(text)>MAX_FILE)throw failure('LIMIT')
 return text
}
function decode(text:string):{revisions:EntryRevision[];content:EntryRevision['content']} {
 const match=/^<!-- nova-memory-v1\n([^\n]+)\n-->\n# ([^\n]*)\n\n<!-- editable-current -->\n([\s\S]*)\n$/.exec(text)
 if(!match)throw failure('FORMAT')
 const metadata=z.object({format:z.literal(1),revisions:z.array(EntryRevisionSchema).min(1)}).strict().parse(JSON.parse(match[1]!))
 const grouped=history(metadata.revisions,true);if(grouped.size!==1)throw failure('FORMAT')
 const current=metadata.revisions.at(-1)!
 if(current.kind!==match[2])throw failure('FORMAT')
 const content=typeof current.content.text==='string'?{...current.content,text:match[3]!}:z.record(z.string(),z.json()).parse(JSON.parse(match[3]!))
 return {revisions:metadata.revisions,content}
}

/** Synchronous, worker-owned repository. Caller makes its SQLite outbox durable before prepare(). */
export class MarkdownRepository {
 readonly root:string
 private baseline:Record<string,string>|undefined
 private cached:{fingerprint:string;snapshot:MarkdownSnapshot}|undefined
 private initialized=false
 private readonly lockWaitMs:number
 constructor(root:string,options:{lockWaitMs?:number}={}){this.root=resolve(root);this.lockWaitMs=options.lockWaitMs??0}

 /** Initializes an independent, local-only Git repository; never recovers an operation implicitly. */
 initialize():void {
  if(this.initialized){this.ensureRoot();for(const name of ['entries','goals','todos','ideas','memory','entities'])this.assertSafe(join(this.root,name),true);return}
  this.ensureRoot()
  const gitPath=join(this.root,'.git')
  if(hasPath(gitPath)){
   this.assertSafe(gitPath,true)
   // A nonempty unrelated repository is not a migration target.
   if(!hasPath(join(this.root,MARKER))&&!hasPath(join(this.root,JOURNAL))){
    const tracked=this.git(['ls-tree','-r','--name-only','HEAD'],undefined,true)
    if(tracked)throw failure('UNOWNED_REPOSITORY')
   }
  }else this.git(['init','--quiet','--template='])
  for(const name of ['entries','goals','todos','ideas','memory','entities']){const directory=join(this.root,name);if(!hasPath(directory))mkdirSync(directory,{mode:0o700});this.assertSafe(directory,true);chmodSync(directory,0o700)}
  this.initialized=true
 }

 /**
  * Covers the caller's full SQLite read/admit/commit/file-publication cycle. Never steals a live owner's lock.
  * The lock and its contender are advisory process state, not data: they are never fsynced (content publication
  * keeps its own fsyncs). A lock name only becomes visible through link() after its bytes are written and closed,
  * so while the system is up a reader never sees partial content; empty or unparseable content can only survive a
  * power loss, whose writer is gone, and is reclaimed like a dead owner's lock.
  */
 withLock<T>(fn:()=>T):T {
  this.ensureRoot()
  const lock=join(this.root,'.nova-memory.lock')
  const owner={pid:process.pid,token:randomUUID()}
  const bytes=JSON.stringify(owner)
  const contender=`.nova-lock-${owner.pid}-${owner.token}.tmp`
  this.writeTransient(contender,bytes)
  let acquired=false
  try {
   const deadline=Date.now()+this.lockWaitMs
   let markerAttempt=false
   for(let stale=0;;){
    try{linkSync(join(this.root,contender),lock);acquired=true;break}
    catch(error){if((error as NodeJS.ErrnoException).code!=='EEXIST')throw error}
    let previous:LockOwner
    try{previous=this.lockOwner(lock)}
    catch(error){if((error as NodeJS.ErrnoException).code==='ENOENT')continue;throw error}
    let dead=previous.owner===null
    if(previous.owner!==null)try{process.kill(previous.owner.pid,0)}catch(error){dead=(error as NodeJS.ErrnoException).code==='ESRCH'}
    if(!dead){
     if(Date.now()>=deadline)throw failure('BUSY')
     Atomics.wait(LOCK_SLEEP,0,0,LOCK_POLL_MS)
     continue
    }
    if(stale>=1)throw failure('BUSY')
    // Only the holder of the reclaim marker may re-check and unlink, so two reclaimers of the same dead lock
    // cannot have the later unlink remove the lock the earlier one has just acquired.
    if(!this.claimReclaim(contender,!markerAttempt)){
     markerAttempt=true
     if(Date.now()>=deadline)throw failure('BUSY')
     Atomics.wait(LOCK_SLEEP,0,0,LOCK_POLL_MS)
     continue
    }
    try{
     let checked:LockOwner
     try{checked=this.lockOwner(lock)}
     catch(error){if((error as NodeJS.ErrnoException).code==='ENOENT')continue;throw error}
     if(checked.bytes!==previous.bytes||checked.ino!==previous.ino||checked.dev!==previous.dev)throw failure('BUSY')
     try{unlinkSync(lock)}
     catch(error){if((error as NodeJS.ErrnoException).code==='ENOENT')continue;throw error}
     stale++
    }finally{this.releaseReclaim(bytes)}
   }
   return fn()
  }finally{
   if(acquired){const current=this.lockOwner(lock);if(current.bytes!==bytes)throw failure('LOCK_CONFLICT');unlinkSync(lock)}
   if(hasPath(join(this.root,contender))){
    // Once the canonical link is removed this is again a regular, single-link owned file.
    if(this.readFile(contender)!==bytes)throw failure('LOCK_CONFLICT')
    unlinkSync(join(this.root,contender))
   }
  }
 }
 /**
  * Exclusive, non-durable reclaim marker; a marker left by a dead or torn writer is removed at most once per caller.
  * It is published by link() from the already written and closed contender, exactly like the lock itself: creating
  * it in place would expose an empty file that a concurrent claimer reads as torn and unlinks from under a live holder.
  */
 private claimReclaim(contender:string,removeStale:boolean):boolean {
  for(;;){
   try{linkSync(join(this.root,contender),join(this.root,RECLAIM_MARKER));return true}
   catch(error){if((error as NodeJS.ErrnoException).code!=='EEXIST')throw error}
   if(!removeStale)return false
   removeStale=false
   const marker=join(this.root,RECLAIM_MARKER)
   let held:LockOwner
   try{held=this.lockOwner(marker)}
   catch(error){if((error as NodeJS.ErrnoException).code==='ENOENT')continue;throw error}
   let dead=held.owner===null
   if(held.owner!==null)try{process.kill(held.owner.pid,0)}catch(error){dead=(error as NodeJS.ErrnoException).code==='ESRCH'}
   if(!dead)return false
   const checked=(()=>{try{return this.lockOwner(marker)}catch(error){if((error as NodeJS.ErrnoException).code==='ENOENT')return null;throw error}})()
   if(checked&&(checked.bytes!==held.bytes||checked.ino!==held.ino||checked.dev!==held.dev))return false
   if(checked)try{unlinkSync(marker)}catch(error){if((error as NodeJS.ErrnoException).code!=='ENOENT')throw error}
  }
 }
 private releaseReclaim(bytes:string):void {
  const marker=join(this.root,RECLAIM_MARKER)
  try{if(this.lockOwner(marker).bytes===bytes)unlinkSync(marker)}
  catch(error){if((error as NodeJS.ErrnoException).code!=='ENOENT')throw error}
 }
 hasSnapshot():boolean {this.initialize();return hasPath(join(this.root,MARKER))}

 open(initialRevisions:readonly EntryRevision[]):MarkdownSnapshot {
  this.initialize()
  if(this.pendingOperationId())throw failure('PENDING_OPERATION')
  if(!hasPath(join(this.root,MARKER))){
   if(readdirSync(join(this.root,'entries')).length)throw failure('UNOWNED_REPOSITORY')
   this.publish(initialRevisions)
  }
  const snapshot=this.read()
  if(this.needsDocumentMigration()&&!snapshot.edits.length){this.publish(snapshot.revisions);return this.read()}
  return snapshot
 }

 needsDocumentMigration():boolean {
  if(!hasPath(join(this.root,MARKER)))return false
  return this.readFile(MARKER)===legacyMarkerText||(!hasPath(join(this.root,'SOUL.md'))&&this.head()!==null&&!this.git(['ls-tree','--name-only','HEAD']).split('\n').includes('SOUL.md'))
 }

 read():MarkdownSnapshot {
  this.initialize()
  if(this.pendingOperationId())throw failure('PENDING_OPERATION')
  // Every ledger operation reconciles first. A full scan spawns Git and decodes every document twice,
  // so an unchanged repository returns the snapshot it already validated.
  const fingerprint=this.fingerprint()
  if(fingerprint!==null&&this.cached?.fingerprint===fingerprint){this.baseline={...this.cached.snapshot.baselines};return structuredClone(this.cached.snapshot)}
  this.cached=undefined
  const snapshot=this.readUncached()
  if(fingerprint!==null)this.cached={fingerprint,snapshot:structuredClone(snapshot)}
  return snapshot
 }

 /** Identifies the last validated snapshot; null when the latest read could not be cached. */
 snapshotToken():string|null {return this.cached?.fingerprint??null}

 /**
  * Digest of every input a scan depends on: the marker, each entry and semantic document, and the
  * Git refs. Objects are content-addressed, so a ref that has not moved names the same history.
  * Lock files and untracked notes are excluded. Any doubt returns null and forces a full scan,
  * which reports the canonical failure.
  */
 private fingerprint():string|null {
  try{
   const hash=createHash('sha256'),add=(relative:string)=>{hash.update(relative+'\0');hash.update(hasPath(join(this.root,relative))?this.readFile(relative):'\u0000absent');hash.update('\0')}
   add(MARKER)
   for(const name of ['USER.md','MEMORY.md','SOUL.md'])add(name)
   for(const folder of ['entries','goals','todos','ideas','memory','entities']){
    const directory=join(this.root,folder);if(!hasPath(directory)){hash.update(folder+'\0absent\0');continue}
    this.assertSafe(directory,true)
    const names=readdirSync(directory).sort();if(names.length>MAX_ENTRIES)return null
    hash.update(folder+'/\0'+names.join('\0')+'\0')
    for(const name of names)add(`${folder}/${name}`)
   }
   const refs=(relative:string)=>{
    const path=join(this.root,relative),stat=lstatSync(path,{throwIfNoEntry:false})
    if(stat===undefined){hash.update(relative+'\0absent\0');return}
    if(stat.isSymbolicLink())throw failure('UNSAFE_PATH')
    if(stat.isDirectory()){for(const name of readdirSync(path).sort())refs(`${relative}/${name}`);return}
    add(relative)
   }
   for(const name of ['.git/HEAD','.git/packed-refs','.git/refs'])refs(name)
   return hash.digest('hex')
  }catch{return null}
 }

 private readUncached():MarkdownSnapshot {
  const revisions:EntryRevision[]=[];const edits:MarkdownEdit[]=[];const baselines:Record<string,string>={}
  let documents=false
  if(hasPath(join(this.root,MARKER))){const marker=this.readFile(MARKER);if(marker!==markerText&&marker!==legacyMarkerText)throw failure('FORMAT');documents=marker===markerText;baselines[MARKER]=digest(marker)}
  const names=readdirSync(join(this.root,'entries')).sort()
  if(names.length>MAX_ENTRIES)throw failure('LIMIT')
  const head=this.head(),tracked=head?this.git(['ls-tree','-r','--name-only',head]).split('\n').filter(Boolean):[]
  // Publication replaces the whole owned Git tree; never drop a foreign tracked file.
  for(const path of tracked)if(path!==MARKER&&!/^entries\/[a-f0-9]{64}\.md$/u.test(path)&&!semanticPath.test(path))throw failure('CONFLICT')
  const recordPaths=tracked.filter(path=>path.startsWith('entries/'))
  for(const path of recordPaths)if(!names.includes(path.slice('entries/'.length)))throw failure('CONFLICT')
  const committedFiles=head?this.committedFiles(head,[...recordPaths,...(tracked.includes(MARKER)?[MARKER]:[])]):new Map<string,string>()
  if(head&&(!committedFiles.has(MARKER)||digest(committedFiles.get(MARKER)!)!==baselines[MARKER]))throw failure('CONFLICT')
  let bytes=0
  for(const name of names){
   const path=`entries/${name}`
   this.assertSafe(join(this.root,path),false)
   if(!/^[a-f0-9]{64}\.md$/.test(name))throw failure('UNSAFE_PATH')
   const text=this.readFile(path);bytes+=Buffer.byteLength(text);if(bytes>MAX_BATCH)throw failure('LIMIT')
   const parsed=decode(text),current=parsed.revisions.at(-1)!
   if(path!==entryPath(current.entry_id))throw failure('FORMAT')
   if(head){
    if(!recordPaths.includes(path))throw failure('UNADMITTED_EDIT')
    // Identical bytes carry identical history; only a changed file needs its committed header decoded.
    const committedText=committedFiles.get(path)!
    if(committedText!==text&&canonicalJson(parsed.revisions)!==canonicalJson(decode(committedText).revisions))throw failure('HISTORY_EDIT')
   }
   revisions.push(...parsed.revisions);baselines[path]=digest(text)
   // Legacy body edits still enter the same merge path; conflicting document edits are rejected below.
   if(canonicalJson(parsed.content)!==canonicalJson(current.content))edits.push({entry_id:current.entry_id,expected_revision:current.revision,content:parsed.content,path,hash:digest(text)})
  }
  revisions.sort((a,b)=>a.entry_id<b.entry_id?-1:a.entry_id>b.entry_id?1:a.revision-b.revision)
  if(documents){
   const expected=memoryDocuments(revisions),paths=new Set([...expected.keys(),...tracked.filter(path=>semanticPath.test(path))])
   for(const path of paths){
    // A pre-SOUL repository needs its empty projection published, not a user-data reset.
    if(path==='SOUL.md'&&!tracked.includes(path)&&!hasPath(join(this.root,path))&&!revisions.some(row=>row.kind==='soul'))continue
    if(!tracked.includes(path)||!hasPath(join(this.root,path)))throw failure('CONFLICT')
    const text=this.readFile(path);bytes+=Buffer.byteLength(text);if(bytes>MAX_BATCH)throw failure('LIMIT')
    baselines[path]=digest(text)
    if(text===(expected.get(path)??EMPTY_MEMORY_DOCUMENT))continue
    for(const edit of memoryDocumentEdits(path,text,revisions)){
     const prior=edits.find(value=>value.entry_id===edit.entry.entry_id)
     if(prior){if(canonicalJson(prior.content)!==canonicalJson(edit.content))throw failure('CONFLICT');continue}
     edits.push({entry_id:edit.entry.entry_id,expected_revision:edit.entry.revision,content:edit.content,path,hash:digest(text)})
    }
   }
  }
  this.baseline={...baselines}
  return {revisions,edits,baselines}
 }

 /** Preserve this baseline across admission of external corrections and the SQLite outbox commit. */
 prepare(revisions:readonly EntryRevision[],operationId:string=randomUUID(),baselines:Record<string,string>|undefined=this.baseline,approvedEdits:readonly ApprovedMarkdownEdit[]=[]):string {
  this.initialize()
  if(!/^[A-Za-z0-9_-]{1,128}$/.test(operationId))throw failure('OPERATION_ID')
  if(this.pendingOperationId())throw failure('PENDING_OPERATION')
  const current=this.read()
  if(baselines&&canonicalJson(baselines)!==canonicalJson(current.baselines))throw failure('CONFLICT')
  const grouped=history(revisions)
  for(const old of current.revisions){
   const replacement=grouped.get(old.entry_id)?.find(item=>item.revision===old.revision)
   if(!replacement||canonicalJson(replacement)!==canonicalJson(old))throw failure('HISTORY')
  }
  for(const edit of current.edits){
   const accepted=grouped.get(edit.entry_id)?.at(-1)
   const approval=approvedEdits.some(item=>item.entry_id===edit.entry_id&&item.expected_revision===edit.expected_revision&&item.path===edit.path&&item.hash===edit.hash)
   if(accepted?.revision!==edit.expected_revision+1||accepted.supersedes!==edit.expected_revision||accepted.written_by!=='user_correction'||accepted.origin!=='stated'||(!approval&&canonicalJson(accepted.content)!==canonicalJson(edit.content)))throw failure('UNADMITTED_EDIT')
  }
  const files:Journal['files']=[{path:MARKER,beforeHash:current.baselines[MARKER]??null,after:markerText}]
  for(const [id,list] of [...grouped].sort(([a],[b])=>a.localeCompare(b)))files.push({path:entryPath(id),beforeHash:current.baselines[entryPath(id)]??null,after:render(list)})
  const documents=memoryDocuments(revisions)
  for(const path of Object.keys(current.baselines))if(semanticPath.test(path)&&!documents.has(path))documents.set(path,EMPTY_MEMORY_DOCUMENT)
  for(const [path,after] of documents)files.push({path,beforeHash:current.baselines[path]??null,after})
  const journal:Journal={version:1,operationId,baseCommit:this.head(),files}
  const text=JSON.stringify(journalSchema.parse(journal))
  if(Buffer.byteLength(text)>MAX_BATCH)throw failure('LIMIT')
  // Exclusive creation is the inter-process batch lock. No stale lock is ever removed implicitly.
  const stagedJournal=`.nova-batch-${operationId}.tmp`
  if(hasPath(join(this.root,stagedJournal))){if(this.readFile(stagedJournal,MAX_BATCH)!==text)throw failure('CONFLICT')}
  else this.writeExclusive(stagedJournal,text)
  linkSync(join(this.root,stagedJournal),join(this.root,JOURNAL))
  unlinkSync(join(this.root,stagedJournal));this.syncDirectory(this.root)
  return operationId
 }

 publish(revisions:readonly EntryRevision[]):void {const operation=this.prepare(revisions);this.publishPrepared(operation);this.finalize(operation)}
 pendingOperationId():string|null {this.initialize();return hasPath(join(this.root,JOURNAL))?this.journal().operationId:null}

 publishPrepared(operationId:string):void {
  this.initialize();const journal=this.journal();if(journal.operationId!==operationId)throw failure('OPERATION_ID')
  this.checkBatch(journal)
  const initialHead=this.head()
  if(initialHead!==journal.baseCommit&&!this.isOperationCommit(initialHead,journal))throw failure('CONFLICT')
  for(const file of journal.files){
   if(this.fileHash(file.path)===digest(file.after))continue
   this.checkFile(file)
   this.atomicWrite(file,journal.operationId)
  }
  this.checkBatch(journal,true)
  const head=this.head()
  if(head!==journal.baseCommit){
   if(!this.isOperationCommit(head,journal))throw failure('CONFLICT')
  }else {
   // Build exactly the owned understanding tree. Untracked files and the batch journal never enter Git.
   const tree=this.documentTree(new Map(journal.files.map(file=>[file.path,file.after])),head)
   const previousTree=head?this.git(['rev-parse',`${head}^{tree}`]).trim():null
   if(tree!==previousTree){
    const commit=this.git(['commit-tree',tree,...(head?['-p',head]:[])],`NearSide understanding ${operationId}\n`).trim()
    this.checkBatch(journal,true)
    this.git(['update-ref','HEAD',commit,head??'0'.repeat(40)])
   }
  }
  this.checkBatch(journal,true)
 }

 finalize(operationId:string):void {
  const journal=this.journal();if(journal.operationId!==operationId)throw failure('OPERATION_ID')
  this.checkBatch(journal,true)
  if(!this.isOperationCommit(this.head(),journal))throw failure('UNCOMMITTED')
  const stagedJournal=join(this.root,`.nova-batch-${operationId}.tmp`)
  if(hasPath(stagedJournal)){
   const staged=lstatSync(stagedJournal),active=lstatSync(join(this.root,JOURNAL))
   if(staged.ino!==active.ino||staged.dev!==active.dev)throw failure('CONFLICT')
   unlinkSync(stagedJournal)
  }
  this.assertSafe(join(this.root,JOURNAL),false);unlinkSync(join(this.root,JOURNAL));this.syncDirectory(this.root)
  this.baseline=Object.fromEntries(journal.files.map(file=>[file.path,digest(file.after)]))
 }
 recover(operationId:string,expectedRevisions?:readonly EntryRevision[]):void {
  this.initialize()
  if(expectedRevisions){
   const journal=this.journal(),expected=new Map<string,string>()
   expected.set(MARKER,journal.files.find(file=>file.path===MARKER)!.after)
   for(const [id,rows] of history(expectedRevisions))expected.set(entryPath(id),render(rows))
   if(expected.get(MARKER)===markerText){for(const [path,text] of memoryDocuments(expectedRevisions))expected.set(path,text);for(const file of journal.files)if(semanticPath.test(file.path)&&!expected.has(file.path))expected.set(file.path,EMPTY_MEMORY_DOCUMENT)}
   if(journal.operationId!==operationId||journal.files.length!==expected.size||journal.files.some(file=>file.after!==expected.get(file.path)))throw failure('CONFLICT')
  }
  this.publishPrepared(operationId);this.finalize(operationId)
 }

 /** The caller first durably records the retained snapshot and these preimages in SQLite. */
 purge(revisions:readonly EntryRevision[],operationId:string,baselines:Record<string,string>):void {
  this.initialize();if(this.pendingOperationId())throw failure('PENDING_OPERATION')
  if(readdirSync(this.root).some(name=>name.startsWith('.nova-')&&name.endsWith('.tmp')&&!name.startsWith('.nova-lock-')))throw failure('PURGE_INCOMPLETE')
  if(!/^[A-Za-z0-9_-]{1,128}$/.test(operationId))throw failure('OPERATION_ID')
  const files=new Map<string,string>([[MARKER,markerText]])
  for(const [id,list] of history(revisions))files.set(entryPath(id),render(list))
  for(const [path,text] of memoryDocuments(revisions))files.set(path,text)
  const check=(published=false)=>{
   for(const [path,expected] of files){const actual=this.fileHash(path);if(actual!==digest(expected)&&(published||!semanticPath.test(path)||actual!==baselines[path]))throw failure('CONFLICT')}
   for(const name of readdirSync(join(this.root,'entries'))){const path=`entries/${name}`;if(!files.has(path)&&(!Object.hasOwn(baselines,path)||this.fileHash(path)!==baselines[path]))throw failure('CONFLICT')}
   for(const path of Object.keys(baselines)){if(path!==MARKER&&!/^entries\/[a-f0-9]{64}\.md$/.test(path)&&!semanticPath.test(path))throw failure('UNSAFE_PATH');if(!files.has(path)&&this.fileHash(path)!==null&&this.fileHash(path)!==baselines[path])throw failure('CONFLICT')}
  }
  check()
  // Other refs or a staged user change require explicit reconciliation, never silent removal.
  const branch=this.git(['symbolic-ref','-q','HEAD']).trim()
  if(this.git(['for-each-ref','--format=%(refname)']).trim().split('\n').filter(Boolean).some(ref=>ref!==branch)||this.git(['ls-files']).trim())throw failure('CONFLICT')
  // No path outside the known Git directory may participate in object cleanup.
  this.assertGitRefs(join(this.root,'.git'))
  if(hasPath(join(this.root,'.git','objects','info','alternates')))throw failure('UNSAFE_PATH')
  for(const [path,after] of files)if(semanticPath.test(path)&&this.fileHash(path)!==digest(after))this.atomicWrite({path,after,beforeHash:baselines[path]??null},operationId)
  check(true)
  const tree=this.documentTree(files)
  const head=this.head(),parents=head?this.git(['rev-list','--parents','-n','1',head]).trim().split(' '):[]
  if(!head||this.git(['rev-parse',`${head}^{tree}`]).trim()!==tree||parents.length!==1){
   const commit=this.git(['commit-tree',tree],`NearSide permanent purge ${operationId}\n`).trim()
   check();this.git(['update-ref','HEAD',commit,head??'0'.repeat(40)])
  }
  check()
  for(const name of readdirSync(join(this.root,'entries'))){const path=`entries/${name}`;if(!files.has(path)){if(this.fileHash(path)!==baselines[path])throw failure('CONFLICT');unlinkSync(join(this.root,path))}}
  for(const path of Object.keys(baselines))if(semanticPath.test(path)&&!files.has(path)&&hasPath(join(this.root,path))){if(this.fileHash(path)!==baselines[path])throw failure('CONFLICT');unlinkSync(join(this.root,path));this.syncDirectory(dirname(join(this.root,path)))}
  this.syncDirectory(join(this.root,'entries'))
  this.git(['reflog','expire','--expire=now','--all'])
  this.git(['-c','gc.auto=0','gc','--prune=now','--quiet'])
  if(this.git(['fsck','--no-reflogs','--unreachable']).trim())throw failure('PURGE_INCOMPLETE')
  this.baseline=Object.fromEntries([...files].map(([path,text])=>[path,digest(text)]))
 }

 private journal():Journal {
  const text=this.readFile(JOURNAL,MAX_BATCH,true)
  const value=journalSchema.parse(JSON.parse(text))
  const active=lstatSync(join(this.root,JOURNAL))
  if(active.nlink!==1){
   const staged=join(this.root,`.nova-batch-${value.operationId}.tmp`)
   if(active.nlink!==2||!hasPath(staged))throw failure('UNSAFE_PATH')
   const original=lstatSync(staged)
   if(original.isSymbolicLink()||original.ino!==active.ino||original.dev!==active.dev)throw failure('UNSAFE_PATH')
  }
  if(new Set(value.files.map(file=>file.path)).size!==value.files.length||value.files.filter(file=>file.path===MARKER&&(file.after===markerText||file.after===legacyMarkerText)).length!==1)throw failure('FORMAT')
  const revisions:EntryRevision[]=[]
  for(const file of value.files)if(file.path.startsWith('entries/')){const entry=decode(file.after);if(entryPath(entry.revisions.at(-1)!.entry_id)!==file.path)throw failure('FORMAT');revisions.push(...entry.revisions)}
  if(value.files.find(file=>file.path===MARKER)!.after===markerText){
   const documents=memoryDocuments(revisions)
   for(const [path,text] of documents)if(value.files.find(file=>file.path===path)?.after!==text)throw failure('FORMAT')
   for(const file of value.files)if(semanticPath.test(file.path)&&file.after!==(documents.get(file.path)??EMPTY_MEMORY_DOCUMENT))throw failure('FORMAT')
  }
  return value
 }
 private checkFile(file:Journal['files'][number],published=false):void {
  const current=this.fileHash(file.path)
  if(current!==digest(file.after)&&(published||current!==file.beforeHash))throw failure('CONFLICT')
 }
 private checkBatch(journal:Journal,published=false):void {
  for(const file of journal.files)this.checkFile(file,published)
  const expected=new Set(journal.files.filter(file=>file.path!==MARKER).map(file=>file.path))
  for(const name of readdirSync(join(this.root,'entries')))if(!expected.has(`entries/${name}`))throw failure('CONFLICT')
 }
 private isOperationCommit(head:string|null,journal:Journal):boolean {
  if(!head)return false
  // Also handles a no-op batch whose tree already matched its base commit.
  const paths=this.git(['ls-tree','-r','--name-only',head]).trim().split('\n').filter(Boolean)
  if(paths.length!==journal.files.length)return false
  const committed=this.committedFiles(head,paths)
  return journal.files.every(file=>committed.has(file.path)&&digest(committed.get(file.path)!)===digest(file.after))
 }
 private documentTree(files:ReadonlyMap<string,string>,head:string|null=this.head()):string {
  const algorithm=head?.length===40?'sha1':head?.length===64?'sha256':null
  const committed=new Map<string,string>()
  // Only reuse blobs reachable from this operation's live HEAD, never a cache that purge could prune.
  if(head&&algorithm)for(const row of this.git(['ls-tree','-r','-z',head]).split('\0')){
   const match=/^[0-7]{6} blob ([a-f0-9]{40}|[a-f0-9]{64})\t([\s\S]+)$/.exec(row)
   if(match)committed.set(match[2]!,match[1]!)
  }
  const directories=new Map<string,string[]>(),top:string[]=[]
  for(const [path,text] of files){
   const candidate=algorithm?createHash(algorithm).update(`blob ${Buffer.byteLength(text)}\0`).update(text).digest('hex'):null
   const blob=candidate&&committed.get(path)===candidate?candidate:this.git(['hash-object','-w','--stdin'],text).trim(),slash=path.indexOf('/')
   if(slash<0)top.push(`100644 blob ${blob}\t${path}\n`)
   else{const folder=path.slice(0,slash),rows=directories.get(folder)??[];rows.push(`100644 blob ${blob}\t${path.slice(slash+1)}\n`);directories.set(folder,rows)}
  }
  for(const [folder,rows] of directories){const tree=this.git(['mktree'],rows.sort().join('')).trim();top.push(`040000 tree ${tree}\t${folder}\n`)}
  return this.git(['mktree'],top.sort().join('')).trim()
 }
 private committedFiles(head:string,paths:readonly string[]):Map<string,string> {
  const files=new Map<string,string>()
  if(!paths.length)return files
  for(const path of paths)if(path!==MARKER&&!/^entries\/[a-f0-9]{64}\.md$/.test(path)&&!semanticPath.test(path))throw failure('UNSAFE_PATH')
  const output=this.git(['cat-file','--batch'],paths.map(path=>`${head}:${path}\n`).join(''),false,true)
  let offset=0,bytes=0
  for(const path of paths){
   const newline=output.indexOf(10,offset)
   if(newline<0)throw failure('FORMAT')
   const header=/^[a-f0-9]{40,64} blob ([0-9]+)$/.exec(output.subarray(offset,newline).toString('ascii'))
   if(!header)throw failure('FORMAT')
   const size=Number(header[1]);bytes+=size
   if(!Number.isSafeInteger(size)||size>MAX_FILE||bytes>MAX_BATCH)throw failure('LIMIT')
   const start=newline+1,end=start+size
   if(end>=output.length||output[end]!==10)throw failure('FORMAT')
   files.set(path,output.subarray(start,end).toString('utf8'));offset=end+1
  }
  if(offset!==output.length)throw failure('FORMAT')
  return files
 }
 private head():string|null {const value=this.git(['rev-parse','--verify','HEAD'],undefined,true).trim();return /^[a-f0-9]{40,64}$/.test(value)?value:null}
 private git(args:string[],input?:string,optional?:boolean):string
 private git(args:string[],input:string|undefined,optional:boolean,binary:true):Buffer
 private git(args:string[],input?:string,optional=false,binary=false):string|Buffer {
  const gitDir=join(this.root,'.git')
  if(hasPath(gitDir)){
   this.assertSafe(gitDir,true)
   if(hasPath(join(gitDir,'commondir'))||hasPath(join(gitDir,'gitdir')))throw failure('UNSAFE_PATH')
   // Git must not follow user-data symlinks into another repository or command configuration.
   for(const name of ['config','HEAD','objects','refs','index','packed-refs','shallow'])if(hasPath(join(gitDir,name)))this.assertSafe(join(gitDir,name),['objects','refs'].includes(name))
   const objects=join(gitDir,'objects')
   // Git itself may leave regular temp/lock files directly in objects/ (and may remove them between readdir and lstat);
   // anything else must be a plain directory.
   if(hasPath(objects))for(const name of readdirSync(objects)){const stat=lstatSync(join(objects,name),{throwIfNoEntry:false});if(stat===undefined||!stat.isSymbolicLink()&&stat.isFile())continue;this.assertSafe(join(objects,name),true)}
   const refs=join(gitDir,'refs')
   if(hasPath(refs))this.assertGitRefs(refs)
  }
  const env:NodeJS.ProcessEnv={...process.env}
  for(const key of Object.keys(env))if(key.startsWith('GIT_'))delete env[key]
  Object.assign(env,{GIT_CONFIG_NOSYSTEM:'1',GIT_CONFIG_GLOBAL:process.platform==='win32'?'NUL':'/dev/null',GIT_TERMINAL_PROMPT:'0',GIT_AUTHOR_NAME:'NearSide',GIT_AUTHOR_EMAIL:'nova@localhost',GIT_COMMITTER_NAME:'NearSide',GIT_COMMITTER_EMAIL:'nova@localhost'})
  try{const output=execFileSync('git',['-c','core.hooksPath=/dev/null','-c','core.fsmonitor=false','-c','commit.gpgSign=false','-c','gc.auto=0','-c','maintenance.auto=false','-C',this.root,...args],{input,env,timeout:15_000,maxBuffer:MAX_BATCH,stdio:['pipe','pipe','pipe']});return binary?output:output.toString('utf8')}
  catch(error){if(optional)return binary?Buffer.alloc(0):'';throw new Error('MEMORY_MARKDOWN_GIT',{cause:error})}
 }
 private ensureRoot():void {
  this.assertAncestors()
  if(!hasPath(this.root))mkdirSync(this.root,{recursive:true,mode:0o700})
  this.assertSafe(this.root,true);chmodSync(this.root,0o700)
 }
 private lockOwner(path:string):LockOwner {
  const stat=lstatSync(path)
  if(stat.isSymbolicLink()||!stat.isFile()||stat.size>4096)throw failure('UNSAFE_PATH')
  const fd=openSync(path,constants.O_RDONLY|constants.O_NOFOLLOW)
  try{
   const bytes=readFileSync(fd,'utf8')
   let parsed:unknown=null
   try{parsed=JSON.parse(bytes)}catch{ /* torn by a crash; see withLock */ }
   const owner=LOCK_OWNER.safeParse(parsed)
   return {owner:owner.success?owner.data:null,bytes,ino:stat.ino,dev:stat.dev}
  }finally{closeSync(fd)}
 }
 private assertGitRefs(path:string):void {
  for(const name of readdirSync(path)){const child=join(path,name);const stat=lstatSync(child,{throwIfNoEntry:false});if(stat===undefined)continue;this.assertSafe(child,stat.isDirectory());if(stat.isDirectory())this.assertGitRefs(child)}
 }
 private assertAncestors():void {
  const root=parse(this.root).root;let cursor=root
  for(const component of this.root.slice(root.length).split(/[\\/]/).filter(Boolean)){
   cursor=join(cursor,component)
   if(!hasPath(cursor))continue
   // macOS has these system aliases; user-controlled symlink ancestors remain forbidden.
   if(process.platform==='darwin'&&['/tmp','/var','/etc'].includes(cursor))continue
   this.assertSafe(cursor,true)
  }
 }
 private assertSafe(path:string,directory:boolean):void {
  const stat=lstatSync(path)
  if(stat.isSymbolicLink()||(directory?!stat.isDirectory():!stat.isFile())||(!directory&&stat.nlink!==1))throw failure('UNSAFE_PATH')
 }
 private readFile(relative:string,limit=MAX_FILE,journalLink=false):string {
  const path=join(this.root,relative);this.assertSafe(dirname(path),true)
  if(journalLink){const stat=lstatSync(path);if(stat.isSymbolicLink()||!stat.isFile())throw failure('UNSAFE_PATH')}else this.assertSafe(path,false)
  const fd=openSync(path,constants.O_RDONLY|constants.O_NOFOLLOW)
  try {if(fstatSync(fd).size>limit)throw failure('LIMIT');const text=readFileSync(fd,'utf8');if(Buffer.byteLength(text)>limit)throw failure('LIMIT');return text}finally{closeSync(fd)}
 }
 private fileHash(path:string):string|null {return hasPath(join(this.root,path))?digest(this.readFile(path)):null}
 /** Durable exclusive create for content staging (journal, atomic writes). */
 private writeExclusive(relative:string,text:string):void {
  this.createExclusive(relative,text,true)
 }
 /** Exclusive create without fsync, for the advisory lock contender only. */
 private writeTransient(relative:string,text:string):void {
  this.createExclusive(relative,text,false)
 }
 private createExclusive(relative:string,text:string,durable:boolean):void {
  const path=join(this.root,relative);this.assertSafe(dirname(path),true)
  const fd=openSync(path,constants.O_WRONLY|constants.O_CREAT|constants.O_EXCL|constants.O_NOFOLLOW,0o600)
  try{writeFileSync(fd,text);if(durable)fsyncSync(fd)}finally{closeSync(fd)}
  if(durable)this.syncDirectory(dirname(path))
 }
 private atomicWrite(file:Journal['files'][number],operationId:string):void {
  const path=join(this.root,file.path);const temporary=`.nova-${operationId}-${digest(file.path)}.tmp`
  const temporaryPath=join(this.root,temporary)
  // The operation ID and expected bytes prove ownership of a crash-left staging file.
  if(hasPath(temporaryPath)){if(this.readFile(temporary)!==file.after)throw failure('CONFLICT')}
  else this.writeExclusive(temporary,file.after)
  this.checkFile(file)
  this.assertSafe(dirname(path),true)
  renameSync(temporaryPath,path);chmodSync(path,0o600);this.syncDirectory(dirname(path));this.syncDirectory(this.root)
 }
 private syncDirectory(path:string):void {
  if(process.platform==='win32')return
  const fd=openSync(path,constants.O_RDONLY);try{fsyncSync(fd)}finally{closeSync(fd)}
 }
}
