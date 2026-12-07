import React,{useEffect,useMemo,useRef,useState} from 'react'
import {Button,Dialog} from '@radix-ui/themes'
import {Cloud,GitMerge,Monitor,Trash2} from 'lucide-react'
import {t} from '../../locale.mjs'

// 11-sync-spec §10.1 (board join-conflicts, desktop): joining a Space that already has content, every difference is
// asked once. No answer is preselected; 合并 needs one for each. Same rules and options as the phone's sheet.

export type JoinSide='space'|'mine'|'both'
export type JoinConflict={key:string,kind:'about'|'diary'|'todos'|'ideas'|'goals'|'memory'|'setting',id:string,space:unknown,mine:unknown,options:JoinSide[]}

const GROUPS:{kinds:JoinConflict['kind'][],label:string,tone:string,mark:string}[]=[
 {kinds:['diary'],label:'日记',tone:'diary',mark:'✎'},
 {kinds:['about'],label:'简介',tone:'about',mark:'☺'},
 {kinds:['todos','ideas','goals'],label:'待办和目标',tone:'todo',mark:'✓'},
 {kinds:['memory'],label:'记住的事',tone:'memory',mark:'◆'},
 {kinds:['setting'],label:'设置',tone:'setting',mark:'⚙'},
]
const SETTING_LABELS:Record<string,string>={user_name:'你的称呼',assistant_name:'助手的名字',persona:'助手性格',quiet_hours:'免打扰',briefing:'早晚简报',proactive_daily_cap:'每天主动消息上限',voice_message_frequency:'语音消息频率',diary_enabled:'日记',discovery:'发现',news_rank_fallback:'新闻排序兜底'}

const record=(v:unknown):Record<string,unknown>=>v!==null&&typeof v==='object'&&!Array.isArray(v)?v as Record<string,unknown>:{}
const str=(v:unknown)=>typeof v==='string'?v:''
/** "12 月 3 日" in Chinese, "Dec 3" otherwise. */
const dayLabel=(day:string)=>{const [,m,d]=day.split('-').map(Number);return t('{0} 月 {1} 日',m,d)}

function settingText(key:string,v:unknown):string{
 const o=record(v)
 if(typeof v==='boolean')return v?t('开'):t('关')
 if(typeof v==='string'||typeof v==='number')return String(v)
 if(key==='quiet_hours')return `${str(o.start)} – ${str(o.end)}`
 if(key==='persona')return str(o.preset)||str(o.style)
 if(key==='discovery')return o.enabled===false?t('关'):t('每 {0} 分钟',o.interval_minutes)
 if(key==='briefing')return [o.outlook_enabled?t('早 {0}',str(o.outlook_time)):'',o.review_enabled?t('晚 {0}',str(o.review_time)):''].filter(Boolean).join(' · ')||t('关')
 return JSON.stringify(v)
}

/** What one side says, as one or two lines; null where that side deleted it. */
function sideText(c:JoinConflict,v:unknown):string|null{
 if(v===null||v===undefined)return null
 const o=record(v)
 switch(c.kind){
  case 'about':return str(v)
  case 'diary':return str(o.text)
  case 'memory':return str(record(o.content).text)||JSON.stringify(o.content)
  case 'setting':return settingText(c.id,v)
  default:return rowText(c.kind,o)
 }
}

const STATUS:Record<string,string>={open:'未开始',doing:'进行中',waiting:'等待中',done:'已完成',cancelled:'已取消',active:'进行中',paused:'已暂停',completed:'已完成',archived:'已归档'}
/** A todo, idea or goal: its title and note, then what else differs at a glance (status, due date, criteria). */
function rowText(kind:JoinConflict['kind'],o:Record<string,unknown>):string{
 const status=str(o.status),due=str(o.due)
 const facts=[status&&STATUS[status]?t(STATUS[status]!):status,due&&t('截止 {0}',due),kind==='goals'&&str(o.success_criteria)!==str(o.note)?str(o.success_criteria):''].filter(Boolean)
 return [str(o.title),str(o.note),...facts].filter(Boolean).join(' · ')||str(o.text)
}

