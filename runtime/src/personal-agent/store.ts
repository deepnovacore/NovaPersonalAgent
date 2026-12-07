import {notificationSchema,type NotificationInput} from '../notifications/contracts.js';
import {conversationSchema,conversationsStateSchema,initialConversations,type ConversationsState} from './conversations.js';
import {Worker} from 'node:worker_threads';
import { z } from 'zod';
import { constants } from 'node:fs';
import { mkdir, open, readdir, rename, unlink } from 'node:fs/promises';
import { dirname } from 'node:path';
import { randomUUID } from 'node:crypto';
import { preparePrivateDatabasePath } from '../storage/private-database.js';
import { feedItemSchema, goalProgressSchema, personalSettingsSchema, type FeedItem, type GoalProgress, type PersonalSettings } from './contracts.js';
import {PROACTIVE_SAID_MAX} from './arbitration.js';
export interface PersonalState {
    schema_version: number;
    notification_intents: Record<string,NotificationInput>;
    notification_fingerprints: Record<string,string>;
    notifications_initialized: boolean;
    notification_task_baseline: string[];
    conversations:ConversationsState;
    user_scope: string | null;
    revision: number;
    feed: FeedItem[];
    dedupe: string[];
    brief_runs: Record<string,{status:'processing'|'success'|'failed'|'empty';attempts:number;last_attempt_at:string}>;
    goal_progress: GoalProgress[];
    /** Declined goal topics stay suppressed until `until`; separate from preferences. */
    goal_proposal_rejections: {topic_key:string;title:string;rejected_at:string;until:string}[];
    /** `last_run_date` caps runs per local date; `consumed_through` advances only when a run succeeds. */
    goal_proposer: {last_run_date:string|null;consumed_through:string|null;last_outcome:'processing'|'success'|'empty'|'failed'|null};
    /** Goal check-ins per local date (`feed_id` only once a summary is admitted) and when each goal's check-in was last delivered. */
    goal_checkins: {runs:Record<string,{status:'processing'|'success'|'failed'|'empty'|'invalidated'|'delivered';attempts:number;last_attempt_at:string;feed_id:string|null}>;last_at:Record<string,string>};
    settings: PersonalSettings;
    /** When the user last reset each arbitration class's feedback; signals before it no longer count. */
    arbitration_resets: Record<string,string>;
    /** Proactive keys already said (deadline lines, timeline cards) and when; pruned to the last 30 days on write. */
    proactive_said: Record<string,string>;
    receipts: Record<string, {
        payload: string;
        result: unknown;
    }>;
}
export const initialState = (): PersonalState => ({ schema_version: STATE_SCHEMA_VERSION, notification_task_baseline:[],notification_intents:{},notification_fingerprints:{},notifications_initialized:false,conversations:initialConversations(), user_scope: null, revision: 0, feed: [], dedupe: [], brief_runs: {}, goal_progress: [], goal_proposal_rejections: [], goal_proposer: {last_run_date:null,consumed_through:null,last_outcome:null}, goal_checkins: {runs:{},last_at:{}}, settings: { discovery_enabled: true, discovery_interval_minutes: 30, proactive_daily_cap: 5, news_rank_fallback: true }, arbitration_resets: {}, proactive_said: {}, receipts: {} });
// ponytail: bounded JSON ledger; move to the existing Worker if 10000 retained matters are needed.
const MAX_STORE_BYTES = 16 * 1024 * 1024;
/** Root state is versioned so a newer build can refuse to read a file it would silently rewrite. */
export const STATE_SCHEMA_VERSION = 1;
export type PersonalStoreErrorCode =
    | 'personal_store_capacity'
    | 'state_corrupt'
    | 'state_version_unsupported'
    | 'state_schema_incompatible'
    | 'state_write_failed';
