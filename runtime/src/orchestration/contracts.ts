import {z} from 'zod'

/** Phase 0 contract: shared by runtime, desktop UI and fixtures. Keep it free of organisation-specific data. */

export const acpBackendIdSchema = z.string().min(1).max(64).regex(/^[a-z0-9][a-z0-9._-]*$/u)

/** A workspace binds a GitHub repo to a local directory and one ACP backend. `repo` is null only for legacy records, shown as incomplete. `directory_label` is a `~`-abbreviated display path; absolute paths never leave the host. */
export const orchWorkspaceSchema = z.object({
  workspace_id: z.string().min(1).max(128),
  name: z.string().min(1).max(80),
  repo: z.object({owner: z.string().min(1).max(100), name: z.string().min(1).max(100), url: z.string().url().max(300)}).strict().nullable(),
  directory_label: z.string().max(120),
  backend: acpBackendIdSchema,
  default_branch: z.string().max(120).nullable(),
  busy_worker_id: z.string().min(1).max(128).nullable(),
  feishu_chat_ids: z.array(z.string().min(1).max(128)).max(50).optional(),
}).strict()
export type OrchWorkspace = z.infer<typeof orchWorkspaceSchema>

export const sourceKindSchema = z.enum(['github', 'feishu', 'agent'])
export type SourceKind = z.infer<typeof sourceKindSchema>

/** Legacy observe remains a dry run. Actual execution requires selecting auto. */
export const policyModeSchema = z.enum(['off', 'suggest', 'observe', 'auto'])
export const orchPolicySchema = z.object({
  source: sourceKindSchema,
  mode: policyModeSchema,
  daily_budget: z.number().int().min(0).max(500),
  allowed_actions: z.array(z.enum(['analyze', 'draft'])).max(2),
}).strict()
export type OrchPolicy = z.infer<typeof orchPolicySchema>

/** Authorisation record: immutable once created, bound to the card revision the user saw. */
export const mandateSchema = z.object({
  mandate_id: z.string().min(1).max(128),
  strength: z.enum(['explicit', 'inferred']),
  card_id: z.string().min(1).max(128),
  card_revision: z.string().min(1).max(128),
  policy_version: z.number().int().nonnegative(),
  scope: z.object({workspace_id: z.string().min(1).max(128).nullable(), actions: z.array(z.enum(['analyze', 'draft'])).max(2)}).strict(),
  created_at: z.string().datetime(),
}).strict()
export type Mandate = z.infer<typeof mandateSchema>

export const workerStateSchema = z.enum(['queued', 'working', 'waiting', 'ready', 'blocked', 'failed', 'cancelled', 'unknown'])
export type WorkerState = z.infer<typeof workerStateSchema>

/** Worker-to-Router report. Waiting on a person must use `attention`, never free text. */
export const workerReportSchema = z.object({
  report_id: z.string().min(1).max(128),
  state: z.enum(['progress', 'waiting', 'ready', 'blocked', 'failed', 'dropped']),
  summary: z.string().max(600),
  attention: z.object({kind: z.enum(['approval', 'question']), prompt: z.string().max(400)}).strict().nullable(),
  evidence_refs: z.array(z.string().max(512)).max(16),
  at: z.string().datetime(),
}).strict()
export type WorkerReport = z.infer<typeof workerReportSchema>

export const workerThreadItemSchema = z.discriminatedUnion('kind', [
  z.object({kind: z.literal('notice'), code: z.literal('corrupt_record'), at: z.string().datetime()}).strict(),
  z.object({kind: z.literal('message'), role: z.enum(['agent', 'user', 'router']), text: z.string().max(8000), at: z.string().datetime()}).strict(),
  z.object({kind: z.literal('tool'), call_id: z.string().max(128).optional(), title: z.string().max(200), status: z.enum(['running', 'done', 'failed']), at: z.string().datetime()}).strict(),
  z.object({kind: z.literal('permission'), request_id: z.string().max(128), summary: z.string().max(2000), decision: z.enum(['pending', 'allowed', 'denied', 'expired']), at: z.string().datetime()}).strict(),
  z.object({kind: z.literal('report'), report: workerReportSchema}).strict(),
])
export type WorkerThreadItem = z.infer<typeof workerThreadItemSchema>

export const workerViewSchema = z.object({
  worker_id: z.string().min(1).max(128),
  task_id: z.string().min(1).max(128).nullable(),
  workspace_id: z.string().min(1).max(128).nullable(),
  workspace_name: z.string().max(80),
  backend: acpBackendIdSchema,
  title: z.string().max(160),
  state: workerStateSchema,
  controller: z.enum(['router', 'user']),
  origin: z.object({source: sourceKindSchema.or(z.literal('user')), card_id: z.string().max(128).nullable()}).strict(),
  started_at: z.string().datetime(),
  updated_at: z.string().datetime(),
  last_report: workerReportSchema.nullable(),
}).strict()
export type WorkerView = z.infer<typeof workerViewSchema>

