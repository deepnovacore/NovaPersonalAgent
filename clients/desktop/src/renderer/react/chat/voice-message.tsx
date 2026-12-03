import React,{useEffect,useRef,useState} from 'react'
import {Play,Square} from 'lucide-react'
import {t,message,shown} from '../../locale.mjs'
import {ContextMenu,useContextMenu} from '../pages/shared'
import {pcmPeaks,playPcm,type PcmPlayback} from '../pcm-player'

/**
 * A proactive message the host also voiced. The message text is unchanged; `voice` adds the spoken
 * script and the clip length, and the audio itself is fetched page by page on the first play.
 */
const BARS=28,CACHE_LIMIT=4,HEARD_KEY='nova:heard-voice-messages',HEARD_LIMIT=512
type Clip={pcm:Uint8Array,peaks:number[]}
/** Ends the latest play in this window: a clip still loading must neither take over from a newer one nor report an error after it. */
let stopLatest:(()=>void)|undefined
const clips=new Map<string,Clip>(),loading=new Map<string,{clip:Promise<Clip>,wanted:Set<AbortSignal>}>()

function cached(key:string){const clip=clips.get(key);if(clip){clips.delete(key);clips.set(key,clip)}return clip}
function remember(key:string,clip:Clip){clips.delete(key);clips.set(key,clip);while(clips.size>CACHE_LIMIT)clips.delete(clips.keys().next().value!)}
function decode(base64:string){const binary=atob(base64),bytes=new Uint8Array(binary.length);for(let i=0;i<binary.length;i++)bytes[i]=binary.charCodeAt(i);return bytes}
/** Pages are fetched once per clip even when several plays race, and no further page is asked for once none of them wants it. */
function loadClip(c:any,conversationId:string,messageId:string,signal:AbortSignal){
 const key=conversationId+'\n'+messageId,hit=cached(key)
 if(hit)return Promise.resolve(hit)
 let pending=loading.get(key)
 if(!pending){
  const wanted=new Set<AbortSignal>()
  const clip=(async()=>{
   const parts:Uint8Array[]=[];let offset:number|null=0,size=0
   do{
    if(offset!==0&&[...wanted].every(request=>request.aborted))throw Error('cancelled')
    const page:any=await c.command('voice_messages.audio',{conversation_id:conversationId,message_id:messageId,offset})
    if(typeof page?.data!=='string'||page.next_offset!==null&&(!Number.isSafeInteger(page.next_offset)||page.next_offset<=offset!))throw Error('invalid_audio_page')
    const bytes=decode(page.data);parts.push(bytes);size+=bytes.length;offset=page.next_offset
    if(size>16*1024*1024)throw Error('invalid_audio_page')
   }while(offset!==null)
   const pcm=new Uint8Array(size);let at=0
   for(const part of parts){pcm.set(part,at);at+=part.length}
   const clip={pcm,peaks:pcmPeaks(pcm,BARS)};remember(key,clip);return clip
  })().finally(()=>loading.delete(key))
  pending={clip,wanted};loading.set(key,pending)
 }
 pending.wanted.add(signal)
 return pending.clip
}
function loadError(error:any){
 const code=error?.refusal_code??error?.message
 return code==='voice_message_not_found'?t('这条语音已不可用。'):t('语音加载失败：{0}',String(error?.message??error))
}

function readHeard():string[]{try{const rows=JSON.parse(localStorage.getItem(HEARD_KEY)??'[]');return Array.isArray(rows)?rows.filter(id=>typeof id==='string').slice(-HEARD_LIMIT):[]}catch{return[]}}
function markHeard(id:string){try{const rows=readHeard().filter(row=>row!==id);rows.push(id);localStorage.setItem(HEARD_KEY,JSON.stringify(rows.slice(-HEARD_LIMIT)))}catch{/* unavailable storage only loses the dot */}}
export const isHeard=(id:string)=>readHeard().includes(id)

/** Deterministic placeholder bars until the real peaks are known, so the shape does not jump between renders. */
function placeholder(seed:string){let h=2166136261;for(const ch of seed)h=Math.imul(h^ch.charCodeAt(0),16777619);return Array.from({length:BARS},(_,i)=>{h=Math.imul(h^i,16777619)>>>0;return .25+.5*((h>>>8)%100)/100})}
export function formatDuration(ms:number){const seconds=Math.max(1,Math.round((Number.isFinite(ms)?ms:0)/1000));return `${Math.floor(seconds/60)}:${String(seconds%60).padStart(2,'0')}`}

