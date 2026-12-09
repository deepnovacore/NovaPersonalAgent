import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'http://localhost'})
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,HTMLInputElement:dom.window.HTMLInputElement,MutationObserver:dom.window.MutationObserver,IS_REACT_ACT_ENVIRONMENT:true})
const {render,fireEvent,waitFor,cleanup,act,within}=await import('@testing-library/react')
const {default:SettingsApp}=await import('../src/renderer/react/settings.tsx')
const {SETTINGS_CATEGORIES}=await import('../src/renderer/settings-categories.mjs')
afterEach(()=>{cleanup();dom.window.localStorage.clear()})
function base(extra:any={}){return {language:'zh-CN',startupView:'workbench',pipelineMode:'integrated',integratedProvider:'qwen',integratedModel:'qwen-audio-3.1-realtime-plus',integratedVoice:'longanqian_v3.1',cascadedAsrProvider:'volcengine',cascadedLlmProvider:'deepseek',cascadedLlmModels:{deepseek:'deepseek-flash'},cascadedTtsProvider:'volcengine',cascadedTtsVoice:'zh_female_vv_uranus_bigtts',codexBinaryMode:'auto',codexApprovalMode:'ask',proactivity:'balanced',codexHeartbeatSeconds:30,settingsApplyStatus:'applied',backendStatus:'connected',secretsPresent:{dashscopeApiKey:true},secretSources:{},capabilitiesDocument:{version:1},capabilities:{},...extra}}
function bridge(view=base(),set?:any){let push:any;const calls:any[]=[];let off=0;const api={get:async()=>view,onChanged:(fn:any)=>{push=fn;return()=>{off++}},personalCommand:async()=>({settings:{},capabilities:{}}),feishuCommand:async()=>({available:false,configured:false}),voiceprint:async()=>({healthy:false}),set:async(commit:any)=>{calls.push(structuredClone(commit));return set?set(commit):base({...view,...commit.settingsPatch,saved:true,restarted:false})}};return {api,bridge:{settings:api,wakeWord:{activity(){}},camera:{requestPermission:async()=>({status:'granted'}),listDevices:async()=>[]}},calls,push:(v:any)=>push(v),off:()=>off}}
test('the rail groups categories under the phone app headings and splits MCP out below 执行器',async()=>{
 const b=bridge(),v=render(<SettingsApp bridge={b.bridge}/>)
 try{
  await waitFor(()=>assert.equal((v.container.querySelector('#startup-view') as HTMLSelectElement).value,'workbench'))
  const rail=[...v.container.querySelectorAll('#settings-nav .nav-item')].map(node=>node.textContent)
  assert.deepEqual(rail,['API 密钥','模型','用量','连接器','技能','执行器','MCP','知识库','权限','设备','通用','外观','简报','隐私与数据'])
  const groups=[...v.container.querySelectorAll('#settings-nav .nav-group')].map(group=>[group.querySelector('.nav-group-label')!.textContent,group.querySelectorAll('.nav-item').length])
  assert.deepEqual(groups,[['模型',3],['能力',6],['设备与空间',1],['通用',4]])
  for(const group of v.container.querySelectorAll('#settings-nav .nav-group'))assert.equal(group.getAttribute('aria-labelledby'),group.querySelector('.nav-group-label')!.id)
  assert.equal(v.container.querySelectorAll('#settings-nav .nav-group-label[tabindex], #settings-nav .nav-group-label button').length,0,'headings never take focus')
  assert.equal(v.container.querySelector('#category-codex'),null,'编程 is no longer a top-level tab')
  // 执行器 only offers coding in v1.0; Loop Camera (vision) controls are hidden.
  fireEvent.click(v.container.querySelector('#category-capabilities')!)
  assert.equal(v.container.querySelector('#executor-tab-vision'),null)
  assert.equal(v.container.querySelector('[data-executor-pane="vision"]'),null)
  assert.equal(v.container.querySelector('#monitor-camera'),null)
  assert.equal(v.container.querySelector('#watch-model'),null)
  assert.equal(v.container.querySelector('#camera-executor-toggle'),null)
  assert.equal((v.container.querySelector('#executor-tab-coding') as HTMLElement).getAttribute('aria-selected'),'true')
  assert.equal((v.container.querySelector('[data-executor-pane="coding"]') as HTMLElement).hidden,false)
  assert.equal((v.container.querySelector('#codex-projects') as HTMLElement).hidden,false,'the coding pane also owns the executor config')
  // MCP is its own page and the capability editor no longer lives on 执行器.
  fireEvent.click(v.container.querySelector('#category-mcp')!)
  assert.equal((v.container.querySelector('#mcp-section') as HTMLElement).hidden,false)
  assert.equal((v.container.querySelector('#executors-section') as HTMLElement).hidden,true)
  assert.ok(v.getByRole('heading',{name:'MCP'}))
  assert.ok(v.container.querySelector('#capabilities-editor'))
 }finally{v.unmount()}
})

