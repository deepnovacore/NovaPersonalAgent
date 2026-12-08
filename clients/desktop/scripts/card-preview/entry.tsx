// Development-only preview of the timeline and profile pages. Run `npm run preview:cards --workspace @nova-personal-agent/desktop`.
// Renders the real page components with neutral sample data, or with a private JSON file passed by `--data` (never commit one).
import React,{useState} from 'react'
import {createRoot} from 'react-dom/client'
import '@radix-ui/themes/styles.css'
import '../../src/renderer/controls.css'
import '../../src/renderer/design-tokens.css'
import '../../src/renderer/index.css'
import '../../src/renderer/workbench.css'
import '../../src/renderer/react/theme.css'
import {setLanguage} from '../../src/renderer/locale.mjs'
import {WorkspacePage} from '../../src/renderer/react/pages.tsx'
import {DesktopTheme} from '../../src/renderer/react/theme.tsx'

/** 'file' when the server was started with --data, else 'sample'. */
declare const PREVIEW_DEFAULT_DATA:string
const params=new URLSearchParams(location.search)
const get=(key:string,fallback:string)=>params.get(key)??fallback
const page=get('page','timeline'),en=get('lang','zh')==='en',theme=get('theme','system'),source=get('data',PREVIEW_DEFAULT_DATA),width=Number(get('width','760'))
// `src` reads another JSON file next to the page (a static build); `bar=0` hides the controls when the page is embedded.
const src=get('src','/data.json'),bar=get('bar','1')!=='0'
setLanguage(en?'en':'zh-CN')
// The app follows the system colour scheme; the preview pins it so both can be checked side by side.
if(theme!=='system'){const original=window.matchMedia.bind(window);window.matchMedia=(query:string)=>/prefers-color-scheme:\s*dark/.test(query)?{...original(query),matches:theme==='dark',media:query,addEventListener(){},removeEventListener(){}} as any:original(query)}
// Stylesheets ask the system for the scheme themselves, so their media conditions are pinned to the same theme.
const pinScheme=(rules:CSSRuleList)=>{for(const rule of Array.from(rules)){
 if(rule instanceof CSSMediaRule)rule.media.mediaText=rule.media.mediaText.replace(/\(prefers-color-scheme:\s*(dark|light)\)/g,(_,scheme)=>scheme===theme?'(min-width:0px)':'(max-width:0px)')
 if('cssRules' in rule)pinScheme((rule as CSSGroupingRule).cssRules)
}}
if(theme!=='system')for(const sheet of Array.from(document.styleSheets))pinScheme(sheet.cssRules)
if(!params.has('src'))new EventSource('/esbuild').addEventListener('change',()=>location.reload())
const day=(offset:number)=>new Date(Date.now()+offset*86400000).toLocaleDateString('en-CA'),today=day(0)
const iso=(offset:number)=>new Date(Date.now()+offset*86400000).toISOString()
const L=(zh:string,e:string)=>en?e:zh
const cards=[
 {id:'c1',version:1,kind:'deadline',category:L('季度规划','Quarterly planning'),status_label:L('待评审','In review'),title:L('季度计划草稿需在周五前提交评审','Quarterly plan draft is due for review on Friday'),facts:[{label:L('大纲','Outline'),tone:'positive',text:L('三个方向的大纲已整理完','Outlines for the three directions are ready')},{label:L('预算','Budget'),tone:'risk',text:L('预算数字还没有确认','Budget numbers are not confirmed yet')},{label:L('评审人','Reviewers'),tone:'neutral',text:L('评审名单已确定','The reviewer list is set')}],why_now:L('距离评审只剩几天，预算部分仍有缺口','The review is days away and the budget section still has gaps'),next_steps:[{title:L('补齐预算','Fill in the budget'),detail:L('先确认两项主要开支','Confirm the two main costs first')}],uncertainty:L('评审时间是否调整尚不清楚','It is unclear whether the review date has moved'),question:{text:L('评审还是安排在周五吗？','Is the review still on Friday?'),options:[{label:L('是的','Yes')},{label:L('改期了','Moved')},{label:L('不确定','Not sure')}]},people:['Avery','Blake','Casey','Devon','Emery'].map(name=>({name})),actions:[{kind:'discuss',label:L('讨论这件事','Discuss this')}],sources:[{type:'im',label:L('团队群聊','Team chat'),summary:L('计划讨论','Plan thread')}],time:{kind:'deadline',anchor_date:today,anchor_basis:'reported',as_of:today,last_reported_on:today,scheduled_on:day(2),due_on:day(4),evidence_from:day(-6),evidence_to:today,started_on:day(-20)}},
 {id:'c2',version:1,kind:'progress',category:L('读书会','Reading group'),status_label:L('已完成','Done'),title:L('本月读书会已顺利结束','This month’s reading group has wrapped up'),facts:[{label:L('参与','Attendance'),tone:'positive',text:L('八位成员参加','Eight members attended')}],why_now:L('下一期主题已经定下','The next topic is decided'),next_steps:[],uncertainty:'',closing:L('这件事告一段落了，下一期再见。','This one is wrapped up; see you at the next session.'),people:[{name:'Avery'}],actions:[],sources:[],time:{kind:'event',anchor_date:day(-1),anchor_basis:'occurred',occurred_on:day(-1),as_of:today}},
 {id:'c3',version:1,kind:'attention',category:L('设备','Equipment'),status_label:L('需处理','Needs action'),title:L('共享打印机多次报错','The shared printer keeps reporting errors'),facts:[{label:L('影响','Impact'),tone:'warning',text:L('打印任务排队','Print jobs are queuing')}],why_now:L('这周已经出现三次','It happened three times this week'),next_steps:[],uncertainty:'',actions:[],sources:[],time:{kind:'progress',anchor_date:day(-2),anchor_basis:'reported',as_of:today,last_reported_on:day(-2)}},
 {id:'c4',version:1,kind:'insight',category:L('习惯','Habits'),status_label:'',title:L('最近常在晚上整理笔记','Notes are often organized in the evening lately'),facts:[{text:L('近两周有九次晚间整理','Nine evening sessions in two weeks')}],why_now:L('也许可以固定一个时间','A fixed time might help'),next_steps:[],uncertainty:'',actions:[],sources:[],time:{kind:'progress',anchor_date:day(-3),anchor_basis:'reported',as_of:today,last_reported_on:day(-3)}},
]
const ref=(id:string)=>[{entry_id:id,version:1}]
const draft={about:{text:L('喜欢把事情提前规划好，周末常去散步和拍照。','Likes to plan ahead and often walks and takes photos on weekends.'),refs:ref('s1')},work:[{id:'w1',title:L('季度规划','Quarterly planning'),text:L('负责整理团队的季度目标与预算。','Organizes the team’s quarterly goals and budget.'),refs:ref('s1')}],keywords:[{id:'k1',text:L('规划','Planning'),refs:ref('s1'),added_at:iso(-30)},{id:'k2',text:L('跑步','Running'),refs:ref('s1'),added_at:iso(-1)},{id:'k3',text:L('阅读','Reading'),refs:ref('s2'),added_at:iso(-30)}],interests:[{id:'i1',label:L('摄影','Photography'),detail:L('周末散步时拍照，并整理成相册。','Takes photos on weekend walks and keeps an album.'),refs:ref('s2'),added_at:iso(-30)},{id:'i2',label:L('烘焙面包','Bread baking'),detail:L('最近开始尝试自己做酸面包。','Recently started making sourdough.'),refs:ref('s2'),added_at:iso(-0.1)},{id:'i3',label:L('城市漫步','City walks'),detail:'',refs:ref('s2'),added_at:iso(-30)}]}
const snapshot={life:{ideas:[],goals:[],todos:[],profile:{version:0,about:''}},timeline:{status:'ready',generation_id:'g1',pagination_key:'p1',available:true,opening:L('这周有两件事离截止日期很近，其余都在按计划推进。','Two items are close to their dates this week; the rest are on track.'),cards,input_count:4},profile_preparation:{status:'ready',draft,sources:[{id:'s1',version:1,label:L('笔记/规划','Notes/Planning')},{id:'s2',version:1,label:L('聊天/周末','Chat/Weekend')}]},derived_understanding:{projects:[{id:'p1',name:L('读书会','Reading group'),relation:'participating',status:'current',summary:L('每月组织一次读书讨论。','Runs a monthly reading discussion.'),as_of:null,refs:[]},{id:'p2',name:L('旧版网站','Old website'),relation:'participating',status:'historical',summary:L('去年完成的个人网站改版。','A personal site redesign finished last year.'),as_of:null,refs:[]}],corrections:{p2:'historical'},suggestions:[]}}

