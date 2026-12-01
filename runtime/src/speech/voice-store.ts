import {createHash,randomBytes} from 'node:crypto'
import {constants} from 'node:fs'
import {mkdir,open,readdir,rename,stat,unlink} from 'node:fs/promises'
import {join} from 'node:path'

/** One page of audio on the wire: base64 of at most this many raw bytes. */
export const VOICE_PAGE_BYTES=192*1024
const TEMP_GRACE_MS=60_000
/** Raw PCM is about 2.9 MB a minute: past this the oldest clips go and their messages show as text. */
export const VOICE_STORE_BYTES=200*1024*1024

export interface VoiceAudioPage {data:string;next_offset:number|null;sample_rate:24000}
/** The file a message's audio lives in: a hash of both ids, never user text. */
export const voiceKey=(conversationId:string,messageId:string):string=>createHash('sha256').update(conversationId+'\0'+messageId).digest('hex').slice(0,48)
/** Keys of every message that carries audio. */
export function voiceKeys(conversations:readonly {id:string;messages:readonly {id:string;voice?:unknown}[]}[]):Set<string>{
 const keys=new Set<string>()
 for(const conversation of conversations)for(const message of conversation.messages)if(message.voice!==undefined)keys.add(voiceKey(conversation.id,message.id))
 return keys
}

/** `<store path>.voice/<key>.pcm`: private raw PCM beside the personal store. The host removes files after the commit that drops their message. */
export class VoiceStore {
 constructor(readonly directory:string,readonly maxBytes=VOICE_STORE_BYTES){}
 #file(key:string){return join(this.directory,key+'.pcm')}
 /** Atomic and private: a reader or the sweep never sees a partial file under its final name. */
 async write(key:string,pcm:Uint8Array):Promise<void>{
  await mkdir(this.directory,{recursive:true,mode:0o700})
  const temporary=join(this.directory,'.tmp-'+randomBytes(8).toString('hex'))
  const handle=await open(temporary,constants.O_WRONLY|constants.O_CREAT|constants.O_EXCL|constants.O_NOFOLLOW,0o600)
  try{await handle.writeFile(pcm);await handle.sync()}catch(error){await handle.close();await unlink(temporary).catch(()=>undefined);throw error}
  await handle.close()
  try{await rename(temporary,this.#file(key))}catch(error){await unlink(temporary).catch(()=>undefined);throw error}
  await this.#bound(key)
 }
 /** Oldest first, never the clip just written. Best effort: a failure here never fails the write. */
 async #bound(fresh:string):Promise<void>{
  try{
   const files=[]
   for(const name of await readdir(this.directory)){
    if(!name.endsWith('.pcm'))continue
    const info=await stat(join(this.directory,name)).catch(()=>undefined)
    if(info?.isFile())files.push({key:name.slice(0,-4),size:info.size,at:info.mtimeMs})
   }
   let total=files.reduce((sum,file)=>sum+file.size,0)
   for(const file of files.sort((a,b)=>a.at-b.at)){
    if(total<=this.maxBytes)break
    if(file.key===fresh)continue
    await this.remove(file.key);total-=file.size
   }
  }catch{}
 }
 async read(key:string,offset:number):Promise<VoiceAudioPage>{
  if(!Number.isSafeInteger(offset)||offset<0||offset%2)throw Error('invalid_offset')
  let handle
  try{handle=await open(this.#file(key),constants.O_RDONLY|constants.O_NOFOLLOW)}catch{throw Error('voice_message_not_found')}
  try{
   const info=await handle.stat()
   if(!info.isFile())throw Error('voice_message_not_found')
   if(offset>info.size)throw Error('invalid_offset')
   const length=Math.min(VOICE_PAGE_BYTES,info.size-offset),buffer=Buffer.alloc(length)
   const {bytesRead}=await handle.read(buffer,0,length,offset)
   const end=offset+bytesRead
   return {data:buffer.subarray(0,bytesRead).toString('base64'),next_offset:end<info.size?end:null,sample_rate:24000}
  }finally{await handle.close()}
 }
 async remove(key:string):Promise<void>{await unlink(this.#file(key)).catch(()=>undefined)}
 /** Removes the audio of messages that left `before` for `after`. */
 async discard(before:ReadonlySet<string>,after:ReadonlySet<string>):Promise<void>{
  await Promise.all([...before].filter(key=>!after.has(key)).map(key=>this.remove(key)))
 }
 /**
  * Deletes audio nobody references: left behind by a crash between write and commit, a quarantined state or a discarded draft.
  * `keep` is every live key plus any file the host is writing right now; stray temporary files older than a minute go too.
  */
 async sweep(keep:ReadonlySet<string>,now=Date.now()):Promise<number>{
  let names:string[]
  try{names=await readdir(this.directory)}catch{return 0}
  let removed=0
  for(const name of names){
   const path=join(this.directory,name)
   if(name.endsWith('.pcm')){if(keep.has(name.slice(0,-4)))continue}
   else if(!name.startsWith('.tmp-')||now-(await stat(path).then(info=>info.mtimeMs,()=>now))<TEMP_GRACE_MS)continue
   await unlink(path).then(()=>{removed++},()=>undefined)
  }
  return removed
 }
}
