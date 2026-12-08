import React,{useState} from 'react'
import {Segmented} from '../ui/kit'
import {usePage,t} from './shared'
import {ProfilePage} from './profile'
import {DiarySection,MemorySection} from './memory'
import {AssistantPage} from './assistant'
import {assistantNameIn} from '../../persona-file.mjs'
import {currentLanguage} from '../../locale.mjs'

type Section='about'|'memory'|'diary'|'persona'
/** The assistant's own page, opened from its portrait: 关于你 · 记忆 · 日记 like the phone, plus 人设 for the persona card. */
export function AssistantHome(){
 const {identity,snapshot:s}=usePage(),[section,setSection]=useState<Section>('about')
 // The runtime's name wins over the desktop's copy once a snapshot carries one.
 const name=assistantNameIn(((s?.soul?.assistant_name||identity?.profile?.assistantName||'Nova')+'').trim()||'Nova',currentLanguage()),src=identity?.profile?.avatar??identity?.defaultAvatar
 const sections:{value:Section,label:string}[]=[{value:'about',label:t('关于你')},{value:'memory',label:t('记忆')},...(s?.capabilities?.memory?.diaries?[{value:'diary' as Section,label:t('日记')}]:[]),{value:'persona',label:t('人设')}]
 const shown=sections.some(item=>item.value===section)?section:'about'
 return <div className="assistant-home">
  <header className="assistant-home-head">{src&&<button type="button" className="assistant-home-portrait" title={t('编辑人设')} onClick={()=>setSection('persona')}><img src={src} alt={t('{0} 的头像',name)}/></button>}<h2>{name}</h2></header>
  <Segmented className="schedule-tabs assistant-home-tabs" label={name} value={shown} options={sections} onChange={value=>setSection(value)}/>
  {shown==='about'?<ProfilePage withMemory={false} heading={false}/>:shown==='memory'?<MemorySection/>:shown==='diary'?<DiarySection/>:<AssistantPage/>}
 </div>
}
