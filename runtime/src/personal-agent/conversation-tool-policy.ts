import type {ToolBinding} from '../core/tool-schema.js'

/**
 * Chat is the default conversation surface. It may retrieve context, write the user's own memory
 * and manage scheduled rules, but it must not dispatch delegated work or create or cancel tasks.
 * Scheduling belongs to Chat alone: a rule is checked by its own authorization judge and its runs
 * only read, while Plan and Build are about the work in front of them.
 * `enter_plan_mode` was removed: mode changes are an explicit UI action, never a model tool.
 */
export const CHAT_DENIED_TOOLS: ReadonlySet<string> = Object.freeze(new Set([
  'dispatch', 'cancel', 'confirm', 'task', 'publish_plan', 'finish_build',
]))

export function chatToolAllowed(name: string, binding: ToolBinding | undefined, readonlyNames: ReadonlySet<string>): boolean {
  if (CHAT_DENIED_TOOLS.has(name)) return false
  if (name === 'schedule') return true
  if (name.startsWith('memory__')) return true
  if (name === 'app__context') return true
  if (binding?.kind === 'query') return true
  if (binding?.executor != null && readonlyNames.has(name)) return true
  return false
}
