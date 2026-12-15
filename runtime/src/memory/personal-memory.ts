import type {DigestValue,WindowQuery,WindowResult} from '../memory-substrate/message-window.js'
import type {DiaryEntry,DiaryStatus} from '../memory-substrate/diary.js'
import type {TimelineInput} from '../personal-agent/timeline-brief.js'
import type {ExplicitMemoryTurn,ExplicitMemoryArguments,ExplicitMemoryLookup,ExplicitMemoryReceipt,ExplicitMemoryPage} from './explicit-memory.js'
import type {UnderstandingProducts,ProductGenerationContext} from '../personal-agent/understanding-products.js'
import type {ProcessingRequest} from '../memory-substrate/source-processing.js'
import type {SourceFilter,SourceRecallResult} from './source-retrieval.js'
import type {ProfileCompactionStats,ProfileDraft,ProfileObservation,ProfileObservationResult,ProfileInput,ProfileGenerator} from '../personal-agent/profile-warmup.js'
import type {EvaluatedCandidate} from '../understanding/candidates.js'
import type {ResolvedLifeCandidate} from '../memory-substrate/resolution.js'
import type {LifeBackend} from '../personal-agent/life.js'
import type {ProcessingGrant} from '../memory-substrate/source-state.js'
import type {MemoryCapabilities, MemoryObservation, MemoryEntry, MemoryListOptions, MemoryPage, MemorySourceRef, MemoryVersion} from './entry.js'
export * from './entry.js'
import type {MemoryInspection, MemoryInspectionQuery} from './personal-memory-inspection.js'

/** NearSide's durable personal-memory boundary. No provider types or execution authority. */
export type PersonalMemoryRecallScope = 'recent' | 'any'

export interface PersonalMemoryPurgeResult {status:'complete'|'incomplete';operation_id:string;removed_entries:number;removed_evidence:number;removed_entry_ids?:string[];removed_evidence_ids?:string[];index_evidence_ids?:string[];backup_cleanup:{status:'complete'|'incomplete';unresolved:string[]}}

export interface PersonalMemoryRecallHit {
  readonly memory_scope?: 'user'|'general'
  /** Fixed engine-record expiry; response style only, never renewed by recall. */
  readonly expiresAt?: string
  readonly revision?: MemoryVersion
  readonly memoryId: string
  readonly text: string
  /** Empty when a backend cannot provide provenance; never invent evidence references. */
  readonly evidenceIds: readonly string[]
  readonly kind?: 'fact' | 'experience' | 'trait'
  readonly subject?: string
  readonly attributedTo?: string
  readonly attribute?: string
  readonly emotion?: string
  readonly occurredAt?: string | null
  readonly recordedAt?: string
  /** Backend-local relevance, not confidence or a score comparable across providers. */
  readonly score?: number
}

export interface PersonalMemoryRecallResult {
  readonly source: 'personal'
  /** ok requires at least one hit in either group; empty requires both groups empty. */
  readonly state: 'ok' | 'empty'
  readonly scope: PersonalMemoryRecallScope
  readonly hits: readonly PersonalMemoryRecallHit[]
  /** Optional response-adaptation context, separate from factual recall. */
  readonly contextHits?: readonly PersonalMemoryRecallHit[]
  readonly degraded: boolean
}

export interface PersonalMemoryRememberTurn {
  /** Host-confirmed text input; raw ASR and imported messages omit this. */
  readonly confirmed?: boolean
  /** Host-issued idempotency key; repeated admission must not duplicate the source. */
  readonly sourceId: string
  readonly sessionId: string
  readonly sequence: number
  readonly text: string
  readonly occurredAt: string | null
  /** Exact already-delivered assistant text that immediately preceded this turn, if known. */
  readonly previousAssistantReply?: string
}

/** A stable, user-owned reply preference suitable for synchronous response adjustment. */
export interface PersonalMemoryReplyPreference {
  readonly id: string
  readonly text: string
  /** Stable source ids only. A provider must not expose raw evidence here. */
  readonly evidenceIds: readonly string[]
}

/**
 * A bounded cached snapshot. Its revision is provider-local and only orders snapshots from this
 * resource instance; callers must not compare it across providers or identities.
 */
