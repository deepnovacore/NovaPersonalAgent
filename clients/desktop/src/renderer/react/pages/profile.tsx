import React from 'react'
import {Sparkles} from 'lucide-react'
import {Action,Sources,usePage,t} from './shared'
import {DiarySection,MemorySection} from './memory'
import {Warmup} from './preferences'
import {currentLanguage} from '../../locale.mjs'
import {isNewEntry,noticedLabels,profileInterests,profileKeywords,readLastViewed,visitedAt,writeLastViewed,type ProfileInterest,type ProfileKeyword,type ProfileRef} from './profile-tags'

const NewMark=({show}:{show:boolean})=>show?<span className="profile-new">{t('新')}</span>:null

function KeywordChips({keywords,lastViewed,labels}:{keywords:ProfileKeyword[];lastViewed:number|null;labels:(refs:ProfileRef[])=>string[]}){
 return <div className="profile-keyword-group"><ul className="profile-keywords" aria-label={t('关键词')}>{keywords.map(item=><li key={item.id}>{item.text}<NewMark show={isNewEntry(item,lastViewed)}/></li>)}</ul><Sources labels={keywords.flatMap(item=>labels(item.refs))}/></div>
}

function InterestTags({interests,lastViewed,labels}:{interests:ProfileInterest[];lastViewed:number|null;labels:(refs:ProfileRef[])=>string[]}){
 const [open,setOpen]=React.useState<string|null>(null),id=React.useId(),current=interests.find(item=>item.id===open)
 return <section className="profile-interests" aria-label={t('关注')}><h4>{t('关注')}</h4><div className="interest-chips">{interests.map(item=><button type="button" className="interest-tag" key={item.id} title={item.label} aria-expanded={open===item.id} aria-controls={`${id}-detail`} onClick={()=>setOpen(open===item.id?null:item.id)}>{item.label}<NewMark show={isNewEntry(item,lastViewed)}/></button>)}</div>{current&&<div className="interest-detail" id={`${id}-detail`}><p>{current.detail||current.label}</p><Sources labels={labels(current.refs)}/></div>}</section>
}

/** The model's current judgement of a project (corrections are already applied by the host). */
const projectState=(project:any)=>project.relation==='reference'?'参考资料':project.status==='historical'?'历史项目':project.relation==='participating'&&project.status==='current'?'正在参与':'尚不确定'

export function ProfilePage({withMemory=true,heading=true}:{withMemory?:boolean,heading?:boolean}={}){
 const {snapshot:s,command,delegate}=usePage(),state=s?.life,warmup=s?.profile_preparation,products=s?.derived_understanding
 // The profile is written only by source processing; a legacy hand-written introduction is shown until a portrait exists.
 const saved=!warmup?.draft?warmup?.last_success:null,portrait=warmup?.draft??saved?.draft
 const about=portrait?portrait.about?.text||'':state?.profile?.about||'',work=portrait?.work??[]
 const sources=new Map((saved?.sources??warmup?.sources??[]).map((source:any)=>[source.id,source.label+(source.available===false?' · '+t('来源已不可用'):'')]))
 const labels=(refs:ProfileRef[]=[])=>refs.map(ref=>sources.get(ref.entry_id)).filter((label):label is string=>!!label)
 const interests=profileInterests(portrait),keywords=profileKeywords(portrait,interests)
 // Read once per visit; the visit is recorded only once there are entries, so the first portrait is never all "new".
 const [lastViewed]=React.useState(readLastViewed),hasEntries=interests.length+keywords.length>0,newestShown=visitedAt(0,[...interests,...keywords])
 React.useEffect(()=>{if(hasEntries)writeLastViewed(Math.max(Date.now(),newestShown))},[hasEntries,newestShown])
 const noticed=noticedLabels(interests,keywords,lastViewed)
 return <>{heading&&<h2>{t('关于你')}</h2>}<Warmup/><div className="profile-main">
  <section className="preference-card"><h3>{t('我眼中的你')}</h3>
    {typeof s?.profile_remark==='string'&&s.profile_remark&&<p className="profile-remark">{s.profile_remark}</p>}
    {noticed.length>0&&<p className="profile-notice">{t('这周我注意到你开始关心 {0}',noticed.join(currentLanguage()==='en'?' and ':'、'))}</p>}
    {keywords.length>0&&<KeywordChips keywords={keywords} lastViewed={lastViewed} labels={labels}/>}
    <p className="preference-caption">{t(about||work.length?'这是我目前认识的你，也欢迎你随时补充。':'我们还可以慢慢认识。你可以先聊聊自己。')}</p>
    {about&&<div className="profile-about"><p className="profile-preview">{about}</p>{portrait?.about&&<Sources labels={labels(portrait.about.refs)}/>}</div>}
    {work.length>0&&<div className="profile-work">{work.map((item:any,i:number)=><article className="profile-work-item" key={item.id??i}><span className="profile-work-icon" aria-hidden="true"><Sparkles size={16}/></span><div className="profile-work-copy"><h4>{item.title}</h4><p>{item.text}</p><Sources labels={labels(item.refs)}/></div></article>)}</div>}
    {interests.length>0&&<InterestTags interests={interests} lastViewed={lastViewed} labels={labels}/>}
    <div className="preference-actions"><Action action={()=>delegate(t('我想聊聊自己，和你一起补充对我的了解。'))}>{t('聊聊我')}</Action>{warmup&&<Action actionKey="profile:refresh" disabled={warmup.status==='working'} action={()=>command('profile.refresh',{})}>{t(warmup.status==='working'?'正在整理…':'更新一下')}</Action>}</div>
  </section>
  {products?.projects?.length>0&&<section className="profile-projects"><h3>{t('项目与参与')}</h3>{products.projects.map((project:any)=>{const correction=products.corrections?.[project.id]??'automatic';return <article className="profile-project" key={project.id}><h4>{project.name}</h4><p className="profile-project-state">{t('目前判断：{0}',t(projectState(project)))}</p><p>{project.summary}</p><div className="card-actions">{[['participating','正在参与'],['historical','历史项目'],['reference','参考资料'],['automatic','自动判断']].map(([value,label])=><Action key={value} className="quiet" aria-pressed={correction===value} actionKey={`project:${project.id}`} action={()=>command('projects.correct',{id:project.id,value})}>{t(label)}</Action>)}</div></article>})}</section>}
 {withMemory&&<DiarySection/>}</div>{withMemory&&<MemorySection/>}</>
}