/** Extra fields carried on timeline cards produced by plugin sources. */
export const cardSourceSchema = z.object({
  source_kind: sourceKindSchema,
  source_ref: z.string().min(1).max(512),
  dedupe_key: z.string().min(1).max(512),
  revision: z.string().min(1).max(128),
  workspace_id: z.string().max(128).nullable(),
  /** Feishu conversation the card came from (plain text name from the followed-chat config; never a user identity). */
  chat_id: z.string().max(128).nullable().optional(),
  chat_name: z.string().max(120).nullable().optional(),
  sender_name: z.string().max(120).optional(),
  latest_worker: z.object({
    worker_id: z.string().min(1).max(128), state: workerStateSchema,
    started_at: z.string().datetime(), updated_at: z.string().datetime(),
  }).strict().optional(),
  disposition: z.enum(['suggest', 'would_auto_run', 'running', 'done', 'failed', 'cancelled', 'dismissed', 'expired']),
  observe_note: z.string().max(240).nullable(),
  actions: z.array(z.enum(['run', 'steps', 'dismiss'])).max(3),
}).strict()
export type CardSource = z.infer<typeof cardSourceSchema>

/** A timeline-style card produced by a plugin source. Shape mirrors the timeline brief card (why_now / facts / next_steps / sources). */
export const orchCardSchema = z.object({
  id: z.string().min(1).max(128),
  title: z.string().min(1).max(120),
  why_now: z.string().max(240),
  facts: z.array(z.string().max(240)).max(6),
  next_steps: z.array(z.string().max(240)).max(5),
  links: z.array(z.object({label: z.string().max(80), url: z.string().url().max(500)}).strict()).max(4),
  steps_text: z.string().max(4000).nullable(),
  worker_id: z.string().min(1).max(128).nullable(),
  created_at: z.string().datetime(),
  updated_at: z.string().datetime(),
  source: cardSourceSchema,
}).strict()
export type OrchCard = z.infer<typeof orchCardSchema>

export const COPY = {run: '交给 NearSide 执行', steps: '给我行动步骤'} as const

/** Plugin manifest: declarative, built in, never loads third-party code. */
export const pluginManifestSchema = z.object({
  id: z.string().regex(/^[a-z][a-z0-9-]{1,30}$/u),
  title: z.string().min(1).max(20),
  icon: z.string().min(1).max(40),
  tab: z.object({id: z.string().regex(/^[a-z][a-z0-9-]{1,30}$/u), label: z.string().min(1).max(8)}).strict().nullable(),
  event_sources: z.array(sourceKindSchema).max(4),
  needs_setup: z.boolean(),
}).strict()
export type PluginManifest = z.infer<typeof pluginManifestSchema>

export const BUILTIN_PLUGINS: readonly PluginManifest[] = [
  {id: 'feishu-work', title: '飞书工作', icon: 'message-square', tab: {id: 'feishu-work', label: '飞书工作'}, event_sources: ['feishu'], needs_setup: true},
  {id: 'github', title: 'GitHub', icon: 'git-pull-request', tab: null, event_sources: ['github'], needs_setup: true},
  {id: 'agents', title: '智能体', icon: 'bot', tab: {id: 'agents', label: '智能体'}, event_sources: [], needs_setup: false},
]

export const feishuChatChoiceSchema = z.object({
  chat_id: z.string().min(1).max(128),
  name: z.string().max(120),
  kind: z.enum(['group', 'p2p', 'unknown']),
  last_active: z.string().datetime().nullable(),
  selected: z.boolean(),
}).strict()
export type FeishuChatChoice = z.infer<typeof feishuChatChoiceSchema>

export const orchSnapshotSchema = z.object({
  revision: z.number().int().nonnegative(),
  plugins: z.array(pluginManifestSchema),
  workspaces: z.array(orchWorkspaceSchema),
  workers: z.array(workerViewSchema).max(160),
  policies: z.array(orchPolicySchema),
  cards: z.array(orchCardSchema).max(200),
  github: z.object({
    state: z.enum(['disconnected', 'ready', 'error']),
    login: z.string().max(100).nullable(),
    bound_repos: z.array(z.string().max(220)).max(50),
    last_poll_at: z.string().datetime().nullable(),
    error: z.string().max(200).nullable(),
  }).strict(),
  feishu: z.object({
    state: z.enum(['needs_setup', 'ready', 'paused', 'error']),
    chats: z.array(feishuChatChoiceSchema).max(500),
    last_event_at: z.string().datetime().nullable(),
    last_sync_at: z.string().datetime().nullable().optional(),
    error: z.string().max(200).nullable(),
  }).strict(),
}).strict()
export type OrchSnapshot = z.infer<typeof orchSnapshotSchema>

/** The snapshot before the service opens, or where it is unavailable. */
export function emptyOrchestration():OrchSnapshot {
  return {revision:0,plugins:[],workspaces:[],workers:[],policies:[],cards:[],github:{state:'disconnected',login:null,bound_repos:[],last_poll_at:null,error:null},feishu:{state:'needs_setup',chats:[],last_event_at:null,error:null}}
}
