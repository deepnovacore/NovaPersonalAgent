import React,{useState} from 'react'
import {Segmented} from '../ui/kit'
import {usePage,t} from './shared'
import {ProfilePage} from './profile'
import {DiarySection,MemorySection} from './memory'
import {AssistantPage,UserNameRow} from './assistant'
import {assistantNameIn} from '../../persona-file.mjs'
import {currentLanguage} from '../../locale.mjs'

type Section='about'|'memory'|'diary'
const STRENGTH:Record<string,string>={off:'不加个性',light:'一点点个性',standard:'满满个性'}
const SCOPES:Record<string,string>={chat:'主对话',diary:'日记',memory:'记忆',impression:'印象',tasks:'任务'}

/**
 * The assistant's own page, opened from its portrait in the chat header: one portrait, its name and what its persona
 * reaches, then 关于你 · 记忆 · 日记 as on the phone. The portrait (or ✎) opens 编辑人设; ‹ comes back.
 */
export function AssistantHome(){
 const {identity,snapshot:s}=usePage(),[section,setSection]=useState<Section>('about'),[editing,setEditing]=useState(false)
 // The runtime's name wins over the desktop's copy once a snapshot carries one.
 const name=assistantNameIn(((s?.soul?.assistant_name||identity?.profile?.assistantName||'NearSide')+'').trim()||'NearSide',currentLanguage()),src=identity?.profile?.avatar??identity?.defaultAvatar
 if(editing)return <AssistantPage onBack={()=>setEditing(false)}/>
 const soul=s?.soul,strength=soul?.strength??'light',scopes:string[]=Array.isArray(soul?.scopes)?soul.scopes:[]
 const reach=soul?(strength==='off'?t(STRENGTH.off):`${t(STRENGTH[strength]??STRENGTH.light)} · ${t('{0}里生效',scopes.filter(id=>SCOPES[id]).map(id=>t(SCOPES[id])).join(currentLanguage()==='en'?', ':'、'))}`):''
 const sections:{value:Section,label:string}[]=[{value:'about',label:t('关于你')},{value:'memory',label:t('记忆')},...(s?.capabilities?.memory?.diaries?[{value:'diary' as Section,label:t('日记')}]:[])]
 const shown=sections.some(item=>item.value===section)?section:'about'
 return <div className="assistant-home">
  <header className="assistant-home-head">
   <button type="button" className="assistant-home-portrait" aria-label={t('编辑人设')} title={t('编辑人设')} onClick={()=>setEditing(true)}>{src&&<img src={src} alt=""/>}<span className="assistant-home-edit" aria-hidden="true">✎</span></button>
   <div><h2>{name}</h2>{reach&&<p className="assistant-home-reach">{reach}</p>}</div>
  </header>
  <Segmented className="schedule-tabs assistant-home-tabs" label={name} value={shown} options={sections} onChange={value=>setSection(value)}/>
  {shown==='about'?<><UserNameRow/><ProfilePage withMemory={false} heading={false}/></>:shown==='memory'?<MemorySection/>:<DiarySection/>}
 </div>
}
