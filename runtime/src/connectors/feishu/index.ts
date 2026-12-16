import type {ChannelBinding,PreparedPart,SendContext,SendOutcome} from '../../notifications/contracts.js';
import {processingGrantSchema,type ProcessingGrant} from '../../memory-substrate/source-state.js';
import { createHash, randomUUID } from 'node:crypto';
import { mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import { dirname } from 'node:path';
import { createFeishuRunner, FeishuAppNotConfigured, object, parseFeishuJson, type FeishuRun } from './cli.js';
import { feishuChatKind, type FeishuChatKind } from './chat-kind.js';
import type { FeishuUserIdentity, FeishuUserReader } from '../../orchestration/feishu.js';
import type { FeishuEstimate, FeishuSyncPolicy } from '../../personal-agent/settings-sync.js';

/**
 * Only an explicit server-side rejection of the stored credential may invalidate a login. Every other verify failure is
 * treated as temporarily unverifiable: a blocked network, a proxy returning an HTML page, a TLS, DNS or routing error
 * and a bare EOF all look like failures, and a network-wording allow-list would silently log the user out on the one
 * wording it does not know.
 */
const FEISHU_CREDENTIAL_REJECTION = /\b(?:401|403)\b|unauthorized|forbidden|invalid[ _-]?(?:app[ _-]?)?(?:access[ _-]?)?token|token[ _-]?(?:is[ _-]?)?(?:expired|invalid|revoked|not[ _-]?found)/i;
// Reading group and single-chat history as the user needs the two get_as_user scopes (the phone asks for them too).
export const FEISHU_SCOPES =['offline_access', 'im:chat:read', 'im:message:readonly', 'im:message.group_msg:get_as_user', 'im:message.p2p_msg:get_as_user', 'im:message.reactions:read'];
/** The phone's login (`feishuReadScopes`): reactions are not read with it. */
export const FEISHU_DIRECT_SCOPES = ['offline_access', 'im:chat:read', 'im:message:readonly', 'im:message.group_msg:get_as_user', 'im:message.p2p_msg:get_as_user'];
export interface FeishuMessage {
  sender_type?:'user'|'app';
  processing_consent?: ProcessingGrant;
  message_id?: string; chat_id?: string; recipient_id?: string; sender_name?: string; chat_type?: 'p2p'|'group'; recipient_name?: string;
  thread_id?: string; parent_id?: string; root_id?: string; upper_message_id?: string;
  mention_ids?: string[]; mention?: 'direct'|'all'|'none'|'unknown'; auto_capture?: boolean; source_url?: string;
  id: string; source_id: string; source_kind: 'im'; locator: string; raw_text: string;
  observed_at: string; retention_until: string; sender_id: string; account_id: string;
}
interface FeishuChat {id: string; name: string; kind?: FeishuChatKind}
export const FEISHU_LOGIN_ON_PHONE = '这台电脑使用手机上的飞书登录，请在手机 NearSide 的「设置 → 飞书」中重新登录，登录后会自动同步过来。';
export interface FeishuSnapshot {
  available: boolean; configured: boolean; state: 'unauthorized' | 'ready' | 'paused' | 'disconnected' | 'error';
  /** Authenticated account connection; paused and disconnected views keep account_id, so only this says signed in. */
  signed_in?: boolean;
  /** Set while a transient transport failure keeps the saved login unverified; collection and delivery are fenced. */
  unverified?: boolean;
  account_name?: string; account_id?: string; chats: (FeishuChat & {selected: boolean})[];
  last_sync?: string; error?: string; bot_enabled: boolean; retention_days: 30; verification_url?: string;
  app_id?: string;
  notification_ready?: boolean;
  notification_enabled?: boolean;
  scope_configured?: boolean;
  auth_issue?: 'expired' | 'missing_scopes' | 'login_required';
  /** This computer reads Feishu with the phone's login: signing in (and Feishu delivery) happens on the phone. */
  login_from_phone?: boolean;
  processing_consent_required?: boolean;
  /** Board feishu-scope-1213: the Space's switch as this device applies it. */
  sync?: FeishuSyncPolicy;
  /** A backfill is still reading. */
  reading?: boolean;
  /** What organizing the messages read but not yet organized would cost; only while switched on and not organized. */
  estimate?: FeishuEstimate;
  /** What a day's messages cost to organize (CNY), from the last two weeks read; null amounts without a known price. */
  daily_cost?: {low: number | null; high: number | null};
  chat_discovery_complete?: boolean;
  history_complete?: boolean;
  unsupported_messages?: Partial<Record<UnsupportedReason, number>>;
  app_setup?: {state: 'idle' | 'waiting' | 'ready' | 'error'; verification_url?: string; error?: string};
}
type UnsupportedReason = 'unsupported_type' | 'missing_body' | 'malformed_body' | 'invalid_identity' | 'invalid_time' | 'body_too_large';
const unsupportedReasons = new Set<UnsupportedReason>(['unsupported_type','missing_body','malformed_body','invalid_identity','invalid_time','body_too_large']);
interface Cursor { start: string; end?: string; page?: string; order?: 'asc'|'desc' }
interface Saved {
  account?: string; openId?: string; name?: string; paused: boolean; connected: boolean;
  scopeConfigured?: boolean;
  /** How far back chats were read: 14 or 30 days, or 0 for every message. */
  historyDays?: 0 | 14 | 30;
  /**
   * What was read, for the estimate: messages read since processing was last allowed (`pending`) and, by local day of
   * the message, the last month's volume (`days`).
   */
  volume?: {pending: {messages: number; chars: number; chats: string[]; at?: string}; days: Record<string, {messages: number; chars: number}>; tail?: Record<string, [string, string][]>};
  /** The phone chose every accessible chat: chats found later are taken up here too, except these the user removed or paused. */
  syncedAll?: {excluded: string[]};
  chatDiscovery?: {page: string; chats: FeishuChat[]};
  backfills?: Record<string, Cursor>;
  /** History was deleted (which pauses); switching on resumes. */
  pausedByDelete?: boolean;
  unsupportedMessageKeys?: Record<string, UnsupportedReason>;
  processingConsent?: ProcessingGrant;
  processingConsentPending?: boolean;
  /** The login lapsed (expired, refused or short of scopes) since the chats were last configured. */
  loginLapsed?: boolean;
  outbound?: boolean;
  outboundIdentity?: {account:string;openId:string;generation:number;valid:boolean};
  outboundReceipts?: Record<string,{proposal:string;nonce:string;message:string;chat:string;generation:number;revision?:string;occurrence?:string;feedback?:string[]}>;
  bot: boolean; selected: string[]; cursors: Record<string, Cursor>; lastSync?: string;
  deliveries: Record<string, { nonce: string; message?: string; chat?: string }>;
  actions: string[];
  generation: number; sources: string[]; mentionCaptureSince?: string;
  /** Per chat: only mentions from this instant on are flagged for automatic capture as timeline input; history never is. */
  captureFrom?: Record<string, string>; consentSince?: string;
  /** Per chat: messages from this instant to the live cursor are in the local cache (a finished backfill). */
  coveredSince?: Record<string, string>;
  /** Per chat: an earlier start a read asked for while another backfill was still paging. */
  wantedSince?: Record<string, string>;
  /** Chats not read because no chats were chosen and only the most recently active ones were taken. */
  autoChatsLeftOut?: number;
  /**
   * The chats were taken by an on-demand read the user asked for, not chosen: they are pulled only when a read asks,
   * never on the background tick. Choosing chats clears it.
   */
  autoScope?: boolean;
  /** Chat names as listed, by chat id, so a read can name chats after a restart. */
  chatNames?: Record<string, string>;
  /** Direct or group, by chat id, as listed: whose words a message is depends on it. */
  chatKinds?: Record<string, 'p2p'|'group'>;
}
/** Why an on-demand read could not refresh the cache; the reader says so and uses what is cached. */
export type FeishuFetchCode = 'sync_off'|'not_configured'|'no_chats_chosen'|'paused'|'login_required'|'expired'|'missing_scopes'|'unverified'|'pulled_elsewhere'|'rate_limited'|'offline'|'failed';
/** `chats_left_out`: with no chats chosen, only the most recently active ones are read; at least this many were not. */
export type FeishuFetchOutcome = ({status: 'fresh'} | {status: 'partial'} | {status: 'unavailable'; code: FeishuFetchCode}) & {chats_left_out?: number};
/** With no chats chosen, an on-demand read covers this many of the most recently active chats. */
export const FEISHU_AUTO_CHATS = 50;
export interface FeishuOptions {
  executable: string; credentialRoot: string; statePath: string;
  run?: FeishuRun;
  bootstrapOnly?: boolean;
  /** Upper bound for an explicit `feishu.status` verification (default 15 s); background checks keep the CLI's own limit. */
  statusTimeoutMs?: number;
  processingGrant?: (consent:boolean,revision:number,scopeRevision:number)=>ProcessingGrant | undefined;
  onProcessingConsent?: (sources:string[],grant:ProcessingGrant)=>Promise<void>;
  processingConsentTransition?: ((mode:'suspend'|'reconcile'|'apply'|'activate'|'rescope',sources:string[],grant:ProcessingGrant,pending?:boolean,options?:{removed?:string[];fit?:boolean})=>Promise<ProcessingGrant>) | undefined;
  ingest?: (message: FeishuMessage) => Promise<void>;
  ingestBatch?: (messages: readonly FeishuMessage[], signal: AbortSignal) => Promise<void>;
  deleteMessage?: (sourceId: string, locator: string) => Promise<void>;
  deleteSource?: (sourceId: string) => Promise<void>;
  onAction?: (action: { proposal_id: string; action: 'open' | 'snooze' | 'ignore'; event_id: string; notification?:{revision:string;occurrence:string} }) => Promise<void>;
  onChange?: (snapshot: FeishuSnapshot) => void;
  now?: () => Date;
  /** docs/specs/space-source-sync.md Phase 2: true while the phone's synced login is held here (even one Feishu refused). */
  synced?: () => boolean;
  /** The runner that reads with the synced login (direct.ts). */
  directRun?: FeishuRun;
  /** Whether this computer pulls now (it owns background work); a synced login is only used by the owner. */
  pullsHere?: () => boolean;
  /**
   * Board feishu-scope-1213: the Space's Feishu switch. Without it (tests, embedders) collection runs as before the
   * switch: on, 14 days, a synced login organized at once.
   */
  policy?: () => FeishuSyncPolicy;
  /** Prices organizing `messages`/`chars` with the current model; null amounts when it has no known price. */
  estimate?: (pending: {messages: number; chars: number}, daily: {messages: number; chars: number}) => Omit<FeishuEstimate, 'messages' | 'chats' | 'at'>;
}
/** The phone's choice; with `all_accessible` the computer that pulls also takes up chats joined later, except `excluded`. */
export interface FeishuSyncedSelection {chats: string[]; all_accessible?: boolean; excluded?: string[]}
const LEGACY_POLICY: FeishuSyncPolicy = {enabled: true, history_days: 14, organize: true};
const EPOCH = '1970-01-01T00:00:00.000Z';
const fresh = (): Saved => ({ paused: true, connected: false, bot: false, selected: [], cursors: {}, deliveries: {}, actions: [], generation: 0, sources: [] });
const str = (value: unknown): string => typeof value === 'string' ? value : '';
/** The local calendar day of an instant, `YYYY-MM-DD`. */
const localDay = (at: Date): string => `${at.getFullYear()}-${String(at.getMonth() + 1).padStart(2, '0')}-${String(at.getDate()).padStart(2, '0')}`;
const hash = (value: string): string => createHash('sha256').update(value).digest('hex');
function jsonObject(text: string): Record<string, unknown> {
  try { return object(JSON.parse(text)); } catch { throw new Error('Invalid Feishu JSON payload'); }
}
function pageItems(data: Record<string, unknown>, alternative: string): unknown[] {
  const items = Object.hasOwn(data, 'items') ? data.items : data[alternative];
  if (typeof data.has_more !== 'boolean' || (items !== null && !Array.isArray(items))) throw new Error('Invalid Feishu page');
  return items ?? [];
}
export function messageText(row: Record<string, unknown>): string | null {
  const kind = row.msg_type ?? row.message_type;
  if (kind !== 'text' && kind !== 'post' && kind !== 'interactive') return null;
  // CLI 1.0.69 returns rendered top-level content; raw API records have body.content JSON.
  if (typeof row.content === 'string' && (kind !== 'interactive' || !row.content.trim().startsWith('{'))) return row.content;
  const raw = row.content ?? object(row.body).content;
  const content = typeof raw === 'string' ? jsonObject(raw) : object(raw);
  if (kind === 'text') return str(content.text);
  if (kind === 'interactive') {
    const lines:string[]=[];let visited=0;
    const walk=(value:unknown,depth=0):void=>{
      if(depth>12||++visited>1000)return;
      if(typeof value==='string'){if(value.trim())lines.push(value);return}
      if(Array.isArray(value)){for(const item of value)walk(item,depth+1);return}
      if(!value||typeof value!=='object')return;
      const node=value as Record<string,unknown>;
      if(['button','action','select_static','input'].includes(str(node.tag)))return;
      for(const key of ['header','title','text','content','elements','fields','body','columns','column_set'])if(node[key]!==undefined)walk(node[key],depth+1);
    };
    walk(content);return lines.join('\n').slice(0,16000)||null;
  }
  const post = Array.isArray(content.content) ? content : object(content.zh_cn ?? content.en_us ?? Object.values(content)[0]);
  if (!Array.isArray(post.content)) throw new Error('Invalid Feishu post');
  return [str(post.title), ...post.content.map((line: unknown) => {
    if (!Array.isArray(line)) throw new Error('Invalid Feishu post line');
    return line.map((segment) => str(object(segment).text)).join('');
  })].filter(Boolean).join('\n');
}


/** Only provider top-level mentions identify the addressed user; quotations and rendered names do not. */
export function structuredMention(row: Record<string, unknown>, openId: string): 'direct'|'all'|'none'|'unknown' {
  if (!Array.isArray(row.mentions)) {
    if ((row.msg_type ?? row.message_type) !== 'post') return 'unknown';
    try {
      const raw = object(row.body).content;
      const content = typeof raw === 'string' ? object(JSON.parse(raw)) : object(raw);
      const post = Array.isArray(content.content) ? content : object(content.zh_cn ?? content.en_us ?? Object.values(content)[0]);
      if (!Array.isArray(post.content)) return 'unknown';
      const nodes = post.content.flat().filter(node => node && typeof node === 'object') as Record<string, unknown>[];
      const targets = nodes.filter(node => node.tag === 'at').map(node => node.user_id);
      if (targets.includes(openId)) return 'direct';
      if (targets.includes('all')) return 'all';
      return targets.length ? 'none' : 'unknown';
    } catch { return 'unknown'; }
  }
  const mentions = row.mentions.filter(item => item && typeof item === 'object') as Record<string, unknown>[];
  if (mentions.some(item => (item.id_type === undefined || item.id_type === 'open_id') && item.id === openId)) return 'direct';
  if (mentions.some(item => item.id === 'all')) return 'all';
  return 'none';
}

/** A Feishu SDK or HTTP error carries its numeric or string code beside the message. */
function errorCode(error: Error): string {
  const code = (error as {code?: unknown}).code;
  return typeof code === 'string' || typeof code === 'number' ? String(code) : '';
}

function fetchFailure(error: unknown): FeishuFetchCode {
  const text = error instanceof Error ? `${error.message} ${errorCode(error)}` : String(error);
  if (/99991400|rate.?limit|too many|频率|429/iu.test(text)) return 'rate_limited';
  if (/99991672|99991679|scope|permission|权限/iu.test(text)) return 'missing_scopes';
  if (/99991677|expired|过期/iu.test(text)) return 'expired';
  if (/ENOTFOUND|ECONNRE|ETIMEDOUT|EAI_AGAIN|network|fetch failed|socket/iu.test(text)) return 'offline';
  return 'failed';
}
function readSaved(value: unknown): Saved {
  const data = object(value);
  for (const key of ['paused', 'connected', 'bot']) if (typeof data[key] !== 'boolean') throw new Error('Invalid Feishu state');
  for (const key of ['selected', 'actions', 'sources']) if (!Array.isArray(data[key]) || !(data[key] as unknown[]).every((item) => typeof item === 'string')) throw new Error('Invalid Feishu state');
  if (!Number.isSafeInteger(data.generation) || Number(data.generation) < 0) throw new Error('Invalid Feishu generation');
  for (const key of ['account', 'openId', 'name', 'lastSync']) if (data[key] !== undefined && typeof data[key] !== 'string') throw new Error('Invalid Feishu identity');
  for (const cursor of [...Object.values(object(data.cursors)), ...Object.values(object(data.backfills ?? {}))]) {
    const row = object(cursor);
    if (!str(row.start) || !Number.isFinite(Date.parse(str(row.start))) || (row.end !== undefined && !Number.isFinite(Date.parse(str(row.end)))) || (row.page !== undefined && typeof row.page !== 'string') || (row.order !== undefined && row.order !== 'asc' && row.order !== 'desc')) throw new Error('Invalid Feishu cursor');
  }
  for (const delivery of Object.values(object(data.deliveries))) {
    const row = object(delivery);
    if (!str(row.nonce) || ['message', 'chat'].some((key) => row[key] !== undefined && typeof row[key] !== 'string')) throw new Error('Invalid Feishu delivery');
  }
  if (data.scopeConfigured !== undefined && typeof data.scopeConfigured !== 'boolean') throw new Error('Invalid Feishu scope state');
  if (data.pausedByDelete !== undefined && typeof data.pausedByDelete !== 'boolean') throw new Error('Invalid Feishu pause state');
  // Before the switch the window was a flag: every message, or two weeks.
  if (data.allHistory !== undefined) { if (typeof data.allHistory !== 'boolean') throw new Error('Invalid Feishu history mode'); data.historyDays ??= data.allHistory ? 0 : 14; delete data.allHistory; }
  if (data.historyDays !== undefined && data.historyDays !== 0 && data.historyDays !== 14 && data.historyDays !== 30) throw new Error('Invalid Feishu history mode');
  if (data.volume !== undefined) {
    const volume = object(data.volume), pending = object(volume.pending), tally = (row: Record<string, unknown>) => Number.isSafeInteger(row.messages) && Number(row.messages) >= 0 && Number.isSafeInteger(row.chars) && Number(row.chars) >= 0;
    if (!tally(pending) || !Array.isArray(pending.chats) || pending.chats.some(id => !str(id)) || (pending.at !== undefined && !Number.isFinite(Date.parse(str(pending.at)))) || !Object.values(object(volume.days)).every(row => tally(object(row))) || (volume.tail !== undefined && !Object.values(object(volume.tail)).every(rows => Array.isArray(rows) && rows.every(row => Array.isArray(row) && !!str(row[0]) && Number.isFinite(Date.parse(str(row[1]))))))) throw new Error('Invalid Feishu volume');
  }
  if (data.syncedAll !== undefined && (!Array.isArray(object(data.syncedAll).excluded) || (object(data.syncedAll).excluded as unknown[]).some(id => !str(id)))) throw new Error('Invalid Feishu chat scope');
  for(const [key,reason] of Object.entries(object(data.unsupportedMessageKeys ?? {})))if(!/^[a-f0-9]{64}$/.test(key)||!unsupportedReasons.has(reason as UnsupportedReason))throw new Error('Invalid Feishu unsupported message');
  if (data.chatDiscovery !== undefined) {
    const discovery=object(data.chatDiscovery);
    if (!str(discovery.page) || !Array.isArray(discovery.chats) || discovery.chats.some(chat=>!str(object(chat).id)||typeof object(chat).name!=='string')) throw new Error('Invalid Feishu chat discovery');
  }
  if (data.autoScope !== undefined && typeof data.autoScope !== 'boolean') throw new Error('Invalid Feishu chat scope');
  if (Object.values(object(data.chatNames ?? {})).some(name => typeof name !== 'string')) throw new Error('Invalid Feishu chat names');
  if (Object.values(object(data.chatKinds ?? {})).some(kind => kind !== 'p2p' && kind !== 'group')) throw new Error('Invalid Feishu chat kinds');
  if (data.autoChatsLeftOut !== undefined && (!Number.isSafeInteger(data.autoChatsLeftOut) || Number(data.autoChatsLeftOut) < 0)) throw new Error('Invalid Feishu chat scope');
  if (data.consentSince !== undefined && !Number.isFinite(Date.parse(str(data.consentSince)))) throw new Error('Invalid Feishu consent state');
  for (const from of [...Object.values(object(data.captureFrom ?? {})), ...Object.values(object(data.coveredSince ?? {})), ...Object.values(object(data.wantedSince ?? {}))]) if (!Number.isFinite(Date.parse(str(from)))) throw new Error('Invalid Feishu capture state');
  if(data.outbound!==undefined&&typeof data.outbound!=='boolean')throw Error('Invalid outbound state');
  if(data.outboundIdentity!==undefined){const row=object(data.outboundIdentity);if(!str(row.account)||!str(row.openId)||!Number.isSafeInteger(row.generation)||Number(row.generation)<0||typeof row.valid!=='boolean')throw Error('Invalid outbound identity');}
  for(const value of Object.values(object(data.outboundReceipts ?? {}))){const row=object(value);if(['proposal','nonce','message','chat'].some(key=>!str(row[key]))||!Number.isSafeInteger(row.generation))throw Error('Invalid outbound receipt');}
  if(data.processingConsentPending!==undefined&&typeof data.processingConsentPending!=='boolean')throw Error('Invalid Feishu consent state');
  if(data.loginLapsed!==undefined&&typeof data.loginLapsed!=='boolean')throw Error('Invalid Feishu consent state');
  if(data.processingConsent!==undefined)processingGrantSchema.parse(data.processingConsent);
  return data as unknown as Saved;
}

export class FeishuConnector {
  readonly workReader: FeishuUserReader = {
    identity: async signal => {
      const status = await this.status(signal);
      signal.throwIfAborted();
      if (status.unverified) throw Error('feishu_user_verification_failed');
      if (!status.signed_in || !this.saved.account || !this.saved.openId) throw Error('feishu_user_authorization_required');
      const displayName = this.saved.name?.trim();
      return { account: this.saved.account, self: this.saved.openId, ...(displayName && displayName !== '已登录' ? { displayName } : {}), ...(this.currentApp ? { app: this.currentApp } : {}) };
    },
    page: async (identity, chat, start, end, page, signal) => {
      this.checkWorkIdentity(identity,signal);
      const query = {container_id_type:'chat',container_id:chat.chat_id,start_time:String(Math.floor(start/1000)),end_time:String(Math.ceil(end/1000)),sort_type:'ByCreateTimeAsc',page_size:50,...(page?{page_token:page}:{})};
      const data = parseFeishuJson(await this.run(['api','GET','/open-apis/im/v1/messages','--params',JSON.stringify(query),'--as','user','--format','json'],{signal}));
      this.checkWorkIdentity(identity,signal);
      const messages = pageItems(data,'messages').flatMap(item => {
        if (!item || typeof item !== 'object' || Array.isArray(item)) throw Error('Invalid Feishu message');
        const row = object(item);
        const sender = row.sender ? object(row.sender) : {};
        const senderId = str(sender.id);
        const person = sender.sender_type === 'user' && sender.is_agent !== true && sender.id_type === 'open_id' && senderId.startsWith('ou_');
        const bot = sender.sender_type === 'app' && sender.id_type === 'app_id' && senderId.startsWith('cli_');
        if (row.deleted === true || !(person || bot) || row.chat_id !== chat.chat_id) return [];
        const type = chat.kind === 'p2p' ? 'p2p' as const : 'group' as const;
        const direct = structuredMention(row,identity.self) === 'direct';
        const thread = str(row.thread_id ?? row.root_id);
        // A bot or app reaches the inbox when it mentions you by name, or in a private chat unless it is our own sending app.
        if (bot ? !direct && !(type === 'p2p' && identity.app && senderId !== identity.app) : type === 'group' && !direct && !thread) return [];
        let content: string|null;
        try { content = messageText(row); } catch { return []; }
        if (!content?.trim()) return [];
        return [{chat_id:chat.chat_id,chat_type:type,message_id:str(row.message_id),sender_id:senderId,sender_type:bot?'app':'user',content:this.workMessageText(content,row.mentions,identity.self),create_time:str(row.create_time),...(thread?{thread_id:thread}:{}),mentions:direct?[{id:identity.self}]:[]}];
      });
      const next = data.has_more === true ? str(data.page_token) : null;
      if (next !== null && (!next || next === page)) throw Error('Invalid Feishu message cursor');
      return {messages,next};
    },
    details: async (identity, ids, signal) => {
      this.checkWorkIdentity(identity,signal);
      const data = parseFeishuJson(await this.run(['im','+messages-mget','--message-ids',ids.join(','),'--as','user','--no-reactions','--format','json'],{signal}));
      this.checkWorkIdentity(identity,signal);
      if (!Array.isArray(data.messages)) throw Error('Invalid Feishu message details');
      return data.messages.flatMap(item => {
        const row=object(item),sender=object(row.sender??{}),id=str(row.message_id);
        if (!ids.includes(id) || row.deleted===true || sender.sender_type!=='user' && sender.sender_type!=='app') return [];
        const name=str(sender.name).trim();
        return [{id,chatId:str(row.chat_id),senderId:str(sender.id),senderName:/^(ou|cli)_/u.test(name)||name===sender.id?'':name,content:this.workMessageText(str(row.content),row.mentions,identity.self)}];
      });
    },
  };
  private checkWorkIdentity(identity:FeishuUserIdentity,signal:AbortSignal):void {
    signal.throwIfAborted();
    if (!this.saved.connected || this.unverified || this.saved.account!==identity.account || this.saved.openId!==identity.self) throw Error('feishu_user_authorization_required');
  }
  private workMessageText(content:string,mentions:unknown,self:string):string {
    const targets=new Map((Array.isArray(mentions)?mentions:[]).flatMap(value=>{
      if (!value||typeof value!=='object'||Array.isArray(value)) return [];
      const item=object(value);
      return [[str(item.key),item.id===self?'@你':str(item.name)?'@'+str(item.name):'']] as const;
    }));
    return content.replace(/@_user_\d+\b/gu,key=>targets.get(key)??'').trim().slice(0,16000);
  }
  private run: FeishuRun;
  private readonly cliRun: FeishuRun;
  /** Reading with the phone's synced login instead of this computer's own CLI login. */
  private syncedMode = false;
  /** A synced selection not applied yet (verification failed); the sync tick tries again. */
  private syncedPending: FeishuSyncedSelection | undefined;
  private adoption: Promise<void> = Promise.resolve();
  private saved = fresh();
  private view: FeishuSnapshot = { available: false, configured: false, state: 'unauthorized', chats: [], bot_enabled: false, retention_days: 30 };
  private deviceCode: string | undefined;
  private deviceExpiry = 0;
  private notificationLogin = false;
  private active: AbortController | undefined;
  private timer: ReturnType<typeof setTimeout> | undefined;
  private busy = false;
  /** The last verification failed without proving the login invalid, so collection waits instead of disconnecting. */
  private unverified = false;
  private readonly mentionReads=new Set<Promise<Record<string,unknown>>>();
  private pending: Promise<void> | undefined;
  /** Rounds that pulled every chat in scope; a read tells a round that pulled from one that returned early. */
  private rounds = 0;
  private listener: Promise<void> | undefined;
  private listenerController: AbortController | undefined;
  private listenerRetry: ReturnType<typeof setTimeout> | undefined;
  private closed = false;
  private saving = Promise.resolve();
  private listenerApp: string | undefined;
  private currentApp: string | undefined;
  private lastPublished = '';
  private setupController: AbortController | undefined;
  private setupTask: Promise<void> | undefined;
  constructor(private readonly options: FeishuOptions) {
    if (!options.bootstrapOnly && (!(options.ingest || options.ingestBatch) || !options.deleteSource || !options.onAction)) throw new Error('Feishu collection callbacks required');
    this.cliRun = options.run ?? createFeishuRunner(options.executable, options.credentialRoot);
    this.run = this.cliRun;
    if (options.directRun && options.synced?.()) { this.run = options.directRun; this.syncedMode = true; }
  }
  /** Whether this computer pulls Feishu with the phone's login (`feishu: true` in its device entry). */
  get pullingSynced(): boolean { return this.syncedMode && this.saved.connected && !this.saved.paused && this.view.state === 'ready' && this.saved.selected.length > 0 && !this.saved.autoScope; }
  /**
   * The phone's login arrived (or changed) through the Space, or went away (null). Sync is the consent: the chats the
   * phone chose are configured here with consent, processed with this computer's own models. Serialized; a failure
   * leaves the selection pending for the next tick.
   */
  adoptSynced(selection: FeishuSyncedSelection | null): Promise<void> {
    const run = this.adoption.then(() => this.adoptSyncedNow(selection));
    this.adoption = run.catch(() => { /* The caller receives the failure; the tick retries a pending selection. */ });
    return run;
  }
  private async adoptSyncedNow(selection: FeishuSyncedSelection | null): Promise<void> {
    if (this.closed || this.options.bootstrapOnly || !this.options.directRun) return;
    if (selection === null) {
      this.syncedPending = undefined;
      if (!this.syncedMode) return;
      // Local only: the runner's logout never revokes the phone's login.
      try { await this.disconnect(); } finally { this.run = this.cliRun; this.syncedMode = false; this.publish(); }
      return;
    }
    if (!this.syncedMode) {
      this.active?.abort(); await this.pending?.catch(() => { /* A CLI round in flight ends first. */ });
      this.listenerController?.abort(); await this.listener?.catch(() => { /* Callbacks need the CLI's bot. */ });
      this.run = this.options.directRun; this.syncedMode = true;
      // A sign-in started here cannot be finished through the phone's login.
      this.deviceCode = undefined; delete this.view.verification_url;
    }
    if (!this.view.available) { this.view.available = true; delete this.view.error; }
    this.syncedPending = selection;
    if (!this.timer) this.schedule();
    await this.status();
    if (this.view.state === 'unauthorized' || this.unverified) {
      // Fewer chats chosen while the login lapsed: the ones left out are withdrawn now, not at the next sign-in.
      const dropped = this.saved.selected.some(id => selection.all_accessible === true ? (selection.excluded ?? []).includes(id) : !selection.chats.includes(id));
      if (dropped) {
        // Only the chats left out are withdrawn; the rest keep their consent for the next sign-in.
        const kept = this.saved.selected.filter(id => selection.all_accessible === true ? !(selection.excluded ?? []).includes(id) : selection.chats.includes(id));
        if (await this.rescopeProcessingConsent(kept)) { this.saved.selected = kept; await this.save(); }
        else { delete this.saved.loginLapsed; await this.setProcessingConsent(false, true); this.saved.selected = kept; await this.save(); }
      }
      this.publish(); return;
    }
    // Switched off: the login is kept for sending and for when it is switched on; nothing is read.
    if (!this.policy().enabled) { this.syncedPending = undefined; this.publish(); return; }
    // A login with no chats chosen (and none configured here): held for on-demand reads, nothing configured.
    const all = selection.all_accessible === true, excluded = new Set(selection.excluded ?? []);
    if (selection.chats.length === 0 && !all && !this.saved.scopeConfigured) { this.syncedPending = undefined; this.publish(); return; }
    // Every accessible chat: the phone's list is what it found so far; chats found here since stay unless now excluded.
    const wanted = all ? [...new Set([...selection.chats, ...this.saved.selected])].filter(id => !excluded.has(id)) : selection.chats;
    const scope = all ? {excluded: [...excluded].sort()} : undefined;
    if (JSON.stringify(scope) !== JSON.stringify(this.saved.syncedAll)) {
      if (scope) this.saved.syncedAll = scope; else delete this.saved.syncedAll;
      // A newly widened scope is looked over on the next tick.
      this.discoveredAt = 0; await this.save();
    }
    const selected = new Set(this.saved.selected);
    // How far back is the switch's (`historyChanged`), not the chat choice's.
    // Paused by deleting history: the same login and chats leave it paused (switching on resumes it).
    const same = this.saved.connected && (!this.saved.paused || this.saved.pausedByDelete === true) && this.saved.scopeConfigured === true
      && selected.size === wanted.length && wanted.every(id => selected.has(id)) && (!this.policy().organize || !this.snapshot().processing_consent_required);
    if (!same) {
      // Names only: the phone already chose among the chats this login can read.
      await this.listChats().catch(() => undefined);
      await this.applyConfiguration(wanted);
      // Board feishu-scope-1213: reading is free; organizing waits for the user's 「开始整理」 after the estimate.
      if (this.policy().organize && this.snapshotConsentRequired()) await this.setProcessingConsent(true);
    }
    this.syncedPending = undefined;
    this.publish();
  }
  /**
   * The phone chose every accessible chat and this computer pulls: chats joined since are found here, as the phone
   * finds them on each of its scans, and read like the rest. Feishu sends a user login no event for a new chat, so the
   * list is looked over at most every 15 minutes, on the pull tick. Serialized with adoption.
   */
  private discoveredAt = 0;
  discoverSynced(): Promise<void> {
    const run = this.adoption.then(() => this.discoverSyncedNow());
    this.adoption = run.catch(() => { /* Tried again on a later tick. */ });
    return run;
  }
  private async discoverSyncedNow(): Promise<void> {
    const all = this.saved.syncedAll;
    if (this.closed || !this.syncedMode || !all || this.options.pullsHere?.() === false || !this.policy().enabled) return;
    if (!this.saved.connected || this.saved.paused || this.saved.autoScope || this.unverified || this.view.state !== 'ready') return;
    if (this.now().getTime() - this.discoveredAt < 15 * 60_000) return;
    await this.listChats();
    // A long list pages over several ticks.
    if (this.saved.chatDiscovery) return;
    this.discoveredAt = this.now().getTime();
    const excluded = new Set(all.excluded), selected = new Set(this.saved.selected);
    const found = this.view.chats.filter(chat => !selected.has(chat.id) && !excluded.has(chat.id)).map(chat => chat.id);
    if (found.length === 0) return;
    await this.applyConfiguration([...this.saved.selected, ...found]);
    if (this.policy().organize && this.snapshotConsentRequired()) await this.setProcessingConsent(true);
    this.publish();
  }
  snapshot(): FeishuSnapshot { const view = structuredClone(this.view);view.signed_in=this.saved.connected===true;if(this.syncedMode)view.login_from_phone=true;else delete view.login_from_phone;if(this.unverified)view.unverified=true;else delete view.unverified;if(this.saved.account)view.account_id=this.saved.account;else delete view.account_id;view.processing_consent_required=this.snapshotConsentRequired(); view.scope_configured = this.saved.scopeConfigured ?? this.saved.selected.length > 0; view.sync=this.policy(); const reading=this.saved.selected.some(id=>this.saved.backfills?.[id]); if(reading)view.reading=true; else delete view.reading; const estimate=this.estimateNow(); if(estimate)view.estimate=estimate; else delete view.estimate; const daily=this.dailyCostNow(); if(daily)view.daily_cost=daily; else delete view.daily_cost; view.chat_discovery_complete=!this.saved.chatDiscovery; view.history_complete=this.saved.selected.every(id=>!this.saved.backfills?.[id]); const counts:Partial<Record<UnsupportedReason,number>>={}; for(const reason of Object.values(this.saved.unsupportedMessageKeys??{}))counts[reason]=(counts[reason]??0)+1; view.unsupported_messages=counts; if (view.app_setup) delete view.app_setup.verification_url; return view; }
  private setupSnapshot(): FeishuSnapshot {const view=this.snapshot();if(this.view.app_setup)view.app_setup=structuredClone(this.view.app_setup);return view;}
  private publish(): void {
    if (this.closed) return;
    const snapshot = this.snapshot(); const key = JSON.stringify(snapshot);
    if (key === this.lastPublished) return;
    this.lastPublished = key;
    queueMicrotask(() => { if (!this.closed) this.options.onChange?.(snapshot); });
  }
  private async stopOwnedBus(): Promise<void> {
    if (!this.listenerApp) return;
    // This connector's isolated profile only; never --all or --force another consumer.
    await this.run(['event', 'stop', '--app-id', this.listenerApp, '--json']);
    this.listenerApp = undefined;
  }
  private now(): Date { return this.options.now?.() ?? new Date(); }
  private save(): Promise<void> {
    const contents = JSON.stringify(this.saved);
    const saving = this.saving.then(async () => {
      await mkdir(dirname(this.options.statePath), { recursive: true, mode: 0o700 });
      const temporary = `${this.options.statePath}.${randomUUID()}.tmp`;
      await writeFile(temporary, contents, { mode: 0o600 });
      await rename(temporary, this.options.statePath);
    });
    this.saving = saving.catch(() => { /* Caller receives the failure; a later save can retry. */ });
    return saving;
  }
  private async json(args: string[], input?: string): Promise<Record<string, unknown>> {
    return parseFeishuJson(await this.run(args, { ...(input ? { input } : {}), ...(this.active ? { signal: this.active.signal } : {}) }));
  }
  async restore(): Promise<void> {
    try { this.saved = readSaved(JSON.parse(await readFile(this.options.statePath, 'utf8'))); }
    catch (error) { if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw new Error('Cannot read Feishu state'); }
    if (this.saved.chatDiscovery) this.view.chats=this.saved.chatDiscovery.chats.map(chat=>({...chat,selected:this.saved.selected.includes(chat.id)}));
  }
  async open(): Promise<void> {
    this.closed = false;
    await this.serializeConsent(async()=>{
      await this.restore();
      await this.recoverProcessingConsent();
    });
    try {
      const version = await this.run(['--version']);
      const match = /(\d+)\.(\d+)\.(\d+)/.exec(version);
      if (!match || Number(match[1]) < 1 || (Number(match[1]) === 1 && Number(match[2]) === 0 && Number(match[3]) < 69)) throw new Error('飞书 CLI 需要 1.0.69 或更高版本');
      this.view.available = true;
      await this.status();
      this.schedule();
    } catch (error) { this.view.state = 'error'; this.view.error = error instanceof Error ? error.message : '飞书连接不可用'; }
    this.publish();
  }
  async close(): Promise<void> {
    this.closed = true;
    await this.cancelAppSetup();
    if (this.timer) clearTimeout(this.timer); this.timer = undefined;
    if (this.listenerRetry) clearTimeout(this.listenerRetry); this.listenerRetry = undefined;
    this.listenerController?.abort(); await this.listener?.catch(() => { /* Stop the event process, not queued host actions. */ });
    this.active?.abort(); await this.pending?.catch(() => { /* Cancellation is expected while draining. */ });
    await this.saving;
    await this.stopOwnedBus();
  }
  private schedule(): void {
    if (this.closed || this.options.bootstrapOnly) return;
    this.startListener();
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => {
      const pending = this.syncedMode ? this.syncedPending : undefined;
      void (pending ? this.adoptSynced(pending).catch(() => undefined) : Promise.resolve()).then(() => this.syncedMode ? this.discoverSynced().catch(() => undefined) : undefined).then(() => this.sync()).catch(() => { this.view.error = '飞书同步失败，请重试或重新登录'; this.publish(); }).finally(() => this.schedule());
    }, 60_000);
    this.timer.unref();
  }
  private startListener(): void {
    if (this.options.bootstrapOnly || this.listener || this.listenerRetry || this.closed || !this.callbackReady()) return;
    void this.consumeActions().catch(() => { if (!this.closed && !this.saved.paused) { this.view.error = '飞书提醒连接中断，正在重连'; this.publish(); } }).finally(() => {
      if (this.closed || !this.callbackReady()) return;
      this.listenerRetry = setTimeout(() => { this.listenerRetry = undefined; this.startListener(); }, 5_000);
      this.listenerRetry.unref();
    });
  }
  /** Keep the connection and consent, fence delivery, and let observers (the notification service rebinds on a readiness edge) see the fence. */
  private async fenceVerification(): Promise<FeishuSnapshot> {
    this.unverified = true; this.view.error = '飞书暂时无法验证登录，网络恢复后会自动继续';
    if (this.saved.outboundIdentity) this.saved.outboundIdentity = {...this.saved.outboundIdentity, valid: false};
    this.view.notification_ready = false;
    await this.save();
    this.publish();
    return this.snapshot();
  }
  async status(signal?: AbortSignal): Promise<FeishuSnapshot> {
    // Preserve the preflight error instead of attempting credential access with an unsupported CLI.
    if (!this.view.available) return this.snapshot();
    let data: Record<string, unknown>;
    try {data = signal ? parseFeishuJson(await this.run(['auth', 'status', '--json', '--verify'], {signal})) : await this.json(['auth', 'status', '--json', '--verify']);}
    catch (error) {
      if (error instanceof FeishuAppNotConfigured) data = {};
      else {
        const message = error instanceof Error ? error.message : '';
        // A bare EOF, a DNS/TLS error or unparseable output proves nothing about the credential. Keep the saved
        // connection and fence delivery instead of rethrowing past the caller that would publish a stale ready view.
        if (!FEISHU_CREDENTIAL_REJECTION.test(message)) {
          if (!this.saved.connected && !this.saved.outboundIdentity?.valid) throw error;
          return this.fenceVerification();
        }
        // An explicit server rejection still takes the invalidation path with the identity we already knew.
        data = {appId: this.currentApp, identities: {user: {openId: this.saved.openId ?? '', status: 'verify_failed', verified: false, tokenStatus: 'valid', message}}};
      }
    }
    const app = str(data.appId ?? data.app_id);
    this.currentApp = app || undefined;
    this.view.configured = Boolean(app);
    if (app) this.view.app_id = app; else delete this.view.app_id;
    const identities = data.identities ? object(data.identities) : {};
    const user = identities.user ? object(identities.user) : {};
    const scopes = Array.isArray(user.scopes ?? user.scope) ? user.scopes ?? user.scope : str(user.scope ?? user.scopes).split(/[ ,]+/);
    const id = str(user.openId ?? user.open_id);
    // CLI --verify may refresh successfully while retaining the pre-refresh status.
    const valid = data.verified !== false && user.verified !== false && (user.status === 'authenticated' || user.tokenStatus === 'valid' || user.authenticated === true
      || user.status === 'needs_refresh' && user.verified === true);
    const priorIdentity=this.saved.outboundIdentity;
    // A blocked network makes the CLI report verify_failed while the stored token is still valid. That is
    // not a logout: keep the connection and consent, collect nothing, and resume once verification passes.
    // Only an explicit server rejection of the credential takes the invalidation path below; an unknown failure
    // wording is treated as temporarily unverifiable, so it can never silently clear the login.
    // Notification sends and callbacks stay fenced either way.
    if (app && id && user.status === 'verify_failed' && user.tokenStatus !== 'expired' && !FEISHU_CREDENTIAL_REJECTION.test(str(user.message))) {
      if (priorIdentity) this.saved.outboundIdentity = {...priorIdentity, valid: false};
      return this.fenceVerification();
    }
    const identityAccount=app&&id&&valid?hash(JSON.stringify([app,user.tenantKey??user.tenant_key??null,id])):null;
    if(identityAccount){this.saved.outboundIdentity={account:identityAccount,openId:id,generation:(priorIdentity?.generation??0)+Number(!!priorIdentity&&priorIdentity.account!==identityAccount),valid:true};if(priorIdentity&&priorIdentity.account!==identityAccount)this.saved.outbound=false;}
    else if(priorIdentity)this.saved.outboundIdentity={...priorIdentity,valid:false};
    this.view.notification_enabled=this.saved.outbound===true;
    this.view.notification_ready=!!this.saved.outboundIdentity?.valid;
    if (!app || !id || !valid || !(this.syncedMode ? FEISHU_DIRECT_SCOPES : FEISHU_SCOPES).every((scope) => (scopes as unknown[]).includes(scope))) {
      if (app) this.view.auth_issue = user.tokenStatus === 'expired' ? 'expired' : valid && id ? 'missing_scopes' : 'login_required';
      else delete this.view.auth_issue;
      if (this.unverified) { this.unverified = false; delete this.view.error; }
      // A provider failure, not a withdrawal (AGENTS.md): reading stops, consent and what was built from it stay.
      // Disconnecting, deleting history or choosing fewer chats still withdraw it. Another account that verified but
      // lacks a scope is a switch, not a lapse: the old account's consent goes.
      // Marked only as a connected login lapses: checks repeated while it stays lapsed, or after history was deleted,
      // never mark it again.
      if (identityAccount && this.saved.account && identityAccount !== this.saved.account) {delete this.saved.loginLapsed; if (this.saved.processingConsent?.extraction_provider) await this.setProcessingConsent(false);}
      else if (this.saved.account && this.saved.connected) this.saved.loginLapsed = true;
      // A round in flight stops between pages: nothing it reads after this is stored under the lapsed login.
      this.active?.abort();
      this.view.state = 'unauthorized'; this.view.bot_enabled = false;
      this.saved.connected = false; this.saved.bot = false;
      if(!this.saved.outbound){this.listenerController?.abort(); await this.listener?.catch(() => { /* Collection authorization is no longer valid. */ });}
      await this.save();
      return this.snapshot();
    }
    delete this.view.auth_issue;
    if (this.unverified) { this.unverified = false; delete this.view.error; }
    const account = hash(JSON.stringify([app, user.tenantKey ?? user.tenant_key ?? null, id]));
    if (this.saved.account && this.saved.account !== account) {
      await this.setProcessingConsent(false);
      this.listenerController?.abort(); await this.listener?.catch(() => { /* Fence the old identity. */ });
      await this.stopOwnedBus();
      const { sources, generation, outboundIdentity } = this.saved;
      this.saved = { ...fresh(), sources, generation: generation + 1, ...(outboundIdentity?{outboundIdentity}: {}) };
      this.view.chats = [];
    }
    this.saved.mentionCaptureSince ??= this.now().toISOString();
    this.saved.account = account; this.saved.openId = id; this.saved.name = str(user.name ?? user.userName) || '已登录';
    this.view.account_name = this.saved.name;
    this.view.account_id = account;
    this.view.state = !this.saved.connected ? 'disconnected' : this.saved.paused ? 'paused' : 'ready';
    this.view.bot_enabled = this.saved.bot && this.saved.connected;
    if (this.saved.lastSync) this.view.last_sync = this.saved.lastSync;
    await this.save();
    return this.snapshot();
  }
  async beginLogin(notificationOnly=false): Promise<FeishuSnapshot> {
    // Checked before pausing: the phone's login cannot be renewed here, and a refused attempt must not stop reading.
    if (this.syncedMode) throw new Error(FEISHU_LOGIN_ON_PHONE);
    if (this.setupController) throw new Error('请先完成应用配置');
    await this.pause();
    this.notificationLogin=notificationOnly;
    const data = await this.json(['auth', 'login', '--scope', notificationOnly?'offline_access':FEISHU_SCOPES.join(','), '--no-wait', '--json']);
    const url = str(data.verification_url ?? data.verification_uri_complete ?? data.verificationUrl);
    const parsed = new URL(url);
    if (parsed.protocol !== 'https:' || !['feishu.cn', 'larksuite.com'].some((domain) => parsed.hostname === domain || parsed.hostname.endsWith(`.${domain}`))) throw new Error('Invalid Feishu verification URL');
    this.deviceCode = str(data.device_code ?? data.deviceCode);
    if (!this.deviceCode) throw new Error('Missing Feishu device code');
    this.deviceExpiry = this.now().getTime() + Math.min(900, Number(data.expires_in ?? 900)) * 1000;
    this.view.verification_url = url;
    return this.snapshot();
  }
  beginAppSetup(binding?: {app_id: string; app_secret: string}): Promise<FeishuSnapshot> {
    if (this.closed || !this.view.available) throw new Error('飞书 CLI 暂不可用');
    if (this.setupController) return Promise.resolve(this.setupSnapshot());
    const controller = new AbortController(); this.setupController = controller;
    this.view.app_setup = {state: 'waiting'}; this.publish();
    const task = (async () => {
      // Never turn an OAuth/network/scope failure into a new app: establish absence first.
      await this.status(controller.signal); controller.signal.throwIfAborted();
      if (this.view.configured) {if (binding) throw new Error('app_already_configured'); this.view.app_setup = {state: 'ready'}; return;}
      let output = '';
      const inspect = (chunk: string): void => {
        if (controller.signal.aborted || this.closed) return;
        output = (output + chunk).slice(-8192);
        const candidate = /https:\/\/open\.feishu\.cn\/page\/cli\?[^\s<>"'\x1b]+(?=[\s<>"'\x1b])/u.exec(output)?.[0];
        if (!candidate || candidate.length > 4096) return;
        try {
          const url = new URL(candidate);
          if (url.origin !== 'https://open.feishu.cn' || url.pathname !== '/page/cli' || url.username || url.password || url.hash) return;
          this.view.app_setup = {state: 'waiting', verification_url: url.href}; this.publish();
        } catch { /* Incomplete streamed URL. */ }
      };
      if (binding) await this.run(['config', 'init', '--app-id', binding.app_id, '--app-secret-stdin', '--brand', 'feishu'], {signal: controller.signal, input: binding.app_secret});
      else await this.run(['config', 'init', '--new', '--lang', 'zh'], {signal: controller.signal, onOutput: inspect});
      controller.signal.throwIfAborted();
      await this.status(controller.signal); controller.signal.throwIfAborted();
      if (!this.view.configured) throw new Error('app_not_configured');
      this.view.app_setup = {state: 'ready'};
    })().catch(() => {
      this.view.app_setup = controller.signal.aborted ? {state: 'idle'} : {state: 'error', error: '应用配置未完成，请重试；已绑定应用不会被自动替换。'};
    }).finally(() => {
      if (this.setupController === controller) this.setupController = undefined;
      if (this.setupTask === task) this.setupTask = undefined;
      this.publish();
    });
    this.setupTask = task;
    return Promise.resolve(this.setupSnapshot());
  }
  async cancelAppSetup(): Promise<FeishuSnapshot> {
    this.setupController?.abort(); await this.setupTask;
    this.view.app_setup = {state: 'idle'}; this.publish();
    return this.snapshot();
  }
  async completeLogin(): Promise<FeishuSnapshot> {
    if (!this.deviceCode || this.now().getTime() >= this.deviceExpiry) throw new Error('请重新开始飞书登录');
    await this.json(['auth', 'login', '--device-code', this.deviceCode, '--json']);
    this.deviceCode = undefined; delete this.view.verification_url;
    await this.status();
    if(this.notificationLogin){this.notificationLogin=false;if(!this.saved.outboundIdentity?.valid)throw Error('飞书身份未验证');await this.save();return this.snapshot();}
    if (this.view.state === 'unauthorized') throw new Error('飞书授权缺少所需权限');
    this.saved.connected = true; this.saved.paused = true;
    this.view.state = 'paused'; await this.save();
    return this.snapshot();
  }
  async listChats(): Promise<FeishuSnapshot> {
    await this.status();
    if (!this.saved.openId || this.view.state === 'unauthorized') throw new Error('请先登录飞书');
    const chats: FeishuSnapshot['chats'] = this.saved.chatDiscovery?.chats.map(chat=>({...chat,selected:this.saved.selected.includes(chat.id)}))??[];
    let page = this.saved.chatDiscovery?.page??'';
    for (let count = 0; count < 20; count++) {
      const data = await this.json(['im', '+chat-list', '--as', 'user', '--types', 'p2p,group', '--sort', 'active_time', '--format', 'json', '--page-size', '50', ...(page ? ['--page-token', page] : [])]);
      const items = pageItems(data, 'chats');
      for (const item of items) {
        const row = object(item); const id = str(row.chat_id);
        if (!id) throw new Error('Missing Feishu chat ID');
        if (!chats.some((chat) => chat.id === id)) chats.push({ id, name: str(row.name) || '未命名会话', kind: feishuChatKind(row.chat_mode,row.chat_type), selected: this.saved.selected.includes(id) });
      }
      if (data.has_more !== true) { this.view.chats = chats; delete this.saved.chatDiscovery; this.rememberNames(chats); await this.save(); return this.snapshot(); }
      const next = str(data.page_token);
      if (!next || next === page) throw new Error('Invalid Feishu chat cursor');
      page = next;
      this.saved.chatDiscovery={page,chats:chats.map(({selected: _selected,...chat})=>chat)};
      this.view.chats=chats;
      await this.save();
    }
    return this.snapshot();
  }
  /** Chat names by chat id: the listed ones, kept across restarts. */
  chatNames(): Record<string, string> {
    return {...this.saved.chatNames, ...Object.fromEntries(this.view.chats.filter(chat => chat.name && chat.name !== '飞书会话').map(chat => [chat.id, chat.name]))};
  }
  private rememberNames(chats: readonly {id: string; name: string; kind?: FeishuChatKind}[]): void {
    const kinds = {...this.saved.chatKinds};
    for (const chat of chats) if (chat.kind === 'p2p' || chat.kind === 'group') kinds[chat.id] = chat.kind;
    this.saved.chatKinds = Object.fromEntries(Object.entries(kinds).slice(-2000));
    const names = {...this.saved.chatNames};
    for (const chat of chats) if (chat.name && chat.name !== '飞书会话') names[chat.id] = chat.name.slice(0, 120);
    // Bounded: the most recently listed win.
    this.saved.chatNames = Object.fromEntries(Object.entries(names).slice(-2000));
  }
  async configure(chatIds: string[], consent: boolean): Promise<void> {
    if (this.saved.chatDiscovery) throw new Error('会话列表尚未完整加载');
    if (!consent || this.view.state === 'unauthorized' || !this.saved.account || chatIds.some((id) => !this.view.chats.some((chat) => chat.id === id))) throw new Error('请选择已授权的飞书会话');
    await this.applyConfiguration(chatIds);
    // Chats chosen again after the user already chose to organize: organized as before.
    if (this.options.policy && this.policy().organize && this.snapshotConsentRequired()) await this.setProcessingConsent(true);
  }
  private policy(): FeishuSyncPolicy { return this.options.policy?.() ?? LEGACY_POLICY; }
  /** Where a chat's backfill starts for a window of `days` (0: every message). */
  private windowStart(days: 0 | 14 | 30): string { return days === 0 ? EPOCH : new Date(this.now().getTime() - days * 86400_000).toISOString(); }
  /** Counts what a page brought in: the messages not organized yet, and per local day the last month's volume. */
  private tally(chat: string, read: readonly FeishuMessage[]): void {
    const volume = this.saved.volume ??= {pending: {messages: 0, chars: 0, chats: []}, days: {}};
    // Only a round's first minute is read twice (it starts a minute before the last one ended): the ids counted in
    // the newest two minutes are kept, and one of them read again is not counted again. Backfills read older,
    // unread stretches.
    const key = (message: FeishuMessage): string => message.message_id ?? message.id;
    const tail = (volume.tail ??= {})[chat] ?? [], known = new Set(tail.map(([id]) => id));
    const messages = read.filter(message => !known.has(key(message)));
    if (!messages.length) return;
    const rows = [...tail, ...messages.map(message => [key(message), message.observed_at] as [string, string])];
    const newest = Math.max(...rows.map(([, at]) => Date.parse(at)));
    volume.tail[chat] = rows.filter(([, at]) => Date.parse(at) >= newest - 120_000).slice(-1000);
    // Messages read before processing was allowed wait for it; read after it they are organized as they come.
    if (this.snapshotConsentRequired()) {
      volume.pending.messages += messages.length;
      volume.pending.chars += messages.reduce((sum, message) => sum + message.raw_text.length, 0);
      if (!volume.pending.chats.includes(chat)) volume.pending.chats.push(chat);
      volume.pending.at = this.now().toISOString();
    }
    for (const message of messages) {
      const day = localDay(new Date(message.observed_at)), row = volume.days[day] ??= {messages: 0, chars: 0};
      row.messages++; row.chars += message.raw_text.length;
    }
    // A month is enough for a daily average.
    volume.days = Object.fromEntries(Object.entries(volume.days).sort(([a], [b]) => a.localeCompare(b)).slice(-31));
  }
  /** Processing is not allowed, or was allowed for models other than the current ones. */
  private snapshotConsentRequired(): boolean {
    const expected=this.options.processingGrant?.(true,1,0);
    return this.saved.processingConsentPending===true||!this.saved.processingConsent?.extraction_provider||this.saved.processingConsent.extraction_provider!==expected?.extraction_provider||this.saved.processingConsent.embedding_provider!==expected?.embedding_provider||JSON.stringify([...(this.saved.processingConsent.conversation_providers??[])].sort())!==JSON.stringify([...(expected?.conversation_providers??[])].sort());
  }
  /** The last two weeks' daily average volume. */
  private dailyVolume(): {messages: number; chars: number} {
    const since = localDay(new Date(this.now().getTime() - 14 * 86400_000)), recent = Object.entries(this.saved.volume?.days ?? {}).filter(([day]) => day > since).map(([, row]) => row);
    return {messages: Math.round(recent.reduce((sum, row) => sum + row.messages, 0) / 14), chars: Math.round(recent.reduce((sum, row) => sum + row.chars, 0) / 14)};
  }
  /** The estimate shown before organizing: the messages read so far and the last two weeks' daily average. */
  private estimateNow(): FeishuEstimate | undefined {
    const policy = this.policy(), pending = this.saved.volume?.pending;
    if (!this.options.estimate || !policy.enabled || !pending?.messages || !this.snapshotConsentRequired()) return undefined;
    // `at` moves with what was counted, not with each round: an unchanged estimate is not rewritten.
    // Still reading: the amount grows, so 「开始整理」 waits for the whole window.
    const reading = this.saved.selected.some(id => this.saved.backfills?.[id]);
    return {messages: pending.messages, chats: pending.chats.length, ...this.options.estimate(pending, this.dailyVolume()), ...(reading ? {reading: true} : {}), at: pending.at ?? EPOCH};
  }
  /** What a day of messages costs to organize, for reading further back once organizing is allowed. */
  private dailyCostNow(): {low: number | null; high: number | null} | undefined {
    if (!this.options.estimate || !this.policy().enabled || !Object.keys(this.saved.volume?.days ?? {}).length) return undefined;
    const amounts = this.options.estimate({messages: 0, chars: 0}, this.dailyVolume());
    return {low: amounts.daily_low, high: amounts.daily_high};
  }
  /**
   * The Space's switch changed (here or on another device). Off stops the next tick; a wider window reads further back
   * in each chat without touching what was read; 「开始整理」 allows processing with this computer's models.
   */
  policyChanged(): Promise<void> {
    // Off stops the round under way at once, not after a queued adoption's checks.
    if (!this.policy().enabled) this.active?.abort();
    const run = this.adoption.then(() => this.policyChangedNow());
    this.adoption = run.catch(() => { /* Applied again on the next change or adoption. */ });
    return run;
  }
  private async policyChangedNow(): Promise<void> {
    const policy = this.policy();
    if (this.closed || !this.saved.account || !this.saved.scopeConfigured) { this.publish(); return; }
    const days = policy.history_days, prior = this.saved.historyDays ?? 14;
    if (days !== prior) {
      this.saved.historyDays = days;
      // Wider: each chat reads the stretch before what it already holds. Narrower: what was read stays, and a
      // backfill still under way stops at the new start.
      if (days !== 0 && (prior === 0 || days < prior)) {
        // The round under way holds its cursors: it stops, and the next one starts from the clipped ones.
        this.active?.abort(); await this.pending?.catch(() => { /* Cancellation is expected. */ });
        const start = this.windowStart(days);
        for (const [id, backfill] of Object.entries(this.saved.backfills ?? {})) {
          if (Date.parse(backfill.start) >= Date.parse(start)) continue;
          if (backfill.end && Date.parse(backfill.end) <= Date.parse(start)) delete this.saved.backfills![id];
          else { backfill.start = start; delete backfill.page; }
        }
        for (const id of Object.keys(this.saved.wantedSince ?? {})) if (Date.parse(this.saved.wantedSince![id]!) < Date.parse(start)) this.saved.wantedSince![id] = start;
      }
      if (days === 0 || (prior !== 0 && days > prior)) {
        const backfills = this.saved.backfills ??= {}, start = this.windowStart(days);
        for (const id of this.saved.selected) {
          const end = this.saved.coveredSince?.[id] ?? backfills[id]?.start;
          if (!backfills[id] && end && Date.parse(start) < Date.parse(end)) backfills[id] = {start, end, order: 'desc'};
          else if (backfills[id] && Date.parse(start) < Date.parse(backfills[id].start)) (this.saved.wantedSince ??= {})[id] = start;
        }
      }
      await this.save();
    }
    if (!policy.enabled) {
      // Off: the round under way stops between pages; the next tick reads nothing.
      this.active?.abort(); await this.pending?.catch(() => { /* Cancellation is expected. */ });
    } else if (this.saved.paused && this.saved.connected && this.saved.pausedByDelete) {
      // Switched on after deleting history (which pauses): reading resumes.
      this.saved.paused = false; delete this.saved.pausedByDelete; if (this.view.state === 'paused') this.view.state = 'ready'; await this.save();
    }
    if (policy.enabled && policy.organize && this.snapshotConsentRequired()) await this.setProcessingConsent(true);
    this.publish();
  }
  private async applyConfiguration(chatIds: string[]): Promise<void> {
    if (!this.saved.account) throw new Error('请先登录飞书');
    await this.pause();
    const days = this.policy().history_days;
    const previous = new Set(this.saved.selected), since = this.now().toISOString(), modeChanged=days!==(this.saved.historyDays??14);
    // Signed in again after the login lapsed, with the same chats: the consent given stays (a lapse is no withdrawal).
    // Any other configuration is consented anew.
    const next = new Set(chatIds), resumed = this.saved.loginLapsed === true && this.policy().organize && !modeChanged && next.size === previous.size && [...next].every(id => previous.has(id));
    // Chats added or removed under the same models and window (found in every-chat mode, chosen besides, left out): the consent
    // stays, added chats take it and removed ones are withdrawn. A fresh consent would re-stamp every message already organized
    // and send it all through again.
    // The grants change before the choice is saved: a failure leaves the old choice, so trying again fits it again.
    const rescoped = !resumed && !modeChanged && (next.size !== previous.size || [...next].some(id => !previous.has(id))) && await this.rescopeProcessingConsent(chatIds);
    if (!resumed && !rescoped) await this.setProcessingConsent(false,true);
    this.saved.scopeConfigured = true; this.saved.selected = [...new Set(chatIds)]; this.saved.connected = true; this.saved.paused = false; delete this.saved.pausedByDelete; delete this.saved.loginLapsed;
    delete this.saved.autoScope; delete this.saved.autoChatsLeftOut;
    this.saved.historyDays=days;
    // A newly authorized scope gets a complete window, including previously selected chats.
    if(modeChanged||chatIds.some(id=>!previous.has(id))){
      const backfills=this.saved.backfills??={};
      for(const id of this.saved.selected)if(modeChanged||!backfills[id]&&(!rescoped||!previous.has(id)))backfills[id]={start:this.windowStart(days),end:since,order:'desc'};
    }
    this.saved.captureFrom = Object.fromEntries(this.saved.selected.map((id) => [id, previous.has(id) ? this.saved.captureFrom?.[id] ?? this.saved.mentionCaptureSince ?? since : since]));
    this.view.chats = this.view.chats.map((chat) => ({ ...chat, selected: chatIds.includes(chat.id) }));
    // A synced choice may name a chat beyond the pages listed here.
    for (const id of this.saved.selected) if (!this.view.chats.some(chat => chat.id === id)) this.view.chats.push({id, name: '飞书会话', selected: true});
    this.view.state = 'ready'; await this.save();
  }
  /**
   * Fits the active consent to `chats`: added chats take it, removed ones are withdrawn, each alone; the others keep their
   * grant. False when there is no consent to fit (switched off, withdrawn or pending meanwhile, other models) or the scope no
   * longer holds it: the caller then consents anew.
   */
  private rescopeProcessingConsent(chats:readonly string[]):Promise<boolean>{
    const run=this.consentTail.then(async()=>{
      const grant=this.saved.processingConsent,transition=this.options.processingConsentTransition;
      if(!transition||!grant?.extraction_provider||this.saved.processingConsentPending||!this.policy().organize||this.snapshotConsentRequired())return false;
      const sources=this.consentSources(chats),removed=this.consentSources().filter(id=>!sources.includes(id));
      try{await transition('rescope',sources,grant,false,{removed});return true}
      catch(error){const code=(error as {code?:unknown})?.code;if(code==='STORE_STALE_REVISION'||String((error as Error)?.message??error).includes('STORE_STALE_REVISION'))return false;throw error}
    });
    this.consentTail=run.then(()=>undefined,()=>undefined);return run;
  }
  private consentTail:Promise<void>=Promise.resolve();
  private consentSources(chats:readonly string[]=this.saved.selected):string[]{return this.saved.sources.filter(id=>chats.some(chat=>id===`feishu:${this.saved.account}:${this.saved.generation}:${chat}`));}
  private async recoverProcessingConsent():Promise<void>{
    const transition=this.options.processingConsentTransition;if(!transition)return;
    const expected=this.saved.processingConsent??{revision:0,scope_revision:0,extraction_provider:null,embedding_provider:null,conversation_providers:[]};
    const grant=await transition('reconcile',this.consentSources(),expected,this.saved.processingConsentPending===true,{fit:this.policy().organize});
    this.saved.processingConsent=grant;delete this.saved.processingConsentPending;
    if(!grant.extraction_provider)delete this.saved.consentSince;
    await this.save();await transition('activate',this.consentSources(),grant);
  }
  private serializeConsent(work:()=>Promise<void>):Promise<void>{
    const run=this.consentTail.then(work);
    this.consentTail=run.catch(()=>{ /* The caller receives the failure; queued recovery remains available. */ });return run;
  }
  setProcessingConsent(consent:boolean,scopeChanged=false):Promise<void>{return this.serializeConsent(()=>this.applyProcessingConsent(consent,scopeChanged));}
  private async applyProcessingConsent(consent:boolean,scopeChanged:boolean):Promise<void>{
    const prior=this.saved.processingConsent;
    // Every full consent is a new epoch (`scope_revision`): only the epoch tells one consent from the last.
    void scopeChanged;let grant=this.options.processingGrant?.(consent,(prior?.revision??0)+1,(prior?.scope_revision??0)+1);
    if(!grant)return;
    const sources=consent?this.consentSources():this.saved.sources,transition=this.options.processingConsentTransition;
    if(transition){
      await transition('suspend',sources,grant);
      this.saved.processingConsentPending=true;await this.save();
      grant=await transition('apply',consent?sources:[],grant);
    }else await this.options.onProcessingConsent?.(sources,grant);
    this.saved.processingConsent=grant;
    if(grant.extraction_provider){this.saved.consentSince=this.now().toISOString();if(this.saved.volume)this.saved.volume.pending={messages:0,chars:0,chats:[]};}else delete this.saved.consentSince;
    delete this.saved.processingConsentPending;
    try{await this.save();if(transition)await transition('activate',consent?sources:[],grant)}
    catch(error){if(transition)this.saved.processingConsentPending=true;throw error}
    this.publish();
  }
  /** `onDemand`: a read asked for it; chats taken for on-demand reads only (`autoScope`) are pulled only then. */
  async sync(onDemand = false): Promise<void> {
    if (this.options.bootstrapOnly) throw new Error('Feishu collection unavailable during setup');
    if (this.pending || this.closed) return;
    // Off: nothing is read, but a login that could not be verified is still re-checked (sending needs it).
    if (!this.policy().enabled) { if (this.unverified && !this.busy) { await this.status().catch(() => undefined); this.publish(); } return; }
    if (this.saved.autoScope && !onDemand) return;
    const pending = this.syncNow(); this.pending = pending;
    try { await pending; } finally { if (this.pending === pending) this.pending = undefined; this.publish(); }
  }
  /**
   * On-demand read (12-11): make the local cache hold [since, before) for the chats in scope, pulling only what is
   * missing — the live cursor's new messages and, for an earlier start, one backfill per chat. The reader then reads
   * the cache as usual. With no chats chosen yet, every chat the user is in is in scope. Waits at most `budgetMs`;
   * collection keeps going on its own tick after that. Never throws: a failure names its reason and the cache stands.
   */
  async fetchWindow(window: {since: string; before: string}, budgetMs: number, options: {interactive?: boolean} = {}): Promise<FeishuFetchOutcome> {
    if (this.options.bootstrapOnly || this.closed) return {status: 'unavailable', code: 'not_configured'};
    if (!this.policy().enabled) return {status: 'unavailable', code: 'sync_off'};
    if (this.syncedMode && this.options.pullsHere?.() === false) return {status: 'unavailable', code: 'pulled_elsewhere'};
    // The whole read, checks and chat listing included, answers within the budget (a served call has 5 s); what is
    // still running goes on and the next read sees it.
    let timer: ReturnType<typeof setTimeout> | undefined;
    const late = new Promise<FeishuFetchOutcome>(resolve => { timer = setTimeout(() => resolve({status: 'partial', ...this.leftOut()}), Math.max(0, budgetMs)); timer.unref?.(); });
    try { return await Promise.race([this.fetchWindowNow(window, Date.now() + budgetMs, options.interactive === true), late]); }
    finally { clearTimeout(timer); }
  }
  private leftOut(): {chats_left_out?: number} { return this.saved.autoChatsLeftOut ? {chats_left_out: this.saved.autoChatsLeftOut} : {}; }
  private async fetchWindowNow(window: {since: string; before: string}, deadline: number, interactive: boolean): Promise<FeishuFetchOutcome> {
    const unavailable = (code: FeishuFetchCode): FeishuFetchOutcome => ({status: 'unavailable', code});
    const notReady = (): FeishuFetchOutcome => unavailable(this.unverified ? 'unverified' : this.view.state === 'unauthorized' || !this.saved.account
      ? this.view.auth_issue === 'expired' ? 'expired' : this.view.auth_issue === 'missing_scopes' ? 'missing_scopes' : 'login_required'
      : this.saved.connected && this.saved.paused && this.saved.scopeConfigured ? 'paused' : 'not_configured');
    try {
      await this.status();
      if (this.unverified || this.view.state === 'unauthorized' || !this.saved.account) return notReady();
      // Every chat: a read looks the list over first when none is found yet, or the last look is a few minutes old,
      // so a chat just joined is read at once.
      if (this.syncedMode && this.saved.syncedAll && (this.saved.selected.length === 0 || this.now().getTime() - this.discoveredAt >= 5 * 60_000)) {
        this.discoveredAt = 0;
        await this.discoverSynced().catch(() => undefined);
      }
      if (!this.saved.scopeConfigured && this.saved.selected.length === 0) {
        // No chats chosen (a fresh desktop login is connected and paused until then). Only a read the user asked for
        // right now takes the most recently active chats, capped (12-11: connecting Feishu and asking is the consent);
        // a scheduled or other background read never widens the scope on its own.
        if (!interactive) return unavailable('no_chats_chosen');
        await this.listChats();
        // The listing may outlive the read's budget: a choice the user made meanwhile wins.
        if (this.saved.scopeConfigured || this.saved.selected.length > 0) return {status: 'partial', ...this.leftOut()};
        const chats = this.view.chats.map(chat => chat.id);
        await this.applyConfiguration(chats.slice(0, FEISHU_AUTO_CHATS));
        this.saved.autoScope = true;
        this.saved.autoChatsLeftOut = Math.max(0, chats.length - FEISHU_AUTO_CHATS) + (this.saved.chatDiscovery ? 1 : 0);
        delete this.saved.chatDiscovery;
        // Board feishu-scope-1213: reading is no consent to organize; 「开始整理」 is.
        if (!this.options.policy || this.policy().organize) await this.setProcessingConsent(true);
      }
      if (!this.saved.connected || this.saved.paused || this.view.state !== 'ready') return notReady();
      // Chosen, but none: there is nothing to pull, and an empty read is not a fresh one.
      if (this.saved.selected.length === 0) return unavailable('no_chats_chosen');
      // Cached messages are kept 30 days (retention_until) and expired text does not come back: a window reaching
      // past that is pulled from the retention edge on and can only be partial.
      const retained = this.now().getTime() - 30 * 86_400_000, expired = Date.parse(window.since) < retained;
      const since = expired ? new Date(retained).toISOString() : window.since;
      const backfills = this.saved.backfills ??= {}, wanted = this.saved.wantedSince ??= {};
      for (const chat of this.saved.selected) {
        if (this.saved.historyDays === 0) break;
        const covered = this.saved.coveredSince?.[chat];
        if (covered && Date.parse(covered) <= Date.parse(since)) continue;
        const end = covered ?? this.now().toISOString();
        if (!backfills[chat]) backfills[chat] = {start: since, end, order: 'desc'};
        else if (Date.parse(since) < Date.parse(backfills[chat].start) && (!wanted[chat] || Date.parse(since) < Date.parse(wanted[chat]))) wanted[chat] = since;
      }
      await this.save();
      while (Date.now() < deadline) {
        const before = this.rounds;
        let error: unknown;
        await (this.pending ?? this.sync(true)).catch((failure: unknown) => { error = failure; });
        const caughtUp = this.saved.selected.every(chat => !this.saved.backfills?.[chat] && !this.saved.wantedSince?.[chat] && !this.saved.cursors[chat]?.end);
        if (error !== undefined && !(error instanceof Error && error.message.includes('后续页'))) return unavailable(fetchFailure(error));
        // A round that returned without pulling (verification failed, paused, logged out meanwhile) says why, rather
        // than asking again until the budget runs out or calling an old cache fresh.
        if (this.unverified || this.view.state !== 'ready' || this.saved.paused || !this.saved.connected) return notReady();
        if (!error && this.rounds === before) return {status: 'partial', ...this.leftOut()};
        if (!error && caughtUp) return {status: expired ? 'partial' : 'fresh', ...this.leftOut()};
      }
      return {status: 'partial', ...this.leftOut()};
    } catch (error) {
      return unavailable(fetchFailure(error));
    }
  }
  /** When a failed kind lookup may be tried again. */
  private kindsRetryAt = 0;
  /**
   * Direct or group for chosen chats that do not know it yet. Reads the chat list only: it neither re-verifies the login
   * nor touches the listed chats or chat discovery, and a failure is retried half an hour later.
   */
  private async learnChatKinds(): Promise<void> {
    if (this.now().getTime() < this.kindsRetryAt) return;
    let page = '';
    try {
      for (let count = 0; count < 20; count++) {
        this.active?.signal.throwIfAborted();
        const data = await this.json(['im', '+chat-list', '--as', 'user', '--types', 'p2p,group', '--sort', 'active_time', '--format', 'json', '--page-size', '50', ...(page ? ['--page-token', page] : [])]);
        const kinds = {...this.saved.chatKinds};
        for (const item of pageItems(data, 'chats')) { const row = object(item), id = str(row.chat_id), kind = feishuChatKind(row.chat_mode, row.chat_type); if (id && kind !== 'unknown') kinds[id] = kind; }
        this.saved.chatKinds = Object.fromEntries(Object.entries(kinds).slice(-2000));
        if (!this.saved.selected.some(id => !this.saved.chatKinds?.[id]) || data.has_more !== true) break;
        const next = str(data.page_token); if (!next || next === page) break; page = next;
      }
      await this.save();
    } catch { this.active?.signal.throwIfAborted(); }
    // Chats the listing never names (left, or beyond its pages) are not looked up again every tick.
    this.kindsRetryAt = this.now().getTime() + 30 * 60_000;
  }
  private async syncNow(): Promise<void> {
    // The phone's login is used only by the computer that owns background work; another device pulls meanwhile.
    if (this.syncedMode && this.options.pullsHere?.() === false) return;
    // A login that could not be verified is re-checked even when nothing is collected (notification-only or
    // paused), so recovery needs no manual command. A failed check keeps the flag for the next tick.
    if (this.unverified && !this.busy && (this.saved.paused || !this.saved.connected)) { await this.status().catch(() => undefined); return; }
    if (this.busy || this.saved.paused || !this.saved.connected) return;
    this.busy = true; this.active = new AbortController();
    try {
      await this.status();
      if (this.view.state !== 'ready' || this.unverified) return;
      // Chats chosen before their kind was kept learn it here, best effort: never part of the login check.
      if (this.saved.selected.some(id => !this.saved.chatKinds?.[id])) await this.learnChatKinds();
      const chats = [...this.saved.selected]; let next = 0;
      const errors: unknown[] = [];
      // Independent chats get four workers; a failed or capped chat cannot starve the rest.
      await Promise.all(Array.from({length: Math.min(4, chats.length)}, async () => {
        while (next < chats.length && !this.active!.signal.aborted) {
          const chat = chats[next++]!;
          try { await this.syncChat(chat); } catch (error) { errors.push(error); }
        }
      }));
      if (this.active.signal.aborted) return;
      if (errors.length) throw errors[0];
      this.saved.lastSync = this.now().toISOString(); this.view.last_sync = this.saved.lastSync; this.rounds++;
      const total=Object.keys(this.saved.unsupportedMessageKeys??{}).length;
      if (total) this.view.error = `已读取文字消息，${total} 条消息未提取正文`;
      else delete this.view.error;
      await this.save();
    } finally { this.busy = false; this.active = undefined; }
  }
  private async syncChat(chat: string): Promise<number> {
    const sourceId = `feishu:${this.saved.account}:${this.saved.generation}:${chat}`;
    if (!this.saved.sources.includes(sourceId)) this.saved.sources.push(sourceId);
    const backfills = this.saved.backfills ??= {};
    let cursor = this.saved.cursors[chat];
    if (!cursor || cursor.end && cursor.order === undefined) {
      // Legacy page tokens keep their ascending order; only new windows are descending.
      backfills[chat] ??= cursor ?? {start: this.windowStart(this.saved.historyDays ?? 14), end: this.now().toISOString(), order: 'desc'};
      cursor = this.saved.cursors[chat] = {start: new Date(Date.parse(backfills[chat].end!) - 60_000).toISOString(), order: 'desc'};
    }
    cursor.order ??= 'desc';
    await this.save();
    let unsupported = 0; let incomplete = false;
    // Live messages keep moving while the fixed historical window is being backfilled.
    if (cursor.end || this.now().getTime() - Date.parse(cursor.start) >= 61_000) {
      const result = await this.syncWindow(chat, sourceId, cursor, 2);
      unsupported += result.unsupported; incomplete ||= !result.complete;
    }
    if (this.active!.signal.aborted) return unsupported;
    if (backfills[chat]) {
      const start = backfills[chat].start;
      const result = await this.syncWindow(chat, sourceId, backfills[chat], 20);
      unsupported += result.unsupported; incomplete ||= !result.complete;
      if (result.complete) {
        delete backfills[chat];
        const covered = this.saved.coveredSince ??= {};
        if (!covered[chat] || Date.parse(start) < Date.parse(covered[chat])) covered[chat] = start;
        // A read asked for an earlier start while this window was paging: fetch that stretch next.
        const wanted = this.saved.wantedSince?.[chat];
        if (wanted) { delete this.saved.wantedSince![chat]; if (Date.parse(wanted) < Date.parse(covered[chat])) {backfills[chat] = {start: wanted, end: covered[chat], order: 'desc'}; incomplete = true;} }
        await this.save();
      }
    }
    if (incomplete && !this.active!.signal.aborted) throw new Error('消息仍有后续页，将从保存位置继续');
    return unsupported;
  }
  private async originalMessage(id:string):Promise<Record<string,unknown>> {
    while(this.mentionReads.size>=4)await Promise.race(this.mentionReads).catch(()=>undefined);
    this.active?.signal.throwIfAborted();
    const work=this.json(['api','GET',`/open-apis/im/v1/messages/${encodeURIComponent(id)}`,'--as','user','--format','json']);
    this.mentionReads.add(work);
    try{return await work}finally{this.mentionReads.delete(work)}
  }
  private async syncWindow(chat: string, sourceId: string, cursor: Cursor, pages: number): Promise<{complete: boolean; unsupported: number}> {
    let unsupported = 0;
    cursor.end ??= this.now().toISOString();
    await this.save();
    for (let count = 0; count < pages; count++) {
      // Switched off meanwhile: no further page is read or kept.
      if (!this.policy().enabled) return {complete: false, unsupported};
      const data = await this.json(['im', '+chat-messages-list', '--as', 'user', '--chat-id', chat, '--start', cursor.start, '--end', cursor.end, '--order', cursor.order ?? 'asc', '--page-size', '50', '--format', 'json', '--no-reactions', ...(cursor.page ? ['--page-token', cursor.page] : [])]);
      if (this.active!.signal.aborted || !this.policy().enabled) return {complete: false, unsupported};
      const pageIssues=new Map<string,UnsupportedReason>();
      const resolvedKeys=new Set<string>();
      const skip=(reason:UnsupportedReason,item:unknown):undefined=>{
        const id=item&&typeof item==='object'&&!Array.isArray(item)?str((item as Record<string,unknown>).message_id):'';
        pageIssues.set(hash(`${chat}:${id||hash(JSON.stringify(item))}`),reason);return undefined;
      };
      const parsed=await Promise.allSettled(pageItems(data,'messages').map(async(item):Promise<FeishuMessage|undefined>=>{
      if(!item||typeof item!=='object'||Array.isArray(item))return skip('invalid_identity',item);
      const row = item as Record<string,unknown>; const id = str(row.message_id);
      if (!id || (row.chat_id && row.chat_id !== chat)) return skip('invalid_identity',item);
      if (row.deleted === true) {await this.options.deleteMessage?.(sourceId, `feishu://message/${encodeURIComponent(id)}`); return undefined;}
      if(row.sender&& (typeof row.sender!=='object'||Array.isArray(row.sender)))return skip('invalid_identity',item);
      const sender = (row.sender as Record<string,unknown>|undefined) ?? {};
      const senderId = str(sender.open_id ?? sender.openId ?? sender.id);
      const senderType = str(sender.sender_type ?? sender.type);
      const human=(!senderType||senderType==='user')&&senderId.startsWith('ou_');
      const app=senderType==='app'&&senderId.length>0&&senderId.length<=512;
      if(!human&&!app)return undefined;
      // Our own notification cards must not become fresh observations of the world.
      if(app&&(senderId===this.view.app_id||Object.values(this.saved.deliveries).some(item=>item.message===id)||Object.values(this.saved.outboundReceipts??{}).some(item=>item.message===id)))return undefined;
      let text:string|null;
      try{text=messageText(row);}catch{return skip('malformed_body',item);}
      if (text === null) return skip('unsupported_type',item);
      if (!text.trim()) return skip('missing_body',item);
      if (text.length>2_000_000) return skip('body_too_large',item);
      let mention = structuredMention(row, this.saved.openId!);
      let mentionIds = Array.isArray(row.mentions) ? row.mentions.map(item => item&&typeof item==='object'?str((item as Record<string,unknown>).id):'').filter(id => id.startsWith('ou_')).slice(0,50) : [];
      if (human && senderId !== this.saved.openId && mention === 'unknown' && (text.includes('@') || (row.msg_type ?? row.message_type) === 'post')) {
        try {
          const raw = await this.originalMessage(id);
          const original = Array.isArray(raw.items) ? raw.items.map(object).find(item => item.message_id === id) : undefined;
          if (original && (!original.chat_id || original.chat_id === chat)) {for(const key of ['thread_id','parent_id','root_id','upper_message_id'])if(row[key]===undefined&&original[key]!==undefined)row[key]=original[key];mention = structuredMention(original, this.saved.openId!);if(Array.isArray(original.mentions))mentionIds=original.mentions.map(item=>str(object(item).id)).filter(id=>id.startsWith('ou_')).slice(0,50);}
        } catch { this.active!.signal.throwIfAborted(); /* Preserve unknown; rendered @names are not identity evidence. */ }
      }
      // A message you wrote yourself never addresses you.
      if (senderId === this.saved.openId) mention = 'none';
      const rawTime = row.create_time_iso ?? row.create_time;
      const numeric = Number(rawTime);
      const time = Number.isFinite(numeric) ? numeric < 1e12 ? numeric * 1000 : numeric : Date.parse(str(rawTime));
      if (!Number.isFinite(time) || time <= 0 || !Number.isFinite(new Date(time).getTime())) return skip('invalid_time',item);
      resolvedKeys.add(hash(`${chat}:${id}`));
      return { sender_type:human?'user':'app', ...(this.saved.processingConsent?{processing_consent:this.saved.processingConsent}:{}), id: hash(`${sourceId}:${id}:${hash(text)}`), source_id: sourceId, source_kind: 'im', ...(typeof row.message_app_link==='string'&&row.message_app_link.length<=4096&&row.message_app_link.startsWith('https://')?{source_url:row.message_app_link}:{}), message_id: id, ...Object.fromEntries(['thread_id','parent_id','root_id','upper_message_id'].flatMap(key=>{const value=row[key]??(key==='parent_id'?row.reply_to:undefined);return typeof value==='string'&&value.length>0&&value.length<=256?[[key,value]]:[]})), chat_id: chat, ...(this.saved.chatKinds?.[chat]?{chat_type:this.saved.chatKinds[chat]}:{}), ...(this.saved.name&&this.saved.name!=='已登录'?{recipient_name:this.saved.name.slice(0,120)}:{}), recipient_id: this.saved.openId!, sender_name: str(sender.name ?? row.sender_name ?? (senderId === this.saved.openId ? this.saved.name : '')).slice(0, 120), mention_ids: mentionIds, mention, auto_capture: human && mention === 'direct' && time >= Math.max(Date.parse(this.saved.captureFrom?.[chat] ?? this.saved.mentionCaptureSince!), Date.parse(this.saved.consentSince ?? '')), locator: `feishu://message/${encodeURIComponent(id)}`, raw_text: text, observed_at: new Date(time).toISOString(), retention_until: new Date(this.now().getTime() + 30 * 86400_000).toISOString(), sender_id: senderId, account_id: this.saved.account! };

       }));
      const messages:FeishuMessage[]=[];
      for(const result of parsed){if(result.status==='rejected')throw result.reason;if(result.value)messages.push(result.value);}
      if (this.options.ingestBatch) {if (messages.length) await this.options.ingestBatch(messages, this.active!.signal);}
      else for (const message of messages) {if (this.active!.signal.aborted) return {complete: false, unsupported}; await this.options.ingest!(message);}
      this.tally(chat, messages);
      if (this.active!.signal.aborted) return {complete: false, unsupported};
      const issues=this.saved.unsupportedMessageKeys??={};
      for(const key of resolvedKeys)delete issues[key];
      for(const [key,reason] of pageIssues)if(!resolvedKeys.has(key)&&issues[key]===undefined){issues[key]=reason;unsupported++;}
      const issueTotal=Object.keys(issues).length;
      if(issueTotal)this.view.error=`已读取文字消息，${issueTotal} 条消息未提取正文`;
      else delete this.view.error;
      if (data.has_more !== true) {
        cursor.start = new Date(Date.parse(cursor.end) - 60_000).toISOString();
        delete cursor.end; delete cursor.page; cursor.order = 'desc';
        await this.save(); return {complete: true, unsupported};
      }
      const next = str(data.page_token);
      if (!next || next === cursor.page) throw new Error('Invalid Feishu message cursor');
      cursor.page = next; await this.save();
    }
    return {complete: false, unsupported};
  }
  async pause(): Promise<void> {
    this.saved.paused = true; this.view.state = 'paused'; this.active?.abort();
    if(!this.saved.outbound){this.listenerController?.abort(); await this.listener?.catch(() => { /* Cancellation is expected. */ });}
    await this.pending?.catch(() => { /* Cancellation is expected while draining. */ }); await this.save();
  }
  async disconnect(): Promise<void> {
    this.saved.outbound=false;if(this.saved.outboundIdentity){this.saved.outboundIdentity.valid=false;this.saved.outboundIdentity.generation++;}this.view.notification_enabled=false;this.view.notification_ready=false;
    await this.pause(); await this.setProcessingConsent(false); this.saved.connected = false; this.saved.bot = false; this.view.bot_enabled = false; this.view.state = 'disconnected';
    this.deviceCode = undefined; delete this.view.verification_url; await this.save();
    try { await this.stopOwnedBus(); } finally { await this.json(['auth', 'logout', '--json']); }
  }
  async deleteHistory(): Promise<void> {
    if (this.options.bootstrapOnly) throw new Error('Feishu collection unavailable during setup');
    await this.pause();
    const sources = [...this.saved.sources];
    // Persist the new generation before deletion so a crash cannot resume into a fenced source.
    this.saved.generation++; delete this.saved.loginLapsed;
    // Nothing is cached any more: a read pulls its window again.
    this.saved.cursors = {}; this.saved.backfills = {}; delete this.saved.coveredSince; delete this.saved.wantedSince; this.saved.unsupportedMessageKeys = {}; this.saved.outboundReceipts = {}; this.saved.deliveries = {}; this.saved.actions = []; delete this.saved.volume; delete this.saved.lastSync; this.saved.pausedByDelete = true; delete this.view.last_sync; delete this.view.error; await this.save();
    for (const source of sources) {
      await this.options.deleteSource!(source);
      this.saved.sources = this.saved.sources.filter((item) => item !== source); await this.save();
    }
  }
  private callbackReady():boolean{return !this.syncedMode&&!this.unverified&&(!!(this.saved.outbound&&this.saved.outboundIdentity?.valid)||this.saved.bot&&this.saved.connected&&!this.saved.paused);}
  notificationBinding(userScope:string):ChannelBinding|null {
    const identity=this.saved.outboundIdentity;if(!identity)return null;
    return {id:'feishu',provider:'feishu',user_scope:userScope,generation:identity.generation,identity:identity.account,status:identity.valid&&(this.saved.outbound||this.saved.bot)?'ready':'unavailable'};
  }
  async inspectNotificationBinding(binding:ChannelBinding,signal:AbortSignal):Promise<boolean>{
    await this.status(signal);const current=this.notificationBinding(binding.user_scope);
    return !!current&&current.status==='ready'&&current.identity===binding.identity&&current.generation===binding.generation;
  }
  async sendNotificationPart(part:PreparedPart,context:SendContext):Promise<SendOutcome>{
    try{if(!await this.inspectNotificationBinding(context.binding,context.signal))return {kind:'blocked',reason:'binding_changed'};}catch{return {kind:'blocked',reason:'identity_unavailable'};}
    const identity=this.saved.outboundIdentity!;const nonce=hash(context.idempotency_key).slice(0,40);
    const actions=context.notification.feedback.map(action=>({tag:'button',text:{tag:'plain_text',content:action==='open'?'标为已查看':action==='snooze'?'稍后提醒':'忽略'},value:{nonce,proposal_id:context.notification.source.id,action:action==='dismiss'?'ignore':action}}));
    const card={config:{wide_screen_mode:true},header:{title:{tag:'plain_text',content:part.title}},elements:[{tag:'div',text:{tag:'plain_text',content:part.body}},...(actions.length?[{tag:'action',actions}]:[])]};
    if(context.signal.aborted)return {kind:'retryable',definitelyNotAccepted:true};
    try{
      const result=parseFeishuJson(await this.run(['im','+messages-send','--as','bot','--user-id',identity.openId,'--msg-type','interactive','--content',JSON.stringify(card),'--idempotency-key',nonce,'--format','json'],{signal:context.signal}));
      const message=str(result.message_id),chat=str(result.chat_id);if(!message||!chat)return {kind:'unknown',reason:'missing_receipt'};
      this.saved.outboundReceipts??={};this.saved.outboundReceipts[nonce]={proposal:context.notification.source.id,nonce,message,chat,generation:identity.generation,revision:context.notification.revision,occurrence:context.notification.occurrence,feedback:[...context.notification.feedback]};for(const key of Object.keys(this.saved.outboundReceipts).slice(0,-10000))delete this.saved.outboundReceipts[key];await this.save();
      return {kind:'accepted',receipt:{message_id:message,chat_id:chat}};
    }catch{return {kind:'unknown',reason:'feishu_send_uncertain'};}
  }
  async sendReminder(proposal: { id: string; title: string; body: string }): Promise<boolean> {
    if (this.pending || this.closed) return false;
    this.active = new AbortController();
    const task = this.sendReminderNow(proposal);
    const pending = task.then(() => { /* Track completion independently of the send result. */ }); this.pending = pending;
    try { return await task; } finally { await pending.catch(() => { /* Cancellation is expected while draining. */ }); if (this.pending === pending) this.pending = undefined; this.active = undefined; }
  }
  private async sendReminderNow(proposal: { id: string; title: string; body: string }): Promise<boolean> {
    if (!this.saved.bot || !this.saved.connected || this.saved.paused || !this.saved.openId) return false;
    await this.status();
    if (this.view.state !== 'ready' || this.unverified || this.active?.signal.aborted) return false;
    const delivery = this.saved.deliveries[proposal.id] ?? { nonce: randomUUID() };
    if (delivery.message) return true;
    this.saved.deliveries[proposal.id] = delivery; await this.save();
    const card = { config: { wide_screen_mode: true }, header: { title: { tag: 'plain_text', content: proposal.title.slice(0, 150) } }, elements: [
      { tag: 'div', text: { tag: 'plain_text', content: proposal.body.slice(0, 2000) } },
      { tag: 'action', actions: [['open', '在 NearSide 中查看'], ['snooze', '稍后提醒'], ['ignore', '忽略']].map(([action, label]) => ({ tag: 'button', text: { tag: 'plain_text', content: label }, value: { nonce: delivery.nonce, proposal_id: proposal.id, action } })) },
    ] };
    const result = await this.json(['im', '+messages-send', '--as', 'bot', '--user-id', this.saved.openId, '--msg-type', 'interactive', '--content', JSON.stringify(card), '--idempotency-key', delivery.nonce, '--format', 'json']);
    delivery.message = str(result.message_id); delivery.chat = str(result.chat_id);
    if (!delivery.message || !delivery.chat) throw new Error('Missing Feishu delivery receipt');
    await this.save(); return true;
  }
  async consumeActions(): Promise<void> {
    if (this.options.bootstrapOnly) throw new Error('Feishu collection unavailable during setup');
    if (this.listener || this.closed || !this.callbackReady()) return;
    const controller = new AbortController(); this.listenerController = controller;
    this.listenerApp = this.currentApp;
    let callbacks = Promise.resolve(); let queued = 0;
    const task = this.run(['event', 'consume', 'card.action.trigger', '--as', 'bot', '--quiet', '--timeout', '0s', '--max-events', '0'], {
      signal: controller.signal,
      onLine: (line) => {
        if (++queued > 200) { controller.abort(); throw new Error('Feishu callback queue limit'); }
        const event = jsonObject(line);
        callbacks = callbacks.then(async () => { await this.acceptAction(event); }).catch(() => { this.view.error = '飞书操作未保存，请在 NearSide 中处理'; }).finally(() => { queued--; this.publish(); });
      },
    });
    const listener = task.then(() => { /* Process completion only: host callbacks use a separate queue. */ });
    this.listener = listener;
    try {
      await listener;
    } finally {
      if (this.listener === listener) this.listener = undefined;
      if (this.listenerController === controller) this.listenerController = undefined;
    }
  }
  async acceptAction(event: Record<string, unknown>): Promise<boolean> {
    if(this.closed||!this.callbackReady()||event.operator_id!==(this.saved.outbound?this.saved.outboundIdentity?.openId:this.saved.openId)||event.type!=='card.action.trigger')return false;
    const action = jsonObject(str(event.action_value));
    const proposalId = str(action.proposal_id);const outbound=this.saved.outboundReceipts?.[str(action.nonce)];if(outbound&&(outbound.generation!==this.saved.outboundIdentity?.generation||outbound.proposal!==proposalId))return false;const delivery=outbound??this.saved.deliveries[proposalId];const eventId=str(event.event_id);
    if (!delivery || !eventId || this.saved.actions.includes(eventId) || action.nonce !== delivery.nonce || event.message_id !== delivery.message || event.chat_id !== delivery.chat) return false;
    if (action.action !== 'open' && action.action !== 'snooze' && action.action !== 'ignore') return false;
    if(outbound&&(!outbound.revision||!outbound.occurrence||!outbound.feedback?.includes(action.action==='ignore'?'dismiss':action.action)))return false;
    // Host must reuse its feed action ledger; 'open' is navigation, never execution authorization.
    const account = this.saved.account; const generation = this.saved.generation;
    await this.options.onAction!({ proposal_id: proposalId, action: action.action, event_id: eventId,...(outbound?{notification:{revision:outbound.revision!,occurrence:outbound.occurrence!}}:{}) });
    if (!this.closed && this.saved.account === account && this.saved.generation === generation) { this.saved.actions.push(eventId); await this.save(); }
    return true;
  }
  async command(method: string, params: Record<string, unknown> = {}): Promise<FeishuSnapshot> {
    if (!this.view.available && method !== 'feishu.status') throw new Error(this.view.error ?? '飞书 CLI 不可用');
    if (this.options.bootstrapOnly && !['feishu.status', 'feishu.app.start', 'feishu.app.status', 'feishu.app.cancel', 'feishu.app.bind', 'feishu.login', 'feishu.complete'].includes(method)) throw new Error('飞书同步需要运行中的模型服务');
    switch (method) {
      case 'feishu.app.bind':
        if (Object.keys(params).sort().join(',') !== 'app_id,app_secret' || typeof params.app_id !== 'string' || !/^cli_[A-Za-z0-9]{1,128}$/u.test(params.app_id)
          || typeof params.app_secret !== 'string' || !params.app_secret.trim() || params.app_secret.length > 4096 || /[\0\r\n]/u.test(params.app_secret)) throw new Error('Invalid app binding');
        return this.beginAppSetup({app_id: params.app_id, app_secret: params.app_secret});
      case 'feishu.app.start': case 'feishu.app.status': case 'feishu.app.cancel':
        if (Object.keys(params).length) throw new Error('Invalid app setup request');
        return method === 'feishu.app.start' ? this.beginAppSetup() : method === 'feishu.app.cancel' ? this.cancelAppSetup() : this.setupSnapshot();
      case 'feishu.status':
        // Settings pages read the snapshot kept fresh by open() and the sync tick; only an explicit check runs the CLI.
        if (params.cached === true) return this.setupSnapshot();
        try { await this.status(AbortSignal.timeout(this.options.statusTimeoutMs ?? 15_000)); }
        catch {
          // status() throws only when no login is known; a failed check is still a displayable state, not a page error.
          // `unverified` makes the sync tick re-check, and a successful status clears it.
          this.unverified = true; this.view.error = '暂时无法连接飞书，请检查网络后重试'; this.publish();
        }
        return this.setupSnapshot();
      case 'feishu.notification.login': return this.beginLogin(true);
      case 'feishu.notification.configure':
        if(typeof params.enabled!=='boolean')throw Error('invalid_request');await this.status();if(params.enabled&&!this.saved.outboundIdentity?.valid)throw Error('飞书身份未验证');this.saved.outbound=params.enabled;this.view.notification_enabled=params.enabled;if(!this.callbackReady()){this.listenerController?.abort();await this.listener?.catch(()=>{/* caller owns the result */});}await this.save();break;
      case 'feishu.login': return this.beginLogin();
      case 'feishu.complete': case 'feishu.auth.complete': return this.completeLogin();
      case 'feishu.chats': return this.listChats();
      case 'feishu.consent': {
        if(typeof params.consent!=='boolean')throw Error('invalid_request');
        await this.setProcessingConsent(params.consent);break;
      }
      case 'feishu.configure': {
        if (!Array.isArray(params.chat_ids) || !params.chat_ids.every((id) => typeof id === 'string')) throw new Error('Invalid chat selection');
        await this.configure(params.chat_ids, params.consent === true); break;
      }
      // The user asked: pulls chats taken for on-demand reads too.
      case 'feishu.sync': await this.sync(true); break;
      case 'feishu.pause': await this.pause(); break;
      case 'feishu.resume': await this.status(); if (this.view.state === 'unauthorized' || !this.saved.connected) throw new Error('请先重新连接飞书'); this.saved.paused = false; delete this.saved.pausedByDelete; this.view.state = 'ready'; await this.save(); break;
      case 'feishu.disconnect': await this.disconnect(); break;
      case 'feishu.delete': await this.deleteHistory(); break;
      case 'feishu.bot.configure':
        if (typeof params.enabled !== 'boolean' || !this.saved.connected) throw new Error('请先连接飞书');
        this.saved.bot = params.enabled; this.view.bot_enabled = this.saved.bot;
        if (!this.saved.bot) { this.listenerController?.abort(); await this.listener?.catch(() => { /* Delivery disabled. */ }); }
        await this.save(); break;
      default: throw new Error('Unsupported Feishu operation');
    }
    this.startListener();
    this.publish();
    return this.snapshot();
  }
}
