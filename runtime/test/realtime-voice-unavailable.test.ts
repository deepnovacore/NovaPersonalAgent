import assert from 'node:assert/strict'
import {test} from 'node:test'
import type {RealtimeProviderEvent} from '../src/realtime/protocol.js'
import {realtimeServiceHarness} from './support/realtime-service-harness.js'

/**
 * A provider is a dependency of voice, not of the app. Arrears, a revoked key or an outage make voice unavailable
 * with a reason and a background retry; the service (runtime serving, tools, executors, memory) keeps running and
 * `waitStopped`, which lifecycle owners treat as the process ending, stays pending.
 */

function scriptedEvents() {
  const pending: RealtimeProviderEvent[] = []
  let wake: (() => void) | null = null
  let ended = false
  const stream = async function*(signal: AbortSignal): AsyncGenerator<RealtimeProviderEvent> {
    while (!signal.aborted) {
      if (pending.length === 0) {
        if (ended) return
        await new Promise<void>(resolve => {
          const done = (): void => { signal.removeEventListener('abort', done); wake = null; resolve() }
          wake = done
          signal.addEventListener('abort', done, {once: true})
        })
      }
      if (signal.aborted || ended) return
      const event = pending.shift()
      if (event !== undefined) yield event
    }
  }
  return {stream, push(event: RealtimeProviderEvent): void { pending.push(event); wake?.() }, end(): void { ended = true; wake?.() }}
}

async function waitFor(predicate: () => boolean, label: string): Promise<void> {
  for (let attempt = 0; attempt < 500; attempt += 1) {
    if (predicate()) return
    await new Promise(resolve => setTimeout(resolve, 10))
  }
  assert.fail(`timed out waiting for ${label}`)
}

/** True when `promise` has not settled within a few event-loop turns. */
async function stillPending(promise: Promise<unknown>): Promise<boolean> {
  return await Promise.race([promise.then(() => false, () => false), new Promise<boolean>(resolve => setTimeout(() => resolve(true), 50))])
}

test('a provider that rejects at startup leaves the service running with voice unavailable, and a retry recovers', {timeout: 15000}, async t => {
  const events = scriptedEvents()
  const notifications: RealtimeProviderEvent[] = []
  const {service, actions, diagnostics} = realtimeServiceHarness('pipeline', {
    userResponseMode: 'requested', failConnects: 1,
    onProviderEvent: event => notifications.push(event),
    providerEvents: signal => events.stream(signal),
  })
  t.after(async () => { events.end(); await service.close().catch(() => undefined) })

  await service.start()
  assert.equal(service.voiceUnavailable, 'realtime_session_rejected')
  assert.ok(diagnostics.includes('[realtime-diagnostic] voice_unavailable code=realtime_session_rejected'))
  assert.ok(await stillPending(service.waitStopped()), 'a provider failure must not read as the service stopping')
  await assert.rejects(service.sendAudio(new Uint8Array(4)), /voice_unavailable/u)

  await service.retryVoiceNow()
  assert.equal(actions.filter(action => action === 'connect').length, 2)
  assert.equal(service.voiceUnavailable, null)
  assert.equal(service.stopped, false)
  assert.ok(diagnostics.includes('[realtime-diagnostic] voice_recovered'))
  assert.ok(notifications.some(event => event.kind === 'provider_reconnected'), 'owners learn voice is back')
})

test('a non-recoverable provider error mid-run stops voice, not the service, and a retry replaces the session', {timeout: 15000}, async t => {
  const events = scriptedEvents()
  const {service, actions} = realtimeServiceHarness('pipeline', {
    userResponseMode: 'requested',
    providerEvents: signal => events.stream(signal),
  })
  t.after(async () => { events.end(); await service.close().catch(() => undefined) })
  await service.start()

  events.push({kind: 'provider_error', session_epoch: 1, code: 'Arrearage', recoverable: false})
  await waitFor(() => service.voiceUnavailable !== null, 'voice unavailable')
  assert.equal(service.voiceUnavailable, 'Arrearage')
  assert.ok(await stillPending(service.waitStopped()), 'the service outlives its provider')

  await service.retryVoiceNow()
  assert.equal(actions.filter(action => action === 'connect').length, 2)
  assert.equal(service.voiceUnavailable, null)
  assert.equal(service.stopped, false)
})

test("under 'stop' a provider failure still ends the service, as a per-conversation voice graph expects", {timeout: 15000}, async t => {
  const events = scriptedEvents()
  const {service} = realtimeServiceHarness('pipeline', {
    userResponseMode: 'requested', providerRecovery: 'stop',
    providerEvents: signal => events.stream(signal),
  })
  t.after(async () => { events.end(); await service.close().catch(() => undefined) })
  await service.start()
  events.push({kind: 'provider_error', session_epoch: 1, code: 'Arrearage', recoverable: false})
  await service.waitStopped()
  assert.equal(service.stopped, true)
  assert.equal(service.voiceUnavailable, null)
})

test("under 'stop' a provider that rejects at startup still fails the start", async t => {
  const {service} = realtimeServiceHarness('pipeline', {userResponseMode: 'requested', failConnects: 1, providerRecovery: 'stop'})
  t.after(async () => { await service.close().catch(() => undefined) })
  await assert.rejects(service.start())
})

test('a retry that fails again still leaves the next timed retry scheduled, and that retry recovers', {timeout: 15000}, async t => {
  t.mock.timers.enable({apis: ['setTimeout']})
  const events = scriptedEvents()
  const {service, actions} = realtimeServiceHarness('pipeline', {
    userResponseMode: 'requested', failConnects: 2,
    providerEvents: signal => events.stream(signal),
  })
  t.after(async () => { events.end(); await service.close().catch(() => undefined) })
  const turns = async (): Promise<void> => { for (let i = 0; i < 20; i += 1) await new Promise(resolve => setImmediate(resolve)) }
  const connects = (): number => actions.filter(action => action === 'connect').length

  await service.start()
  assert.equal(connects(), 1)
  // The first timed retry (5 s) fails too: before the fix it could not schedule the next one from inside itself.
  t.mock.timers.tick(5_000)
  await turns()
  assert.equal(connects(), 2)
  assert.notEqual(service.voiceUnavailable, null)
  t.mock.timers.tick(15_000)
  await turns()
  assert.equal(connects(), 3, 'the 15 s retry runs on its own')
  assert.equal(service.voiceUnavailable, null)
})
