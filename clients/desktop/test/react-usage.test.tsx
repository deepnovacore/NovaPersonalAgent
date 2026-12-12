import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'http://localhost'})
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,HTMLInputElement:dom.window.HTMLInputElement,MutationObserver:dom.window.MutationObserver,IS_REACT_ACT_ENVIRONMENT:true})
const {render,fireEvent,cleanup}=await import('@testing-library/react')
const {UsagePanel}=await import('../src/renderer/react/settings/usage.tsx')
afterEach(cleanup)
function row(overrides:any={}){return {provider:'qwen',service:'llm',model:'qwen-flash',pricingRegion:'cn-beijing',feature:'conversation',requests:0,missingReports:0,unpricedReports:0,pricedReports:0,reportedCostReports:0,estimatedCostReports:0,failedRequests:0,cancelledRequests:0,costCny:0,costUsd:0,source:null,...overrides}}
const conversation=row({feature:'conversation',requests:1200,missingReports:10,unpricedReports:10,pricedReports:1180,estimatedCostReports:1180,costCny:1234.5678,inputTokens:1234567,outputTokens:23456,cachedTokens:70000,durationMs:120000,failedRequests:7,cancelledRequests:3})
const voice=row({feature:'voice',service:'realtime',model:'qwen-audio-3.1-realtime-plus',requests:20,missingReports:5,unpricedReports:15,audioDurationMs:123456,characters:2048})
const embedding=row({feature:'embedding',service:'embedding',model:'text-embedding-v4',requests:5,pricedReports:5,estimatedCostReports:3,reportedCostReports:2,costCny:.5,costUsd:.02,inputTokens:9999})
function historyView(overrides:any={}){return {requests:12000,costCny:98765.4321,costUsd:0,pricedReports:12000,estimatedCostReports:12000,reportedCostReports:0,missingReports:0,unpricedReports:0,failedRequests:0,cancelledRequests:0,rows:[],features:[],runs:[],recent:[],startedAt:'2026-09-01T00:00:00Z',truncated:false,priceDate:'2026-10-18',unavailable:false,...overrides}}
function usage(overrides:any={}){return {requests:1225,missingReports:15,unpricedReports:25,pricedReports:1185,reportedCostReports:2,estimatedCostReports:1183,failedRequests:8,cancelledRequests:3,costCny:1235.0678,costUsd:.02,inputTokens:1244567,outputTokens:23456,audioDurationMs:123456,characters:2048,
 rows:[row({requests:1000,pricedReports:1000,estimatedCostReports:1000,costCny:1000.5,inputTokens:999999,outputTokens:1000,failedRequests:6,cancelledRequests:2}),row({provider:'volcengine',service:'asr',model:'volc.seedasr.sauc.duration',pricingRegion:'unknown',requests:225,missingReports:15,unpricedReports:25,pricedReports:185,estimatedCostReports:181,reportedCostReports:2,costCny:234.5678,costUsd:.02,audioDurationMs:123456,characters:2048})],
 features:[voice,embedding,conversation],
 runs:[row({feature:'conversation',runId:'run-1',taskId:'task-1',requests:5,pricedReports:5,estimatedCostReports:5,costCny:1.2345})],
 recent:[{feature:'conversation',operation:'chat',outcome:'success',model:'qwen-flash',timestamp:'2026-10-20T10:00:00Z',inputTokens:1234,outputTokens:5678,durationMs:1200,status:'complete'},{feature:'voice',operation:'voice',outcome:'cancelled',model:'qwen-audio-3.1-realtime-plus',timestamp:'2026-10-20T10:05:00Z',inputTokens:10,outputTokens:0,status:'complete'},{feature:'conversation',operation:'digest',outcome:'error',model:'qwen-flash',timestamp:'2026-10-20T10:10:00Z',inputTokens:99,outputTokens:1,status:'missing'}],
 startedAt:'2026-10-19T00:00:00Z',truncated:false,priceDate:'2026-10-18',persistenceError:null,history:historyView(),...overrides}}
