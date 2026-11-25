import type {SpeechPort} from './port.js'
import {voiceScript} from './voice-script.js'

export interface VoiceDraft {script:string;pcm:Uint8Array;duration_ms:number}
/** 24 kHz s16le mono is 48 bytes per millisecond. */
export const pcmDurationMs=(pcm:Uint8Array):number=>Math.max(1,Math.round(pcm.length/48))

/**
 * Script (support-model rewrite with a plain fallback) and audio for one message. The caller has already decided the
 * content may leave the machine; any synthesis failure or cancellation propagates so the message stays text.
 */
export async function composeVoice(speech:SpeechPort,text:string,signal:AbortSignal):Promise<VoiceDraft|undefined>{
 const script=await voiceScript(text,speech.rewrite?.bind(speech),signal)
 if(!script)return undefined
 const pcm=await speech.synthesize(script,signal)
 return {script,pcm,duration_ms:pcmDurationMs(pcm)}
}
