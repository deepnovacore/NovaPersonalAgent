import type {ToolBinding} from '../core/tool-schema.js'
import type {MemoryToolCapabilities} from '../memory/tool-capabilities.js'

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

/**
 * The one tool set offered to on-device models (CONVERSATION_TOOL_PROFILE=local), whatever the tier.
 * Each mode still applies its own policy on top: Chat drops dispatch and cancel, Plan keeps only
 * read-only tools and publish_plan. Left out after the local tool-call evaluation
 * (docs/design/local-models.md): schedule, whose nested rule small models mostly get wrong and whose
 * runs would drive the local engine unattended; memory recall and evidence, whose source and time
 * filters are the most common argument errors; task, confirm and computer use.
 */
export const LOCAL_MODEL_TOOLS: ReadonlySet<string> = Object.freeze(new Set([
  'search__search', 'memory__remember', 'memory__lookup', 'dispatch', 'cancel', 'publish_plan',
  'file_read', 'file_write', 'file_edit', 'shell_execute', 'finish_build',
]))

export function localModelToolAllowed(name: string): boolean {
  return LOCAL_MODEL_TOOLS.has(name)
}

/** What the prompt may describe once recall and evidence are withheld; shared text-turn retrieval still runs. */
export function localMemoryTools(memory: MemoryToolCapabilities): MemoryToolCapabilities {
  return {...memory, recall: false, evidence: false, sourceFilter: false}
}

/**
 * Whether a conversation gets the local tool set. Scheduled runs keep their own read-only scope, and
 * integrated voice runs on its own cloud realtime model; every other live conversation follows the
 * desktop's profile for the conversation model.
 */
export function usesLocalToolProfile(settings: {conversation_tool_profile: 'full' | 'local'; pipeline_mode: string}, mode: 'text' | 'voice', scheduled: boolean): boolean {
  return settings.conversation_tool_profile === 'local' && !scheduled && !(mode === 'voice' && settings.pipeline_mode === 'integrated')
}

/** Computer, browser and phone executors; a local model does not drive them. */
export const GUI_EXECUTORS: ReadonlySet<string> = Object.freeze(new Set(['browser', 'computer', 'mobile']))

/** An agent drives the GUI by name or by the executor it owns; the two must be removed together. */
function drivesGui(agent: {readonly name: string; readonly ownedChannels: readonly string[]}): boolean {
  return GUI_EXECUTORS.has(agent.name) || agent.ownedChannels.some(channel => GUI_EXECUTORS.has(channel))
}

/** The agents a local model may be given work for. */
export function localAgents<D extends {name: string; ownedChannels: readonly string[]}>(agents: readonly D[]): D[] {
  return agents.filter(agent => !drivesGui(agent))
}

/** A local conversation's executors and dispatch targets: everything except the GUI executors. */
export function localExecutorScope<S extends {readonly executors: readonly string[]}, E extends {manifest: {name: string}}, D extends {name: string; ownedChannels: readonly string[]}>(
  scope: {settings: S; executors?: readonly E[]; agentDescriptors?: readonly D[]}): {settings: S; executors: E[]; agentDescriptors: D[]} {
  // Layered like the assembly's own overrides: those settings inherit most of their values, so a spread would lose them.
  const settings = Object.create(scope.settings, {executors: {value: scope.settings.executors.filter(name => !GUI_EXECUTORS.has(name)), enumerable: true}}) as S
  return {settings,
    executors: (scope.executors ?? []).filter(adapter => !GUI_EXECUTORS.has(adapter.manifest.name)),
    agentDescriptors: localAgents(scope.agentDescriptors ?? [])}
}

interface ToolSchemas {readonly schemas: readonly {readonly function?: unknown}[]}

const object = (value: unknown): value is Record<string, unknown> => typeof value === 'object' && value !== null && !Array.isArray(value)

/**
 * Narrows a shared graph, which serves clients that send no conversation id (the older iOS client), to the
 * local tool set. Its executors and controllers stay registered, because its core is reused by every
 * conversation and by scheduled runs, so a dispatch to a GUI executor is refused at the gate. Cancel is not:
 * stopping work is always allowed.
 */
export const LOCAL_TOOL_SCOPE = Object.freeze({
  providerToolView: <T extends ToolSchemas>(tools: T): T => ({...tools, schemas: tools.schemas.filter(schema => {
    const name = object(schema.function) ? schema.function.name : undefined
    return typeof name === 'string' && localModelToolAllowed(name)
  })}),
  toolGate: (name: string, args?: Readonly<Record<string, unknown>>): boolean => localModelToolAllowed(name)
    && !(name === 'dispatch' && typeof args?.executor === 'string' && GUI_EXECUTORS.has(args.executor)),
})

/** The controllers behind `localExecutorScope`'s dispatch targets; the two must match exactly. */
export function localAgentControllers<P, C extends {descriptor: {name: string; ownedChannels: readonly string[]}}>(create: (port: P) => readonly C[]): (port: P) => readonly C[] {
  return port => create(port).filter(controller => !drivesGui(controller.descriptor))
}
