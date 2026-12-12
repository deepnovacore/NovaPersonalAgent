import React,{useMemo} from 'react'
import {Button} from '@radix-ui/themes'
import {ShieldQuestion,Flag} from 'lucide-react'
import {t} from '../../locale.mjs'
import {aggregateToolTraceState,toolTraceStateLabel} from '../../chat-tool-trace.mjs'
import {Markdown} from '../chat/markdown'
import type {WorkerThreadItem} from './types'
import {ago} from './ui'

const ROLE={agent:'智能体',user:'你',router:'NearSide'} as const
export type Decide=(requestId:string,allow:boolean)=>void
type Tool=Extract<WorkerThreadItem,{kind:'tool'}>
type ThreadBlock=Exclude<WorkerThreadItem,Tool>|{kind:'tools';items:Tool[]}

function threadBlocks(items:WorkerThreadItem[]):ThreadBlock[]{
 const blocks:ThreadBlock[]=[],calls=new Map<string,{items:Tool[];index:number}>()
 for(const item of items){
  const previous=blocks.at(-1)
  if(item.kind==='tool'){
   const recorded=item.call_id?calls.get(item.call_id):undefined
   if(recorded){recorded.items[recorded.index]=item;continue}
   const group=previous?.kind==='tools'?previous:{kind:'tools' as const,items:[]}
   if(group!==previous)blocks.push(group)
   if(item.call_id)calls.set(item.call_id,{items:group.items,index:group.items.length})
   group.items.push(item)
  }else if(item.kind==='message'&&item.role==='agent'&&previous?.kind==='message'&&previous.role==='agent'){
   previous.text+=item.text
  }else blocks.push({...item})
 }
 return blocks
}

export function ThreadTimeline({items,decide,disabled}:{items:WorkerThreadItem[];decide:Decide;disabled:boolean}){
 const blocks=useMemo(()=>threadBlocks(items),[items])
 return <>{blocks.map((item,i)=>{
  const previous=blocks[i-1]
  const repeated=item.kind==='report'&&previous?.kind==='message'&&previous.role==='agent'&&previous.text.trim()===item.report.summary.trim()
  return <ThreadItem key={i} item={item} disabled={disabled} decide={decide} repeated={repeated}/>
 })}</>
}

const TOOL_STATE={running:'running',done:'ok',failed:'error'} as const
function ThreadItem({item,decide,disabled,repeated}:{item:ThreadBlock;decide:Decide;disabled:boolean;repeated:boolean}){
 if(item.kind==='notice')return <div className="orch-msg" data-role="router"><span className="orch-msg-role">NearSide<time>{ago(item.at)}</time></span><p>{t('记录损坏，已跳过')}</p></div>
 if(item.kind==='message')return <div className="orch-msg" data-role={item.role}><span className="orch-msg-role">{t(item.role==='agent'?'执行过程':ROLE[item.role])}<time>{ago(item.at)}</time></span>{item.role==='agent'?<Markdown text={item.text}/>:<p>{item.text}</p>}</div>
 if(item.kind==='tools'){
  const tools=item.items.map(tool=>{
   const title=tool.title.replace(/ · 失败$/u,'')
   return {...tool,title,state:title!==tool.title?'error':TOOL_STATE[tool.status]}
  })
  const state=aggregateToolTraceState(tools)
  const status=toolTraceStateLabel(state),running=tools.find(tool=>tool.state==='running')
  if(tools.length===1)return <div className="chat-tool-trace chat-tool-trace-static orch-tool-group" data-state={state} data-live={Boolean(running)}>
   <span className="chat-tool-trace-dot" data-state={state} aria-hidden="true"/><span className="chat-tool-trace-label">{tools[0].title}</span><span className="chat-tool-trace-note" title={ago(tools[0].at)}>{status}</span>
  </div>
  const label=t('{0} 次工具调用',tools.length)
  return <details className="chat-tool-trace orch-tool-group" data-state={state}>
   <summary className="chat-tool-trace-summary"><span className="chat-tool-trace-dot" data-state={state} aria-hidden="true"/><span className="chat-tool-trace-label">{label}</span><span className="chat-tool-trace-note">{status}{running&&state==='running'?' · '+running.title:''}</span></summary>
   <ol className="chat-tool-trace-items">{tools.map((tool,i)=><li key={tool.call_id??i} className="chat-tool-trace-item" data-state={tool.state}><span className="chat-tool-trace-dot" aria-hidden="true"/><span className="chat-tool-trace-label">{tool.title}</span><span className="chat-tool-trace-note">{toolTraceStateLabel(tool.state)} · {ago(tool.at)}</span></li>)}</ol>
  </details>
 }
 if(item.kind==='permission')return <div className="orch-perm" data-decision={item.decision} role={item.decision==='pending'?'group':undefined} aria-label={t('权限请求')}>
  <ShieldQuestion size={16} aria-hidden="true"/><div><strong>{t('需要你的许可')}</strong><p>{item.summary}</p>
   {item.decision==='pending'?<div className="orch-perm-actions"><Button size="2" disabled={disabled} onClick={()=>decide(item.request_id,true)}>{t('允许一次')}</Button><Button size="2" variant="soft" color="gray" disabled={disabled} onClick={()=>decide(item.request_id,false)}>{t('拒绝')}</Button></div>
   :<span className="orch-perm-result">{t(item.decision==='allowed'?'已允许':item.decision==='denied'?'已拒绝':'已过期')}</span>}</div></div>
 const r=item.report
 return <div className="orch-report" data-state={r.state}><Flag size={14} aria-hidden="true"/><div><strong>{t('汇报')}</strong>{!repeated&&<p>{r.summary}</p>}{r.attention&&<p className="orch-attn">{r.attention.prompt}</p>}</div></div>
}
