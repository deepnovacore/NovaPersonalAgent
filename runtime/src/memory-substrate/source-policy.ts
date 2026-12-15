import type {EvidenceRecord} from './store.js'

/**
 * 12-13 (board feishu-scope-1213, option A): what each source may become. Memory comes only from the main conversation
 * and what the user asks to remember there; Feishu, mail, calendar, photos and task results are material for the
 * timeline, the profile and suggestions, never extracted message by message into memory.
 */
export type SourceTarget = 'memory' | 'timeline' | 'profile' | 'suggestions'

const MATERIAL: readonly SourceTarget[] = ['timeline', 'profile', 'suggestions']
const TARGETS: Record<EvidenceRecord['source_kind'], readonly SourceTarget[]> = {
  conversation: ['memory', ...MATERIAL],
  user_correction: ['memory'],
  im: MATERIAL, mail: MATERIAL, calendar: MATERIAL, photo: MATERIAL, task_result: MATERIAL, file: MATERIAL,
}

export const sourceTargets = (kind: EvidenceRecord['source_kind']): readonly SourceTarget[] => TARGETS[kind]
export const becomesMemory = (kind: EvidenceRecord['source_kind']): boolean => TARGETS[kind].includes('memory')