export class PersonalStoreError extends Error {
    constructor(readonly code: PersonalStoreErrorCode) {
        super(code);
        this.name = 'PersonalStoreError';
    }
}
const WINDOWS_RENAME_RETRY_DELAYS_MS = [25, 50, 75, 100, 125, 150, 175, 200] as const;
/** Windows can briefly deny replacing a file while another process closes its handle. */
export async function renamePersonalStoreFile(
    source: string,
    destination: string,
    renameFn: (source: string, destination: string) => Promise<void> = rename,
    platform: NodeJS.Platform = process.platform,
): Promise<void> {
    for (let attempt = 0; ; attempt++) {
        try {
            await renameFn(source, destination);
            return;
        }
        catch (error) {
            const code = (error as NodeJS.ErrnoException).code;
            const delay = WINDOWS_RENAME_RETRY_DELAYS_MS[attempt];
            if (platform !== 'win32' || (code !== 'EPERM' && code !== 'EBUSY') || delay === undefined)
                throw error;
            await new Promise(resolve => setTimeout(resolve, delay));
        }
    }
}
const stateSchema = z.object({ schema_version:z.number().int().nonnegative().default(STATE_SCHEMA_VERSION), notification_task_baseline:z.array(z.string()).default([]),notification_intents:z.record(z.string(),notificationSchema).default({}),notification_fingerprints:z.record(z.string(),z.string()).default({}),notifications_initialized:z.boolean().default(false),conversations:conversationsStateSchema.default(initialConversations), user_scope: z.string().max(512).nullable(), revision: z.number().int().nonnegative(), feed: z.array(feedItemSchema).max(10000), dedupe: z.array(z.string().max(128)).max(20000), brief_runs:z.record(z.string().max(128),z.object({status:z.enum(['processing','success','failed','empty']),attempts:z.number().int().min(1).max(3),last_attempt_at:z.iso.datetime()})).default({}), goal_progress:z.array(goalProgressSchema).max(200).refine(rows=>new Set(rows.map(r=>r.goal_id)).size===rows.length).default([]), goal_proposal_rejections:z.array(z.object({topic_key:z.string().max(64),title:z.string().max(80),rejected_at:z.iso.datetime(),until:z.iso.datetime()}).strict()).max(200).default([]), goal_proposer:z.object({last_run_date:z.string().date().nullable(),consumed_through:z.iso.datetime().nullable(),last_outcome:z.enum(['processing','success','empty','failed']).nullable()}).strict().default({last_run_date:null,consumed_through:null,last_outcome:null}), goal_checkins:z.object({runs:z.record(z.string().date(),z.object({status:z.enum(['processing','success','failed','empty','invalidated','delivered']),attempts:z.number().int().min(0).max(3),last_attempt_at:z.iso.datetime(),feed_id:z.string().max(128).nullable()}).strict()).refine(r=>Object.keys(r).length<=31),last_at:z.record(z.string().max(512),z.iso.datetime()).refine(r=>Object.keys(r).length<=200)}).strict().default({runs:{},last_at:{}}), settings: personalSettingsSchema, arbitration_resets:z.record(z.string().max(256),z.iso.datetime()).refine(r=>Object.keys(r).length<=256).default({}), proactive_said:z.record(z.string().max(256),z.iso.datetime()).refine(r=>Object.keys(r).length<=PROACTIVE_SAID_MAX).default({}), receipts: z.record(z.string().max(128), z.object({ payload: z.string().max(16384), result: z.unknown() })).refine(r => Object.keys(r).length <= 256) }).strict();
const storedStateSchema=stateSchema.extend({schema_version:z.number().int().nonnegative().default(0),conversations:z.object({...conversationsStateSchema.shape,items:z.array(z.union([conversationSchema,conversationSchema.extend({kind:z.literal('proactive')})])).min(1)}).strict().default(initialConversations)});
function parseStoredState(value:unknown):PersonalState {
    const state=storedStateSchema.parse(value), conversations=state.conversations;
    if(state.schema_version>STATE_SCHEMA_VERSION)throw new PersonalStoreError('state_version_unsupported');
    const legacy=conversations.items.filter(item=>item.kind==='proactive');
    for(const item of legacy){
        // Keep historical messages as ordinary topics; deleting the old navigation must not delete history.
        const retained=item.messages.length>0||item.feed_ids.length>0;
        const id=retained?`history:${item.id}`:'chat:main';
        if(retained&&conversations.items.some(other=>other.id===id))throw Error('legacy_conversation_id_collision');
        if(conversations.selected_id===item.id)conversations.selected_id='chat:main';
        if(conversations.voice_id===item.id)conversations.voice_id='chat:main';
        for(const owners of [conversations.work_owners,conversations.approval_owners])for(const key of Object.keys(owners))if(owners[key]===item.id)owners[key]=id;
        for(const other of conversations.items)if(other.build?.source_conversation_id===item.id)other.build.source_conversation_id=id;
        if(retained)conversations.items=conversations.items.map(other=>other===item?{...item,id,kind:'topic',messages:item.messages.map(message=>({...message,conversation_id:id}))}:other);
        else conversations.items=conversations.items.filter(other=>other!==item);
    }
    state.schema_version=STATE_SCHEMA_VERSION;
    return stateSchema.parse(state);
}
/** 14 §4.2: conversations live one per file beside the state file; the state file keeps their order. */
const conversationFileName=(id:string)=>Buffer.from(id,'utf8').toString('base64url')+'.json'
async function readPrivateText(path:string):Promise<string|null>{
    let file
    try{file=await open(path,constants.O_RDONLY|constants.O_NOFOLLOW)}catch(error){if((error as NodeJS.ErrnoException).code==='ENOENT')return null;throw error}
    try{return await file.readFile('utf8')}finally{await file.close()}
}
async function writePrivateText(path:string,text:string):Promise<void>{
    const tmp=path+'.'+randomUUID()+'.tmp'
    const file=await open(tmp,constants.O_WRONLY|constants.O_CREAT|constants.O_EXCL|constants.O_NOFOLLOW,0o600)
    try{await file.writeFile(text);await file.sync()}catch(error){await unlink(tmp).catch(()=>{ /* keep the original failure */ });throw error}finally{await file.close()}
    try{await renamePersonalStoreFile(tmp,path)}catch(error){await unlink(tmp).catch(()=>{ /* keep the original failure */ });throw error}
}
/** Puts split conversations back in place (the whole state as one text); a missing file reads as corrupt state. */
export async function assembleConversations(text:string,directory:string,written?:Map<string,string>):Promise<string>{
    let value:unknown
    try{value=JSON.parse(text)}catch{return text}
    const conversations=(value as {conversations?:{item_files?:unknown,items?:unknown}}|null)?.conversations
    if(!conversations||!Array.isArray(conversations.item_files))return text
    const items=[]
    for(const id of conversations.item_files){
        if(typeof id!=='string')throw new PersonalStoreError('state_corrupt')
        const saved=await readPrivateText(`${directory}/${conversationFileName(id)}`)
        if(saved===null)throw new PersonalStoreError('state_corrupt')
        written?.set(id,saved)
        try{items.push(JSON.parse(saved))}catch{throw new PersonalStoreError('state_corrupt')}
    }
    delete conversations.item_files
    conversations.items=items
    return JSON.stringify(value)
}
function parseStateText(text:string):PersonalState {
    let value:unknown;
    try{value=JSON.parse(text)}catch{throw new PersonalStoreError('state_corrupt')}
    // Check the version before the strict schema: a newer file may contain keys this build does not
    // know yet, and it must fail closed as "unsupported" instead of being quarantined as corrupt.
    if(value!==null&&typeof value==='object'&&!Array.isArray(value)){
        const version=(value as {schema_version?:unknown}).schema_version
        if(typeof version==='number'&&Number.isInteger(version)&&version>STATE_SCHEMA_VERSION)throw new PersonalStoreError('state_version_unsupported')
    }
    try{return parseStoredState(value)}catch(error){
        if(error instanceof PersonalStoreError)throw error;
        // A readable file can belong to another schema; never quarantine it as damaged bytes.
        throw new PersonalStoreError('state_schema_incompatible');
    }
}
export class PersonalStore {
    constructor(readonly path: string) { }
    /** The text last written per conversation file (14 §4.2). */
    readonly #written=new Map<string,string>()
    get conversationDirectory():string{return this.path+'.conversations'}
    async ensureScheduleBackup():Promise<void>{
        const path=this.path+'.before-schedules.json'
        // An empty backup (a truncating reset) is treated as missing and recreated below; any other invalid backup still fails.
        let empty=false
        try{const saved=await open(path,constants.O_RDONLY|constants.O_NOFOLLOW);try{const info=await saved.stat();if(info.size>MAX_STORE_BYTES)throw new PersonalStoreError('personal_store_capacity');if(process.platform!=='win32'&&(info.mode&0o777)!==0o600)throw Error('invalid_schedule_backup');if(info.size===0&&info.isFile())empty=true;else{parseStateText(await assembleConversations(await saved.readFile('utf8'),this.conversationDirectory));return}}finally{await saved.close()}}catch(error){if((error as NodeJS.ErrnoException).code!=='ENOENT')throw error}
        if(empty)await unlink(path)
        const original=await open(this.path,constants.O_RDONLY|constants.O_NOFOLLOW)
        let text:string
        try{if((await original.stat()).size>MAX_STORE_BYTES)throw new PersonalStoreError('personal_store_capacity');text=await original.readFile('utf8')}finally{await original.close()}
        // The backup holds conversations inline: their files change and go away after it is taken.
        text=text?await assembleConversations(text,this.conversationDirectory):JSON.stringify(initialState())
        parseStateText(text)
        const backup=await open(path,constants.O_WRONLY|constants.O_CREAT|constants.O_EXCL|constants.O_NOFOLLOW,0o600)
        try{await backup.writeFile(text);await backup.sync()}finally{await backup.close()}
        const check=await open(path,constants.O_RDONLY|constants.O_NOFOLLOW)
        try{if(await check.readFile('utf8')!==text)throw Error('schedule_backup_mismatch')}finally{await check.close()}
    }
    async read(): Promise<PersonalState> {
        preparePrivateDatabasePath(this.path);
        const file = await open(this.path, constants.O_RDONLY | constants.O_NOFOLLOW);
        try {
            if ((await file.stat()).size > MAX_STORE_BYTES)
                throw new PersonalStoreError('personal_store_capacity');
            const text = await file.readFile('utf8');
            return text === '' ? initialState() : parseStateText(await assembleConversations(text, this.conversationDirectory, this.#written));
        }
        finally {
            await file.close();
        }
    }
    /** Preserve an unreadable state (and its schedule backup) under a timestamped name. */
    async quarantine(code: 'state_corrupt' | 'personal_store_capacity'): Promise<{readonly from: string; readonly to: string}> {
        const stamp = new Date().toISOString().replace(/[:.]/gu, '-');
        const to = `${this.path}.${code}-${stamp}`;
        await renamePersonalStoreFile(this.path, to);
        const backup = this.path + '.before-schedules.json';
        // The primary file is already safe. A backup that cannot be moved must not turn a
        // recoverable corrupt state into a failed startup.
        await renamePersonalStoreFile(backup, `${backup}.${code}-${stamp}`).catch(() => { /* leave the backup in place */ });
        return {from: this.path, to};
    }
    async write(state: PersonalState): Promise<void> {
        let text: string;
        let parsed: PersonalState;
        try {
            parsed = stateSchema.parse(state);
        } catch {
            throw new PersonalStoreError('state_write_failed');
        }
        // Only the conversations that changed are written again; the state file keeps their order.
        const directory = this.conversationDirectory;
        await mkdir(directory, {recursive: true, mode: 0o700});
        const live = new Set<string>();
        for (const item of parsed.conversations.items) {
            live.add(item.id);
            const itemText = JSON.stringify(item);
            if (this.#written.get(item.id) === itemText) continue;
            await writePrivateText(`${directory}/${conversationFileName(item.id)}`, itemText);
            this.#written.set(item.id, itemText);
        }
        const {items, ...rest} = parsed.conversations;
        text = JSON.stringify({...parsed, conversations: {...rest, item_files: items.map(item => item.id)}});
        if (Buffer.byteLength(text) > MAX_STORE_BYTES)
            throw new PersonalStoreError('personal_store_capacity');
        preparePrivateDatabasePath(this.path);
        const tmp = this.path + '.' + randomUUID() + '.tmp';
        const file = await open(tmp, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW, 0o600);
        try {
            await file.writeFile(text);
            await file.sync();
        }
        catch (e) {
            await unlink(tmp).catch(() => { /* cleanup retains original failure */ });
            throw e;
        }
        finally {
            await file.close();
        }
        try {
            await renamePersonalStoreFile(tmp, this.path);
            // Node cannot fsync directories on Windows; the file was synced before rename.
            if (process.platform !== 'win32') {
                const directory = await open(dirname(this.path), constants.O_RDONLY);
                try {
                    await directory.sync();
                }
                finally {
                    await directory.close();
                }
            }
        }
        catch (e) {
            await unlink(tmp).catch(() => { /* cleanup retains original failure */ });
            throw e;
        }
        // Files of deleted conversations, and of writes that never committed.
        const names = new Set([...live].map(conversationFileName));
        for (const name of await readdir(directory).catch(() => [] as string[])) {
            if (!name.endsWith('.json') || names.has(name)) continue;
            await unlink(`${directory}/${name}`).catch(() => { /* retried on the next write */ });
        }
        for (const id of [...this.#written.keys()]) if (!live.has(id)) this.#written.delete(id);
    }
}
/** SQLite's OS lock is released on process death; the Worker stores no user content. */
export async function acquirePersonalLock(path: string): Promise<() => Promise<void>> {
    const worker = new Worker(new URL('./store-lock-worker.js', import.meta.url), {workerData: {path: path + '.owner.sqlite'}});
    try {
        await new Promise<void>((resolve, reject) => {
            worker.once('message', (message: {ready:boolean}) => message.ready ? resolve() : reject(Error('personal_store_locked')));
            worker.once('error', reject);
            worker.once('exit', code => reject(Error(`personal_store_lock_exit:${code}`)));
        });
    } catch (error) { await worker.terminate(); throw error; }
    // Ownership must not keep an otherwise stopped host process alive.
    worker.unref();
    let released=false;
    return async () => {
        if(released)return;
        released=true;
        worker.ref();
        const exited=new Promise<void>(resolve=>worker.once('exit',()=>resolve()));
        worker.postMessage('release');
        await exited;
    };
}
