import {message} from './locale.mjs'

/** A message, so it follows the interface language when shown. Inspection identifies the engine; absent or unknown metadata must not imply mem0. */
export function memoryEngineLabel(inspection) {
  return ['ledger', 'voicemem', 'mem0'].includes(inspection?.engine) ? inspection.engine : message('本机记忆')
}
