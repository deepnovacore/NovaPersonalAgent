import React, { useEffect, useMemo, useRef, useState } from 'react'
import { BarChart3, File, FileAudio, FileText, FileVideo, FolderOpen, Globe, Image, LayoutGrid, List, MessageSquare, MoreHorizontal, Presentation, Search, Table2 } from 'lucide-react'
import { t, message, shown as display } from '../../locale.mjs'
import { ARTIFACT_TYPES, artifactCode, artifactError, artifactsKey, relativeTime, taskErrorText } from './helpers.mjs'

type Artifact = { id:string; title:string; name:string; type:string; size:number; updated_at:string; source:{ kind:'build'|'task'; conversation_id:string; task_id?:string; title:string; ref?:string } }
type Props = { c:any; run?:(fn:()=>any)=>any; api?:any; openTask?:(id:string)=>any; openConversation?:(id:string)=>any; compose?:(text:string)=>any; now?:number }
const ICON:Record<string,any> = { web:Globe, document:FileText, sheet:Table2, slides:Presentation, image:Image, audio:FileAudio, video:FileVideo }
const STARTERS = [['网页','做一个网页：',Globe],['文档','写一份文档：',FileText],['表格','整理一份表格：',Table2],['图表','画一张图表：',BarChart3]] as const
const VIEW_KEY = 'nova:artifacts-view'

// Thumbnails outlive the page so switching tabs does not photograph everything again.
const thumbnails = new Map<string,string|null>(), THUMBNAIL_BYTES = 32*1024*1024
let running = 0
const waiting:(()=>void)[] = []
async function limited<T>(task:()=>Promise<T>):Promise<T> {
  if (running >= 2) await new Promise<void>(resolve=>waiting.push(resolve))
  running++
  try { return await task() } finally { running--; waiting.shift()?.() }
}
const previewable = (item:Artifact) => item.type==='web'||item.type==='image'
const thumbnailKey = (item:Artifact) => `${item.id}:${item.updated_at}:${item.size}`
async function thumbnail(item:Artifact,c:any,api:any):Promise<string|null> {
  const key=thumbnailKey(item)
  if (thumbnails.has(key)) return thumbnails.get(key)!
  let value:string|null=null
  try {
    const preview=await c.command('artifacts.preview',{id:item.id})
    const direct=preview.kind==='image'&&!['image/png','image/jpeg'].includes(preview.media_type)
    // An <img> never runs scripts, so vector and animated images need no separate renderer.
    value=direct?`data:${preview.media_type};base64,${preview.data_base64}`:await api?.personal?.artifactThumbnail?.({key,...preview})??null
  } catch (error:any) { if (!artifactCode(error).startsWith('artifact_')) return null } // Anything else may pass; ask again later.
  thumbnails.set(key,value)
  let kept=0
  for (const [name,data] of [...thumbnails].reverse()) { kept+=data?.length??0; if (name!==key&&kept>THUMBNAIL_BYTES) thumbnails.delete(name) }
  return value
}

function Cover({item,c,api}:{item:Artifact;c:any;api:any}) {
  const host=useRef<HTMLSpanElement>(null),key=thumbnailKey(item),[image,setImage]=useState<string|null>(()=>thumbnails.get(key)??null)
  useEffect(()=>{
    setImage(thumbnails.get(key)??null)
    if (!previewable(item)||thumbnails.has(key)||c.connected===false) return
    let live=true,wanted=true
    const load=()=>{ void limited(async()=>{ if (!live||!wanted) return; const value=await thumbnail(item,c,api); if (live) setImage(value) }) }
    if (typeof IntersectionObserver==='undefined') { load(); return ()=>{live=false} }
    let asked=false
    const observer=new IntersectionObserver(entries=>{ wanted=entries.some(entry=>entry.isIntersecting); if (wanted&&!asked) { asked=true; load() } else if (!wanted) asked=false },{rootMargin:'200px'})
    if (host.current) observer.observe(host.current)
    return ()=>{live=false;observer.disconnect()}
  },[key,c.connected])
  const Icon=ICON[item.type]??File
  return <span ref={host} className="artifact-cover" data-type={item.type} data-image={String(Boolean(image))} aria-hidden="true">{image?<img src={image} alt="" draggable={false} onError={()=>{thumbnails.set(key,null);setImage(null)}}/>:<Icon size={30} strokeWidth={1.5}/>}<span className="artifact-ext">{item.name.split('.').at(-1)?.toUpperCase()}</span></span>
}

