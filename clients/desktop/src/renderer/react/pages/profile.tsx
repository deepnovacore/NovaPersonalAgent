import React from 'react'
import {Sparkles} from 'lucide-react'
import {Action,Sources,usePage,t} from './shared'
import {MemorySection} from './memory'
import {Warmup} from './preferences'
import {interestText,shortLabel,profileTopics} from './profile-tags'

function InterestTags({interests}:{interests:any[]}){
 const [open,setOpen]=React.useState<number|null>(null),id=React.useId()
 return <section className="profile-interests" aria-label={t('关注')}><h4>{t('关注')}</h4><div className="interest-chips">{interests.map((item:any,i:number)=>{const full=t(item.text),label=shortLabel(full)||full;return <button type="button" className="interest-tag" key={`${item.text}-${i}`} title={full} aria-expanded={open===i} aria-controls={`${id}-detail`} aria-label={label===full?undefined:`${label}：${full}`} onClick={()=>setOpen(open===i?null:i)}>{label}</button>})}</div>{open!==null&&interests[open]&&<p className="interest-detail" id={`${id}-detail`}>{t(interests[open].text)}</p>}</section>
}

export function ProfilePage(){
 const {snapshot:s,command,delegate}=usePage(),state=s?.life,warmup=s?.profile_preparation,products=s?.derived_understanding
 // The profile is written only by source processing; a legacy hand-written introduction is shown until a portrait exists.
 const saved=!warmup?.draft?warmup?.last_success:null,portrait=warmup?.draft??saved?.draft
 const about=portrait?portrait.about?.text||'':state?.profile?.about||'',work=portrait?.work??[]
 const sources=new Map((saved?.sources??warmup?.sources??[]).map((source:any)=>[source.id,source.label+(source.available===false?' · '+t('来源已不可用'):'')])),allInterests=(portrait?.interests??[]).map((item:any)=>item&&{...item,text:interestText(item)}).filter((item:any)=>item&&item.text.trim())
 const {keywords,interests}=profileTopics(portrait?.keywords,allInterests,work)
 return <><h2>{t('关于我')}</h2><Warmup/><div className="profile-main">
  <section className="preference-card"><h3>{t('我眼中的你')}</h3>
    {keywords.length>0&&<ul className="profile-keywords" aria-label={t('关键词')}>{keywords.map(word=><li key={word}>{t(word)}</li>)}</ul>}
    <p className="preference-caption">{t(about||work.length?'这是我目前认识的你，也欢迎你随时补充。':'我们还可以慢慢认识。你可以先聊聊自己。')}</p>
    {about&&<div className="profile-about"><p className="profile-preview">{about}</p>{portrait?.about&&<Sources title="查看来源" labels={portrait.about.refs?.map((r:any)=>sources.get(r.entry_id))}/>}</div>}
    {work.length>0&&<div className="profile-work">{work.map((item:any,i:number)=><article className="profile-work-item" key={i}><span className="profile-work-icon" aria-hidden="true"><Sparkles size={16}/></span><div className="profile-work-copy"><h4>{item.title}</h4><p>{item.text}</p><Sources labels={item.refs?.map((r:any)=>sources.get(r.entry_id))}/></div></article>)}</div>}
    {interests.length>0&&<InterestTags interests={interests}/>}
    <div className="preference-actions"><Action action={()=>delegate(t('我想聊聊自己，和你一起补充对我的了解。'))}>{t('聊聊我')}</Action>{warmup&&<Action actionKey="profile:refresh" disabled={warmup.status==='working'} action={()=>command('profile.refresh',{})}>{t(warmup.status==='working'?'正在整理…':'更新一下')}</Action>}</div>
  </section>
  {products?.projects?.length>0&&<section className="profile-projects"><h3>{t('项目与参与')}</h3>{products.projects.map((project:any)=><article className="profile-project" key={project.id}><h4>{project.name}</h4><p>{project.summary}</p><div className="card-actions">{[['participating','正在参与'],['historical','历史项目'],['reference','参考资料'],['automatic','自动判断']].map(([value,label])=><Action key={value} className="quiet" aria-pressed={products.corrections?.[project.id]===value} actionKey={`project:${project.id}`} action={()=>command('projects.correct',{id:project.id,value})}>{t(label)}</Action>)}</div></article>)}</section>}
 </div><MemorySection/></>
}