/** Accepts a snapshot-shaped file ({timeline, profile_preparation}) or a live acceptance report ({timeline:{cards}, profile:{draft}}). */
function fromFile(data:any){
 if(data?.profile_preparation)return {...snapshot,...data}
 const local=today // a past as_of would mark every card historical and hide its actions
 // A card with `time` is a published one and is shown as stored; a report card is a summary carrying the card's own actions.
 const mapped=(data?.timeline?.cards??[]).map((card:any,index:number)=>card.time?{...card,timezone:undefined,time:{...card.time,as_of:local}}:({id:card.id??'card-'+index,version:1,kind:card.kind,category:card.category??'',status_label:card.status_label??'',title:card.title??'',facts:(card.facts??[]).map((fact:any)=>({label:fact.label,tone:fact.tone,text:fact.text??''})),why_now:card.why_now??'',next_steps:card.next_steps??[],uncertainty:card.uncertainty??'',...(card.question?{question:card.question}:{}),...(card.closing?{closing:card.closing}:{}),people:(card.people??[]).map((person:any)=>typeof person==='string'?{name:person}:person),actions:card.actions??[],sources:[],time:{kind:card.temporal_kind??'progress',anchor_date:card.anchor_date??null,anchor_basis:card.anchor_basis??'reported',as_of:local,last_reported_on:card.anchor_date??local}}))
 const opening=typeof data?.timeline?.opening==='string'?data.timeline.opening:data?.timeline?.opening?.text??''
 return {...snapshot,timeline:{...snapshot.timeline,opening,cards:mapped,input_count:mapped.length},...(data?.profile?.draft?{profile_preparation:{status:'ready',draft:{about:typeof data.profile.draft.about==='string'?{text:data.profile.draft.about,refs:[]}:data.profile.draft.about,...Object.fromEntries(['work','interests','keywords'].map(key=>[key,(data.profile.draft[key]??[]).map((item:any)=>({...item,refs:Array.isArray(item.refs)?item.refs:[]}))]))},sources:[]},derived_understanding:{projects:[],corrections:{},suggestions:[]}}:{})}
}

