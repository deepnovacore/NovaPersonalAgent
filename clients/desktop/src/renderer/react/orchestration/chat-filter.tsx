import React,{useState} from 'react'
import {Popover} from '@radix-ui/themes'
import {ChevronDown,Search,Users,User} from 'lucide-react'
import {t} from '../../locale.mjs'
import type {FeishuChatChoice} from './types'
import {FilterChips} from './ui'

export const CHIP_LIMIT=5
export const ALL_CHATS='all'

/** Few followed conversations show as chips; more open a searchable popover. Names are plain text, never identities. */
export function ChatFilter({chats,counts,value,onChange}:{chats:FeishuChatChoice[];counts:Record<string,number>;value:string;onChange:(id:string)=>void}){
 const [query,setQuery]=useState(''),[open,setOpen]=useState(false)
 const total=Object.values(counts).reduce((sum,n)=>sum+n,0)
 if(chats.length<=CHIP_LIMIT)return <FilterChips label="按会话筛选" value={value} onChange={onChange} options={[{value:ALL_CHATS,label:t('全部'),count:total},...chats.map(chat=>({value:chat.chat_id,label:chat.name,count:counts[chat.chat_id]??0}))]}/>
 const q=query.trim().toLowerCase(),shown=chats.filter(chat=>!q||chat.name.toLowerCase().includes(q)),current=chats.find(chat=>chat.chat_id===value)
 const pick=(id:string)=>{onChange(id);setOpen(false);setQuery('')}
 return <Popover.Root open={open} onOpenChange={setOpen}>
  <Popover.Trigger><button type="button" className="orch-chip orch-chip-select" aria-haspopup="listbox" aria-expanded={open} aria-label={t('按会话筛选')}>{current?.kind==='p2p'?<User size={13} aria-hidden="true"/>:<Users size={13} aria-hidden="true"/>}<span>{current?.name??t('全部会话')}</span>{current?<span className="orch-chip-count">{counts[current.chat_id]??0}</span>:total>0&&<span className="orch-chip-count">{total}</span>}<ChevronDown size={13} aria-hidden="true"/></button></Popover.Trigger>
  <Popover.Content size="1" align="start" className="orch-chat-popover">
   <div className="orch-search"><Search size={14} aria-hidden="true"/><input type="search" value={query} onChange={event=>setQuery(event.target.value)} placeholder={t('搜索会话')} aria-label={t('搜索会话')} maxLength={80}/></div>
   <ul className="orch-chat-options" role="listbox" aria-label={t('已关注的会话')}>
    {!q&&<li role="option" aria-selected={value===ALL_CHATS}><button type="button" onClick={()=>pick(ALL_CHATS)}><span>{t('全部会话')}</span>{total>0&&<span className="orch-chip-count">{total}</span>}</button></li>}
    {shown.map(chat=><li key={chat.chat_id} role="option" aria-selected={value===chat.chat_id}><button type="button" onClick={()=>pick(chat.chat_id)}><span>{chat.name}</span>{(counts[chat.chat_id]??0)>0&&<span className="orch-chip-count">{counts[chat.chat_id]}</span>}</button></li>)}
    {!shown.length&&<li className="orch-sub" role="status">{t('没有匹配的会话。')}</li>}
   </ul>
  </Popover.Content>
 </Popover.Root>
}
