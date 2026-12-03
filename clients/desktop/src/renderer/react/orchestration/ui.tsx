import React from 'react'
import {AlertTriangle,Info,type LucideIcon} from 'lucide-react'
import {Button,Tooltip} from '@radix-ui/themes'
import {t,currentLanguage} from '../../locale.mjs'
import {HOST_REFUSALS,refusalText} from '../../host-refusals.mjs'
import type {WorkerState} from './types'

export function ago(iso:string|null|undefined,now=Date.now()){
 const time=iso?Date.parse(iso):NaN
 if(!Number.isFinite(time))return ''
 const m=Math.max(0,Math.round((now-time)/60000))
 if(m<1)return t('刚刚')
 if(m<60)return t('{0} 分钟前',m)
 if(m<1440)return t('{0} 小时前',Math.round(m/60))
 return new Date(time).toLocaleDateString(currentLanguage(),{month:'short',day:'numeric'})
}
export function duration(start:string,end:string|number=Date.now()){
 const s=Math.max(0,Math.round((new Date(end).getTime()-Date.parse(start))/1000))
 return s<60?`${s}s`:s<3600?`${Math.floor(s/60)}m ${s%60}s`:`${Math.floor(s/3600)}h ${Math.floor(s%3600/60)}m`
}
export const STATE_LABEL:Record<WorkerState,string>={queued:'排队中',working:'工作中',waiting:'等待你确认',ready:'已完成',blocked:'受阻',failed:'失败',cancelled:'已取消',unknown:'状态待核实'}
const STATE_TONE:Record<WorkerState,string>={queued:'muted',working:'progress',waiting:'attention',ready:'ok',blocked:'warn',failed:'error',cancelled:'muted',unknown:'warn'}
export function StatusDot({state,dotOnly=false}:{state:WorkerState;dotOnly?:boolean}){
 return <span className="orch-status" data-tone={STATE_TONE[state]} data-state={state}><span className="orch-dot" aria-hidden="true"/>{!dotOnly&&t(STATE_LABEL[state])}</span>
}
export function Tag({tone='muted',children,hint}:{tone?:string;children:React.ReactNode;hint?:string}){
 const tag=<span className="orch-tag" data-tone={tone} tabIndex={hint?0:undefined}>{children}</span>
 return hint?<Tooltip content={t(hint)}>{tag}</Tooltip>:tag
}
/** An info icon whose explanation lives in a hover/focus tooltip rather than in page text. */
export function InfoTip({label,text}:{label:string;text:string}){
 return <Tooltip content={t(text)}><button type="button" className="orch-iconbtn orch-backend-info" aria-label={t(label)}><Info size={14} aria-hidden="true"/></button></Tooltip>
}
export function Skeleton({rows=3}:{rows?:number}){
 return <div className="orch-skeleton" role="status" aria-busy="true" aria-label={t('加载中…')}>{Array.from({length:rows},(_,i)=><div key={i} className="orch-skeleton-card" aria-hidden="true"><span/><span/><span/></div>)}</div>
}
export function Empty({Icon,title,hint,children}:{Icon:LucideIcon;title:string;hint?:string;children?:React.ReactNode}){
 return <div className="orch-empty"><span className="orch-empty-icon" aria-hidden="true"><Icon size={22}/></span><h3>{t(title)}</h3>{hint&&<p>{t(hint)}</p>}{children}</div>
}
export function ErrorBox({message,onRetry}:{message:string;onRetry?:()=>void}){
 return <div className="orch-error" role="alert"><AlertTriangle size={16} aria-hidden="true"/><p>{message}</p>{onRetry&&<Button variant="soft" size="1" onClick={onRetry}>{t('重试')}</Button>}</div>
}
export function Segmented<T extends string>({label,value,options,onChange,disabled}:{label:string;value:T;options:{value:T;label:string;hint?:string;warning?:string}[];onChange:(v:T)=>void;disabled?:boolean}){
 return <div className="orch-segmented" role="radiogroup" aria-label={t(label)}>{options.map(o=>{
  const hint=[o.warning,o.hint].filter((part):part is string=>!!part).map(part=>t(part)).join(' · ')
  const button=<button key={o.value} type="button" role="radio" aria-checked={value===o.value} aria-description={hint||undefined} disabled={disabled} data-active={value===o.value} onClick={()=>onChange(o.value)}>{t(o.label)}{o.warning&&<AlertTriangle className="orch-mode-warning" size={13} aria-hidden="true"/>}</button>
  return hint?<Tooltip key={o.value} content={hint}>{button}</Tooltip>:button
 })}</div>
}
const rawError=(error:any)=>String(error?.message??error??'').trim()
export const errorText=(error:any)=>(Object.hasOwn(HOST_REFUSALS,rawError(error))?refusalText(rawError(error)):rawError(error)).replace(/(?:\/(?:Users|private|var|tmp|home)\/)[^\s'"]*/g,p=>p.split('/').pop()||'').slice(0,200)

const memory=(key:string)=>({read:()=>{try{return localStorage.getItem(key)}catch{return null}},write:(value:string)=>{try{localStorage.setItem(key,value)}catch{ /* a remembered filter is a convenience */ }}})
/** A filter choice remembered per key; an unknown stored value falls back to the first option. */
export function useRemembered(key:string,allowed:readonly string[],initial:string){
 const store=React.useMemo(()=>memory(key),[key]),[value,set]=React.useState(()=>{const saved=store.read();return saved&&allowed.includes(saved)?saved:initial})
 return [allowed.includes(value)?value:initial,(next:string)=>{set(next);store.write(next)}] as const
}
export function FilterChips({label,value,options,onChange}:{label:string;value:string;options:{value:string;label:string;count?:number}[];onChange:(value:string)=>void}){
 return <div className="orch-chips" role="group" aria-label={t(label)}>{options.map(option=><button key={option.value} type="button" className="orch-chip" aria-pressed={value===option.value} onClick={()=>onChange(option.value)}>{option.label}{option.count!==undefined&&option.count>0&&<span className="orch-chip-count">{option.count}</span>}</button>)}</div>
}
