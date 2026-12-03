import assert from 'node:assert/strict'
import test from 'node:test'

test('inspection engine labels are allowlisted and missing metadata stays generic', async () => {
  const {memoryEngineLabel} = await import('../src/renderer/memory-engine-label.mjs'), {shown} = await import('../src/renderer/locale.mjs')
  for (const engine of ['ledger', 'voicemem', 'mem0']) assert.equal(shown(memoryEngineLabel({engine})), engine)
  for (const value of [null, {}, {engine: 'https://private.invalid?token=secret'}]) assert.equal(shown(memoryEngineLabel(value)), '本机记忆')
})
