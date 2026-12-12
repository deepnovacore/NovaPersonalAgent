import test from 'node:test'
import assert from 'node:assert/strict'
import React,{act} from 'react'
import {readFile} from 'node:fs/promises'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'https://nova.local/'})
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,Element:dom.window.Element,Node:dom.window.Node,NodeFilter:dom.window.NodeFilter,HTMLInputElement:dom.window.HTMLInputElement,CustomEvent:dom.window.CustomEvent,MutationObserver:dom.window.MutationObserver,getComputedStyle:dom.window.getComputedStyle,Event:dom.window.Event,MouseEvent:dom.window.MouseEvent,localStorage:dom.window.localStorage,IS_REACT_ACT_ENVIRONMENT:true})
const {createRoot}=await import('react-dom/client')
const {WorkspacePage}=await import('../src/renderer/react/pages.tsx')
const {ENGLISH_MESSAGES}=await import('../src/renderer/messages.en.mjs')
const {setLanguage}=await import('../src/renderer/locale.mjs')
const {TIMELINE_KIND_PALETTE,TIMELINE_TONE_PALETTE}=await import('../src/renderer/react/pages/timeline-palette')
const {PROFILE_LAST_VIEWED_KEY}=await import('../src/renderer/react/pages/profile-tags')
const ROOT=new URL('../',import.meta.url)

async function mount(page:string,snapshot:any){
 const host=document.createElement('div');document.body.append(host);const root=createRoot(host),calls:any[]=[]
 const c={connected:true,everConnected:true,snapshot,command:async(m:any,p:any)=>{calls.push([m,p])}}
 const props:any={page,c,run:async(fn:any)=>{try{await fn()}catch{}},api:{},discuss:async(...args:any[])=>calls.push(['discuss',...args]),startConversation:async(...args:any[])=>calls.push(['start',...args]),openTask:()=>{},openSettings:()=>{}}
 await act(async()=>{root.render(<WorkspacePage {...props}/>)})
 const click=async(node:Element|null|undefined)=>{assert.ok(node,'clickable node');await act(async()=>{(node as HTMLElement).click()})}
 return {host,c,calls,click,props,render:async()=>act(async()=>root.render(<WorkspacePage {...props}/>)),close:async()=>{await act(async()=>root.unmount());host.remove()}}
}
const life={ideas:[],goals:[],todos:[],profile:{version:0,about:''}}
const button=(scope:Element,text:string)=>[...scope.querySelectorAll('button')].find(node=>node.textContent===text)
const brief=(extra:any={})=>({id:'b1',title:'Draft the quarterly plan',version:1,kind:'deadline',category:'Planning',status_label:'In review',facts:[{text:'The outline is ready',label:'Outline',tone:'positive'},{text:'Budget numbers are missing',label:'Budget',tone:'risk'}],why_now:'The review is next week',next_steps:[],uncertainty:'',actions:[{kind:'discuss',label:'Talk it through'}],sources:[{type:'im',label:'Team chat',summary:'Plan thread'}],time:{kind:'deadline',anchor_date:'2026-10-28',anchor_basis:'reported',as_of:'2026-10-28',last_reported_on:'2026-10-28',scheduled_on:'2026-10-29',due_on:'2026-10-30',evidence_from:'2026-10-20',evidence_to:'2026-10-28',started_on:'2026-10-10'},...extra})

// ── Timeline ─────────────────────────────────────────────────────────────

