import {configuredMemoryConsumers} from './consumer.js'
import {createMem0PersonalMemory} from '../mem0/resource.js'
import {resolveMemoryComposition, type MemoryComposition, type Settings} from '../config/config.js'
import {RemotePersonalMemoryResource} from './remote-personal-memory.js'
import type {PersonalMemoryResource} from './personal-memory.js'

export type PersonalMemoryFactory = (() => PersonalMemoryResource) & {
  readonly memoryBackend?: 'mem0' | 'remote'
}

let warnedLegacyProvider = false
export function personalMemoryFactory(settings: Settings): {factory?: PersonalMemoryFactory; composition: MemoryComposition} {
  const composition = resolveMemoryComposition(settings)
  if (settings.memory_provider !== null && !warnedLegacyProvider) {
    warnedLegacyProvider = true
    process.emitWarning('MEMORY_PROVIDER is deprecated; use MEMORY_RECALL_ENGINE and MEMORY_EXTRACTORS for ledger composition', {code: 'MEMORY_PROVIDER_DEPRECATED'})
  }
  const factory = factoryForMemoryComposition(composition, settings)
  return {composition, ...(factory ? {factory} : {})}
}

export function factoryForMemoryComposition(composition: MemoryComposition, settings: Settings): PersonalMemoryFactory | undefined {
  if (composition.kind === 'remote') return Object.assign(() => new RemotePersonalMemoryResource(composition.config), {memoryBackend: 'remote' as const})
  if (composition.kind === 'standalone-mem0') return Object.assign(() => createMem0PersonalMemory({...composition.config, conversationProviders: configuredMemoryConsumers(settings)}), {memoryBackend: 'mem0' as const})
  return undefined
}
