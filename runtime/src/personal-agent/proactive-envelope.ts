import {z} from 'zod'

// The one envelope every non-user-initiated assistant message carries (source, urgency, admission).
// Mirrored by the Flutter client; shared cases live in tests/fixtures/proactive-envelope/v1/cases.json.

export const proactiveKinds = ['task_result', 'task_outcome', 'task_progress', 'attention', 'brief', 'suggestion', 'news', 'checkin'] as const
export const proactiveSourceTypes = ['schedule', 'task', 'orchestration', 'space_task', 'call', 'goal', 'conversation', 'memory', 'file', 'mail', 'calendar', 'im', 'news', 'deadline', 'weather'] as const

export const proactiveEnvelopeSchema = z.object({
  v: z.literal(1),
  kind: z.enum(proactiveKinds),
  source: z.object({type: z.enum(proactiveSourceTypes), id: z.string().min(1).max(512), title: z.string().max(120).optional()}).strict(),
  admission: z.enum(['gated', 'exempt']),
  urgency: z.enum(['low', 'normal', 'high']),
  why_now: z.string().max(200).optional(),
  evidence_refs: z.array(z.string().max(512)).max(16).optional(),
  /** The digest slot that released it together with other messages (each its own message); one push and one daily allowance per group. */
  group: z.string().min(1).max(128).optional(),
  actions: z.array(z.object({type: z.enum(['open', 'continue', 'snooze', 'dismiss']), label: z.string().max(80).optional()}).strict()).max(4).optional(),
}).strict()

export type ProactiveEnvelope = z.infer<typeof proactiveEnvelopeSchema>