test('timeline palette constants match the shared kind/tone palette fixture and the stylesheet',async()=>{
 const fixture=JSON.parse(await readFile(new URL('../../tests/fixtures/personal-agent/v1/contract/kind-tone-palette.json',ROOT),'utf8'))
 assert.deepEqual(TIMELINE_KIND_PALETTE,fixture.kind)
 assert.deepEqual(TIMELINE_TONE_PALETTE,fixture.tone)
 const css=await readFile(new URL('src/renderer/workbench.css',ROOT),'utf8'),theme=await readFile(new URL('src/renderer/react/theme.css',ROOT),'utf8')
 // The stylesheet names NearSide tokens; the fixture holds what they resolve to in each scheme.
 const tokens=(block:string)=>Object.fromEntries([...block.matchAll(/(--nova-[\w-]+):(#[0-9a-f]{6})/gu)].map(match=>[match[1],match[2]]))
 const palettes=[...theme.matchAll(/:root\{\s*(--nova-[^}]*)\}/gu)].map(match=>tokens(match[1]!)),schemes={light:palettes[0]!,dark:palettes[1]!}
 const used=(pattern:RegExp,what:string)=>{const match=pattern.exec(css);assert.ok(match,`${what} uses NearSide tokens in workbench.css`);return match.slice(1) as string[]}
 for(const [kind,entry] of Object.entries<any>(fixture.kind)){
  const selector=kind==='insight'?'\\.timeline-attention-card\\{':`\\.timeline-attention-card\\[data-kind="${kind}"\\]\\{`
  const [accent,wash]=used(new RegExp(`${selector}--brief-accent:var\\((--nova-[\\w-]+)\\);--brief-wash:var\\((--nova-[\\w-]+)\\)`,'u'),kind)
  for(const scheme of ['light','dark'] as const)assert.deepEqual({accent:schemes[scheme][accent!],wash:schemes[scheme][wash!]},entry[scheme],`${kind} ${scheme}`)
 }
 for(const [tone,entry] of Object.entries<any>(fixture.tone)){
  if(!entry.light)continue
  const selector=tone==='risk'?'\\.timeline-fact-tone\\{[^}]*':`\\.timeline-fact\\[data-tone="${tone}"\\] \\.timeline-fact-tone\\{`
  const [dot]=used(new RegExp(`${selector}background:var\\((--nova-[\\w-]+)\\)`,'u'),tone)
  for(const scheme of ['light','dark'] as const)assert.equal(schemes[scheme][dot!],entry[scheme],`${tone} dot ${scheme}`)
 }
})

test('a brief shows at most two time labels and moves the rest into its evidence popover',async()=>{
 const p=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards:[brief()]}})
 try{
  const card=p.host.querySelector('[data-object-id="b1"]')!
  const shown=[...card.querySelectorAll('.timeline-time-label')].map(node=>node.textContent)
  assert.equal(shown.length,2,shown.join(' | '))
  await p.click(card.querySelector('.source-info'))
  const popover=document.querySelector('.source-popover')!.textContent!
  assert.ok(popover.includes('Team chat'),'the real source stays listed')
  assert.match(popover,/依据 /u,'a hidden time label is listed in the popover')
  for(const text of shown)assert.equal(popover.includes(text!),false,`${text} is not repeated`)
 }finally{await p.close()}
})

test('a brief shows three people and a +N control that reveals the rest',async()=>{
 const people=['Avery','Blake','Casey','Devon','Emery'].map(name=>({name}))
 const p=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards:[brief({people})]}})
 try{
  const names=()=>[...p.host.querySelectorAll('.timeline-people span.tag-person')].map(node=>node.textContent)
  assert.deepEqual(names(),['Avery','Blake','Casey'])
  const more=p.host.querySelector('.timeline-people-more')!
  assert.equal(more.textContent,'+2')
  assert.equal(more.getAttribute('aria-expanded'),'false')
  await p.click(more)
  assert.deepEqual(names(),['Avery','Blake','Casey','Devon','Emery'])
  assert.equal(p.calls.length,0)
 }finally{await p.close()}
 const few=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards:[brief({people:people.slice(0,3)})]}})
 try{assert.equal(few.host.querySelector('.timeline-people-more'),null)}finally{await few.close()}
})

test('brief pages are keyed by pagination_key so a new generation id keeps the reader in place',async()=>{
 const cards=Array.from({length:10},(_,i)=>brief({id:'b'+i,title:'Brief '+i,people:[]}))
 const p=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',pagination_key:'page-1',cards}})
 try{
  await p.click(button(p.host,'继续查看进展（还有 2 条）'))
  assert.equal(p.host.querySelectorAll('.timeline-attention-card').length,10)
  p.c.snapshot={...p.c.snapshot,timeline:{...p.c.snapshot.timeline,generation_id:'g2'}};await p.render()
  assert.equal(p.host.querySelectorAll('.timeline-attention-card').length,10)
  p.c.snapshot={...p.c.snapshot,timeline:{...p.c.snapshot.timeline,pagination_key:'page-2'}};await p.render()
  assert.equal(p.host.querySelectorAll('.timeline-attention-card').length,8)
 }finally{await p.close()}
})