/** The part where two texts differ, so the eye lands on it (common head and tail stay plain). */
function marked(text:string,other:string|null):React.ReactNode{
 if(other===null||other===text)return text
 // By grapheme, so an emoji or a combined character is never cut in half.
 const a=graphemes(text),b=graphemes(other)
 let head=0
 while(head<a.length&&head<b.length&&a[head]===b[head])head++
 let tail=0
 while(tail<a.length-head&&tail<b.length-head&&a[a.length-1-tail]===b[b.length-1-tail])tail++
 const middle=a.slice(head,a.length-tail).join('')
 // Only an edit is marked: two texts that share little are just different, and a wash over most of one says nothing.
 if(!middle||(head+tail)*3<Math.min(a.length,b.length))return text
 return <>{a.slice(0,head).join('')}<mark>{middle}</mark>{a.slice(a.length-tail).join('')}</>
}
const segmenter=new Intl.Segmenter(undefined,{granularity:'grapheme'})
const graphemes=(text:string)=>Array.from(segmenter.segment(text),part=>part.segment)

function Choice({id,on,gone,icon,meta,text,other,disabled,onPick}:{id:string,on:boolean,gone?:boolean,icon:React.ReactNode,meta?:string,text:string|null,other:string|null,disabled:boolean,onPick:()=>void}){
 return <button type="button" role="radio" aria-checked={on} id={id} disabled={disabled} className={`join-choice${on?' on':''}${gone?' gone':''}`} onClick={onPick}>
  {meta&&<span className="join-src">{icon}<span>{meta}</span></span>}
  <span className="join-text">{gone?<><Trash2 size={12} aria-hidden="true"/>{text}</>:marked(text??'',other)}</span>
 </button>
}

function GroupMenu({options,disabled,onPick}:{options:JoinSide[],disabled:boolean,onPick:(side:JoinSide)=>void}){
 const [open,setOpen]=useState(false),ref=useRef<HTMLDivElement>(null)
 useEffect(()=>{if(!open)return;const away=(e:MouseEvent)=>{if(!ref.current?.contains(e.target as Node))setOpen(false)};document.addEventListener('mousedown',away);return()=>document.removeEventListener('mousedown',away)},[open])
 const labels:Record<JoinSide,[string,React.ReactNode]>={space:[t('都用 Space 里的'),<Cloud size={14}/>],mine:[t('都用这台电脑的'),<Monitor size={14}/>],both:[t('都两份都留'),<GitMerge size={14}/>]}
 return <div className="join-group-menu" ref={ref}>
  <button type="button" className="join-all" aria-expanded={open} disabled={disabled} onClick={()=>setOpen(!open)}>{t('这一组全部…')}</button>
  {open&&<div className="join-menu" role="menu">{options.map(side=><button type="button" role="menuitem" key={side} onClick={()=>{onPick(side);setOpen(false)}}>{labels[side][1]}{labels[side][0]}</button>)}</div>}
 </div>
}

/** The conflict list; `onResolve` gets one side per conflict key. */
/**
 * The conflict list; `onResolve` gets one side per conflict key. `error`: the last answer failed (shown here, the list
 * stays). `changed`: this computer changed since the Space was read, and `conflicts` is the new list; choices for the
 * differences still there are kept.
 */
