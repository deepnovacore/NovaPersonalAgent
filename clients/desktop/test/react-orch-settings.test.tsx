import React from 'react'
import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import {act,cleanup,fireEvent,waitFor,rtlRender} from './react-fixtures/orch.tsx'
import {GithubSettingsPanel} from '../src/renderer/react/orchestration/settings-panel.tsx'
import {createFixture} from '../src/renderer/react/orchestration/fixture.ts'

afterEach(()=>cleanup())

test('GitHub connector panel offers 立即同步 and sends orch.github.poll_now',async()=>{
 const fx=createFixture('active'),calls:string[]=[]
 const api={personalCommand:async(method:string,params?:any)=>{calls.push(method);return method==='state'?{orchestration:fx.snapshot()}:fx.command(method,params)}}
 const view=rtlRender(<GithubSettingsPanel api={api}/>)
 try{
  const button=await waitFor(()=>{const b=[...view.container.querySelectorAll('button')].find(x=>x.textContent==='立即同步');assert.ok(b);return b!})
  await act(async()=>{fireEvent.click(button)})
  await waitFor(()=>assert.ok(calls.includes('orch.github.poll_now')))
 }finally{fx.dispose()}
})
