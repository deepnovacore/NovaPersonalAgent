import type {TtsFactory,TtsSession} from '../realtime/cascaded/ports.js'
import {SPEECH_SAMPLE_RATE} from './port.js'

export const SPEECH_ERROR_CODES=['speech_not_configured','speech_auth','speech_voice','speech_timeout','speech_network','speech_failed'] as const
export type SpeechErrorCode=typeof SPEECH_ERROR_CODES[number]
/** The only error `synthesizeSpeech` throws: its message is the code, never provider text, keys or addresses. */
export class SpeechError extends Error {
 constructor(readonly code:SpeechErrorCode){super(code);this.name='SpeechError'}
}
/** Cancellation by the caller is not a failure; it keeps the platform name so callers can ignore it. */
export class SpeechAborted extends Error {constructor(){super('speech_aborted');this.name='AbortError'}}
export const SPEECH_TIMEOUT_MS=20_000
export const SPEECH_MAX_BYTES=SPEECH_SAMPLE_RATE*2*60
const SEGMENT=200,BOUNDARY=new Set([...'，。！？；：,.!?;:\n'])
const CLOSE_GRACE_MS=3000

/** Sentence-sized pieces of at most 200 code points; providers chunk further, none sees more than 4000. */
export function speechSegments(text:string):string[]{
 const points=[...text.trim()],segments:string[]=[];let start=0
 while(start<points.length){
  let end=Math.min(points.length,start+SEGMENT)
  if(end<points.length)for(let index=end;index>start;index--)if(BOUNDARY.has(points[index-1]!)){end=index;break}
  const piece=points.slice(start,end).join('').trim();if(piece)segments.push(piece);start=end
 }
 return segments
}

/** Maps what the four providers actually expose; anything else is `speech_failed`. Heuristics are noted per branch. */
export function speechErrorCode(error:unknown):SpeechErrorCode{
 if(error instanceof SpeechError)return error.code
 const message=error instanceof Error?error.message:'',name=error instanceof Error?error.name:''
 // OpenAI-compatible, Gemini and self-hosted report the HTTP status and nothing else.
 if(/^(?:Compatible speech|Gemini speech) http_(?:401|403)$|^TTS HTTP (?:401|403)$/u.test(message))return 'speech_auth'
 // A compatible server rejecting the request body is nearly always the voice or model name; Gemini answers 400 for bad keys too, so it is not mapped.
 if(/^Compatible speech http_(?:400|422)$/u.test(message))return 'speech_voice'
 if(name==='DoubaoTtsFailure'){
  const code=(error as {code?:unknown}).code
  // connect: key, address and network failures are indistinguishable. handshake: the socket opened but the session was refused.
  return code==='configuration'?'speech_not_configured':code==='connect'?'speech_network':code==='handshake'?'speech_voice':'speech_failed'
 }
 // Self-hosted calls fetch directly, so a transport failure surfaces as the runtime's own TypeError.
 if(error instanceof TypeError&&/fetch failed/iu.test(message))return 'speech_network'
 return 'speech_failed'
}

const settled=async(work:()=>Promise<unknown>,ms:number)=>{
 let timer:ReturnType<typeof setTimeout>|undefined
 try{await Promise.race([Promise.resolve().then(work).catch(()=>undefined),new Promise<void>(resolve=>{timer=setTimeout(resolve,ms);timer.unref()})])}finally{clearTimeout(timer)}
}

/**
 * open -> events draining in parallel -> sendText -> finish -> collect -> close. Events are consumed from the start because
 * some providers block `finish` (self-hosted) or cap queued jobs (Gemini, compatible) until audio is read. `close` always runs.
 */
export async function synthesizeSpeech(factory:TtsFactory,text:string,signal?:AbortSignal,options:{timeoutMs?:number}={}):Promise<Uint8Array>{
 const own=new AbortController(),deadline=AbortSignal.timeout(options.timeoutMs??SPEECH_TIMEOUT_MS)
 const owned=AbortSignal.any([own.signal,deadline,...(signal?[signal]:[])])
 let session:TtsSession|undefined,failed=true
 try{
  const segments=speechSegments(text)
  if(!segments.length)throw new SpeechError('speech_failed')
  session=await factory.openClient().open(owned)
  const live=session,chunks:Uint8Array[]=[];let size=0,drainError:unknown
  const drain=(async()=>{
   try{
    for await(const event of live.events(owned)){
     size+=event.pcm.length
     if(size>SPEECH_MAX_BYTES)throw new SpeechError('speech_failed')
     chunks.push(event.pcm)
    }
   }catch(error){drainError=error;throw error}
  })()
  // The drain is awaited below; this branch only guarantees a rejection is never unhandled while sending.
  void drain.catch(()=>undefined)
  try{
   for(const segment of segments)await live.sendText(segment,owned)
   await live.finish(owned)
  }catch(error){
   // A stream that already failed is the root cause; later aborts are our own doing.
   throw drainError??error
  }
  await drain
  const pcm=Buffer.concat(chunks),even=pcm.length-pcm.length%2
  if(!even)throw new SpeechError('speech_failed')
  failed=false
  return new Uint8Array(pcm.buffer,pcm.byteOffset,even).slice()
 }catch(error){
  if(signal?.aborted)throw new SpeechAborted()
  if(deadline.aborted)throw new SpeechError('speech_timeout')
  throw new SpeechError(speechErrorCode(error))
 }finally{
  own.abort()
  if(session){
   const closing=session
   if(failed)await settled(()=>closing.cancel(),CLOSE_GRACE_MS)
   await settled(()=>closing.close(),CLOSE_GRACE_MS)
  }
 }
}
