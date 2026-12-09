import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtempSync, rmSync, statSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {spawnSync} from 'node:child_process'
import {EventEmitter} from 'node:events'
import type {ChildProcess} from 'node:child_process'
import {HANDOFF_STOP_REASON, runSharedHost} from '../src/server/shared-host.js'
import {desktopPresencePath, holdOwnerLock, ownerLockHeld} from '../src/config/data-root.js'

const tick = (): Promise<void> => new Promise(resolve => setTimeout(resolve, 5))

test('owner lock: missing file is free; held across processes until release', () => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-presence-'))
  try {
    const path = desktopPresencePath(join(dir, 'root'))
    assert.equal(ownerLockHeld(path), false)
    const lock = holdOwnerLock(path)
    assert.ok(lock)
    assert.equal(statSync(path).mode & 0o777, 0o600)
    // Another process sees it held and cannot take it.
    const probe = (code: string): string => spawnSync(process.execPath, ['--input-type=module', '-e', code], {encoding: 'utf8'}).stdout.trim()
    const module = JSON.stringify(new URL('../src/config/data-root.js', import.meta.url).href)
    assert.equal(probe(`const m=await import(${module});console.log(m.ownerLockHeld(${JSON.stringify(path)}))`), 'true')
    assert.equal(probe(`const m=await import(${module});console.log(m.holdOwnerLock(${JSON.stringify(path)})===null)`), 'true')
    lock.release()
    lock.release()
    assert.equal(probe(`const m=await import(${module});console.log(m.ownerLockHeld(${JSON.stringify(path)}))`), 'false')
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('shared host: standby while the desktop is present, runs when it leaves, hands back when it returns', async () => {
  let present = true
  const stop = new AbortController()
  const lines: string[] = []
  const reasons: unknown[] = []
  let turns = 0
  const done = runSharedHost({
    stop, pollMs: 5, onDiagnostic: line => lines.push(line), presenceHeld: () => present,
    runOnce: turn => new Promise(resolve => {
      turns++
      turn.signal.addEventListener('abort', () => { reasons.push(turn.signal.reason); resolve(0) }, {once: true})
    }),
  })
  for (let i = 0; i < 5; i++) await tick()
  assert.equal(turns, 0)
  present = false
  for (let i = 0; i < 5; i++) await tick()
  assert.equal(turns, 1)
  present = true
  for (let i = 0; i < 5; i++) await tick()
  assert.deepEqual(reasons, [HANDOFF_STOP_REASON])
  assert.equal(turns, 1)
  present = false
  for (let i = 0; i < 5; i++) await tick()
  assert.equal(turns, 2)
  stop.abort()
  assert.equal(await done, 0)
  assert.notEqual(reasons[1], HANDOFF_STOP_REASON)
  assert.deepEqual(lines.filter(line => !line.includes('handing')), ['[shared-host] standby', '[shared-host] running', '[shared-host] standby', '[shared-host] running'])
})

test('shared host: a turn that fails by itself backs off and retries', async () => {
  const stop = new AbortController()
  const delays: number[] = []
  let turns = 0
  const done = runSharedHost({
    stop, pollMs: 5, onDiagnostic: () => undefined, presenceHeld: () => false, failureBackoffMs: [1, 2, 3],
    sleep: ms => { delays.push(ms); if (delays.length === 4) stop.abort(); return Promise.resolve() },
    runOnce: () => { turns++; return Promise.resolve(2) },
  })
  assert.equal(await done, 0)
  assert.equal(turns, 4)
  assert.deepEqual(delays, [1, 2, 3, 3])
})

class FakeChild extends EventEmitter {
  signals: string[] = []
  kill(signal: string): boolean { this.signals.push(signal); if (signal === 'SIGTERM' || signal === 'SIGUSR2') setTimeout(() => this.emit('exit', 0), 1); return true }
}

test('shared supervisor spawns a turn process when the desktop leaves and SIGTERMs it when it returns', {skip: process.platform === 'win32' && 'POSIX remote host private storage'}, async () => {
  const {initializeServerToken} = await import('../src/server/server-config.js')
  const {runServerEntry} = await import('../src/server-entry.js')
  const dir = mkdtempSync(join(tmpdir(), 'nova-shared-'))
  try {
    const tokenFile = join(dir, 'token')
    initializeServerToken(tokenFile)
    const stop = new AbortController()
    const children: FakeChild[] = []
    let present = true
    const result = runServerEntry({
      environment: {SERVER_TOKEN_FILE: tokenFile, SERVER_PORT: '19876', NEARSIDE_SHARED_HOST: '1', HOME: dir},
      stop, processEvents: new EventEmitter(), presenceHeld: () => present, pollMs: 5, onDiagnostic: () => undefined,
      spawnTurn: () => { const child = new FakeChild(); children.push(child); return child as unknown as ChildProcess },
    })
    for (let i = 0; i < 5; i++) await tick()
    assert.equal(children.length, 0)
    present = false
    for (let i = 0; i < 10; i++) await tick()
    assert.equal(children.length, 1)
    present = true
    for (let i = 0; i < 10; i++) await tick()
    // A takeover is SIGUSR2 (the turn hands its Builds over); a service stop is SIGTERM.
    assert.deepEqual(children[0]!.signals, ['SIGUSR2'])
    assert.equal(children.length, 1)
    present = false
    for (let i = 0; i < 10; i++) await tick()
    assert.equal(children.length, 2)
    stop.abort()
    assert.equal(await result, 0)
    assert.deepEqual(children[1]!.signals, ['SIGTERM'])
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('shared turn holds the turn lock for its whole run and steps aside for a present desktop', {skip: process.platform === 'win32' && 'POSIX remote host private storage'}, async () => {
  const {initializeServerToken} = await import('../src/server/server-config.js')
  const {runServerEntry} = await import('../src/server-entry.js')
  const {sharedHostTurnPath, resolveDataRoot} = await import('../src/config/data-root.js')
  const dir = mkdtempSync(join(tmpdir(), 'nova-turn-'))
  try {
    const tokenFile = join(dir, 'token')
    initializeServerToken(tokenFile)
    const root = resolveDataRoot(dir).root
    const env = {SERVER_TOKEN_FILE: tokenFile, SERVER_PORT: '19876', NEARSIDE_SHARED_TURN: '1', HOME: dir}
    const probe = (code: string): string => spawnSync(process.execPath, ['--input-type=module', '-e', code], {encoding: 'utf8'}).stdout.trim()
    const module = JSON.stringify(new URL('../src/config/data-root.js', import.meta.url).href)
    const heldElsewhere = (path: string): string => probe(`const m=await import(${module});console.log(m.ownerLockHeld(${JSON.stringify(path)}))`)
    // Desktop present: no construction, exit 0.
    const presence = holdOwnerLock(desktopPresencePath(root))!
    let constructed = 0
    const construct = (): never => { constructed++; throw Error('unexpected') }
    assert.equal(await runServerEntry({environment: env, processEvents: new EventEmitter(), onDiagnostic: () => undefined, construct}), 0)
    assert.equal(constructed, 0)
    presence.release()
    // Desktop absent: runs, and the turn lock is held while it does.
    const stop = new AbortController()
    const running = runServerEntry({environment: env, stop, processEvents: new EventEmitter(), onDiagnostic: () => undefined,
      construct: () => ({
        realtime: {start: () => Promise.resolve(), stop: () => Promise.resolve(),
          service: {waitStopped: () => new Promise<void>(() => { /* until stopped */ })}},
        desktop: {server: {start: () => Promise.resolve({token: 'a'.repeat(32), host: '127.0.0.1', port: 1}), close: () => Promise.resolve()}},
      })})
    for (let i = 0; i < 10; i++) await tick()
    assert.equal(heldElsewhere(sharedHostTurnPath(root)), 'true')
    stop.abort()
    assert.equal(await running, 0)
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('handoff resume: records interrupted Builds, resumes them once, holds ones interrupted too often', async () => {
  const {recordInterrupted, takeResumable, readHandoffRecord, writeHandoffRecord, MAX_HANDOFF_RESUMES, HANDOFF_RESUME_WINDOW_MS} = await import('../src/personal-agent/handoff-resume.js')
  let record = recordInterrupted({pending: [], history: {}}, [{id: 'b1', generation: 2}], 1000)
  let taken = takeResumable(record, 2000)
  assert.deepEqual(taken.resume, [{id: 'b1', generation: 2}])
  assert.deepEqual(taken.next.pending, [])
  record = taken.next
  for (let i = 0; i < MAX_HANDOFF_RESUMES; i++) record = recordInterrupted(record, [{id: 'b1', generation: 2}], 3000 + i)
  taken = takeResumable(record, 4000)
  assert.deepEqual(taken.resume, [])
  assert.deepEqual(taken.held, [{id: 'b1', generation: 2}])
  // Outside the window the count starts over.
  taken = takeResumable(recordInterrupted(taken.next, [{id: 'b1', generation: 2}], 4000 + HANDOFF_RESUME_WINDOW_MS), 5000 + HANDOFF_RESUME_WINDOW_MS)
  assert.deepEqual(taken.resume, [{id: 'b1', generation: 2}])
  const dir = mkdtempSync(join(tmpdir(), 'nova-handoff-record-'))
  try {
    const path = join(dir, 'p.handoff.json')
    assert.deepEqual(readHandoffRecord(path), {pending: [], history: {}})
    writeHandoffRecord(path, record)
    assert.equal(statSync(path).mode & 0o777, 0o600)
    assert.deepEqual(readHandoffRecord(path), record)
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('handoff credentials: snapshot plus queued writes; writes queue for the desktop and update the snapshot', async () => {
  const {handoffCredentials, HANDOFF_CREDENTIALS, HANDOFF_CREDENTIALS_PENDING} = await import('../src/server/handoff-credentials.js')
  const {credentialKind} = await import('../src/ledger-v2/credentials-log.js')
  const {readFileSync, writeFileSync} = await import('node:fs')
  const dir = mkdtempSync(join(tmpdir(), 'nova-handoff-cred-'))
  try {
    const key = Buffer.alloc(32, 1)
    assert.equal(handoffCredentials(dir, key), null)
    // Any id the log recognises.
    const ids = ['connector.github'].filter(id => credentialKind(id) !== null)
    assert.ok(ids.length > 0, 'a recognised credential id')
    const id = ids[0]!, kind = credentialKind(id)!
    writeFileSync(join(dir, HANDOFF_CREDENTIALS), JSON.stringify({values: {[id]: {kind, value: {v: 'old'}}, bogus: {kind: 'x', value: {}}}, unmanaged: []}))
    const credentials = handoffCredentials(dir, key)!
    assert.equal(credentials.ready(), true)
    assert.deepEqual(await credentials.binding.read(), {[id]: {kind, value: {v: 'old'}}})
    await credentials.binding.write({[id]: {kind, value: {v: 'new'}}})
    assert.deepEqual((JSON.parse(readFileSync(join(dir, HANDOFF_CREDENTIALS_PENDING), 'utf8')) as {writes: unknown}).writes, [{[id]: {kind, value: {v: 'new'}}}])
    assert.equal(statSync(join(dir, HANDOFF_CREDENTIALS_PENDING)).mode & 0o777, 0o600)
    // A later turn sees the queued write over a snapshot the desktop has not refreshed.
    writeFileSync(join(dir, HANDOFF_CREDENTIALS), JSON.stringify({values: {[id]: {kind, value: {v: 'old'}}}}))
    assert.deepEqual(await handoffCredentials(dir, key)!.binding.read(), {[id]: {kind, value: {v: 'new'}}})
    await handoffCredentials(dir, key)!.binding.write({[id]: null})
    assert.deepEqual(await handoffCredentials(dir, key)!.binding.read(), {})
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('shared supervisor: no handoff file means standby; a turn that fails to spawn resolves', {skip: process.platform === 'win32' && 'POSIX remote host private storage'}, async () => {
  const {initializeServerToken} = await import('../src/server/server-config.js')
  const {runServerEntry} = await import('../src/server-entry.js')
  const {writeFileSync} = await import('node:fs')
  const dir = mkdtempSync(join(tmpdir(), 'nova-shared-standby-'))
  try {
    const tokenFile = join(dir, 'token'), handoff = join(dir, 'handoff.env')
    initializeServerToken(tokenFile)
    const stop = new AbortController()
    let spawned = 0
    const lines: string[] = []
    const result = runServerEntry({
      environment: {SERVER_TOKEN_FILE: tokenFile, SERVER_PORT: '19876', NEARSIDE_SHARED_HOST: '1', HOME: dir, NEARSIDE_HANDOFF_FILE: handoff},
      stop, processEvents: new EventEmitter(), presenceHeld: () => false, pollMs: 5, onDiagnostic: line => { lines.push(line) },
      spawnTurn: () => {
        spawned++
        const child = new FakeChild()
        setTimeout(() => child.emit('error', Error('ENOENT')), 1)
        return child as unknown as ChildProcess
      },
    })
    for (let i = 0; i < 5; i++) await tick()
    assert.equal(spawned, 0)
    writeFileSync(handoff, 'A=1\n')
    for (let i = 0; i < 10; i++) await tick()
    assert.ok(spawned >= 1)
    assert.ok(lines.some(line => line.includes('runtime stopped (exit 2)')))
    stop.abort()
    assert.equal(await result, 0)
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('a shared turn reads handoff.env under its own environment', {skip: process.platform === 'win32' && 'POSIX remote host private storage'}, async () => {
  const {initializeServerToken} = await import('../src/server/server-config.js')
  const {runServerEntry} = await import('../src/server-entry.js')
  const {writeFileSync} = await import('node:fs')
  const dir = mkdtempSync(join(tmpdir(), 'nova-turn-handoff-'))
  try {
    const tokenFile = join(dir, 'token'), handoff = join(dir, 'handoff.env')
    initializeServerToken(tokenFile)
    writeFileSync(handoff, 'PIPELINE_MODE=cascaded\nDEEPSEEK_API_KEY=\nPROMPT_LANGUAGE=invalid\n')
    const env: NodeJS.ProcessEnv = {SERVER_TOKEN_FILE: tokenFile, SERVER_PORT: '19876', NEARSIDE_SHARED_TURN: '1', HOME: dir,
      NEARSIDE_HANDOFF_FILE: handoff, PIPELINE_MODE: 'integrated'}
    const lines: string[] = []
    // The handoff's PROMPT_LANGUAGE reaches the configuration check; its own PIPELINE_MODE wins; cleared stays cleared.
    assert.equal(await runServerEntry({environment: env, processEvents: new EventEmitter(), onDiagnostic: line => { lines.push(line) },
      construct: () => { throw Error('unexpected') }}), 2)
    assert.deepEqual(lines, ['[runtime-diagnostic] configuration_required'])
    assert.equal(env.PIPELINE_MODE, 'integrated')
    assert.equal(env.DEEPSEEK_API_KEY, '')
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('a shared turn whose handoff is gone or unreadable does not start', {skip: process.platform === 'win32' && 'POSIX remote host private storage'}, async () => {
  const {initializeServerToken} = await import('../src/server/server-config.js')
  const {runServerEntry} = await import('../src/server-entry.js')
  const {mkdirSync} = await import('node:fs')
  const dir = mkdtempSync(join(tmpdir(), 'nova-turn-nohandoff-'))
  try {
    const tokenFile = join(dir, 'token')
    initializeServerToken(tokenFile)
    mkdirSync(join(dir, 'dir-not-file'))
    for (const handoff of [join(dir, 'missing.env'), join(dir, 'dir-not-file')]) {
      const lines: string[] = []
      assert.equal(await runServerEntry({environment: {SERVER_TOKEN_FILE: tokenFile, SERVER_PORT: '19876', NEARSIDE_SHARED_TURN: '1', HOME: dir, NEARSIDE_HANDOFF_FILE: handoff},
        processEvents: new EventEmitter(), onDiagnostic: line => { lines.push(line) }, construct: () => { throw Error('unexpected') }}), 2)
      assert.deepEqual(lines, ['[runtime-diagnostic] handoff_unreadable'])
    }
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('handoff markers survive taking and recording, and are never part of the personal state schema', async () => {
  const {recordInterrupted, takeResumable} = await import('../src/personal-agent/handoff-resume.js')
  const {localBuildSchema} = await import('../src/personal-agent/conversations.js')
  const markers = {b1: {generation: 2, side: 'background' as const, at: '2026-12-08T00:00:00.000Z'}}
  const record = recordInterrupted({pending: [], history: {}, markers}, [{id: 'b2', generation: 0}], 1000)
  assert.deepEqual(record.markers, markers)
  assert.deepEqual(takeResumable(record, 2000).next.markers, markers)
  assert.equal('handoff' in localBuildSchema.shape, false)
})

test('a Build taken for resuming but never started goes back without counting as another interruption', async () => {
  const {recordInterrupted, requeueUnstarted, takeResumable} = await import('../src/personal-agent/handoff-resume.js')
  const taken = takeResumable(recordInterrupted({pending: [], history: {}}, [{id: 'b1', generation: 2}], 1000), 2000)
  const back = requeueUnstarted(taken.next, taken.resume)
  assert.deepEqual(back.pending, [{id: 'b1', generation: 2}])
  assert.deepEqual(back.history, taken.next.history)
})