function metric(root:any,label:string){const cell=[...root.querySelectorAll('.usage-metric')].find((node:any)=>node.querySelector('span')?.textContent===label);return cell?cell.querySelector('strong')?.textContent:null}
test('usage overview formats money and counts and marks the active scope',()=>{
 const v=render(<UsagePanel usage={usage()}/>)
 const session=v.getByRole('button',{name:/本次运行/})
 assert.equal(session.getAttribute('aria-pressed'),'true')
 assert.deepEqual([...session.querySelectorAll('.usage-money-line')].map((node:any)=>node.textContent),['¥1,235.0678','$0.0200'])
 assert.match(session.textContent??'',/1,225 次调用/)
 const history=v.getByRole('button',{name:/历史累计/})
 assert.match(history.textContent??'',/¥98,765\.4321/)
 assert.match(history.textContent??'',/12,000 次调用/)
 const status=v.getByRole('status').textContent??''
 assert.match(status,/¥1,235\.0678 \+ \$0\.0200（部分费用）/)
 assert.match(status,/调用 1,225 次 · 缺少用量 15 次 · 无法估价 25 次/)
 fireEvent.click(history)
 assert.equal(v.getByRole('button',{name:/历史累计/}).getAttribute('aria-pressed'),'true')
 assert.equal(v.getByRole('button',{name:/本次运行/}).getAttribute('aria-pressed'),'false')
 assert.match(v.getByRole('status').textContent??'',/¥98,765\.4321/)
})
test('feature tabs are ordered by requests and show formatted money, calls and partial markers',()=>{
 const v=render(<UsagePanel usage={usage()}/>)
 const strip=v.getByRole('tablist',{name:'按功能'}),tabs=[...strip.querySelectorAll('[role="tab"]')]
 assert.deepEqual(tabs.map((tab:any)=>tab.id),['usage-purpose-all','usage-purpose-conversation','usage-purpose-voice','usage-purpose-embedding'])
 assert.equal(tabs[0].getAttribute('aria-selected'),'true')
 assert.equal(tabs[0].getAttribute('tabindex'),'0')
 for(const tab of tabs.slice(1))assert.equal(tab.getAttribute('tabindex'),'-1')
 assert.match(tabs[0].textContent??'',/全部/)
 assert.deepEqual([...tabs[0].querySelectorAll('.usage-money-line')].map((node:any)=>node.textContent),['¥1,235.0678','$0.0200'])
 assert.match(tabs[0].textContent??'',/1,225 次调用/)
 assert.match(tabs[1].textContent??'',/对话/)
 assert.match(tabs[1].textContent??'',/¥1,234\.5678/)
 assert.match(tabs[1].textContent??'',/1,200 次调用/)
 assert.match(tabs[2].textContent??'',/语音对话/)
 assert.match(tabs[2].textContent??'',/未估价/)
 assert.match(tabs[2].textContent??'',/20 次调用/)
 assert.deepEqual([...tabs[3].querySelectorAll('.usage-money-line')].map((node:any)=>node.textContent),['¥0.5000','$0.0200'])
 assert.ok(tabs[1].querySelector('.usage-feature-tab-partial'),'missing or unpriceable feature needs a partial marker')
 assert.ok(tabs[2].querySelector('.usage-feature-tab-partial'),'missing or unpriceable feature needs a partial marker')
 assert.equal(tabs[3].querySelector('.usage-feature-tab-partial'),null)
})
test('selecting a purpose shows formatted money, counters and metered usage',()=>{
 const v=render(<UsagePanel usage={usage()}/>)
 fireEvent.click(document.getElementById('usage-purpose-conversation')!)
 assert.equal(document.getElementById('usage-purpose-conversation')!.getAttribute('aria-selected'),'true')
 const panel=document.getElementById('usage-purpose-panel')!
 assert.match(panel.textContent??'',/¥1,234\.5678/)
 assert.equal(metric(panel,'人民币'),'¥1,234.5678')
 assert.equal(metric(panel,'美元'),null)
 assert.equal(metric(panel,'调用次数'),'1,200')
 assert.equal(metric(panel,'缺少用量'),'10')
 assert.equal(metric(panel,'无法估价'),'10')
 assert.equal(metric(panel,'失败调用'),'7')
 assert.equal(metric(panel,'取消调用'),'3')
 assert.equal(metric(panel,'输入词元'),'1,234,567')
 assert.equal(metric(panel,'输出词元'),'23,456')
 assert.equal(metric(panel,'缓存命中'),'70,000')
 assert.equal(metric(panel,'平均耗时'),'0.10 秒')
 fireEvent.click(document.getElementById('usage-purpose-embedding')!)
 const both=document.getElementById('usage-purpose-panel')!
 assert.equal(metric(both,'人民币'),'¥0.5000')
 assert.equal(metric(both,'美元'),'$0.0200')
 fireEvent.click(document.getElementById('usage-purpose-voice')!)
 const unpriced=document.getElementById('usage-purpose-panel')!
 assert.equal(metric(unpriced,'人民币'),null)
 assert.ok(unpriced.querySelector('.usage-empty')?.textContent==='未估价')
 assert.equal(metric(unpriced,'音频时长'),'123.5 秒')
 assert.equal(metric(unpriced,'计费字符'),'2,048')
 assert.equal(metric(unpriced,'调用次数'),'20')
})
test('purpose tabs support arrow, home and end roving keyboard navigation',()=>{
 render(<UsagePanel usage={usage()}/>)
 const all=document.getElementById('usage-purpose-all')!
 all.focus()
 assert.equal(document.activeElement,all)
 fireEvent.keyDown(all,{key:'ArrowRight'})
 const conversationTab=document.getElementById('usage-purpose-conversation')!
 assert.equal(conversationTab.getAttribute('aria-selected'),'true')
 assert.equal(document.activeElement,conversationTab)
 fireEvent.keyDown(conversationTab,{key:'End'})
 const embeddingTab=document.getElementById('usage-purpose-embedding')!
 assert.equal(embeddingTab.getAttribute('aria-selected'),'true')
 assert.equal(document.activeElement,embeddingTab)
 fireEvent.keyDown(embeddingTab,{key:'Home'})
 assert.equal(document.getElementById('usage-purpose-all')!.getAttribute('aria-selected'),'true')
 assert.equal(document.activeElement,document.getElementById('usage-purpose-all'))
 fireEvent.keyDown(document.getElementById('usage-purpose-all')!,{key:'ArrowLeft'})
 assert.equal(embeddingTab.getAttribute('aria-selected'),'true')
 assert.equal(document.activeElement,embeddingTab)
})
test('dimension tablist switches to formatted model and task rows with keyboard support',()=>{
 const v=render(<UsagePanel usage={usage()}/>)
 assert.equal(document.getElementById('usage-dimension-features')!.getAttribute('aria-selected'),'true')
 fireEvent.click(document.getElementById('usage-dimension-models')!)
 assert.equal(v.queryByRole('tablist',{name:'按功能'}),null)
 const panel=document.getElementById('usage-dimension-panel')!
 assert.match(panel.textContent??'',/llm · qwen/)
 assert.match(panel.textContent??'',/qwen-flash/)
 assert.match(panel.textContent??'',/¥1,000\.5000/)
 assert.match(panel.textContent??'',/999,999/)
 assert.match(panel.textContent??'',/asr · volcengine/)
 const asrCard=[...panel.querySelectorAll('.usage-card')].find((node:any)=>node.textContent.includes('asr · volcengine'))!;assert.deepEqual([...asrCard.querySelectorAll('.usage-money-line')].map((node:any)=>node.textContent),['¥234.5678','$0.0200'])
 assert.match(panel.textContent??'',/123\.5 秒/)
 assert.equal(panel.querySelectorAll('.usage-card').length,2)
 fireEvent.click(document.getElementById('usage-dimension-runs')!)
 const runs=document.getElementById('usage-dimension-panel')!
 assert.match(runs.textContent??'',/任务 task-1/)
 assert.equal(runs.querySelectorAll('.usage-card').length,1)
 fireEvent.click(document.getElementById('usage-dimension-features')!)
 const featuresTab=document.getElementById('usage-dimension-features')!,runsTab=document.getElementById('usage-dimension-runs')!
 featuresTab.focus()
 fireEvent.keyDown(featuresTab,{key:'ArrowLeft'})
 assert.equal(runsTab.getAttribute('aria-selected'),'true')
 assert.equal(document.activeElement,runsTab)
 fireEvent.keyDown(runsTab,{key:'End'})
 assert.equal(runsTab.getAttribute('aria-selected'),'true')
 fireEvent.keyDown(runsTab,{key:'Home'})
 const first=document.getElementById('usage-dimension-features')!
 assert.equal(first.getAttribute('aria-selected'),'true')
 assert.equal(document.activeElement,first)
})
test('recent calls stay collapsed and filter to the selected purpose',()=>{
 render(<UsagePanel usage={usage()}/>)
 let details=document.querySelector('#usage-dimension-panel details.usage-recent') as HTMLDetailsElement
 assert.equal(details.hasAttribute('open'),false)
 assert.match(details.querySelector('summary')!.textContent??'',/最近 3 次调用/)
 assert.equal(details.querySelectorAll('.usage-call').length,3)
 fireEvent.click(document.getElementById('usage-purpose-conversation')!)
 details=document.querySelector('#usage-dimension-panel details.usage-recent') as HTMLDetailsElement
 assert.match(details.querySelector('summary')!.textContent??'',/最近 2 次调用/)
 assert.equal(details.querySelectorAll('.usage-call').length,2)
 assert.doesNotMatch(details.textContent??'',/已取消/)
})
test('empty usage hides grouping controls and shows guidance instead',()=>{
 let v=render(<UsagePanel usage={{}}/>)
 assert.match(v.getByRole('status').textContent??'',/模型调用后显示用量/)
 assert.equal(v.queryAllByRole('tab').length,0)
 assert.equal(v.getAllByRole('button').length,2)
 assert.ok(v.getByText('包含对话与后台任务，费用为估算值。'))
 assert.ok(v.getByText('部分外部工具的用量可能未计入。'))
 v.unmount()
 v=render(<UsagePanel usage={{requests:0,features:[],rows:[],runs:[],recent:[]}}/>)
 assert.equal(v.queryAllByRole('tab').length,0)
 assert.match(v.getByRole('status').textContent??'',/模型调用后显示用量/)
 v.unmount()
 v=render(<UsagePanel usage={undefined}/>)
 assert.equal(v.queryAllByRole('tab').length,0)
 assert.match(v.getByRole('status').textContent??'',/模型调用后显示用量/)
})
test('persistence failures and unreadable history are surfaced and leave no tabs',()=>{
 const data=usage({persistenceError:'storage_failed',history:historyView({requests:0,unavailable:true,costCny:0,pricedReports:0,estimatedCostReports:0})})
 const v=render(<UsagePanel usage={data}/>)
 assert.equal(v.getByRole('status').textContent,'历史用量读取或保存失败，当前用量仍保留。')
 const history=v.getByRole('button',{name:/历史累计/})
 assert.match(history.textContent??'',/读取失败/)
 assert.match(history.textContent??'',/—/)
 fireEvent.click(history)
 assert.equal(v.getByRole('status').textContent,'历史用量读取或保存失败，当前用量仍保留。')
 assert.equal(v.queryAllByRole('tab').length,0)
})
test('USD-only charges never render an invented CNY zero',()=>{
 const data=usage({costCny:0,costUsd:.02,pricedReports:2,estimatedCostReports:0,reportedCostReports:2,missingReports:0,unpricedReports:0,features:[],rows:[],runs:[],recent:[],history:undefined,truncated:false})
 const v=render(<UsagePanel usage={data}/>)
 const session=v.getByRole('button',{name:/本次运行/})
 assert.match(session.textContent??'',/\$0\.0200/)
 assert.doesNotMatch(session.textContent??'',/¥0\.0000/)
 assert.match(v.getByRole('status').textContent??'',/\$0\.0200/)
 assert.doesNotMatch(v.getByRole('status').textContent??'',/¥/)
})
test('missing feature, row, run and recent collections degrade gracefully',()=>{
 const v=render(<UsagePanel usage={{requests:3,costCny:.1,pricedReports:3,estimatedCostReports:3,reportedCostReports:0,missingReports:0,unpricedReports:0}}/>)
 const tabs=[...v.getByRole('tablist',{name:'按功能'}).querySelectorAll('[role="tab"]')]
 assert.equal(tabs.length,1)
 fireEvent.click(document.getElementById('usage-purpose-all')!)
 assert.match(document.getElementById('usage-purpose-panel')!.textContent??'',/¥0\.1000/)
 assert.equal(metric(document.getElementById('usage-purpose-panel')!,'调用次数'),'3')
 fireEvent.click(document.getElementById('usage-dimension-models')!)
 assert.match(document.getElementById('usage-dimension-panel')!.textContent??'',/暂无该维度的用量记录/)
 fireEvent.click(document.getElementById('usage-dimension-runs')!)
 assert.match(document.getElementById('usage-dimension-panel')!.textContent??'',/暂无该维度的用量记录/)
 assert.equal(document.querySelector('details.usage-recent'),null)
})