test('brief kinds pick their icon and palette, and category and fact label/tone are rendered',async()=>{
 const cards=['attention','deadline','progress','insight','unknown'].map((kind,i)=>brief({id:'k'+i,kind,category:'Category '+i,people:[],time:{kind:'progress',anchor_date:'2026-10-28',anchor_basis:'reported',as_of:'2026-10-28'}}))
 const p=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards}})
 try{
  const kinds=[...p.host.querySelectorAll('.timeline-attention-card')].map(node=>node.getAttribute('data-kind'))
  assert.deepEqual(kinds,['attention','deadline','progress','insight','insight'])
  const icons=new Set([...p.host.querySelectorAll('.timeline-topic-icon svg')].slice(0,4).map(node=>node.getAttribute('class')))
  assert.equal(icons.size,4,'four distinct kind icons')
  const card=p.host.querySelector('[data-object-id="k0"]')!
  assert.equal(card.querySelector('.timeline-topic')?.textContent,'Category 0')
  assert.deepEqual([...card.querySelectorAll('.timeline-fact')].map(node=>[node.getAttribute('data-tone'),node.querySelector('h4')?.textContent]),[['positive','Outline'],['risk','Budget']])
 }finally{await p.close()}
})

test('the opening line replaces the briefing title and falls back to it when absent',async()=>{
 const opening='Two items are close to their dates this week'
 const p=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',opening,cards:[brief()]}})
 try{
  assert.equal(p.host.querySelector('.timeline-opening')?.textContent,opening)
  assert.equal(p.host.querySelector('.timeline-overview')?.textContent?.includes('近期简报'),false)
 }finally{await p.close()}
 const q=await mount('timeline',{life,timeline_opening:opening,timeline:{status:'ready',generation_id:'g1',cards:[brief()]}})
 try{assert.equal(q.host.querySelector('.timeline-opening')?.textContent,opening,'Space snapshot field')}finally{await q.close()}
 const r=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards:[brief()]}})
 try{
  assert.equal(r.host.querySelector('.timeline-opening'),null)
  assert.equal(r.host.querySelector('.timeline-overline')?.textContent,'近期简报')
 }finally{await r.close()}
})

test('a brief question answers through the existing discuss action and a closing line ends the card',async()=>{
 const question={text:'Is the budget review still on Friday?',options:[{label:'Yes'},{label:'Moved'},{label:'Not sure'}]}
 const p=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards:[brief({question,closing:'This one has wrapped up.'})]}})
 try{
  const card=p.host.querySelector('[data-object-id="b1"]')!
  const box=card.querySelector('.timeline-question')!
  assert.ok(box.textContent!.includes(question.text))
  assert.deepEqual([...box.querySelectorAll('button')].map(node=>node.textContent),['Yes','Moved','Not sure'])
  await p.click(button(box,'Moved'))
  const [method,refs,text]=p.calls.at(-1)
  assert.equal(method,'discuss')
  assert.deepEqual(refs,[{kind:'timeline',id:'b1',version:1,interaction:'discuss'}])
  assert.ok(text.includes(question.text)&&text.includes('Moved'),text)
  assert.equal(p.calls.filter(([name])=>name!=='discuss').length,0,'no new write channel')
  const closing=card.querySelector('.timeline-closing')!
  assert.equal(closing.textContent,'This one has wrapped up.')
  assert.equal(card.lastElementChild,closing,'closing sits at the bottom of the card')
 }finally{await p.close()}
 const plain=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards:[brief(),brief({id:'h',historical:true,question})]}})
 try{
  assert.equal(plain.host.querySelector('[data-object-id="b1"] .timeline-question'),null)
  assert.equal(plain.host.querySelector('.timeline-closing'),null)
  assert.equal(plain.host.querySelector('[data-object-id="h"] .timeline-question button'),null,'historical cards take no answers')
 }finally{await plain.close()}
})

