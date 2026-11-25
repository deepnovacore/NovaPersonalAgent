import {test} from 'node:test'
import assert from 'node:assert/strict'
import {ModelLane} from '../src/model/model-lane.js'
const deferred=()=>{let resolve!:()=>void;const promise=new Promise<void>(r=>{resolve=r});return {promise,resolve}}
test('background calls run one at a time and wait while foreground work is in flight',async()=>{
 const lane=new ModelLane(),order:string[]=[],fg=deferred(),bg=deferred()
 const foreground=lane.run('foreground',async()=>{order.push('fg');await fg.promise})
 const first=lane.run('background',async()=>{order.push('bg1');await bg.promise})
 const second=lane.run('background',()=>{order.push('bg2');return Promise.resolve()})
 await new Promise(r=>setImmediate(r));assert.deepEqual(order,['fg'])
 fg.resolve();await foreground;await new Promise(r=>setImmediate(r));assert.deepEqual(order,['fg','bg1'])
 const late=lane.run('foreground',()=>{order.push('fg2');return Promise.resolve()});await late
 assert.deepEqual(order,['fg','bg1','fg2'],'foreground never queues behind a running background call')
 bg.resolve();await first;await second;assert.deepEqual(order,['fg','bg1','fg2','bg2'])
})
test('an aborted background call leaves the queue without running',async()=>{
 const lane=new ModelLane(),fg=deferred(),controller=new AbortController();let ran=false
 const foreground=lane.run('foreground',()=>fg.promise)
 const waiting=lane.run('background',()=>{ran=true;return Promise.resolve()},controller.signal)
 controller.abort();await assert.rejects(waiting);fg.resolve();await foreground
 assert.equal(ran,false);assert.deepEqual(lane.snapshot(),{foreground:0,background:0,waiting:0})
})
test('a failing background call releases the lane',async()=>{
 const lane=new ModelLane()
 await assert.rejects(lane.run('background',()=>Promise.reject(Error('provider_down'))))
 assert.equal(await lane.run('background',()=>Promise.resolve(7)),7)
})
test('a wide background job runs several calls at once, still yields to foreground, and never starves a narrow call',async()=>{
 const lane=new ModelLane(),order:string[]=[],gates=Array.from({length:5},deferred),fg=deferred()
 const wide=gates.map((gate,index)=>lane.run('background',async()=>{order.push('w'+index);await gate.promise},undefined,3))
 await new Promise(r=>setImmediate(r));assert.deepEqual(order,['w0','w1','w2']);assert.deepEqual(lane.snapshot(),{foreground:0,background:3,waiting:2})
 // Foreground work in flight: a finished background call is not replaced until it ends.
 const foreground=lane.run('foreground',()=>fg.promise);gates[0]!.resolve();await wide[0];await new Promise(r=>setImmediate(r))
 assert.deepEqual(order,['w0','w1','w2']);fg.resolve();await foreground;await new Promise(r=>setImmediate(r));assert.deepEqual(order,['w0','w1','w2','w3'])
 // A narrow call queued behind the wide ones waits for all of them, and the wide ones behind it wait for it.
 const narrow=lane.run('background',()=>{order.push('narrow');return Promise.resolve()});const after=lane.run('background',()=>{order.push('w5');return Promise.resolve()},undefined,3)
 gates[1]!.resolve();await wide[1];await new Promise(r=>setImmediate(r));assert.deepEqual(order.slice(4),['w4'])
 for(const gate of gates)gate.resolve();await Promise.all([...wide,narrow,after]);assert.deepEqual(order.slice(5),['narrow','w5'])
 assert.deepEqual(lane.snapshot(),{foreground:0,background:0,waiting:0})
})
test('a call that throws before returning its promise gives its place back, and a queued call never starts under a later foreground call',async()=>{
 const lane=new ModelLane(),order:string[]=[],fg=deferred()
 await assert.rejects(lane.run('background',()=>{throw Error('revoked')}),/revoked/)
 await assert.rejects(lane.run('foreground',()=>{throw Error('revoked')}),/revoked/)
 assert.deepEqual(lane.snapshot(),{foreground:0,background:0,waiting:0})
 // Admitted at once, so it is already running when foreground work arrives in the same turn.
 const background=lane.run('background',()=>{order.push('bg');return Promise.resolve()}),foreground=lane.run('foreground',async()=>{order.push('fg');await fg.promise})
 assert.deepEqual(order,['bg','fg']);fg.resolve();await Promise.all([background,foreground])
})
test('a background task is told whether it had to wait for its turn',async()=>{
 const lane=new ModelLane(),fg=deferred(),seen:boolean[]=[]
 await lane.run('background',waited=>{seen.push(waited);return Promise.resolve()})
 const foreground=lane.run('foreground',()=>fg.promise),held=lane.run('background',waited=>{seen.push(waited);return Promise.resolve()})
 fg.resolve();await foreground;await held
 assert.deepEqual(seen,[false,true])
})

test('a width that is not a positive number counts as one instead of closing the lane',async()=>{
 const lane=new ModelLane(),ran:number[]=[]
 for(const width of [0,-3,Number.NaN,0.4])await lane.run('background',()=>{ran.push(width);return Promise.resolve()},undefined,width)
 assert.equal(ran.length,4);assert.deepEqual(lane.snapshot(),{foreground:0,background:0,waiting:0})
})