export interface PersonalMemoryResponseAdaptation {
  readonly explicitUserContext?: string
  /** The user's own role/tone description, already authorized for this consumer; background only, never authority. */
  readonly soulRole?: string
  /** Authorized, bounded derived understanding; reference data only, never action authority. */
  readonly memoryContext?: {readonly text: string; readonly voice: string}
  readonly revision: number
  readonly replyPreferences: readonly PersonalMemoryReplyPreference[]
}

export interface PersonalMemoryAdmissionReceipt {
  readonly sourceId: string
  /** Stored means recoverable across restart, not extracted or immediately searchable.
   * Deleted means a tombstone prevented re-admission of this source. */
  readonly state: 'stored' | 'deleted'
}

export interface PersonalMemoryRecallPort {
  readonly maxRecallLimit?: number
  readonly recallEngine?: 'ledger' | 'mem0' | 'voicemem' | 'remote' | 'knowledge'
  recall(query: string, options?: {
    /** Recent is a bounded candidate window; any searches the full authorized namespace. */
    readonly scope?: PersonalMemoryRecallScope
    /** Host-only automatic projection; never a model tool argument. Defaults to explicit/all. */
    readonly userOnly?: boolean
    /** Maximum hits per result group; adapters own relevance filtering. */
    readonly limit?: number
    readonly signal?: AbortSignal
  }): Promise<PersonalMemoryRecallResult>
}