test('a malformed question never breaks the card: bad options are filtered and fewer than two leave only the question text',async()=>{
 const cards=[
  brief({id:'bad',question:{text:'Still on Friday?',options:[null,{label:'Later'}]}}),
  brief({id:'mixed',question:{text:'Which day?',options:[{label:'Mon'},{label:5},{label:'  '},'Tue',{label:'Wed'},{label:'Thu'}]}}),
  brief({id:'notext',question:{text:'   ',options:[{label:'Yes'},{label:'No'}]}}),
  brief({id:'notarray',question:{text:'Broken?',options:'Yes,No'}}),
  brief({id:'old',historical:true,question:{text:'Was it settled?',options:[{label:'Yes'},{label:'No'}]}}),
 ]
 const p=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards}})
 try{
  const box=(id:string)=>p.host.querySelector(`[data-object-id="${id}"] .timeline-question`)
  const labels=(id:string)=>[...(box(id)?.querySelectorAll('button')??[])].map(node=>node.textContent)
  for(const id of ['bad','mixed','notext','notarray','old'])assert.ok(p.host.querySelector(`[data-object-id="${id}"]`),id+' still renders')
  assert.ok(box('bad')!.textContent!.includes('Still on Friday?'));assert.deepEqual(labels('bad'),[],'one valid label is not enough for options')
  assert.deepEqual(labels('mixed'),['Mon','Wed','Thu'],'only non-empty string labels count, at most three')
  assert.equal(box('notext'),null,'a question needs non-empty text');assert.equal(box('notarray')?.querySelector('button')??null,null)
  assert.ok(box('old')!.textContent!.includes('Was it settled?'),'a historical card keeps its question text');assert.deepEqual(labels('old'),[],'but takes no answers')
 }finally{await p.close()}
})

test('every non-neutral fact tone shows a dot with a localized accessible name, labelled or not',async()=>{
 const facts=[{text:'Budget numbers are missing',tone:'risk'},{text:'Review moved',label:'Schedule',tone:'warning'},{text:'Outline approved',tone:'positive'},{text:'Shared with the team',tone:'neutral'}]
 const p=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards:[brief({facts})]}})
 try{
  const marks=[...p.host.querySelectorAll('.timeline-fact')].map(node=>node.querySelector('.timeline-fact-tone')?.getAttribute('aria-label')??null)
  assert.deepEqual(marks,['风险','需留意','正面',null])
 }finally{await p.close()}
 setLanguage('en')
 const q=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards:[brief({facts})]}})
 try{
  assert.deepEqual([...q.host.querySelectorAll('.timeline-fact-tone')].map(node=>node.getAttribute('aria-label')),['Risk','Needs attention','Positive'])
 }finally{await q.close();setLanguage('zh')}
 const css=await readFile(new URL('src/renderer/workbench.css',ROOT),'utf8')
 assert.ok(css.includes('.timeline-fact-tone'),'the dot hangs on the fact, not on its optional heading')
})

// ── Profile ──────────────────────────────────────────────────────────────

const ref=(id:string)=>[{entry_id:id,version:1}]
const portrait=(extra:any={})=>({about:{text:'Portrait',refs:ref('s1')},work:[],keywords:[{id:'k1',text:'Planning',refs:ref('s1'),added_at:'2026-10-01T00:00:00Z'},{id:'k2',text:'Photography',refs:ref('s2'),added_at:'2026-10-01T00:00:00Z'}],interests:[{id:'i1',label:'Photography',detail:'Takes photos on weekend walks and keeps an album of them',refs:ref('s2'),added_at:'2026-10-01T00:00:00Z'},{id:'i2',label:'A rather long interest label that is not clipped',detail:'',refs:ref('s1'),added_at:'2026-10-01T00:00:00Z'}],...extra})
const sources=[{id:'s1',version:1,label:'Notes/Plan'},{id:'s2',version:1,label:'Chat/Weekend'}]

test('keywords are read-only neutral chips and interests are expandable accent chips with their own sources',async()=>{
 localStorage.clear()
 const p=await mount('profile',{life,profile_preparation:{status:'ready',draft:portrait(),sources}})
 try{
  const keywords=p.host.querySelector('.profile-keywords')!
  assert.deepEqual([...keywords.querySelectorAll('li')].map(node=>node.textContent),['Planning'],'a keyword naming an interest shows once, as the interest')
  assert.equal(keywords.querySelector('button'),null,'keywords are read-only')
  assert.ok(p.host.querySelector('.profile-keyword-group .source-info'),'keywords have a source control')
  const tags=[...p.host.querySelectorAll<HTMLButtonElement>('.profile-interests .interest-tag')]
  assert.deepEqual(tags.map(node=>node.textContent),['Photography','A rather long interest label that is not clipped'])
  await p.click(tags[0])
  const detail=p.host.querySelector('.interest-detail')!
  assert.ok(detail.textContent!.includes('Takes photos on weekend walks and keeps an album of them'))
  await p.click(detail.querySelector('.source-info'))
  assert.ok(document.querySelector('.source-popover')?.textContent?.includes('Chat/Weekend'))
  assert.equal(p.host.querySelector('.profile-main textarea,.profile-main input'),null)
  assert.deepEqual(p.calls,[])
 }finally{await p.close()}
})