type Props={c:any,message:any,children?:React.ReactNode,footer?:React.ReactNode}
export function VoiceMessage({c,message:voiceMessage,children,footer}:Props){
 const {voice}=voiceMessage,conversationId:string=voiceMessage.conversation_id??c.selectedId,id:string=voiceMessage.id
 const key=conversationId+'\n'+id,[status,setStatus]=useState<'idle'|'loading'|'playing'>('idle'),[progress,setProgress]=useState(0),[error,setError]=useState(''),[expanded,setExpanded]=useState(false),[heard,setHeard]=useState(()=>isHeard(id)),[note,setNote]=useState(''),[peaks,setPeaks]=useState<number[]>(()=>cached(key)?.peaks??placeholder(key))
 const menu=useContextMenu(),generation=useRef(0),request=useRef<AbortController|null>(null),playback=useRef<PcmPlayback|null>(null),live=Boolean(c.voiceId||c.isVoiceConversation||c.dictationId||c.capturePending)
 const hear=()=>{markHeard(id);setHeard(true)}
 const stop=()=>{generation.current++;request.current?.abort();playback.current?.stop();playback.current=null;setStatus('idle');setProgress(0)}
 const play=async()=>{
  // Said where it was asked for, not under every bubble at once.
  if(live){setNote(message('通话或听写进行中，暂时无法播放'));return}
  stopLatest?.();stopLatest=stop
  const token=++generation.current
  const controller=request.current=new AbortController()
  setStatus('loading');setError('')
  try{
   const clip=await loadClip(c,conversationId,id,controller.signal)
   if(token!==generation.current)return
   setPeaks(clip.peaks)
   const started=await playPcm(clip.pcm,controller.signal)
   if(token!==generation.current){started.stop();return}
   playback.current=started;setStatus('playing');if(started.started())hear()
   await started.done
   if(token!==generation.current)return
   playback.current=null;setStatus('idle');setProgress(0)
  }catch(cause){
   if(token!==generation.current)return
   playback.current=null;setStatus('idle');setProgress(0);setError(loadError(cause));setExpanded(true)
  }
 }
 const toggle=()=>status==='idle'?void play():stop()
 const showText=(value:boolean)=>{setExpanded(value);if(value)hear()}
 useEffect(()=>{if(status!=='playing')return;const timer=setInterval(()=>{const active=playback.current;if(active)setProgress(active.duration?active.position()/active.duration:0)},80);return()=>clearInterval(timer)},[status])
 useEffect(()=>{if(live&&status!=='idle')stop()},[live])
 useEffect(()=>()=>{generation.current++;request.current?.abort();playback.current?.stop();playback.current=null;setStatus('idle')},[c.selectedId,key])
 useEffect(()=>{if(!note)return;const timer=setTimeout(()=>setNote(''),2500);return()=>clearTimeout(timer)},[note])
 const copy=async()=>{try{await navigator.clipboard.writeText(voice.script);setNote(message('已复制'))}catch{setNote(message('复制失败'))}}
 const open=(event:any)=>{if(event.defaultPrevented)return;menu.show(event)}
 const label=status==='idle'?t('播放语音'):status==='loading'?t('取消加载'):t('停止播放')
 const scriptId=`voice-script-${id.replace(/[^A-Za-z0-9_-]/gu,'-')}`
 return <div className="voice-message" data-state={status} data-unheard={heard?undefined:'true'} data-expanded={String(expanded)}>
  <div className="voice-row">
   <div className="voice-bubble" role="group" tabIndex={0} aria-label={t('语音消息')} aria-describedby={expanded?scriptId:undefined} onContextMenu={open} onKeyDown={event=>{if(event.key==='ContextMenu'||event.key==='F10'&&event.shiftKey)open(event)}}>
    <button type="button" className="voice-play" aria-disabled={live||undefined} aria-label={label} title={live?t('通话或听写进行中，暂时无法播放'):label} aria-busy={status==='loading'||undefined} onClick={toggle}>{status!=='idle'?<Square size={14} aria-hidden="true"/>:<Play size={16} aria-hidden="true"/>}</button>
    <div className="voice-wave" role="progressbar" aria-label={t('播放进度')} aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(progress*100)} aria-hidden={status==='idle'?true:undefined}>{peaks.map((peak,index)=><i key={index} data-played={status==='playing'&&index/BARS<progress?'true':undefined} style={{height:`${Math.round((.2+.8*peak)*100)}%`}}/>)}</div>
    <time className="voice-duration">{formatDuration(voice.duration_ms)}</time>
   </div>
   {!heard&&<span className="voice-unheard" role="img" aria-label={t('未听')}/>}
  </div>
  {error&&<p className="voice-error" role="alert">{error}</p>}
  {note&&<p className="voice-hint" role="status">{shown(note)}</p>}
  {expanded&&<div className="voice-transcript"><p className="voice-script" id={scriptId}>{voice.script}</p>{children&&<div className="voice-original">{children}</div>}</div>}
  {footer}
  {menu.menu&&<ContextMenu menu={menu.menu} close={menu.close} origin={menu.origin} label={t('语音消息')} items={[
   {label:expanded?t('收起文本'):t('转文本'),onSelect:()=>showText(!expanded)},
   {label:t('复制文本'),onSelect:()=>void copy()},
   {label:t('重新播放'),onSelect:()=>void play(),disabled:live},
  ]}/>}
 </div>
}