/** A read-only view of finished files; opening and revealing happen in the host, by id. */
export function ArtifactsPage({c,run,api,openTask,openConversation,compose,now=Date.now()}:Props) {
  const [items,setItems]=useState<Artifact[]|null>(null),[error,setError]=useState(''),[query,setQuery]=useState(''),[type,setType]=useState('all'),[menu,setMenu]=useState<string|null>(null),[attempt,setAttempt]=useState(0)
  const [view,setView]=useState(()=>{try{return window.localStorage.getItem(VIEW_KEY)==='list'?'list':'grid'}catch{return 'grid'}})
  const connected=c.connected!==false,key=artifactsKey(c.snapshot),loaded=useRef(false),menuHost=useRef<HTMLDivElement>(null)
  useEffect(()=>{
    if (!connected) return
    let live=true
    // A running Build changes its log often; one read after it settles is enough.
    const timer=setTimeout(()=>{ void c.command('artifacts.list',{}).then((result:any)=>{ if (live) { if (!loaded.current) setError(''); loaded.current=true; setItems(result?.items??[]) } }).catch(()=>{ if (live&&!loaded.current) setError(message('无法读取作品，请重试')) }) },loaded.current?600:0)
    return ()=>{live=false;clearTimeout(timer)}
  },[key,connected,attempt])
  useEffect(()=>{
    if (!menu) return
    const close=(event:Event)=>{ if (event.type==='keydown'?(event as KeyboardEvent).key==='Escape':!menuHost.current?.contains(event.target as Node)) setMenu(null) }
    document.addEventListener('pointerdown',close);document.addEventListener('keydown',close)
    return ()=>{document.removeEventListener('pointerdown',close);document.removeEventListener('keydown',close)}
  },[menu])
  const types=useMemo(()=>Object.keys(ARTIFACT_TYPES).filter(name=>items?.some(item=>item.type===name)),[items])
  const needle=query.trim().toLowerCase(),filter=types.includes(type)?type:'all'
  const shown=(items??[]).filter(item=>(filter==='all'||item.type===filter)&&(!needle||`${item.title}\n${item.name}\n${item.source.title}`.toLowerCase().includes(needle)))
  const perform=async(action:()=>any)=>{ setError(''); try { await (run?run(action):action()) } catch (problem:any) { setError(taskErrorText(problem.message)) } }
  async function open(item:Artifact,reveal=false) {
    setMenu(null);setError('')
    try { await c.command('artifacts.open',{id:item.id,...(reveal?{reveal:true}:{})}) }
    catch (problem:any) { setError(artifactError(problem)); if (artifactCode(problem)==='artifact_unavailable') setAttempt(value=>value+1) }
  }
  function source(item:Artifact) { setMenu(null); void perform(()=>item.source.task_id?openTask?.(item.source.task_id):openConversation?.(item.source.conversation_id)) }
  function choose(next:string) { setView(next); try { window.localStorage.setItem(VIEW_KEY,next) } catch {} }
  const starters=<div className="artifact-starters" role="group" aria-label={t('新建作品')}>{STARTERS.map(([label,prompt,Icon])=><button type="button" key={label} disabled={!connected} onClick={()=>void perform(()=>compose?.(t(prompt)))}><Icon size={18} strokeWidth={1.6} aria-hidden="true"/><span>{t(label)}</span></button>)}</div>
  return <section className="artifacts-page" aria-label={t('作品')}>
    <h3 className="artifact-heading">{t('让 NearSide 做点新的')}</h3>
    {starters}
    {error&&<p className="artifact-error" role="alert">{display(error)}{!items&&<button type="button" onClick={()=>{setError('');setAttempt(value=>value+1)}}>{t('重试')}</button>}</p>}
    {!!items?.length&&<div className="artifact-toolbar">
      <label className="artifact-search"><Search size={15} aria-hidden="true"/><input type="search" value={query} placeholder={t('搜索作品')} aria-label={t('搜索作品')} onChange={event=>setQuery(event.target.value)}/></label>
      <select aria-label={t('作品类型')} value={filter} onChange={event=>setType(event.target.value)}><option value="all">{t('全部类型')}</option>{types.map(name=><option key={name} value={name}>{t((ARTIFACT_TYPES as any)[name])}</option>)}</select>
      <div className="artifact-views" role="group" aria-label={t('显示方式')}>{([['grid','网格',LayoutGrid],['list','列表',List]] as const).map(([id,label,Icon])=><button type="button" key={id} title={t(label)} aria-label={t(label)} aria-pressed={view===id} onClick={()=>choose(id)}><Icon size={15} aria-hidden="true"/></button>)}</div>
    </div>}
    {!items&&!error&&<p className="artifact-note" role="status">{t(connected?'正在加载…':'尚未连接')}</p>}
    {items&&!items.length&&<p className="artifact-empty">{t('NearSide 做好的网页和文档会出现在这里')}</p>}
    {!!items?.length&&!shown.length&&<p className="artifact-empty">{t('没有匹配的作品')}</p>}
    <ul className="artifact-grid" data-view={view}>{shown.map(item=><li key={item.id} className="artifact-card">
      <button type="button" className="artifact-open" title={item.name} disabled={!connected} onClick={()=>void open(item)}>
        <Cover item={item} c={c} api={api}/>
        <span className="artifact-text"><span className="artifact-title">{item.title}</span><span className="artifact-meta">{[item.source.title,relativeTime(item.updated_at,now)].filter(Boolean).join(' · ')}</span></span>
      </button>
      <div className="artifact-more" ref={menu===item.id?menuHost:undefined}>
        <button type="button" aria-label={t('更多操作：{0}',item.title)} aria-haspopup="menu" aria-expanded={menu===item.id} onClick={()=>setMenu(menu===item.id?null:item.id)}><MoreHorizontal size={16} aria-hidden="true"/></button>
        {menu===item.id&&<div className="artifact-menu" role="menu">
          <button type="button" role="menuitem" disabled={!connected} onClick={()=>void open(item,true)}><FolderOpen size={14} aria-hidden="true"/>{t('在文件夹中显示')}</button>
          <button type="button" role="menuitem" disabled={!connected} onClick={()=>source(item)}><MessageSquare size={14} aria-hidden="true"/>{t('查看来源任务')}</button>
        </div>}
      </div>
    </li>)}</ul>
  </section>
}
