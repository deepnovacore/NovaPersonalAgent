import type {MemoryComposition, Settings} from '../config/config.js'
import type {HostSpaceConfig} from '../data-space/config.js'
import type {PersonalMemoryResource} from './personal-memory.js'
import type {PersonalMemoryFactory} from './factory.js'

export interface MemoryToolCapabilities {
  readonly recall: boolean
  readonly evidence: boolean
  readonly sourceFilter: boolean
  readonly lookup: boolean
  readonly remember: boolean
  readonly engine: 'ledger' | 'mem0' | 'voicemem' | 'remote' | 'knowledge' | 'none'
}
export const FULL_MEMORY_TOOLS: MemoryToolCapabilities = Object.freeze({recall: true, evidence: true, sourceFilter: true, lookup: true, remember: true, engine: 'ledger'})
export const NO_MEMORY_TOOLS: MemoryToolCapabilities = Object.freeze({recall: false, evidence: false, sourceFilter: false, lookup: false, remember: false, engine: 'none'})

export function deriveMemoryToolCapabilities(resource: PersonalMemoryResource | undefined, engine: MemoryToolCapabilities['engine'] = 'none'): MemoryToolCapabilities {
  // Session recall remains available even without a personal resource.
  return {recall: true, evidence: !!resource?.readEvidence, sourceFilter: !!resource?.recallSources,
    lookup: !!resource?.lookupExplicit && !!resource.get, remember: !!resource?.beginExplicitTurn && !!resource.writeExplicit, engine}
}

interface MemoryPlanInput {memoryComposition?: MemoryComposition; settings: Settings; createPersonalMemory?: unknown; knowledge: boolean; spaceConfig?: HostSpaceConfig; spaceLedger?: boolean}

/** The same branch predicate owns both static tool planning and resource composition. */
export function useLocalLedger(input: Pick<MemoryPlanInput, 'createPersonalMemory' | 'knowledge' | 'spaceConfig' | 'memoryComposition' | 'spaceLedger'>): boolean {
  return (input.spaceConfig !== undefined && input.spaceConfig.data_mode !== 'existing')
    || input.memoryComposition?.kind === 'ledger'
    || (input.knowledge && input.createPersonalMemory === undefined && (!input.memoryComposition || input.memoryComposition.kind === 'disabled'))
    // Local memory off (no embedding or extraction model): a host whose ledger carries the Space still runs it, because
    // Space sync and the devices page ride on it. It learns nothing and serves no recall. Only the production host
    // says so; other compositions (tests among them) never open a ledger they did not ask for.
    || (input.spaceLedger === true && input.createPersonalMemory === undefined && input.memoryComposition?.kind === 'disabled')
}

export function planMemoryToolCapabilities(input: MemoryPlanInput): MemoryToolCapabilities {
  if (useLocalLedger(input)) {
    const isolated = input.spaceConfig !== undefined && input.spaceConfig.data_mode !== 'existing'
    const composition=input.memoryComposition
    const local=composition?.kind==='ledger'
    return isolated || local ? {...FULL_MEMORY_TOOLS,engine:local?composition.engine:'ledger'} : input.knowledge ? {...NO_MEMORY_TOOLS, recall: true, evidence: true, engine: 'knowledge'} : {...NO_MEMORY_TOOLS, recall: true}
  }
  if (input.memoryComposition?.kind === 'remote') return {...NO_MEMORY_TOOLS, recall: true, engine: 'remote'}
  if (input.memoryComposition?.kind === 'standalone-mem0') return {...NO_MEMORY_TOOLS, recall: true, evidence: true, engine: 'mem0'}
  if (input.createPersonalMemory === undefined) return {...NO_MEMORY_TOOLS, recall: true}
  const backend = (input.createPersonalMemory as PersonalMemoryFactory).memoryBackend
  if (input.settings.memory_connection === 'remote' || backend === 'remote') return {...NO_MEMORY_TOOLS, recall: true, engine: 'remote'}
  if (backend === 'mem0') return {...NO_MEMORY_TOOLS, recall: true, evidence: true, engine: 'mem0'}
  // Untagged injected factories retain legacy tools; live resources refine this plan.
  return FULL_MEMORY_TOOLS
}

export function memoryToolsFor(caps: MemoryToolCapabilities, mode: {scheduled: boolean}): MemoryToolCapabilities {
  return mode.scheduled ? {...caps, remember: false, lookup: false} : caps
}

/** Shared conversations may compile before the owning graph has created its resource. */
export function resolveMemoryToolCapabilities(resource: PersonalMemoryResource | undefined, planned: MemoryToolCapabilities): MemoryToolCapabilities {
  if (!resource) return planned
  const engine = resource.writeExplicit ? resource.recallEngine??'ledger' : planned.engine === 'mem0' ? 'mem0' : resource.readEvidence ? 'knowledge' : planned.engine
  return deriveMemoryToolCapabilities(resource, engine)
}
