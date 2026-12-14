import {ORCHESTRATION_METHODS} from '../orchestration/methods.js';
import {personaSettingsSchema,type PersonaSettings} from '../persona/persona.js';
import { z } from 'zod';
import {scheduleReferenceSchema,type ScheduleReference} from './schedule-reference.js';
import {SCHEDULE_METHODS} from '../core/schedule-tools.js';
export const versionSchema = z.union([z.number().int().nonnegative(), z.string().min(1).max(128)]);
/** One pooled discovery window may surface a few unrelated matters, never a flood. */
export const MAX_PROPOSALS_PER_DISCOVERY = 3
/** Strong news matches get their own small daily allowance, so a busy news day never crowds out briefs and suggestions. Every news delivery counts, one arriving with a digest slot's group included; news that only stays on the Days feed does not. */
export const NEWS_DAILY_CAP = 2
/** News stops being worth an interruption a day after it was published, however long it waited for quiet hours. */
export const NEWS_MAX_AGE_MS = 24 * 3600_000
export const proposalSchema = z.object({ kind: z.enum(['notify', 'question']), summary: z.string().trim().min(1).max(200), why_now: z.string().max(200), evidence_refs: z.array(z.string().min(1).max(512)).max(16), memory_refs: z.array(z.object({ entry_id: z.string().min(1).max(256), version: versionSchema }).strict()).max(16), timing: z.enum(['now', 'digest', 'feed']).optional() }).strict().refine(p => p.evidence_refs.length + p.memory_refs.length > 0);
export type Proposal = z.infer<typeof proposalSchema>;
export const personalCommandSchema = z.object({ type: z.literal('personal.command'), request_id: z.string().min(1).max(128), method: z.enum(['space.models.status','space.models.configure','workspaces.list','workspaces.create','conversations.mode','settings.local_tool_approval','plans.get','plans.edit','plans.delegate','build.start','build.begin','build.computer_use','build.stop','build.resume','build.details','build.approve','artifacts.list','artifacts.preview','artifacts.open','voice_messages.audio',...SCHEDULE_METHODS,...ORCHESTRATION_METHODS,'identity.configure','soul.set','persona.apply','persona.configure','persona.avatar.set','persona.avatar.get','persona.draft','conversations.start','notifications.configure','notifications.retry','notifications.status','feishu.notification.login','feishu.notification.configure','timeline.refresh','timeline.dismiss','context.dismiss','context.adopt','context.refresh','context.undo','profile.refresh','profile.history','profile.suppress','profile.about','presentation.set','presentation.seen','projects.correct','understanding.adopt','understanding.dismiss','understanding.start','understanding.action','life.mutate','news.convert','news.configure','news.action','news.refresh','news.state','conversations.targets','conversations.target','conversations.read','conversations.create','conversations.select','conversations.open_work','conversations.clear','conversations.confirm','conversations.open_feed','conversations.discuss','conversations.voice','state', 'feed.action', 'proactive.arbitration.reset','owner_gate.run_here', 'memory.diaries', 'memory.list', 'memory.evidence', 'memory.correct', 'memory.forget', 'memory.purge', 'memory.reextract', 'memory.restore_external', 'discovery.configure', 'sources.add', 'sources.authorize_computer', 'sources.consent', 'sources.pause', 'sources.resume', 'sources.disconnect', 'sources.delete', 'sources.sync', 'connector.github_connect','connector.mail_status', 'connector.mail_access', 'connector.mail_connect', 'connector.local_status', 'connector.local_access', 'connector.local_connect', 'connector.status', 'connector.link', 'connector.complete', 'connector.configure', 'connector.consent', 'connector.scopes', 'connector.sync', 'connector.pause', 'connector.resume', 'connector.disconnect', 'connector.delete', 'feishu.status', 'feishu.app.start', 'feishu.app.status', 'feishu.app.cancel', 'feishu.app.bind', 'feishu.login', 'feishu.complete', 'feishu.chats', 'feishu.configure', 'feishu.consent', 'feishu.sync','feishu.sync.configure', 'feishu.pause', 'feishu.resume', 'feishu.disconnect', 'feishu.delete', 'feishu.bot.configure','tasks.list','tasks.get','tasks.delegate','tasks.control','tasks.input','tasks.cancel','tasks.continue','tasks.reconcile','tasks.complete_todo','conversations.approve']), params: z.record(z.string(), z.unknown()).default({}) }).strict();
export const discussionReferenceSchema=z.discriminatedUnion('kind',[
    z.object({kind:z.literal('timeline'),interaction:z.enum(['discuss','draft']).optional(),id:z.string().min(1).max(128),version:z.string().min(1).max(128)}).strict(),
    z.object({kind:z.literal('todo'),id:z.string().min(1).max(512),version:z.number().int().nonnegative()}).strict(),
    z.object({kind:z.literal('goal'),id:z.string().min(1).max(512),version:z.number().int().nonnegative()}).strict(),
    z.object({kind:z.literal('news'),id:z.string().min(1).max(512),content_hash:z.string().min(1).max(256)}).strict(),
    z.object({kind:z.literal('feed'),id:z.string().min(1).max(128),updated_at:z.string().datetime()}).strict(),
]);
export type DiscussionReference=z.infer<typeof discussionReferenceSchema>;
export const preparedContentSchema=z.object({trust:z.literal('untrusted_external'),text:z.string().trim().min(1).max(12000),evidence_refs:z.array(z.string().min(1).max(512)).max(16)}).strict();
export type PreparedContent=z.infer<typeof preparedContentSchema>;
/** A proposed goal shown in chat:main; `revision` binds the user's click to what the card displayed. */
export const goalProposalSchema=z.object({title:z.string().trim().min(1).max(80),success_criteria:z.string().max(400),cadence:z.enum(['daily','progress']),topic_key:z.string().min(1).max(64),revision:z.string().min(1).max(64),evidence_refs:z.array(z.string().min(1).max(300)).min(1).max(4)}).strict();
export type GoalProposal=z.infer<typeof goalProposalSchema>;
/** One goal check-in summary in chat:main: a line per goal, `recalled` quoting that goal's own progress record or the user's words. */
export const goalCheckinSchema=z.object({local_date:z.string().date(),items:z.array(z.object({goal_id:z.string().min(1).max(512),goal_version:z.number().int().positive(),text:z.string().trim().min(1).max(200),recalled:z.string().trim().min(2).max(160).nullable()}).strict()).min(1).max(5)}).strict();
export type GoalCheckin=z.infer<typeof goalCheckinSchema>;
export const deadlineTodoRefSchema=z.object({todo_id:z.string().min(1).max(256),version:z.number().int().nonnegative(),due:z.string().date(),status:z.enum(['open','doing','waiting']),state:z.enum(['due_today','overdue'])}).strict();
export type DeadlineTodoRef=z.infer<typeof deadlineTodoRefSchema>;
export const timelineCardRefSchema=z.object({id:z.string().min(1).max(512),said_key:z.string().min(1).max(128),version:z.string().min(1).max(128)}).strict();
export type TimelineCardRef=z.infer<typeof timelineCardRefSchema>;
/** How a gated feed item reaches the user, decided once when it first could notify: `now` interrupts, `digest` waits for the next digest slot, `feed` only stays on the Days feed. */
export const arbitrationSchema=z.object({tier:z.enum(['now','digest','feed']),reason:z.enum(['snooze','brief','user_cadence','covered','news_default','model','default','feedback_downgrade']),decided_at:z.string().datetime(),group:z.string().min(1).max(128).optional(),covered_by:z.string().min(1).max(128).optional(),said_at:z.string().datetime().optional(),dismissed_at:z.string().datetime().optional()}).strict();
export type Arbitration=z.infer<typeof arbitrationSchema>;
export type ArbitrationTier=Arbitration['tier'];
/** `covered`: for a brief, the ids of the timeline cards and due todos it was given (`daily.timeline_cards` / `daily.due_todos`) that its text speaks of. */
export interface PreparedMaterial {prepared:PreparedContent;action_label:string;memory_refs:Proposal['memory_refs'];covered?:{timeline_cards:string[];due_todos:string[]}|undefined}
export interface FeedItem {
    /** Non-product task prose cannot become product context, even after a backend change. */
    memory_origin?:'non_product'|undefined;
    /** Durable producer identity; task_ref may instead identify a work result or revision. */
    task_id?:string|undefined;
    schedule_ref?:ScheduleReference|undefined;
    goal_proposal?:GoalProposal|undefined;
    goal_checkin?:GoalCheckin|undefined;
    /** The todos a deadline triage or a brief names, as they were when it was written; any one no longer open, doing or waiting, gone or with another due date voids it. */
    deadline_todos?:DeadlineTodoRef[]|undefined;
    /** The timeline cards a brief speaks of, each with its state key and version (covering its text and evidence) when written; any one gone, no longer current, in another state or rewritten voids it. */
    timeline_cards?:TimelineCardRef[]|undefined;
    prepared?:PreparedContent|undefined;
    action_label?:string|undefined;
    /** The producer's own tier hint (Discovery's `timing`); arbitration may still lower it. */
    timing?:ArbitrationTier|undefined;
    /** Admitted `now` from evidence addressed to the user; the daily allowance does not hold it back. */
    addressed?:true|undefined;
    /** Set once by arbitration and never re-decided; `group` is the digest slot key that released it (its own message carries it), `covered_by` the id of the group member whose message says its matter (cleared with `group` when that one will not be said), `said_at` when its message, or the covering member's, entered the conversation, `dismissed_at` when the user dismissed it. */
    arbitration?:Arbitration|undefined;
    id: string;
    kind: 'notify' | 'question' | 'task_result' | 'schedule' | 'change';
    title: string;
    why_now: string;
    evidence_refs: string[];
    memory_refs: Proposal['memory_refs'];
    /** Content proof for retaining reminders across provenance-only automatic merges. */
    memory_basis?:Record<string,string>|undefined;
    source: {
        type: 'conversation' | 'task' | 'memory' | 'file' | 'mail' | 'calendar' | 'im' | 'news' | 'deadline';
        ref: string;
    };
    suggestion_id: string | null;
    task_ref: {
        work_id: string;
    } | null;
    subject_key: string;
    priority: number;
    created_at: string;
    updated_at: string;
    expires_at: string | null;
    user_state: 'new' | 'seen' | 'snoozed' | 'dismissed';
    snooze_until: string | null;
    lifecycle: 'active' | 'resolved' | 'invalidated';
    delivery: {
        presented_at: string | null;
        notified_at: string | null;
        spoken_at: string | null;
        im_sent_at?: string | null | undefined;
    };
}
export interface PersonalSettings {
    assistant_name?:string|undefined;
    persona?:PersonaSettings|undefined;
    /** The persona version before any persona exists, advanced by renames so an older template apply cannot undo one. */
    persona_base_version?:number|undefined;
    user_name?:string|undefined;
    discovery_enabled: boolean;
    discovery_interval_minutes: number;
    timezone?:string|undefined;
    briefing_outlook_enabled?:boolean|undefined;
    briefing_review_enabled?:boolean|undefined;
    briefing_outlook_time?:string|undefined;
    briefing_review_time?:string|undefined;
    briefing_weekdays?:number[]|undefined;
    quiet_start?:string|undefined;
    quiet_end?:string|undefined;
    /** Daily limit for proactive `brief`/`suggestion` notifications arbitrated to `now`; one digest slot's group counts once, however many of its messages arrive; `feed`-tier items not at all. The schema fills the default of 5. */
    proactive_daily_cap?:number|undefined;
    /** Without an OpenRouter key, rank news with the chat-side model; defaults to on. */
    news_rank_fallback?:boolean|undefined;
    diary_enabled?:boolean|undefined;
    /** How often a proactive text message is also spoken; read as `sometimes` when unset. */
    voice_message_frequency?:VoiceMessageFrequency|undefined;
}
export const feedItemSchema: z.ZodType<FeedItem> = z.object({
    memory_basis:z.record(z.string().min(1).max(256),z.string().regex(/^[a-f0-9]{64}$/)).refine(value=>Object.keys(value).length<=16).optional(),
    memory_origin:z.literal('non_product').optional(),task_id:z.string().min(1).max(128).optional(),
    schedule_ref:scheduleReferenceSchema.optional(),goal_proposal:goalProposalSchema.optional(),goal_checkin:goalCheckinSchema.optional(),deadline_todos:z.array(deadlineTodoRefSchema).min(1).max(16).optional(),timeline_cards:z.array(timelineCardRefSchema).min(1).max(4).optional(),prepared:preparedContentSchema.optional(),action_label:z.string().trim().min(1).max(80).optional(),timing:z.enum(['now','digest','feed']).optional(),addressed:z.literal(true).optional(),arbitration:arbitrationSchema.optional(),
    id: z.string().min(1).max(128), kind: z.enum(['notify', 'question', 'task_result', 'schedule', 'change']), title: z.string().max(120), why_now: z.string().max(200), evidence_refs: z.array(z.string().max(512)).max(16), memory_refs: z.array(z.object({ entry_id: z.string().max(256), version: versionSchema }).strict()).max(16), source: z.object({ type: z.enum(['conversation', 'task', 'memory', 'file', 'mail', 'calendar', 'im', 'news', 'deadline']), ref: z.string().max(512) }).strict(), suggestion_id: z.string().nullable(), task_ref: z.object({ work_id: z.string() }).strict().nullable(), subject_key: z.string(), priority: z.number().finite(), created_at: z.string().datetime(), updated_at: z.string().datetime(), expires_at: z.string().datetime().nullable(), user_state: z.enum(['new', 'seen', 'snoozed', 'dismissed']), snooze_until: z.string().datetime().nullable(), lifecycle: z.enum(['active', 'resolved', 'invalidated']), delivery: z.object({ presented_at: z.string().datetime().nullable(), notified_at: z.string().datetime().nullable(), spoken_at: z.string().datetime().nullable(), im_sent_at: z.string().datetime().nullable().optional() }).strict(),
}).strict();
const wallClockSchema=z.string().regex(/^(?:[01]\d|2[0-3]):[0-5]\d$/u);
const timezoneSchema=z.string().min(1).max(80).refine(value=>{try{new Intl.DateTimeFormat('en',{timeZone:value});return true}catch{return false}},'invalid timezone');
export const identityNameSchema=z.string().trim().max(40).refine(value=>!/[\p{Cc}\p{Cf}]/u.test(value),'invalid_name');
export const userNameSchema=z.string().trim().max(64).refine(value=>!/[\p{Cc}\p{Cf}]/u.test(value),'invalid_name');
export const voiceMessageFrequencySchema=z.enum(['never','sometimes','often','always']);
export type VoiceMessageFrequency=z.infer<typeof voiceMessageFrequencySchema>;
/** Chance that an eligible proactive message is also sent as a voice message. */
export const VOICE_MESSAGE_PROBABILITY:Readonly<Record<VoiceMessageFrequency,number>>={never:0,sometimes:0.2,often:0.5,always:1};
export const personalSettingsSchema = z.object({ assistant_name:identityNameSchema.min(1).optional(),user_name:userNameSchema.optional(), discovery_enabled: z.boolean(), discovery_interval_minutes: z.number().int().min(5).max(1440),
    timezone:timezoneSchema.optional(),briefing_outlook_enabled:z.boolean().optional(),briefing_review_enabled:z.boolean().optional(),
    briefing_outlook_time:wallClockSchema.optional(),briefing_review_time:wallClockSchema.optional(),
    briefing_weekdays:z.array(z.number().int().min(1).max(7)).max(7).refine(days=>new Set(days).size===days.length).optional(),
    quiet_start:wallClockSchema.optional(),quiet_end:wallClockSchema.optional(),
    proactive_daily_cap:z.number().int().min(1).max(10).default(5),
    news_rank_fallback:z.boolean().optional(),
    diary_enabled:z.boolean().optional(),
    voice_message_frequency:voiceMessageFrequencySchema.optional(),
    persona:personaSettingsSchema.optional(),
    persona_base_version:z.number().int().nonnegative().optional(),
}).strict();
/** Model-derived goal progress, kept apart from user-confirmed Life data; a different `goal_version` means it predates the user's latest edit. */
export const goalProgressSchema=z.object({goal_id:z.string().min(1).max(512),goal_version:z.number().int().positive(),summary:z.string().trim().min(1).max(1000),next_step:z.string().trim().max(500),last_progress_at:z.iso.datetime().nullable(),evidence_refs:z.array(z.string().min(1).max(512)).max(16),basis_revision:z.string().min(1).max(128),updated_at:z.iso.datetime()}).strict();
export type GoalProgress=z.infer<typeof goalProgressSchema>;
