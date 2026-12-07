import React,{useState} from 'react'
import {Laptop,Smartphone} from 'lucide-react'
import {t} from '../../locale.mjs'

export type MentionDevice={device?:string,name:string,kind:'desktop'|'phone'}

/** Devices offered while the draft is still "@" plus the start of a name (the host hands "@名字 …" to that device, 15 §P4). */
export function mentionCandidates(draft:string,devices:readonly MentionDevice[]):MentionDevice[]{
 const match=/^[@＠]([^\n]*)$/u.exec(draft)
 if(!match)return []
 const query=match[1]!.toLowerCase()
 // A whole name followed by a space has been chosen: the menu steps aside.
 const picked=query.trimEnd()
 if(picked.length<query.length&&devices.some(device=>device.name.toLowerCase()===picked)&&!devices.some(device=>device.name.toLowerCase().startsWith(query)))return []
 return devices.filter(device=>device.name&&device.name.toLowerCase().startsWith(query))
}

/** The "@" dropdown above the chat draft: arrows move, Enter or Tab picks, Escape closes. */
export function useDeviceMention({draft,devices,enabled,choose}:{draft:string,devices:readonly MentionDevice[],enabled:boolean,choose:(text:string)=>void}){
 const [active,setActive]=useState(0),[dismissed,setDismissed]=useState<string|null>(null)
 const candidates=enabled&&dismissed!==draft?mentionCandidates(draft,devices):[]
 const index=Math.min(active,Math.max(0,candidates.length-1))
 const pick=(device:MentionDevice)=>{setActive(0);choose(`@${device.name} `)}
 const keyDown=(event:React.KeyboardEvent):boolean=>{
  if(!candidates.length||event.nativeEvent.isComposing)return false
  if(event.key==='ArrowDown'||event.key==='ArrowUp'){setActive((index+(event.key==='ArrowDown'?1:candidates.length-1))%candidates.length);return true}
  if((event.key==='Enter'&&!event.shiftKey)||event.key==='Tab'){pick(candidates[index]!);return true}
  if(event.key==='Escape'){setDismissed(draft);return true}
  return false
 }
 const element=candidates.length?<div className="device-mention-menu" role="listbox" aria-label={t('交给哪台设备')}>
  <p className="device-mention-hint">{t('交给这台设备去做，结果会回到这里')}</p>
  {candidates.map((device,i)=><button type="button" key={device.device??device.name} role="option" aria-selected={i===index} className="device-mention-option" data-active={i===index?'true':undefined} onMouseDown={event=>{event.preventDefault();pick(device)}} onMouseEnter={()=>setActive(i)}>
   {device.kind==='phone'?<Smartphone size={14} aria-hidden="true"/>:<Laptop size={14} aria-hidden="true"/>}<span>{device.name}</span><span className="device-mention-kind">{t(device.kind==='phone'?'手机':'电脑')}</span>
  </button>)}
 </div>:null
 return {element,keyDown,open:candidates.length>0}
}
