import React,{useRef,useState} from 'react'
import {Switch} from '@radix-ui/themes'
import {t} from '../../locale.mjs'
import {useOrch} from './context'
import {FEISHU_MODES,TIER,type OrchPolicy,type PolicyMode,type SourceKind} from './types'
import {InfoTip,Segmented,errorText} from './ui'

const SOURCE_LABEL:Record<SourceKind,string>={github:'GitHub',feishu:'飞书',agent:'智能体'}
export const MODES:{value:PolicyMode;label:string;hint:string;warning?:string}[]=[
 {value:'suggest',label:TIER.ask,hint:TIER.askHint},
 {value:'auto',label:TIER.auto,hint:TIER.autoHint,warning:TIER.autoWarning},
]

export function PolicyRow({policy}:{policy:OrchPolicy}){
 const {command,connected}=useOrch(),[error,setError]=useState(''),[budget,setBudget]=useState(String(policy.daily_budget)),last=useRef<PolicyMode>(policy.mode==='off'?'suggest':policy.mode),on=policy.mode!=='off'
 const feishu=policy.source==='feishu',mode=feishu&&policy.mode==='observe'?'suggest':policy.mode
 if(on)last.current=mode
 const save=async(patch:Partial<OrchPolicy>)=>{
  setError('')
  try{await command('orch.policy.set',{source:policy.source,mode:policy.mode,daily_budget:policy.daily_budget,allowed_actions:policy.allowed_actions,...patch})}
  catch(e){setError(errorText(e))}
 }
 const name=t(SOURCE_LABEL[policy.source])
 return <div className="orch-policy" data-source={policy.source}>
  <div className="orch-policy-row"><h4>{name}</h4><span className="orch-policy-controls"><label className="orch-policy-switch"><Switch size="1" checked={on} disabled={!connected} aria-label={`${name} · ${t('启用')}`} onCheckedChange={v=>void save({mode:v?last.current:'off'})}/>{t('启用')}</label><span data-off={!on} className="orch-policy-modes"><Segmented label={`${name} · ${t('主动程度')}`} value={on?mode:last.current} options={feishu?MODES.map(option=>({...option,label:option.value==='auto'?FEISHU_MODES.auto:FEISHU_MODES.ask,hint:option.value==='auto'?option.hint:'你点「派遣智能体」后才会执行。'})):MODES} disabled={!connected||!on} onChange={mode=>void save({mode})}/></span></span></div>
  {!feishu&&policy.mode==='observe'&&<p className="orch-sub">{t('当前仍是试运行，请选择一种执行方式。')}</p>}
  {on&&<div className="orch-policy-row"><span className="orch-policy-budget"><label>{t('每日预算')}<input type="number" min={0} max={500} value={budget} disabled={!connected} aria-label={`${name} · ${t('每日预算')}`} onChange={e=>setBudget(e.target.value)} onBlur={()=>{const n=Math.max(0,Math.min(500,Math.round(Number(budget))||0));setBudget(String(n));if(n!==policy.daily_budget)void save({daily_budget:n})}}/></label><InfoTip label="每日预算说明" text="每天最多生成的事项数"/></span></div>}
  {error&&<p className="orch-inline-error" role="alert">{error}</p>}
 </div>
}
export function PolicyPanel({sources}:{sources?:SourceKind[]}){
 const {orch}=useOrch()
 const rows=(orch?.policies??[]).filter(p=>!sources||sources.includes(p.source))
 return <div className="orch-policies">{rows.map(p=><PolicyRow key={p.source} policy={p}/>)}</div>
}
