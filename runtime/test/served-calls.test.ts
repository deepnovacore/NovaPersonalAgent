import test from 'node:test'
import assert from 'node:assert/strict'
import {DeviceCallError} from '../src/ledger-v2/device-calls.js'
import {ServedCallForwarder, serveForwardedCalls} from '../src/ledger-v2/served-calls.js'

test('a forwarded call is answered by the main thread serving the same directory, errors keep their code', async () => {
  const stop = serveForwardedCalls('/space-a', async (from, method, params) => {
    if (method === 'task.progress' && (params as {task?: string}).task === 't1') return {steps: [{text: from, at: '2026-12-07T10:00:00.000Z'}]}
    throw new DeviceCallError('unknown_task')
  })
  const forwarder = new ServedCallForwarder('/space-a', 1_000)
  // Both channels are unref'd, as a serving process has other work keeping it alive; this test has none.
  const timer = setInterval(() => undefined, 10)
  try {
    assert.deepEqual(await forwarder.forward('phone', 'task.progress', {task: 't1'}), {steps: [{text: 'phone', at: '2026-12-07T10:00:00.000Z'}]})
    await assert.rejects(forwarder.forward('phone', 'task.progress', {task: 'other'}), (error: unknown) => error instanceof DeviceCallError && error.code === 'unknown_task')
  } finally {
    clearInterval(timer)
    forwarder.close()
    stop()
  }
})

test('nobody serving (or another Space directory) ends as unavailable after the wait', async () => {
  const stop = serveForwardedCalls('/space-b', () => Promise.resolve({}))
  const forwarder = new ServedCallForwarder('/space-a', 50)
  const timer = setInterval(() => undefined, 10)
  try {
    await assert.rejects(forwarder.forward('phone', 'task.progress', {task: 't1'}), (error: unknown) => error instanceof DeviceCallError && error.code === 'unavailable')
  } finally {
    clearInterval(timer)
    forwarder.close()
    stop()
  }
})
