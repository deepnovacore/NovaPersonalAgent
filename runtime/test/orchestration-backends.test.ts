import {test} from 'node:test'
import assert from 'node:assert/strict'
import {resolveAcpLaunch,ACP_BACKENDS} from '../src/executors/acp/backends.js'
import {verifyCodexWorkerMode} from '../src/executors/acp/codex-worker-guard.js'

test('Codex worker pins read-only and native routing is unchanged',()=>{
  assert.equal(ACP_BACKENDS.some(backend=>String(backend.id)==='codex'),false)
  const launch=resolveAcpLaunch({backendId:'codex',cwd:'/workspace',permissionMode:'ask',env:{HOME:'/home/test',GH_TOKEN:'secret',LARK_TOKEN:'secret'}})
  assert.equal(launch.command,'codex-acp')
  assert.equal(launch.env.INITIAL_AGENT_MODE,'read-only')
  assert.equal(launch.env.GH_TOKEN,undefined)
  assert.equal(launch.env.LARK_TOKEN,undefined)
  assert.equal(resolveAcpLaunch({backendId:'codex',cwd:'/workspace',permissionMode:'ask',workerApproval:true,env:{INITIAL_AGENT_MODE:'agent'}}).env.INITIAL_AGENT_MODE,'read-only')
})

test('Codex unrelated config updates do not weaken initial mode verification',()=>{
  verifyCodexWorkerMode({configOptions:[{id:'model',currentValue:'test'}]},true)
  assert.throws(()=>verifyCodexWorkerMode({configOptions:[]}))
  assert.throws(()=>verifyCodexWorkerMode({configOptions:[{id:'mode',currentValue:'agent'}]},true))
  assert.throws(()=>verifyCodexWorkerMode({reviewer:'agent'},true))
  verifyCodexWorkerMode({configOptions:[{id:'reviewer',currentValue:'user'}]},true)
  assert.throws(()=>verifyCodexWorkerMode({configOptions:[{id:'reviewer',currentValue:'agent'}]},true))
})