// docs/specs/usage-cross-device.md §5: the device switch and the merged monthly view.
const t0=Date.parse('2026-12-12T10:00:00Z')
function monthly(month:string,cny:number,usd:number,vendors:any[],features:any[]){const calls=vendors.reduce((n,v)=>n+v.calls,0);return {month,cny,usd,calls,unpriced:0,vendors,features}}
const own={v:1,updatedAt:'2026-12-12T09:59:00Z',priceDate:'2026-12-11',months:[monthly('2026-12',35.87,1.92,[{id:'deepseek',cny:17.2,usd:0,calls:812,unpriced:0,models:[{id:'deepseek-flash',cny:17.2,usd:0,calls:812,unpriced:0}]},{id:'openrouter',cny:0,usd:1.92,calls:40,unpriced:0}],[{id:'chat',cny:20,usd:1.92,calls:800,unpriced:0},{id:'background',cny:15.87,usd:0,calls:52,unpriced:0}])]}
const phone={v:1,updatedAt:'2026-12-12T09:15:00Z',priceDate:'2026-12-11',months:[monthly('2026-12',10.4,0,[{id:'deepseek',cny:4.1,usd:0,calls:300,unpriced:0}],[{id:'chat',cny:4.2,usd:0,calls:200,unpriced:0},{id:'speech',cny:6.2,usd:0,calls:100,unpriced:0},{id:'future-thing',cny:0,usd:0,calls:0,unpriced:0}]),monthly('2026-11',1,0,[{id:'qwen',cny:1,usd:0,calls:2,unpriced:0}],[])]}
const devices=[{device:'mac',name:'MacBook',kind:'desktop',self:true,usage:own},{device:'ip',name:'iPhone',kind:'phone',self:false,usage:phone},{device:'mini',name:'Mac mini',kind:'desktop',self:false,usage:null}]
test('without another device publishing usage the page has no device switch',()=>{
 const v=render(<UsagePanel usage={usage({devices:[devices[0],devices[2]]})}/>)
 assert.equal(v.queryByRole('tablist',{name:'设备'}),null)
 assert.ok(v.getByRole('button',{name:/本次运行/}))
})
test('all devices sums per currency, lists each device and attributes vendor rows',()=>{
 const v=render(<UsagePanel usage={usage({devices})} now={t0}/>)
 const tabs=[...v.getByRole('tablist',{name:'设备'}).querySelectorAll('[role="tab"]')].map((n:any)=>n.textContent)
 assert.deepEqual(tabs,['全部设备','本机','iPhone'])
 const total=v.container.querySelector('.usage-device-total strong')?.textContent
 assert.equal(total,'¥46.2700 + $1.9200')
 const list=v.container.querySelector('.usage-device-list')?.textContent??''
 assert.match(list,/本机¥35\.8700 \+ \$1\.9200/)
 assert.match(list,/iPhone¥10\.4000/)
 assert.match(list,/45 分钟前同步/)
 assert.match(list,/Mac mini未开启用量记录/)
 const deepseek=[...v.container.querySelectorAll('.usage-device-row')].find((n:any)=>/DeepSeek/.test(n.textContent))
 assert.match(deepseek?.textContent??'',/本机 ¥17\.2000 · iPhone ¥4\.1000/)
 assert.match(deepseek?.textContent??'',/¥21\.3000/)
 // An unknown feature id folds into 其他.
 assert.ok([...v.container.querySelectorAll('.usage-device-row')].some((n:any)=>/^其他/.test(n.textContent)))
 fireEvent.click(v.getByRole('button',{name:'上个月'}))
 assert.equal(v.container.querySelector('.usage-device-total strong')?.textContent,'¥1.0000')
})
test('another device is read-only, shows its sync age in amber after a day, and 本机 keeps local detail',()=>{
 const v=render(<UsagePanel usage={usage({devices})} now={t0+3*24*3600_000}/>)
 fireEvent.click(v.getByRole('tab',{name:'iPhone'}))
 assert.equal(v.container.querySelector('.usage-device-total strong')?.textContent,'¥10.4000')
 const sync=v.container.querySelector('.usage-sync')
 assert.equal(sync?.getAttribute('data-stale'),'true')
 assert.match(sync?.textContent??'',/3 天前同步/)
 assert.equal(v.container.querySelector('.usage-recent'),null)
 fireEvent.click(v.getByRole('tab',{name:'本机'}))
 assert.ok(v.getByRole('button',{name:/本次运行/}))
})
test('a peer vendor id named like an Object property renders as an id, and feature lines never list models',()=>{
 const odd={v:1,updatedAt:'2026-12-12T09:15:00Z',priceDate:'2026-12-11',months:[monthly('2026-12',2,0,
  [{id:'constructor',cny:1,usd:0,calls:1,unpriced:0,models:[]},{id:'__proto__',cny:1,usd:0,calls:1,unpriced:0}],
  [{id:'toString',cny:2,usd:0,calls:2,unpriced:0,models:[null,{id:'leak',cny:0,usd:0,calls:1,unpriced:0}]}])]}
 const v=render(<UsagePanel usage={usage({devices:[devices[0],{device:'ip',name:'iPhone',kind:'phone',self:false,usage:odd}]})} now={t0}/>)
 fireEvent.click(v.getByRole('tab',{name:'iPhone'}))
 const rows=[...v.container.querySelectorAll('.usage-device-row')].map((n:any)=>n.textContent)
 assert.ok(rows.some(text=>/^constructor/.test(text)))
 assert.ok(rows.some(text=>/^__proto__/.test(text)))
 assert.ok(rows.some(text=>/^其他/.test(text)),'an unknown feature id folds into 其他')
 assert.doesNotMatch(v.container.textContent??'',/leak|个型号/)
})