export function JoinConflicts({conflicts,busy,error,changed,onResolve,onCancel}:{conflicts:JoinConflict[],busy:boolean,error?:React.ReactNode,changed?:boolean,onResolve:(choices:Record<string,JoinSide>)=>void,onCancel:()=>void}){
 const [choices,setChoices]=useState<Record<string,JoinSide>>({})
 const valid=(c:JoinConflict)=>choices[c.key]!==undefined&&c.options.includes(choices[c.key]!)
 const done=conflicts.filter(valid).length,total=conflicts.length,left=total-done
 const pick=(keys:string[],side:JoinSide)=>{if(!busy)setChoices(prev=>({...prev,...Object.fromEntries(keys.map(k=>[k,side]))}))}
 const answer=()=>onResolve(Object.fromEntries(conflicts.filter(valid).map(c=>[c.key,choices[c.key]!])))
 const groups=useMemo(()=>GROUPS.map(g=>({...g,items:conflicts.filter(c=>g.kinds.includes(c.kind))})).filter(g=>g.items.length>0),[conflicts])
 // Leaving drops the choices and the Space: a click outside never does it, and Esc or 取消加入 asks once something
 // was chosen (HIG modality: confirm before closing loses what people made).
 const [asking,setAsking]=useState(false)
 const cancel=()=>{if(busy)return;if(done===0)onCancel();else setAsking(true)}
 return <Dialog.Root open onOpenChange={open=>{if(!open)cancel()}}>
  <Dialog.Content maxWidth="680px" id="join-dialog" className="devices-dialog join-dialog" aria-describedby={undefined}
   onPointerDownOutside={event=>event.preventDefault()} onInteractOutside={event=>event.preventDefault()} onEscapeKeyDown={event=>{if(busy)event.preventDefault()}}>
   <div className="join-head"><Dialog.Title>{t('有 {0} 处两边不一样',total)}</Dialog.Title><span className="join-count">{t('已选 {0} / {1}',done,total)}</span></div>
   <div className="join-progress" role="progressbar" aria-valuemin={0} aria-valuemax={total} aria-valuenow={done}><b style={{width:`${total?100*done/total:0}%`}}/></div>
   <p className="devices-lead">{changed?t('刚才这台电脑上又有了变化，已按最新内容重新对比；之前的选择还在。'):t('每处选一下，选完才会合并。点哪边就留哪边。')}</p>
   <div className="join-cols" aria-hidden="true"><span/><span><Cloud size={13}/>{t('Space 里')}</span><span><Monitor size={13}/>{t('这台电脑')}</span><span/></div>
   <div className="join-body">
    {groups.map(g=>{
     const shared=g.items.every(c=>c.options.includes('both'))?['space','mine','both'] as JoinSide[]:['space','mine'] as JoinSide[]
     return <section key={g.label} className="join-group">
      <div className="join-group-head"><span className={`join-kind ${g.tone}`}><i aria-hidden="true">{g.mark}</i>{t(g.label)}</span>{g.items.length>1&&<GroupMenu options={shared} disabled={busy} onPick={side=>pick(g.items.filter(c=>c.options.includes(side)).map(c=>c.key),side)}/>}</div>
      {g.items.map(c=>{
       const space=sideText(c,c.space),mine=sideText(c,c.mine),chosen=choices[c.key]
       const time=(v:unknown)=>{const at=c.kind==='diary'?record(v).generated_at:undefined;return typeof at==='string'?at.slice(11,16):undefined}
       const label=c.kind==='diary'?dayLabel(c.id):c.kind==='setting'?t(SETTING_LABELS[c.id]??c.id):''
       return <div key={c.key} className="join-row" role="radiogroup" aria-label={label||t(g.label)}>
        <div className="join-what">{label}</div>
        <Choice id={`join-${c.key}-space`} on={chosen==='space'} gone={space===null} icon={<Cloud size={12}/>} meta={time(c.space)} text={space??(c.kind==='diary'?t('这天删过了'):t('这条删掉了'))} other={mine} disabled={busy} onPick={()=>pick([c.key],'space')}/>
        <Choice id={`join-${c.key}-mine`} on={chosen==='mine'} gone={mine===null} icon={<Monitor size={12}/>} meta={time(c.mine)} text={mine??(c.kind==='diary'?t('这天删过了'):t('你在这里删掉了这条'))} other={space} disabled={busy} onPick={()=>pick([c.key],'mine')}/>
        {c.options.includes('both')?<button type="button" role="radio" aria-checked={chosen==='both'} id={`join-${c.key}-both`} disabled={busy} className={`join-choice join-both${chosen==='both'?' on':''}`} onClick={()=>pick([c.key],'both')}><GitMerge size={14} aria-hidden="true"/><span>{t('都留')}</span></button>:<span/>}
       </div>
      })}
     </section>
    })}
   </div>
   {error&&<p className="devices-error" role="alert">{error}</p>}
   <div className="devices-dialog-actions join-foot">
    <Button id="join-cancel" type="button" variant="soft" color="gray" onClick={cancel} disabled={busy}>{t('取消加入')}</Button>
    <Button id="join-merge" type="button" variant="solid" disabled={busy||left>0} onClick={answer}>{left>0?t('还差 {0} 处',left):t('合并')}</Button>
   </div>
   {asking&&<div className="join-confirm" role="alertdialog" aria-labelledby="join-confirm-title">
    <div className="join-confirm-card">
     <strong id="join-confirm-title">{t('放弃加入？')}</strong>
     <p>{t('已选的 {0} 处不会保存，这台电脑上的东西保持不变。',done)}</p>
     <div className="devices-dialog-actions">
      <Button id="join-keep" type="button" variant="soft" color="gray" autoFocus onClick={()=>setAsking(false)}>{t('继续选')}</Button>
      <Button id="join-leave" type="button" variant="soft" color="red" onClick={onCancel}>{t('放弃加入')}</Button>
     </div>
    </div>
   </div>}
  </Dialog.Content>
 </Dialog.Root>
}
