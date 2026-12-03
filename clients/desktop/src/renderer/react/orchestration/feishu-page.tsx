import React,{useState} from 'react'
import {Button} from '@radix-ui/themes'
import {Pause,Play,ListChecks,Inbox,MessageSquare} from 'lucide-react'
import {t} from '../../locale.mjs'
import {useOrch} from './context'
import {CardFeed} from './cards'
import {FeishuWizard} from './feishu-wizard'
import {needsOnboarding} from './onboarding'
import {liveCards} from './types'
import {Empty,ErrorBox,Skeleton,Tag,ago,errorText,useRemembered} from './ui'
import {ALL_CHATS,ChatFilter} from './chat-filter'

export function FeishuPage({requestedChat,clearRequestedChat}:{requestedChat?:string|null;clearRequestedChat?:()=>void}={}){
 const {orch,command,connected,run}=useOrch()
 const [reselect,setReselect]=useState(false),[error,setError]=useState('')
 const followed=(orch?.feishu.chats??[]).filter(chat=>chat.selected),[rememberedChat,setChat]=useRemembered('nova:feishu-chat-filter',[ALL_CHATS,...followed.map(item=>item.chat_id)],ALL_CHATS)
 if(!orch)return <section className="orch-page"><Skeleton/></section>
 if(needsOnboarding(orch)||reselect)return <section className="orch-page"><FeishuWizard onDone={()=>setReselect(false)} onCancel={needsOnboarding(orch)?undefined:()=>setReselect(false)}/></section>
 const chat=requestedChat&&followed.some(item=>item.chat_id===requestedChat)?requestedChat:rememberedChat
 const f=orch.feishu,all=liveCards(orch,'feishu'),cards=chat===ALL_CHATS?all:all.filter(card=>card.source.chat_id===chat),counts:Record<string,number>={},paused=f.state==='paused',selected=f.chats.filter(c=>c.selected).length
  for(const card of all)if(card.source.chat_id&&['suggest','would_auto_run'].includes(card.source.disposition))counts[card.source.chat_id]=(counts[card.source.chat_id]??0)+1
  const recover=paused||f.state==='error'
  const toggle=async()=>{setError('');try{await command(recover?'orch.feishu.resume':'orch.feishu.pause')}catch(e){setError(errorText(e))}}
 return <section className="orch-page" aria-label={t('飞书工作')}>
  <header className="orch-page-head">
   <div><h2>{t('飞书工作')}</h2><p className="orch-sub">{t('已关注 {0} 个会话',selected)}{f.last_sync_at&&<> · {t('上次同步 {0}',ago(f.last_sync_at))}</>}{f.last_event_at&&<> · {t('最近消息 {0}',ago(f.last_event_at))}</>}</p></div>
   <div className="orch-head-actions"><Tag tone={f.state==='error'?'error':paused?'muted':'ok'}>{t(f.state==='error'?'同步异常':paused?'已暂停':f.last_sync_at?'用户账号已连接':'正在同步')}</Tag>
     <Button variant="soft" size="2" disabled={!connected} onClick={()=>void run(toggle)}>{recover?<Play size={14}/>:<Pause size={14}/>}{t(recover?'恢复':'暂停')}</Button>
    <Button variant="ghost" size="2" onClick={()=>setReselect(true)}><ListChecks size={14}/>{t('重新选择会话')}</Button></div>
  </header>
  {(f.error||error)&&<ErrorBox message={error||f.error!}/>}
  {paused&&<p className="orch-banner" role="status">{t('已暂停：不会生成新卡片，已有卡片仍可操作。')}</p>}
  {followed.length>0&&<ChatFilter chats={followed} counts={counts} value={chat} onChange={id=>{setChat(id);clearRequestedChat?.()}}/>}
  {cards.length?<CardFeed cards={cards}/>:<Empty Icon={f.chats.length?Inbox:MessageSquare} title={chat===ALL_CHATS?'暂时没有需要处理的消息':'这个会话暂时没有需要处理的消息'} hint="被关注的会话里出现需要你行动的消息时，会在这里生成卡片。"/>}
 </section>
}
