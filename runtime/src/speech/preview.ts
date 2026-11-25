import {resolveSpeech} from './config.js'
import {loadSpeechSettings} from './settings.js'
import {SPEECH_SAMPLE_RATE} from './port.js'
import {SpeechError,synthesizeSpeech} from './synthesize.js'

export const PREVIEW_MAX_CHARACTERS=200
export interface PreviewSpeechInput {
 environment:Readonly<Record<string,string|undefined>>
 text:string
 signal:AbortSignal
 /** The caller deliberately sends no key (a local OpenAI-compatible server without auth); the compatible provider then accepts an empty one. */
 secretless?:boolean
}

/** Synthesizes a short sample with the TTS the environment selects. Failures are `SpeechError` codes only; cancellation is an AbortError. */
export async function previewSpeech(input:PreviewSpeechInput):Promise<{pcm:Uint8Array;sample_rate:24000}>{
 const environment:Record<string,string|undefined>={...input.environment}
 if(input.secretless===true&&!environment.COMPATIBLE_TTS_API_KEY?.trim())environment.COMPATIBLE_TTS_API_KEY='-'
 const settings=loadSpeechSettings(environment)
 if(!settings)throw new SpeechError('speech_not_configured')
 const factory=resolveSpeech(settings)
 if(!factory)throw new SpeechError('speech_not_configured')
 const text=[...input.text.trim()].slice(0,PREVIEW_MAX_CHARACTERS).join('')
 if(!text)throw new SpeechError('speech_failed')
 return {pcm:await synthesizeSpeech(factory,text,input.signal),sample_rate:SPEECH_SAMPLE_RATE}
}
