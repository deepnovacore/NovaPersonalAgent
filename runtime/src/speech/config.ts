import {requireSelectedTtsConfig} from '../config/cascaded-realtime-config.js'
import {cascadedProviderRegistries,selectedTtsFactory,type CascadedProviderRegistries} from '../composition/cascaded-realtime-assembly.js'
import type {Settings} from '../config/config.js'
import {randomUUID} from 'node:crypto'
import type {IdFactory} from '../core/ids.js'
import type {TtsFactory} from '../realtime/cascaded/ports.js'
import {bindUsageReporter,usageReporterForEndpoint,type UsageReporter} from '../realtime/usage.js'

/** Provider connection ids must differ per session, so a fresh random one each time. */
const ids:IdFactory={next:namespace=>namespace+'-'+randomUUID()}

/**
 * The selected TTS provider as a factory, whatever the pipeline mode. Missing or invalid configuration is `undefined`:
 * speech is optional and must never block startup.
 */
export function resolveSpeech(settings:Settings,options:{onUsage?:UsageReporter|undefined;registry?:CascadedProviderRegistries;operation?:string}={}):TtsFactory|undefined{
 try{
  const config=requireSelectedTtsConfig(settings)
  const bound=bindUsageReporter(options.onUsage,{feature:'proactivity',operation:options.operation??'voice_message'})
  const onUsage=usageReporterForEndpoint(bound,config.endpoint)
  return selectedTtsFactory(options.registry??cascadedProviderRegistries,{config,ids,...(onUsage?{onUsage}:{})})
 }catch{return undefined}
}