test('legacy interest shapes stay readable without front-end clipping',async()=>{
 localStorage.clear()
 const long='Long-form legacy interest written as one sentence, kept whole'
 const p=await mount('profile',{life,profile_preparation:{status:'ready',draft:{about:null,work:[],interests:[long,{text:'Cycling'}]}}})
 try{assert.deepEqual([...p.host.querySelectorAll('.interest-tag')].map(node=>node.textContent),[long,'Cycling']);assert.equal(p.host.querySelector('.profile-keywords'),null,'no keywords are derived from interests')}finally{await p.close()}
 const q=await mount('profile',{life,profile_preparation:{status:'ready',draft:{about:null,work:[],interests:['ignored'],interest_items:[{id:'i9',label:'Gardening',detail:'Balcony herbs'}]}}})
 try{assert.deepEqual([...q.host.querySelectorAll('.interest-tag')].map(node=>node.textContent),['Gardening'])}finally{await q.close()}
})

test('entries added since the last visit are marked new with one noticing line; a first visit marks nothing',async()=>{
 localStorage.clear()
 const recent=new Date(Date.now()-86400000).toISOString(),newer=new Date(Date.now()-3600000).toISOString()
 const draft=portrait({keywords:[{id:'k1',text:'Planning',refs:ref('s1'),added_at:'2026-10-01T00:00:00Z'},{id:'k3',text:'Running',refs:ref('s1'),added_at:recent}],interests:[{id:'i1',label:'Photography',detail:'x',refs:ref('s2'),added_at:'2026-10-01T00:00:00Z'},{id:'i3',label:'Bread baking',detail:'y',refs:ref('s2'),added_at:newer}]})
 const first=await mount('profile',{life,profile_preparation:{status:'ready',draft,sources}})
 try{
  assert.equal(first.host.querySelectorAll('.profile-new').length,0)
  assert.equal(first.host.querySelector('.profile-notice'),null)
  assert.ok(Number(localStorage.getItem(PROFILE_LAST_VIEWED_KEY))>0,'first visit records the time')
 }finally{await first.close()}
 localStorage.setItem(PROFILE_LAST_VIEWED_KEY,String(Date.now()-2*86400000))
 const p=await mount('profile',{life,profile_preparation:{status:'ready',draft,sources}})
 try{
  const marked=[...p.host.querySelectorAll('.profile-new')].map(node=>node.parentElement?.textContent)
  assert.equal(marked.length,2,marked.join(' | '))
  assert.ok(marked.some(text=>text!.includes('Running'))&&marked.some(text=>text!.includes('Bread baking')))
  assert.equal(p.host.querySelector('.profile-notice')?.textContent,'这周我注意到你开始关心 Bread baking、Running')
 }finally{await p.close()}
 // Storage that throws must not break the page.
 const original=Object.getOwnPropertyDescriptor(globalThis,'localStorage')!
 Object.defineProperty(globalThis,'localStorage',{configurable:true,get(){throw Error('denied')}})
 try{const q=await mount('profile',{life,profile_preparation:{status:'ready',draft,sources}});try{assert.equal(q.host.querySelectorAll('.profile-new').length,0);assert.ok(q.host.querySelector('.interest-tag'))}finally{await q.close()}}
 finally{Object.defineProperty(globalThis,'localStorage',original)}
})

test('a visit records the later of its own time and the newest shown entry, so a host clock ahead of this one does not re-mark seen entries',async()=>{
 localStorage.clear()
 const ahead=new Date(Date.now()+5*60000).toISOString()
 const draft=portrait({interests:[{id:'i1',label:'Photography',detail:'x',refs:ref('s2'),added_at:'2026-10-01T00:00:00Z'},{id:'i4',label:'Pottery',detail:'z',refs:ref('s2'),added_at:ahead}]})
 localStorage.setItem(PROFILE_LAST_VIEWED_KEY,String(Date.now()-86400000))
 const first=await mount('profile',{life,profile_preparation:{status:'ready',draft,sources}})
 try{assert.ok([...first.host.querySelectorAll('.profile-new')].some(node=>node.parentElement?.textContent?.includes('Pottery')),'new on the visit that first shows it')}finally{await first.close()}
 assert.ok(Number(localStorage.getItem(PROFILE_LAST_VIEWED_KEY))>=Date.parse(ahead),'the stored visit covers the shown entry')
 const again=await mount('profile',{life,profile_preparation:{status:'ready',draft,sources}})
 try{assert.equal(again.host.querySelectorAll('.profile-new').length,0,'a seen entry is not new on the next visit')}finally{await again.close()}
})

