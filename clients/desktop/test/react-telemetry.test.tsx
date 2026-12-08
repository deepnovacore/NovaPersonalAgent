import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'http://localhost'})
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,HTMLInputElement:dom.window.HTMLInputElement,MutationObserver:dom.window.MutationObserver,IS_REACT_ACT_ENVIRONMENT:true})
const {render,fireEvent,waitFor,cleanup}=await import('@testing-library/react')
const {TelemetryCard}=await import('../src/renderer/react/settings/telemetry.tsx')
afterEach(()=>cleanup())

function api(view:any){
 const calls:any[]=[]
 return {calls,state:async()=>view,set:async(key:string,value:boolean)=>{calls.push(['set',key,value]);view={...view,[key]:value};return view},
  preview:async()=>({pending:'{\n  "v": 1\n}',lastSent:null}),openDocs:async()=>{calls.push(['docs'])},onChanged:()=>()=>{}}
}

test('a build without an address shows why and disables both switches',async()=>{
 const v=render(<TelemetryCard api={api({configured:false,dailyActive:false,usage:false})}/>)
 await waitFor(()=>assert.ok(v.getByText('这个版本没有配置统计地址，不会发送任何内容。')))
 for(const label of ['每日活跃信号','使用统计与错误报告'])assert.equal((v.getByLabelText(label) as HTMLInputElement).disabled,true)
})

test('switches go to main, the exact body is shown and the field reference opens',async()=>{
 const a=api({configured:true,dailyActive:true,usage:false})
 const v=render(<TelemetryCard api={a}/>)
 const usage=()=>v.getByLabelText('使用统计与错误报告') as HTMLInputElement
 await waitFor(()=>assert.equal(usage().disabled,false))
 assert.equal((v.getByLabelText('每日活跃信号') as HTMLInputElement).checked,true)
 assert.equal(usage().checked,false)
 fireEvent.click(usage())
 await waitFor(()=>assert.equal(usage().checked,true))
 fireEvent.click(v.getByRole('button',{name:'查看发送内容'}))
 await waitFor(()=>assert.equal(v.container.querySelector('#telemetry-body')?.textContent,'{\n  "v": 1\n}'))
 fireEvent.click(v.getByRole('tab',{name:'上次已发'}))
 assert.equal(v.container.querySelector('#telemetry-body')?.textContent,'还没有发送过。')
 fireEvent.click(v.getByRole('button',{name:/字段说明/}))
 await waitFor(()=>assert.deepEqual(a.calls,[['set','usage',true],['docs']]))
})
