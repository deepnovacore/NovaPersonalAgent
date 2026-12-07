import {homeTranscript} from './chat-transcript.mjs'
/**
 * Spots proactive messages that newly land in the main conversation, for the OS notification.
 *
 * A snapshot carries only part of the history (the home transcript is byte-limited, and which conversation is
 * selected decides what sits in `messages`), so "not seen before" cannot tell an arrival from history that was
 * merely left out of the first snapshot. The moment a connection is seeded is the line instead: only a message
 * created at or after it can be an arrival, so opening, reconnecting or switching to the main conversation never
 * replays what was already waiting.
 *
 * It follows the runtime's phone-push rule (`#deliverProactive`/`#pushProactive`): a low-urgency message stays in the
 * conversation without a banner, a digest group announces only through its first message, and the title is the
 * envelope's source title when it has one.
 */
export function createProactiveNotifyDetector({now=Date.now}={}){
 let seededAt=null;const seen=new Set(),groups=new Set()
 const reset=()=>{seededAt=null;seen.clear();groups.clear()}
 function observe(snapshot,{connected}){
  if(!connected||!snapshot){reset();return null}
  const unread=homeTranscript(snapshot.conversations).filter(message=>message.role==='assistant'&&message.origin==='proactive'&&message.read!==true)
  const fresh=unread.filter(message=>!seen.has(message.id))
  const seeding=seededAt===null,arrivals=[]
  for(const message of fresh){
   seen.add(message.id)
   const group=typeof message.proactive?.group==='string'?message.proactive.group:null,groupSeen=group!==null&&groups.has(group)
   if(group!==null)groups.add(group)
   if(!seeding&&!groupSeen&&message.proactive?.urgency!=='low'&&Date.parse(message.created_at)>=seededAt)arrivals.push(message)
  }
  if(seeding){seededAt=now();return null}
  if(!arrivals.length)return null
  return {items:arrivals.map(message=>{
   const text=String(message.text??''),source=typeof message.proactive?.source?.title==='string'?message.proactive.source.title.trim():''
   if(source)return {id:message.id,title:source,body:(text.startsWith(source+'\n')?text.slice(source.length+1):text).replace(/\n/g,' ').trim()}
   const [title='',...rest]=text.split('\n')
   return {id:message.id,title:title.trim()||'Nova',body:rest.join(' ').trim()}
  })}
 }
 return {observe,reset}
}