test('projects show the current judgement and keep the classification correction',async()=>{
 localStorage.clear()
 const projects=[{id:'p1',name:'Garden journal',relation:'participating',status:'historical',summary:'An older side project',as_of:null,refs:[]},{id:'p2',name:'Reading list',relation:'participating',status:'current',summary:'Ongoing',as_of:null,refs:[]},{id:'p3',name:'Style guide',relation:'reference',status:'current',summary:'Reference',as_of:null,refs:[]},{id:'p4',name:'Unclear',relation:'uncertain',status:'uncertain',summary:'?',as_of:null,refs:[]}]
 const p=await mount('profile',{life,profile_preparation:{status:'ready',draft:portrait(),sources},derived_understanding:{projects,corrections:{p1:'historical'},suggestions:[]}})
 try{
  assert.deepEqual([...p.host.querySelectorAll('.profile-project-state')].map(node=>node.textContent),['目前判断：历史项目','目前判断：正在参与','目前判断：参考资料','目前判断：尚不确定'])
  const first=p.host.querySelector('.profile-project')!
  assert.equal(button(first,'历史项目')?.getAttribute('aria-pressed'),'true')
  const second=p.host.querySelectorAll('.profile-project')[1]!
  assert.equal(button(second,'自动判断')?.getAttribute('aria-pressed'),'true','no correction means the automatic judgement')
  await p.click(button(first,'参考资料'))
  assert.deepEqual(p.calls.at(-1),['projects.correct',{id:'p1',value:'reference'}])
 }finally{await p.close()}
})

// ── Copy ─────────────────────────────────────────────────────────────────

test('every Chinese string on the profile and timeline pages has an English translation in a neutral voice',async()=>{
 for(const file of ['profile.tsx','timeline.tsx','timeline-palette.ts']){
  const source=await readFile(new URL(`src/renderer/react/pages/${file}`,ROOT),'utf8')
  // Quoted literals only; markup characters inside a match mean the quotes were paired across JSX.
  const strings=[...source.matchAll(/'([^'"\n<>=]*\p{Script=Han}[^'"\n<>=]*)'|"([^'"\n<>=]*\p{Script=Han}[^'"\n<>=]*)"/gu)].map(match=>match[1]??match[2])
  assert.ok(strings.length>=4,`${file}: extractor found ${strings.length} strings`)
  const missing=strings.filter(text=>!Object.hasOwn(ENGLISH_MESSAGES,text))
  assert.deepEqual(missing,[],`${file} missing English`)
  for(const text of strings){assert.doesNotMatch(text,/[!！]/u);assert.doesNotMatch(ENGLISH_MESSAGES[text],/!/u)}
 }
})

test('the timeline and profile companion copy renders in English',async()=>{
 localStorage.setItem(PROFILE_LAST_VIEWED_KEY,String(Date.now()-2*86400000))
 setLanguage('en')
 try{
  const p=await mount('timeline',{life,timeline:{status:'ready',generation_id:'g1',cards:[brief({people:['A','B','C','D'].map(name=>({name}))})]}})
  try{assert.doesNotMatch(p.host.querySelector('.timeline-attention-card')!.textContent!.replace(/[A-D]/g,''),/\p{Script=Han}/u)}finally{await p.close()}
  const draft=portrait({interests:[{id:'i3',label:'Bread baking',detail:'y',refs:ref('s2'),added_at:new Date().toISOString()}]})
  const q=await mount('profile',{life,profile_preparation:{status:'ready',draft,sources}})
  try{assert.equal(q.host.querySelector('.profile-notice')?.textContent,'This week I noticed you have started to care about Bread baking');assert.equal(q.host.querySelector('.profile-new')?.textContent,'New')}finally{await q.close()}
 }finally{setLanguage('zh-CN')}
})