function Bar({said}:{said:string}){
 const go=(key:string,value:string)=>{const next=new URLSearchParams(location.search);next.set(key,value);location.search=next.toString()}
 const pick=(key:string,current:string,options:string[])=><label style={{display:'flex',gap:4,alignItems:'center'}}>{key}<select value={current} onChange={event=>go(key,event.target.value)}>{options.map(option=><option key={option}>{option}</option>)}</select></label>
 return <div style={{position:'sticky',top:0,zIndex:50,display:'flex',flexWrap:'wrap',gap:12,padding:'8px 16px',font:'12px ui-monospace,monospace',background:'var(--color-panel-solid,#fff)',borderBottom:'1px solid var(--gray-a5,#ddd)'}}>
  {pick('page',page,['timeline','profile'])}{pick('lang',en?'en':'zh',['zh','en'])}{pick('theme',theme,['system','light','dark'])}{pick('data',source,['sample','file'])}{pick('width',String(width),['420','760','1100'])}
  <button onClick={()=>{try{localStorage.clear()}catch{}location.reload()}}>reset “new” markers</button>
  {said?<span style={{flexBasis:'100%'}}>discuss → {said}</span>:null}
 </div>
}
function Preview({data}:{data:any}){
 const [said,setSaid]=useState('')
 const report=(...args:any[])=>setSaid(args.map(arg=>typeof arg==='string'?arg:JSON.stringify(arg)).join(' · ').slice(0,400))
 const c={connected:true,everConnected:true,snapshot:data,command:async(...args:any[])=>report('command',...args)}
 const props:any={page,c,run:async(fn:any)=>{try{await fn()}catch(error){report('error',String(error))}},api:{},discuss:async(...args:any[])=>report(...args),startConversation:async(...args:any[])=>report(...args),openTask:()=>{},openSettings:()=>{}}
 return <DesktopTheme>{bar&&<Bar said={said}/>}<main className="workbench personal-workspace" style={{display:'block',maxWidth:width,margin:'0 auto',padding:'16px 20px'}}><div className="workbench-page"><WorkspacePage {...props}/></div></main></DesktopTheme>
}
const root=createRoot(document.getElementById('root')!)
if(source==='file')fetch(src).then(reply=>reply.ok?reply.json():Promise.reject(new Error('no --data file was given'))).then(data=>root.render(<Preview data={fromFile(data)}/>),error=>root.render(<pre style={{padding:24}}>{String(error)}</pre>))
else root.render(<Preview data={snapshot}/>)
