import {z} from 'zod';
import type {ProfileContract} from '../personal-agent/display-contract.js';
import {scheduleContextSchema,scheduleInputSchema} from '../personal-agent/scheduled-tasks.js';
import {scheduleRuleSchema} from '../personal-agent/scheduled-time.js';
const id=z.string().min(1).max(128);
export const intentSchema=z.object({v:z.literal(1),type:z.literal('intent'),op_id:id,kind:z.enum(['life.mutate','snapshot.request','chat.send','chat.cancel','card.dismiss','mobile.result','push.register','push.unregister','source.input','settings.patch','secret.put','secret.clear','connector.feishu','device.revoke','approval.resolve','voice.start','voice.stop','schedule.mutate','schedule.adopt_result','profile.suppress','profile.about','memory.forget']),input:z.record(z.string(),z.unknown()),created_at:z.number().int().nonnegative(),expires_at:z.number().int().optional(),base_version:z.number().int().nonnegative().optional(),temp_id:id.optional(),depends_on:z.array(id).max(64).optional()});
export type SpaceIntent=z.infer<typeof intentSchema>;
export type BusinessMessage=Record<string,unknown>;
export interface DisplayCard {id:string;kind:string;title:string;body:string;version:string|number;created_at?:string;date?:string;dismissed?:boolean}
/** An executor approval the Host is waiting on. `expires_at` is wall-clock epoch ms, or null while the head is held. */
export interface DisplayApproval {id:string;conversation_id:string;summary:string;kind:string|null;allowed_decisions:string[];expires_at:number|null}
export const approvalResolveSchema=z.object({conversation_id:id,approval_id:id,approved:z.boolean(),scope:z.enum(['once','session']).optional()}).strict();
export interface DisplaySnapshot {schema_version:1;revision:number;processing_provider:{id:string;label:string}|null;source_processing:{status:'idle'|'working'|'ready'|'failed';needs_update:boolean};goals:Record<string,unknown>[];todos:Record<string,unknown>[];ideas:Record<string,unknown>[];profile:{about:string;version:number};/** `interests` keeps the earlier one-line strings (<=100 chars); `interest_items` is the structured display contract. */profile_presentation?:Omit<ProfileContract,'interests'>&{interests:string[];interest_items:ProfileContract['interests'];source:'current'|'last_success'|'empty';/** Who wrote the introduction shown; `about_version` is the base for editing the user's own. */about_author?:'you'|'nova';about_version?:number};/** Every active memory, newest first (`profile.memory` display). */profile_memory?:{id:string;version:string|number;kind:string;text:string;created_at:string;editable:boolean}[];/** Owner devices only: what each shown profile entry (by id, or `about`) was read from. */profile_sources?:Record<string,{observed_at:string;type:string;provider?:string;text:string}[]>;/** Set when memory and sources together passed 256 KiB and were cut (sources first). */profile_truncated?:true;/** The persona's one line about the profile; display only, absent until written. */profile_remark?:string;timeline:DisplayCard[];timeline_entries?:Record<string,unknown>[];/** Optional opening line above the timeline (display contract `timelineOpeningSchema`). */timeline_opening?:string;timeline_available_evidence_ids?:string[];conversations?:Record<string,unknown>[];/** Owner devices only: the newest diary entries, newest first. */diaries?:{id:string;version:number;day:string;text:string}[];feed:DisplayCard[];notifications:DisplayCard[];chat:Record<string,unknown>[];owner?:boolean;host_capabilities?:string[];host_settings?:Record<string,unknown>;host_credentials?:{name:string;configured:boolean;source:'environment'|'space'|null;fingerprint?:string}[];host_feishu?:Record<string,unknown>;pending_approvals?:DisplayApproval[];/** Owner only: the user's scheduled tasks on this Host (see `displaySchedulesSchema`). */schedules?:DisplaySchedules;capabilities?:{schedules:boolean}}
export const mobileActionSchema=z.discriminatedUnion('tool',[
 z.object({tool:z.literal('calendar.read'),args:z.object({start:z.string().datetime(),end:z.string().datetime()}).strict()}),
 z.object({tool:z.literal('reminder.create'),args:z.object({title:z.string().min(1).max(200),due:z.string().datetime()}).strict()}),
 z.object({tool:z.literal('camera.capture'),args:z.object({prompt:z.string().max(500)}).strict()}),
]);
/** Scheduled tasks a snapshot carries, so a phone reads lists, details, history and presets without asking the Host. */
export const SCHEDULE_SNAPSHOT_ITEMS=64;
/** Recent runs kept per rule. Three covers "the last result and the two before it"; older history stays on the Host. */
export const SCHEDULE_SNAPSHOT_RUNS=3;
const scheduleId=z.string().min(1).max(512),scheduleRevision=z.number().int().positive(),count=z.number().int().nonnegative();
const slot=z.object({scheduled_at:z.string().datetime(),local_date:z.string(),local_time:z.string(),slot_key:scheduleId}).strict();
/** `partial` marks a rule too large to carry whole: its goal and acceptance are excerpts, so it can be paused, run or deleted but not edited. */
export const displayScheduleSchema=z.object({id:scheduleId,title:z.string().min(1).max(200),goal:z.string().min(1).max(16000),acceptance:z.array(z.string().min(1).max(2000)).min(1).max(64),rule:scheduleRuleSchema,context:scheduleContextSchema,revision:scheduleRevision,enabled:z.boolean(),next_slot:slot.nullable(),spent:z.literal(true).optional(),missed_count:count,dst_gap_count:count,partial:z.literal(true).optional()}).strict();
/** `scheduleRunView` fields; `truncated` marks a summary text shortened for the snapshot. */
export const displayScheduleRunSchema=z.object({run_id:scheduleId,schedule_id:scheduleId,definition_revision:scheduleRevision,slot:slot.nullable(),trigger:z.enum(['scheduled','manual']),claimed_at:z.string().datetime(),stage:z.enum(['claimed','bound','prepared','terminal']),task_id:scheduleId.nullable(),summary:z.object({outcome:z.enum(['completed','cancelled','missed','skipped','failed']),text:z.string().max(16000),published:z.boolean(),truncated:z.literal(true).optional()}).strict().nullable()}).strict();
export const displaySchedulesSchema=z.object({timezone:z.string().min(1).max(100),items:z.array(displayScheduleSchema).max(SCHEDULE_SNAPSHOT_ITEMS),truncated:z.literal(true).optional(),presets:z.array(z.object({id:scheduleId,description:z.string().max(500),input:scheduleInputSchema}).strict()).max(8),runs:z.record(scheduleId,z.array(displayScheduleRunSchema).max(SCHEDULE_SNAPSHOT_RUNS))}).strict();
export type DisplaySchedules=z.infer<typeof displaySchedulesSchema>;
const scheduleTarget={id:scheduleId,expected_revision:scheduleRevision};
/** One write intent for every rule change; `op` selects the `schedules.<op>` command the Host runs. */
export const scheduleMutateSchema=z.union([
 z.object({op:z.literal('create'),input:scheduleInputSchema}).strict(),
 z.object({op:z.literal('update'),...scheduleTarget,input:scheduleInputSchema}).strict(),
 z.object({op:z.enum(['pause','resume','delete','run_now']),...scheduleTarget}).strict(),
]);
export const scheduleAdoptResultSchema=z.object({run_id:z.string().min(1).max(128),kind:z.enum(['todo','idea']),title:z.string().trim().min(1).max(200),note:z.string().max(4000),goal_id:z.string().min(1).max(512).nullable().optional(),goal_version:z.number().int().nonnegative().optional()}).strict();
