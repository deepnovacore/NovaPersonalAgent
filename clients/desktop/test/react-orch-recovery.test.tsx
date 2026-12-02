import React from 'react'
import test from 'node:test'
import assert from 'node:assert/strict'
import {act,cleanup,fireEvent,mountOrch,waitFor} from './react-fixtures/orch.tsx'
import {FeishuPage} from '../src/renderer/react/orchestration/feishu-page.tsx'

test('Feishu error state offers an enabled resume action',async()=>{
  const current=mountOrch(<FeishuPage/>,'error')
  try {
    const button=[...current.container.querySelectorAll('button')].find(button=>button.textContent==='恢复')!
    assert.ok(button);assert.equal(button.disabled,false)
    await act(async()=>{fireEvent.click(button)})
    await waitFor(()=>assert.ok(current.log.some(([method])=>method==='orch.feishu.resume')))
  }finally{current.dispose();cleanup()}
})
