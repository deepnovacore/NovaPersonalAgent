import test from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><head><title>设置 · NearSide</title></head><body></body></html>',{url:'http://localhost'})
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,HTMLInputElement:dom.window.HTMLInputElement,MutationObserver:dom.window.MutationObserver,IS_REACT_ACT_ENVIRONMENT:true})
;(dom.window as any).matchMedia=()=>({matches:false,addEventListener(){},removeEventListener(){}})
const {render,fireEvent,waitFor,act}=await import('@testing-library/react')
const {default:SettingsApp}=await import('../src/renderer/react/settings.tsx')
const {DesktopTheme}=await import('../src/renderer/react/theme.tsx')
const {setLanguage}=await import('../src/renderer/locale.mjs')

function base(extra:any={}){return {language:'zh-CN',startupView:'workbench',pipelineMode:'integrated',integratedProvider:'qwen',integratedModel:'qwen-audio-3.1-realtime-plus',integratedVoice:'longanqian_v3.1',codexBinaryMode:'auto',codexApprovalMode:'ask',proactivity:'balanced',codexHeartbeatSeconds:30,settingsApplyStatus:'applied',backendStatus:'connected',secretsPresent:{dashscopeApiKey:true},secretSources:{},capabilitiesDocument:{version:1},capabilities:{},...extra}}

test('the real settings window switches language in place: its save status, title and unsaved edits follow', async () => {
 const view=base()
 const api={get:async()=>view,onChanged:()=>()=>{},personalCommand:async()=>({settings:{},capabilities:{}}),feishuCommand:async()=>({available:false,configured:false}),voiceprint:async()=>({healthy:false}),
  set:async(commit:any)=>base({...commit.settingsPatch,saved:true,restarted:false,settingsApplyStatus:'pending_restart'})}
 const bridge={settings:api,wakeWord:{activity(){}},camera:{requestPermission:async()=>({status:'granted'}),listDevices:async()=>[]}}
 const v=render(<DesktopTheme><SettingsApp bridge={bridge}/></DesktopTheme>)
 try {
  await waitFor(()=>assert.equal((v.container.querySelector('#startup-view') as HTMLSelectElement).value,'workbench'))
  // The save reply lands first, while the window is still in Chinese.
  fireEvent.change(v.container.querySelector('#language')!,{target:{value:'en'}})
  // The language select saves itself; the reply lands while the window is still in Chinese.
  await waitFor(()=>assert.equal(v.container.querySelector('#status')?.textContent,'已保存，待重启'),{timeout:2000})
  // An edit made after saving is still unsaved (its autosave has not fired yet) when the language switches.
  fireEvent.change(v.container.querySelector('#startup-view')!,{target:{value:'orb'}})
  await act(async()=>setLanguage('en'))
  assert.equal(v.container.querySelector('#status')?.textContent,'Saved, restart pending')
  // The window title settles on the open category once the page has followed the theme.
  await waitFor(()=>assert.equal(document.title,'General'))
  assert.ok(v.getByRole('button',{name:'General'}))
  assert.equal((v.container.querySelector('#startup-view') as HTMLSelectElement).value,'orb')
  await act(async()=>setLanguage('zh-CN'))
  assert.equal(v.container.querySelector('#status')?.textContent,'已保存，待重启')
  await waitFor(()=>assert.equal(document.title,'通用'))
  assert.equal((v.container.querySelector('#startup-view') as HTMLSelectElement).value,'orb')
 } finally { v.unmount(); setLanguage('zh-CN') }
})

test('a partial-save warning composed before the language push is shown in the new language, labels included', async () => {
 const view=base()
 const api={get:async()=>view,onChanged:()=>()=>{},personalCommand:async()=>({settings:{},capabilities:{}}),feishuCommand:async()=>({available:false,configured:false}),voiceprint:async()=>({healthy:false}),
  // Main commits the language and turns down two keys with invalid characters.
  set:async(commit:any)=>base({...commit.settingsPatch,saved:true,restarted:false,rejectedSecrets:['dashscopeApiKey','doubaoBigmodelApiKey']})}
 const bridge={settings:api,wakeWord:{activity(){}},camera:{requestPermission:async()=>({status:'granted'}),listDevices:async()=>[]}}
 const v=render(<DesktopTheme><SettingsApp bridge={bridge}/></DesktopTheme>)
 try {
  await waitFor(()=>assert.equal((v.container.querySelector('#startup-view') as HTMLSelectElement).value,'workbench'))
  fireEvent.change(v.container.querySelector('#language')!,{target:{value:'en'}})
  // The language select saves itself; the reply lands before the language push.
  await waitFor(()=>assert.equal(v.container.querySelector('#status')?.textContent,'部分密钥未保存(含非法字符): DashScope、火山语音'),{timeout:2000})
  await act(async()=>setLanguage('en'))
  assert.equal(v.container.querySelector('#status')?.textContent,'Some keys not saved (invalid characters): DashScope, Volcengine Speech')
  // The knowledge panel's note, set when it mounted, follows as well.
  fireEvent.click(v.container.querySelector('#category-knowledge')!)
  await waitFor(()=>assert.equal(v.container.querySelector('#knowledge-status')?.textContent,'Click Refresh to view the knowledge base.'))
  await act(async()=>setLanguage('zh-CN'))
  assert.equal(v.container.querySelector('#knowledge-status')?.textContent,'点击刷新查看知识库。')
  assert.equal(v.container.querySelector('#status')?.textContent,'部分密钥未保存(含非法字符): DashScope、火山语音')
 } finally { v.unmount(); setLanguage('zh-CN') }
})