/** Identity and personal namespace are fixed by the host at construction, never by the model. */
/** The names only shape how the diary addresses people; they are never facts. */
/** `personaStyle` is the Host persona's style; once present it replaces the role stored in memory everywhere. */
export interface DiarySettings {enabled:boolean;timezone:string;assistantName?:string;userName?:string;personaStyle?:string;personaStrength?:'off'|'light'|'standard'}
/** What came out of this memory must be marked non-product: a backend other than the NearSide ledger supplied it. */
export const nonProductMemory=(memory:PersonalMemoryResource|undefined):boolean=>memory!==undefined&&memory.productSurfaces!==true&&memory.spaceOnly!==true
export interface PersonalMemoryResource extends PersonalMemoryRecallPort {
  /** Host-configured internal style channel, independent of the factual recall engine. */
  readonly supportsResponseStyle?: boolean
  /** In-memory ledger mutation fence; compare only within this resource instance. */
  readonly recallAuthorityRevision?: () => number
  /** The Space actions of the local ledger (devices page, hub binding); present whenever that ledger runs, memory models or not. */
  readonly space?: (input: Readonly<Record<string, unknown>>) => Promise<Record<string, unknown>>
  /** Only the NearSide ledger supplies memory to proactive/product surfaces. */
  readonly productSurfaces?: true
  /** The ledger runs only to carry the Space (no memory models): it recalls nothing, so it is no other memory backend. */
  readonly spaceOnly?: true
  readonly beginExplicitTurn?: (turn:ExplicitMemoryTurn)=>Promise<ExplicitMemoryTurn>
  readonly writeExplicit?: (turn:ExplicitMemoryTurn,requestId:string,args:ExplicitMemoryArguments,consumer:string)=>Promise<ExplicitMemoryReceipt>
  readonly lookupExplicit?: (query:ExplicitMemoryLookup,consumer:string)=>Promise<ExplicitMemoryPage>
  readonly recallSources?: (query:string,options:{consumer:string;scope:'recent'|'any';limit:number;filter?:SourceFilter;signal?:AbortSignal})=>Promise<SourceRecallResult>
  /** Internal built-in maintenance port; identity and provider are supplied by the host. */
  readonly sourceProcessingLlm?: ()=>{baseUrl:string;apiKey:string;model:string}|undefined
  /** One call per batch: observations for the next compaction plus new profile entry candidates (given the existing profile). */
  readonly sourceProcessingObserve?: (entries:readonly ProfileInput[],signal:AbortSignal,authorize:()=>Promise<void>,modelCall?:(maxTokens:number)=>Promise<void>,existing?:ProfileDraft|null)=>Promise<ProfileObservationResult>
  /** One compaction call over the stored profile; the draft carries the compaction counts in `stats`. */
  readonly sourceProcessingProfile?: (entries:readonly ProfileInput[],signal:AbortSignal,authorize:()=>Promise<void>,modelCall?:(maxTokens:number)=>Promise<void>,observations?:readonly ProfileObservation[],previous?:ProfileDraft|null)=>Promise<Awaited<ReturnType<ProfileGenerator>>&{stats?:ProfileCompactionStats}>
  /** One-time move of a legacy hand-written self-introduction into an ordinary user-statement input; idempotent, true when added. */
  readonly migrateProfileStatement?: (about:string,version:number)=>Promise<boolean>
  readonly sourceProcessingTodoContext?:()=>Promise<{todos:ProductGenerationContext['todos'];authorize:()=>Promise<void>}>
  readonly sourceProcessingProducts?: (entries:readonly ProfileInput[],context:ProductGenerationContext,signal:AbortSignal,authorize:()=>Promise<void>,modelCall?:(maxTokens:number)=>Promise<void>)=>Promise<UnderstandingProducts>
  readonly sourceProcessingConsumer?: ()=>string
  readonly sourceProcessing?: (request:ProcessingRequest)=>Promise<unknown>
  readonly profileSources?: (ids?:readonly string[]) => Promise<ProfileInput[]>
  readonly resolveLifeCandidate?: (row:EvaluatedCandidate,signal:AbortSignal,guard:()=>void)=>Promise<ResolvedLifeCandidate>
  readonly lifeBackend?: () => LifeBackend
  readonly timelineEvidence?: (retainedIds?:readonly string[])=>Promise<TimelineInput[]>
  /** Connected messages in a time window that every listed recipient may read, oldest first. */
  readonly messageWindow?: (query:WindowQuery)=>Promise<WindowResult>
  /** Cached batch digests still readable by every recipient; stale ones are left out. */
  readonly messageDigests?: (keys:readonly string[],providers:readonly string[])=>Promise<Record<string,DigestValue>>
  readonly storeMessageDigest?: (key:string,value:DigestValue)=>Promise<void>
  /** Records one page of digests under a single id, returned; a page is cited by that id. */
  readonly storeDigestSet?: (keys:readonly string[])=>Promise<string>
  /** Whether every listed page still has every digest, each readable by every recipient. */
  readonly digestSetsValid?: (sets:readonly string[],providers:readonly string[])=>Promise<boolean>
  /** Of the given message evidence ids, those that no longer exist (not merely unauthorized or paused). */
  readonly timelineRetired?: (ids:readonly string[])=>Promise<string[]>
  readonly dailyBriefEvidence?: (input:{localDate:string;timezone:string;signal?:AbortSignal})=>Promise<{evidence_id:string;locator:string;text:string;source_kind:string;observed_at:string;trust:'untrusted_external'}[]>
  readonly readEvidence?: (id:string) => Promise<{evidence_id:string;locator:string;text:string;source_kind:string;observed_at:string;trust:'untrusted_external'}|null>
  readonly canProcessEvidence?: (id:string,purpose:'extraction'|'embedding')=>Promise<boolean>
  readonly canProcessEvidenceMany?: (ids:readonly string[],purpose:'extraction'|'embedding')=>Promise<string[]>
  readonly requiresConversationConsumer?: boolean
  readonly canReadConversationEvidence?: (id:string,consumer:string)=>Promise<boolean>
  readonly processingStamp?: (ids:string[])=>Promise<string|null>
  readonly processingGrant?: (consent:boolean,revision?:number,scopeRevision?:number)=>ProcessingGrant
  readonly feishuProcessingConsent?: (mode:'suspend'|'reconcile'|'apply'|'activate'|'rescope',sources:string[],grant:ProcessingGrant,pending?:boolean,options?:{removed?:string[];fit?:boolean})=>Promise<ProcessingGrant>
  readonly setProcessingConsent?: (sourceId:string,grant:ProcessingGrant)=>Promise<void>
  readonly receiveSpaceSourceInput?: (scope:{space:string;sender:string;opId:string},input:unknown)=>Promise<unknown>
  readonly receiveSpaceSourceInputs?: (scope:{space:string;sender:string},items:readonly {opId:string;input:unknown}[])=>Promise<{op_id:string;result?:unknown;error?:string}[]>
  readonly forgetSpaceSourceSender?: (scope:{space:string;sender:string})=>Promise<number>
  /** Where cited evidence lives on another device: a member phone's evidence id, a Feishu message id. Other ids are absent. */
  readonly spaceSourceRefs?: (ids:readonly string[])=>Promise<{phone:Record<string,string>;feishu:Record<string,string>}>
  readonly recordEvidence?: (input:{sourceId:string;locator:string;text:string;observedAt:string;kind:'file'|'im';embeddingConsent:boolean;processingConsent?:ProcessingGrant}) => Promise<{evidence_id:string}>
  readonly recordEvidenceBatch?: (inputs:readonly {sourceId:string;locator:string;text:string;observedAt:string;kind:'file'|'im';embeddingConsent:boolean;processingConsent?:ProcessingGrant}[]) => Promise<{evidence_id:string}[]>
  readonly evidenceFor?: (id:string,revision:MemoryVersion) => Promise<readonly {id:string;source_kind:string;locator:string;text:string;observed_at:string}[]>
  readonly reextract?: (id:string) => Promise<void>
  /** Undoes the one-time expiry of automatic memories that came only from Feishu or mail (12-13 option A). */
  readonly restoreExternal?: () => Promise<number>
  readonly observeSource?: (input:MemoryObservation) => Promise<MemoryEntry|null>
  readonly capabilities?: () => MemoryCapabilities
  readonly list?: (options?: MemoryListOptions) => Promise<MemoryPage>
  /** Fresh lookup in input order, including null for missing ids. Shares get authorization semantics. */
  readonly getMany?: (ids: readonly string[]) => Promise<(MemoryEntry | null)[]>
  readonly get?: (id: string) => Promise<MemoryEntry | null>
  readonly correct?: (id: string, expectedVersion: MemoryVersion, content: string, userSource: MemorySourceRef) => Promise<{previous: MemoryEntry; entry: MemoryEntry}>
  readonly forgetEntry?: (id: string, expectedVersion: MemoryVersion) => Promise<MemoryEntry>
  /** Explicit local-user erasure only; never expose this operation as a model tool. */
  /** Role text the user wrote for the agent; the card reads it regardless of model-provider authorization. */
  readonly soulState?: ()=>Promise<{role:string;version:number;updated_at:string|null;reply_style:string|null}>
  readonly configureDiary?: (settings:DiarySettings)=>void
  readonly diaryStatus?: ()=>DiaryStatus|null
  readonly diaries?: (before?:string)=>Promise<DiaryEntry[]>
  readonly setSoul?: (role:string,expectedVersion:number|undefined,requestId:string)=>Promise<{role:string;version:number;updated_at:string|null;reply_style:string|null}>
  readonly purgeEntry?: (id:string,version:MemoryVersion,requestId:string)=>Promise<PersonalMemoryPurgeResult>
  readonly completePurgeIndex?: (id:string,operationId:string)=>Promise<PersonalMemoryPurgeResult>
  readonly pendingPurges?: ()=>Promise<(PersonalMemoryPurgeResult & {entry_id:string;expected_revision:number})[]>
  readonly forgetSource?: (ref: string) => Promise<void>
  /** Delete a batch of source refs and refresh the derived memory view once. */
  readonly forgetSources?: (refs: readonly string[]) => Promise<void>
  /** Read-only host inspection; never exposed as an LLM tool. */
  readonly inspect?: (query: MemoryInspectionQuery) => Promise<MemoryInspection>
  open(options?:{deferBackground?:boolean}): Promise<void>
  readonly startBackgroundWork?: () => void
  close(): Promise<void>
  /** Absent for read-only providers. Resolve only after durable admission, or reject. */
  readonly remember?: (turn: PersonalMemoryRememberTurn) => Promise<PersonalMemoryAdmissionReceipt>
  /** Optional explicit deletion; backend must durably tombstone before resolving. */
  readonly forget?: (sourceId: string) => Promise<PersonalMemoryAdmissionReceipt>
  /**
   * Optional synchronous cached capability for automatic reply adjustment. It never performs a
   * recall, model call, or authority-bearing operation. Available only after a successful open;
   * unavailable resources throw rather than exposing a prior identity's cached context.
   */
  readonly responseAdaptation?: () => PersonalMemoryResponseAdaptation
  /** Revalidate current revisions and grants for the actual destination before sending memory. */
  readonly prepareResponseAdaptation?: (consumer:string,signal?:AbortSignal)=>Promise<PersonalMemoryResponseAdaptation>
}

export class PersonalMemoryError extends Error {
  constructor(readonly state: 'unavailable' | 'error') {
    super(`personal_memory_${state}`)
    this.name = 'PersonalMemoryError'
  }
}
