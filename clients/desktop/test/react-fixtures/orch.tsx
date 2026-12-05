import {JSDOM} from 'jsdom'
import React,{useMemo,useSyncExternalStore} from 'react'
import {parseOrchResponse} from '../../../../runtime/src/orchestration/responses.ts'

const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'http://localhost',pretendToBeVisual:true})
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,MutationObserver:dom.window.MutationObserver,CustomEvent:dom.window.CustomEvent,localStorage:dom.window.localStorage,IS_REACT_ACT_ENVIRONMENT:true})
Object.assign(globalThis,{HTMLFormElement:dom.window.HTMLFormElement,NodeFilter:dom.window.NodeFilter,getComputedStyle:dom.window.getComputedStyle,Element:dom.window.Element,Node:dom.window.Node})
Object.assign(globalThis,{ResizeObserver:class{observe(){}unobserve(){}disconnect(){}}})
const rtl=await import('@testing-library/react')
const {Theme}=await import('@radix-ui/themes')
const {OrchProvider}=await import('../../src/renderer/react/orchestration/context.tsx')
const {createFixture}=await import('../../src/renderer/react/orchestration/fixture.ts')

export const {act,fireEvent,waitFor,cleanup,screen}=rtl
export const rtlRender=(ui:React.ReactElement)=>rtl.render(<Theme>{ui}</Theme>)
export type Log=[string,any][]

export function mountOrch(ui:React.ReactElement,scenario:'active'|'empty'|'setup'|'error'='active',opts:{override?:(fx:any,log:Log)=>Record<string,(p:any)=>any>;connected?:boolean;api?:any;openTask?:(id:string,workerId:string)=>Promise<void>}={}){
 const fx=createFixture(scenario),log:Log=[]
 const over=opts.override?.(fx,log)??{}
  function Harness(){
   const orch=useSyncExternalStore(fx.subscribe,fx.snapshot,fx.snapshot)
   const command=useMemo(()=>async(m:string,p?:any)=>{log.push([m,p]);return over[m]?over[m](p):parseOrchResponse(m,await fx.command(m,p))},[])
   const value=useMemo(()=>({orch,command,connected:opts.connected??true,fixture:true,api:opts.api??{},run:(a:()=>any)=>a(),openSettings:(category?:string)=>{log.push(['openSettings',category])},openWorker:(id:string)=>{log.push(['open',id])},openTask:opts.openTask}),[orch,command])
   return <Theme><OrchProvider value={value as any}>{ui}</OrchProvider></Theme>
 }
 const view=rtl.render(<Harness/>)
 return {...view,fx,log,dispose:()=>fx.dispose()}
}
