/** What the personal host needs to speak a proactive message; composition builds it, tests inject fakes. */
export interface SpeechPort {
 /** 24 kHz s16le mono PCM of `text`; failures carry only a stable `SpeechError` code. */
 synthesize(text:string,signal:AbortSignal):Promise<Uint8Array>
 /** Raw spoken rewrite of untrusted notification text; absent when no support model may be used. */
 rewrite?(text:string,signal:AbortSignal):Promise<string>
}
export const SPEECH_SAMPLE_RATE=24000
