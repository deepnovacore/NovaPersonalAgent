import React,{useEffect,useReducer,useState} from 'react'
import {Button,Tooltip} from '@radix-ui/themes'
import {Check,ArrowLeft,ArrowRight,MessageSquare,Eye,Lightbulb,AlertTriangle} from 'lucide-react'
import {t} from '../../locale.mjs'
import {useOrch} from './context'
import {ChatPicker} from './chat-picker'
import {STEPS,canAdvance,initialWizard,wizardReducer} from './onboarding'
import {FEISHU_MODES,TIER,unwrapList,type FeishuChatChoice} from './types'
import {ErrorBox,errorText} from './ui'

const STEP_LABEL={connect:'连接状态',chats:'选择会话',mode:'主动程度'} as const
export function FeishuWizard({onDone,onCancel}:{onDone:()=>void;onCancel?:()=>void}){
 const {orch,command,connected,openSettings}=useOrch()
 const feishu=orch!.feishu
 const mode=orch?.policies.find(p=>p.source==='feishu')?.mode
 const [state,dispatch]=useReducer(wizardReducer,undefined,()=>initialWizard(feishu.chats,mode==='auto'?'auto':'suggest'))
 const [busy,setBusy]=useState(false),[error,setError]=useState('')
 const [fetched,setFetched]=useState<FeishuChatChoice[]|null>(null)
 const chats=fetched??feishu.chats.map(chat=>({...chat,kind:'unknown' as const}))
 // The snapshot only carries chats that were already configured; the full candidate list comes from the command.
 useEffect(()=>{
  let live=true
  command('orch.feishu.chats').then(r=>{if(!live)return;const list=unwrapList<FeishuChatChoice>(r,'chats');setFetched(list);dispatch({type:'all',ids:list.filter(c=>c.selected).map(c=>c.chat_id)})}).catch(e=>{if(live)setError(errorText(e))})
  return()=>{live=false}
 },[])
  const linked=connected,index=STEPS.indexOf(state.step)
 // The runtime snapshot says whether Feishu itself is authorized; the settings page owns that flow.
 const feishuLinked=feishu.state==='ready'||feishu.state==='paused'
 const finish=async()=>{
  setBusy(true);setError('')
  try{
   await command('orch.feishu.configure',{chat_ids:state.selected})
   const current=orch?.policies.find(p=>p.source==='feishu')
   await command('orch.policy.set',{source:'feishu',mode:state.mode,daily_budget:current?.daily_budget??5,allowed_actions:current?.allowed_actions??['analyze']})
   await command('orch.feishu.resume')
   onDone()
  }catch(e){setError(errorText(e))}finally{setBusy(false)}
 }
 return <section className="orch-wizard" aria-label={t('飞书工作引导')}>
  <ol className="orch-steps-bar" aria-label={t('设置步骤')}>{STEPS.map((s,i)=><li key={s} data-state={i<index?'done':i===index?'current':'todo'} aria-current={i===index?'step':undefined}><span className="orch-step-num">{i<index?<Check size={12} aria-hidden="true"/>:i+1}</span>{t(STEP_LABEL[s])}</li>)}</ol>
  {state.step==='connect'&&<div className="orch-panel"><h2>{t('连接飞书')}</h2><p className="orch-lead">{t('NearSide 使用你在设置里授权的飞书账号，定期读取已关注会话的新消息。')}</p>
    <div className="orch-conn" data-ok={linked}><MessageSquare size={18} aria-hidden="true"/><div><strong>{linked?t('NearSide 运行时已连接'):t('NearSide 运行时未连接')}</strong><p>{t('在 NearSide 的连接器设置中登录飞书并授权读取消息。完成设置后即可开始同步。')}</p></div></div>
    {!feishuLinked&&<Button variant="soft" onClick={()=>openSettings('connectors')}>{t('去设置连接')}</Button>}</div>}
  {state.step==='chats'&&<div className="orch-panel"><h2>{t('选择要关注的会话')}</h2><p className="orch-lead">{t('只有被选中的群聊和个人会话才会被检查；消息先经过规则筛选，才会生成卡片。')}</p>
   <ChatPicker chats={chats} selected={state.selected} loading={fetched===null&&!error} onChange={ids=>dispatch({type:'selection',ids})}/></div>}
  {state.step==='mode'&&<div className="orch-panel"><h2>{t('NearSide 可以多主动？')}</h2>
   <div className="orch-modes" role="radiogroup" aria-label={t('主动程度')}>
    {([['suggest',Lightbulb,FEISHU_MODES.ask,'你点「派遣智能体」后才会执行。'],['auto',Eye,FEISHU_MODES.auto,TIER.autoHint]] as const).map(([value,Icon,title,hint])=>{
     const automatic=value==='auto'
     const description=automatic?`${t(TIER.autoWarning)} · ${t(hint)}`:t(hint)
     return <Tooltip key={value} content={description}><button type="button" role="radio" aria-checked={state.mode===value} aria-description={description} data-active={state.mode===value} onClick={()=>dispatch({type:'mode',mode:value})}><Icon size={18} aria-hidden="true"/><strong>{t(title)}{automatic&&<AlertTriangle className="orch-mode-warning" size={14} aria-hidden="true"/>}</strong></button></Tooltip>
    })}
   </div></div>}
  {error&&<ErrorBox message={error}/>}
  <div className="orch-wizard-nav">
   {index>0?<Button variant="ghost" onClick={()=>dispatch({type:'back'})}><ArrowLeft size={14}/>{t('上一步')}</Button>:onCancel?<Button variant="ghost" onClick={onCancel}>{t('取消')}</Button>:<span/>}
   {state.step==='mode'?<Button disabled={busy||!connected} aria-busy={busy} onClick={()=>void finish()}>{t('完成')}</Button>:<Button disabled={!canAdvance(state,linked)} onClick={()=>dispatch({type:'next'})}>{t('下一步')}<ArrowRight size={14}/></Button>}
  </div>
 </section>
}
