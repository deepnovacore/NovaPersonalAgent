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
 // The HTTP adapters name a request that never completed; nothing else about it leaves them.
 if(/^(?:Compatible|Gemini) speech network$/u.test(message))return 'speech_network'
 // Self-hosted calls fetch directly, so a transport failure surfaces as the runtime's own TypeError.
 if(error instanceof TypeError&&/fetch failed|terminated/iu.test(message))return 'speech_network'
 return 'speech_failed'
}

const settled=async(work:()=>Promise<unknown>,ms:number)=>{
 let timer:ReturnType<typeof setTimeout>|undefined
 try{await Promise.race([Promise.resolve().then(work).catch(()=>undefined),new Promise<void>(resolve=>{timer=setTimeout(resolve,ms);timer.unref()})])}finally{clearTimeout(timer)}
}

/**
 * open -> events draining in parallel -> sendText -> finish -> collect -> close. Events are consumed from the start because
 * some providers block `finish` (self-hosted) or cap queued jobs (Gemini, compatible) until audio is read. `close` always runs.
 * Every step is raced against one owned signal, so a provider that ignores cancellation cannot hold the caller; whatever aborts it first
 * (the caller, the deadline or a failed stream) is the reported cause. A plain timer is used because a combined signal can be collected.
 */
export async function synthesizeSpeech(factory:TtsFactory,text:string,signal?:AbortSignal,options:{timeoutMs?:number}={}):Promise<Uint8Array>{
 const own=new AbortController(),owned=own.signal
 const stopped=new Promise<never>((_resolve,reject)=>{owned.addEventListener('abort',()=>reject(owned.reason as Error),{once:true})})
 void stopped.catch(()=>undefined)
 const cancelled=()=>own.abort(new SpeechAborted())
 const timer=setTimeout(()=>own.abort(new SpeechError('speech_timeout')),options.timeoutMs??SPEECH_TIMEOUT_MS)
 signal?.addEventListener('abort',cancelled,{once:true})
 if(signal?.aborted)cancelled()
 let opening:Promise<TtsSession>|undefined,opened:TtsSession|undefined,failed=true
 const work=async()=>{
  const segments=speechSegments(text)
  if(!segments.length)throw new SpeechError('speech_failed')
  owned.throwIfAborted()
  opening=factory.openClient().open(owned)
  const live=opened=await opening,chunks:Uint8Array[]=[];let size=0
  owned.throwIfAborted()
  const drain=(async()=>{
   try{
    for await(const event of live.events(owned)){
     size+=event.pcm.length
     if(size>SPEECH_MAX_BYTES)throw new SpeechError('speech_failed')
     chunks.push(event.pcm)
    }
   }catch(error){own.abort(error);throw error}
  })()
  // The drain is awaited below; this branch only guarantees a rejection is never unhandled while sending.
  void drain.catch(()=>undefined)
  // A provider that ignores cancellation may settle after the session was closed; nothing more is sent then.
  for(const segment of segments){await live.sendText(segment,owned);owned.throwIfAborted()}
  await live.finish(owned)
  await drain
  const pcm=Buffer.concat(chunks),even=pcm.length-pcm.length%2
  if(!even)throw new SpeechError('speech_failed')
  return new Uint8Array(pcm.buffer,pcm.byteOffset,even).slice()
 }
 try{
  const pcm=await Promise.race([work(),stopped])
  failed=false
  return pcm
 }catch(error){
  const cause:unknown=owned.aborted?owned.reason:error
  throw cause instanceof SpeechAborted?cause:new SpeechError(speechErrorCode(cause))
 }finally{
  clearTimeout(timer);signal?.removeEventListener('abort',cancelled)
  own.abort(new SpeechAborted())
  if(opened){
   const closing=opened
   if(failed)await settled(()=>closing.cancel(),CLOSE_GRACE_MS)
   await settled(()=>closing.close(),CLOSE_GRACE_MS)
  }else if(opening)void opening.then(late=>late.close()).catch(()=>undefined) // Opened after the caller was already released.
 }
}
