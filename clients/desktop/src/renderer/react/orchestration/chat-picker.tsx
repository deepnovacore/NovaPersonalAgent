import React,{useState} from 'react'
import {Check,MessageSquare,Search,User,Users} from 'lucide-react'
import {t} from '../../locale.mjs'
import {visibleChats} from './onboarding'
import type {FeishuChatChoice} from './types'
import {ago,FilterChips} from './ui'

const FILTERS=[{value:'all',label:'全部'},{value:'group',label:'群聊'},{value:'p2p',label:'单聊'},{value:'selected',label:'已选'}]
const KINDS={group:{label:'群聊',Icon:Users},p2p:{label:'单聊',Icon:User},unknown:{label:'类型未知',Icon:MessageSquare}}

export function ChatPicker({chats,selected,onChange,loading=false,boundElsewhere}:{chats:FeishuChatChoice[];selected:string[];onChange:(ids:string[])=>void;loading?:boolean;boundElsewhere?:ReadonlyMap<string,string>}){
 const [query,setQuery]=useState(''),[filter,setFilter]=useState('all')
 const chosen=new Set(selected)
 const shown=visibleChats(chats,query).filter(chat=>filter==='all'||(filter==='selected'?chosen.has(chat.chat_id):chat.kind===filter))
 const selectable=shown.filter(chat=>!boundElsewhere?.has(chat.chat_id))
 return <>
  <FilterChips label="会话类型" value={filter} onChange={setFilter} options={FILTERS.map(option=>({...option,label:t(option.label)}))}/>
  <div className="orch-search"><Search size={15} aria-hidden="true"/><input type="search" value={query} onChange={event=>setQuery(event.target.value)} placeholder={t('搜索会话')} aria-label={t('搜索会话')} maxLength={80}/></div>
  <div className="orch-list-head"><span role="status" aria-live="polite">{t('已选 {0} / {1}',selected.length,chats.length)}</span><span>
   <button type="button" className="orch-linkbtn" disabled={!selectable.length} onClick={()=>onChange([...new Set([...selected,...selectable.map(chat=>chat.chat_id)])])}>{t('全选当前结果')}</button>
   <button type="button" className="orch-linkbtn" disabled={!selected.length} onClick={()=>onChange([])}>{t('清空')}</button>
  </span></div>
  {shown.length>0?<ul className="orch-chat-list">{shown.map(chat=>{
   const id=chat.chat_id,on=chosen.has(id),bound=boundElsewhere?.get(id),{Icon,label}=KINDS[chat.kind]??KINDS.unknown
   return <li key={id}><label className="orch-chat-row" data-on={on}>
    <input type="checkbox" checked={on} disabled={Boolean(bound&&!on)} onChange={()=>onChange(on?selected.filter(value=>value!==id):[...selected,id])}/>
    <span className="orch-check" aria-hidden="true">{on&&<Check size={12}/>}</span>
    <Icon size={15} aria-hidden="true"/><span className="orch-chat-name">{chat.name}</span>
    <span className="orch-chat-meta">{bound?t('已绑定到 {0}',bound):t(label)}{chat.last_active&&` · ${ago(chat.last_active)}`}</span>
   </label></li>
  })}</ul>:<p className="orch-lead" role="status">{t(chats.length?'没有匹配的会话。':loading?'加载中…':'没有可选会话。')}</p>}
 </>
}
