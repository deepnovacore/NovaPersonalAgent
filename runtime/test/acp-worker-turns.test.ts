import {test} from 'node:test'
import assert from 'node:assert/strict'
import {WorkerTurns} from '../src/executors/acp/worker-turns.js'

test('worker input cancels a running turn, waits for it, then prompts without replay',async()=>{
  let end!:()=>void,cancels=0,invalidated=0
  const gate=new Promise<void>(resolve=>{end=resolve}),prompts:string[]=[]
  const turns=new WorkerTurns(()=>{cancels++;return Promise.resolve()},()=>{invalidated++},10)
  const done=turns.run('initial',async text=>{prompts.push(text);if(prompts.length===1)await gate;return {stopReason:prompts.length===1?'cancelled':'end_turn'}},()=>{ /* idle */ })
  const input=turns.input('new </user> instruction')
  assert.equal(cancels,1);assert.equal(prompts.length,1)
  end();assert.equal(await input,true)
  assert.equal((await done).stopReason,'end_turn')
  assert.equal(invalidated,1);assert.equal(prompts.length,2)
  assert.match(prompts[1]!,/<user>/u);assert.doesNotMatch(prompts[1]!,/initial/u)
  assert.match(prompts[1]!,/\\u003c\/user>/u)
})

test('idle input prompts directly, cancellation never resubmits queued work',async()=>{
  let idle!:()=>void,cancels=0,prompts=0
  const ready=new Promise<void>(resolve=>{idle=resolve})
  const turns=new WorkerTurns(()=>{cancels++;return Promise.resolve()},()=>{ /* invalidate */ },10)
  const done=turns.run('initial',()=>{prompts++;return Promise.resolve({stopReason:'end_turn'})},()=>idle())
  await ready
  assert.equal(await turns.input('followup'),true)
  await done;assert.equal(cancels,0);assert.equal(prompts,2)
  assert.equal(await turns.input('late'),false)
})

test('expired queued input is never delivered after the original turn finally ends',async()=>{
  let end!:()=>void
  const gate=new Promise<void>(resolve=>{end=resolve}),prompts:string[]=[]
  const turns=new WorkerTurns(()=>Promise.resolve(),()=>{ /* invalidate */ },1)
  const done=turns.run('initial',async text=>{prompts.push(text);await gate;return {stopReason:'end_turn'}},()=>{ /* idle */ })
  const abort=new AbortController(),input=turns.input('expired',abort.signal)
  abort.abort();assert.equal(await input,false)
  end();await done;assert.deepEqual(prompts,['initial'])
})
