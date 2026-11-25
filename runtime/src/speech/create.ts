import {requireSelectedTtsConfig} from '../config/cascaded-realtime-config.js'
import type {Settings} from '../config/config.js'
import type {ModelGateway} from '../model/model-gateway.js'
import type {TtsFactory} from '../realtime/cascaded/ports.js'
import type {UsageReporter} from '../realtime/usage.js'
import type {SpeechPort} from './port.js'
import {SpeechError,synthesizeSpeech} from './synthesize.js'
import {createScriptWriter} from './voice-script.js'

/**
 * The host's speech port for the configured TTS, or undefined when the selection does not resolve. The provider stack is
 * imported on first use: this module is reachable from the composition root, which the provider registry itself depends on.
 */
export function createSpeechPort(settings:Settings|undefined,options:{gateway?:ModelGateway;model?:string;onUsage?:UsageReporter|undefined}={}):SpeechPort|undefined{
 if(!settings)return undefined
 try{requireSelectedTtsConfig(settings)}catch{return undefined}
 let factory:Promise<TtsFactory|undefined>|undefined
 const resolve=()=>factory??=import('./config.js').then(module=>module.resolveSpeech(settings,{onUsage:options.onUsage}))
 return {
  synthesize:async(text,signal)=>{const resolved=await resolve();if(!resolved)throw new SpeechError('speech_not_configured');return synthesizeSpeech(resolved,text,signal)},
  ...(options.gateway&&options.model?{rewrite:createScriptWriter(options.gateway,options.model)}:{}),
 }
}