test('arrow keys step across group headings and the window follows the category in title and memory',async()=>{
 const b=bridge(),v=render(<SettingsApp bridge={b.bridge}/>)
 try{
  await waitFor(()=>assert.equal((v.container.querySelector('#startup-view') as HTMLSelectElement).value,'workbench'))
  const usage=v.container.querySelector('#category-usage') as HTMLButtonElement
  fireEvent.click(usage);fireEvent.keyDown(usage,{key:'ArrowDown'})
  assert.equal(v.container.querySelector('#category-connectors')!.getAttribute('aria-current'),'true','用量 → 连接器 crosses the 能力 heading')
  assert.equal(document.activeElement?.id,'category-connectors')
  fireEvent.keyDown(document.activeElement!,{key:'ArrowUp'})
  assert.equal(document.activeElement?.id,'category-usage')
  await waitFor(()=>assert.equal(document.title,'用量'))
  assert.equal(dom.window.localStorage.getItem('nova:settings:last-category'),'usage')
 }finally{v.unmount()}
 const again=render(<SettingsApp bridge={bridge().bridge}/>)
 try{
  await waitFor(()=>assert.equal(again.container.querySelector('#category-usage')?.getAttribute('aria-current'),'true','reopens on the last viewed page'))
 }finally{again.unmount()}
})

test('a remembered category yields to an explicit focus request and an unknown or unshipped one falls back to 通用',async()=>{
 dom.window.localStorage.setItem('nova:settings:last-category','experience')
 const u=render(<SettingsApp bridge={bridge().bridge}/>)
 try{await waitFor(()=>assert.equal(u.container.querySelector('#category-general')?.getAttribute('aria-current'),'true','a build without 体验码 does not reopen on it'))}finally{u.unmount()}
 dom.window.localStorage.setItem('nova:settings:last-category','usage')
 const v=render(<SettingsApp bridge={bridge(base({focusCategory:'mcp'})).bridge}/>)
 try{await waitFor(()=>assert.equal(v.container.querySelector('#category-mcp')?.getAttribute('aria-current'),'true'))}finally{v.unmount()}
 dom.window.localStorage.setItem('nova:settings:last-category','retired-page')
 const w=render(<SettingsApp bridge={bridge().bridge}/>)
 try{await waitFor(()=>assert.equal(w.container.querySelector('#category-general')?.getAttribute('aria-current'),'true'))}finally{w.unmount()}
})

test('the footer asks for a restart only while saved settings wait for one',async()=>{
 const b=bridge(base({settingsApplyStatus:'applied',settingsRestartPending:false})),v=render(<SettingsApp bridge={b.bridge}/>)
 try{
  await waitFor(()=>assert.equal((v.container.querySelector('#startup-view') as HTMLSelectElement).value,'workbench'))
  assert.equal(v.container.querySelector('#restart-pending'),null,'live-applied settings show no restart prompt')
  assert.equal(v.container.textContent?.includes('服务配置保存后'),false)
  assert.equal(v.container.querySelector('#settings-restart'),null,'there is no manual restart button any more')
  assert.equal(v.container.querySelector('#settings-restart-now'),null,'nothing to apply, nothing to offer')
  assert.equal(v.container.querySelector('footer')?.hidden,true,'with nothing to say the footer is not an empty bar')
  const restarts:any[]=[];(b.api as any).restart=async()=>{restarts.push(true);return base({settingsApplyStatus:'applied',settingsRestartPending:false,operationStatus:'applied'})}
  act(()=>b.push(base({settingsApplyStatus:'pending_restart',settingsRestartPending:true,activeTasks:2})))
  await waitFor(()=>assert.ok(v.container.querySelector('#restart-pending')?.textContent?.includes('有 2 个任务在跑，跑完自动生效')))
  assert.equal(v.container.querySelector('footer')?.hidden,false,'a pending restart brings the footer back')
  act(()=>b.push(base({settingsApplyStatus:'pending_restart',settingsRestartPending:true,activeTasks:0,settingsAutoApply:'tried'})))
  await waitFor(()=>assert.ok(v.container.querySelector('#restart-pending')?.textContent?.includes('还没生效')))
  act(()=>b.push(base({settingsApplyStatus:'pending_restart',settingsRestartPending:true,activeTasks:0,settingsAutoApply:'waiting'})))
  await waitFor(()=>assert.ok(v.container.querySelector('#restart-pending')?.textContent?.includes('马上自动生效')))
  const now=v.getByRole('button',{name:'现在就换'})
  assert.equal(now.id,'settings-restart-now')
  fireEvent.click(now)
  await waitFor(()=>assert.equal(restarts.length,1))
 }finally{v.unmount()}
})
