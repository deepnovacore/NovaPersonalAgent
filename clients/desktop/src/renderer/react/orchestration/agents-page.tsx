import React from 'react'
import {Bot,ChevronRight,Clock} from 'lucide-react'
import {t} from '../../locale.mjs'
import {useOrch} from './context'
import {workerGroup,type WorkerGroup,type WorkerView} from './types'
import {Empty,Skeleton,StatusDot,Tag,duration,ago} from './ui'
import {WorkerPage} from './worker-page'

const GROUPS:{id:WorkerGroup;label:string}[]=[{id:'attention',label:'需要你处理'},{id:'active',label:'工作中'},{id:'done',label:'已完成'}]
export function WorkerRow({worker,onOpen}:{worker:WorkerView;onOpen:(id:string)=>void}){
 const live=workerGroup(worker)!=='done',report=worker.last_report
 return <li><button type="button" className="orch-worker" data-state={worker.state} onClick={()=>onOpen(worker.worker_id)}>
  <span className="orch-worker-main"><span className="orch-worker-title">{worker.title}</span>
   <span className="orch-worker-meta"><StatusDot state={worker.state}/>{worker.workspace_id?<><Tag>{worker.workspace_name}</Tag><Tag>{worker.backend}</Tag></>:<Tag>{t('通用智能体')}</Tag>}{worker.controller==='user'&&<Tag tone="accent">{t('你已接管')}</Tag>}</span>
   {report&&<span className="orch-worker-report">{report.attention?.prompt??report.summary}</span>}</span>
  <span className="orch-worker-side"><span className="orch-worker-time"><Clock size={12} aria-hidden="true"/>{live?duration(worker.started_at):ago(worker.updated_at)}</span><ChevronRight size={16} aria-hidden="true"/></span>
 </button></li>
}
export function AgentsPage({selected,onSelect}:{selected:string|null;onSelect:(id:string|null)=>void}){
 const {orch}=useOrch()
 if(!orch)return <section className="orch-page"><Skeleton/></section>
 if(selected)return <WorkerPage key={selected} workerId={selected} onBack={()=>onSelect(null)}/>
 const workers=[...orch.workers].sort((a,b)=>Date.parse(b.updated_at)-Date.parse(a.updated_at))
 return <section className="orch-page" aria-label={t('智能体')}>
  <header className="orch-page-head"><div><h2>{t('智能体')}</h2><p className="orch-sub">{t('每个工作区同一时间只有一个智能体在工作。')}</p></div></header>
  {workers.length===0?<Empty Icon={Bot} title="还没有智能体在工作" hint="在卡片上点击「交给 NearSide 执行」后，智能体会出现在这里。"/>:GROUPS.map(g=>{
   const rows=workers.filter(w=>workerGroup(w)===g.id)
   return rows.length?<section key={g.id} className="orch-group" aria-label={t(g.label)}><h3 className="orch-section-title">{t(g.label)} <span className="orch-count">{rows.length}</span></h3><ul className="orch-worker-list">{rows.map(w=><WorkerRow key={w.worker_id} worker={w} onOpen={onSelect}/>)}</ul></section>:null
  })}
 </section>
}
