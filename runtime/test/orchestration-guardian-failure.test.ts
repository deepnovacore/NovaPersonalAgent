import {test} from 'node:test'
import assert from 'node:assert/strict'
import {cleanupAcpGuardian} from '../src/executors/acp/guardian-cleanup.js'
import {AcpProcessScope} from '../src/executors/acp/process-owner.js'

test('guardian still kills known group and retries scope after ps failures',async()=>{
  const signals:string[]=[],scopeSignals:string[]=[]
  await assert.rejects(cleanupAcpGuardian({signal:signal=>{scopeSignals.push(signal);return Promise.reject(Error('ps failed'))}},signal=>{signals.push(signal)},()=>Promise.resolve()))
  assert.deepEqual(signals,['SIGTERM','SIGKILL'])
  assert.deepEqual(scopeSignals,['SIGTERM','SIGKILL'])
  const scope=new AcpProcessScope('test');let reads=0
  scope.members=()=>++reads<3?Promise.reject(Error('ps failed')):Promise.resolve(new Map<number,string>())
  await scope.signal('SIGKILL')
  assert.equal(reads,4)
})
