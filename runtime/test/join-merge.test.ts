import {test} from 'node:test'
import assert from 'node:assert/strict'
import {lifeId, replay, type JsonObject, type LedgerState} from '../src/ledger-v2/index.js'
import {joinConflicts, joinPlan, hasJoinContent, type JoinConflict, type JoinPlan, type JoinSide} from '../src/ledger-v2/join-merge.js'

// 11-sync-spec §10: the join conflicts, the plan for the user's choices, and replaying the Space's ops plus the plan
// gives what the user chose. Mirrors clients/flutter/test/join_merge_test.dart.

const AT = '2026-12-01T00:00:00.000Z'

class Device {
  readonly ops: JsonObject[] = []
  constructor(readonly name: string) {}
  add(type: string, by: string, body: JsonObject): this {
    const n = this.ops.length + 1
    this.ops.push({id: `${this.name}:${n}`, device: this.name, n, at: AT, by, type, body})
    return this
  }
  put(entry: string, text: string): this {
    return this.add('entry.put', 'user', {entry, kind: 'fact', origin: 'stated', content: {text}, evidence: [{ref: `local:chat:c1:${entry}`, quote: text}]})
  }
  forget(entry: string): this { return this.add('entry.forget', 'user', {entry}) }
  todo(request: string, title: string): this { return this.add('life.apply', 'user', {request, input: {op: 'create', kind: 'todo', title}}) }
  about(text: string): this { return this.add('life.apply', 'user', {request: `about-${this.name}`, input: {op: 'profile', about: text}}) }
  diary(day: string, text: string): this { return this.add('diary.write', 'model', {day, text, sources: [], generated_at: AT}) }
  deleteDay(day: string): this { return this.add('diary.delete', 'user', {day}) }
}

const ROW_DIFF = lifeId('rt-diff'), ROW_NEW = lifeId('rt-new')

function scenario(): {a: Device, space: LedgerState, mine: LedgerState} {
  const a = new Device('A')
    .about('space about').put('e-same', 'same').put('e-diff', 'space text').put('e-sdel', 'gone in space').forget('e-sdel')
    .put('e-mdel', 'kept in space').todo('rt-same', 'same').todo('rt-diff', 'space title')
    .diary('2026-11-01', 'space day').diary('2026-11-02', 'deleted in space').deleteDay('2026-11-02')
    .diary('2026-11-03', 'space keeps').diary('2026-11-04', 'same text')
  const b = new Device('B')
    .about('my about').put('e-same', 'same').put('e-diff', 'mine text').put('e-sdel', 'still mine')
    .put('e-mdel', 'kept in space').forget('e-mdel').put('e-new', 'new')
    .todo('rt-same', 'same').todo('rt-diff', 'mine title').todo('rt-new', 'new')
    .diary('2026-11-01', 'my day').diary('2026-11-02', 'mine kept').diary('2026-11-03', 'deleted here').deleteDay('2026-11-03')
    .diary('2026-11-04', 'same text').diary('2026-11-05', 'only mine').diary('2026-11-06', 'deleted only here').deleteDay('2026-11-06')
  return {a, space: replay('s', a.ops), mine: replay('m', b.ops)}
}

function joined(a: Device, plan: JoinPlan): LedgerState {
  const b = new Device('B')
  if (plan.merge !== null) b.add('merge', 'system', plan.merge)
  for (const entry of plan.forget) b.forget(entry)
  for (const day of plan.days) b.deleteDay(day)
  return replay('s', [...a.ops, ...b.ops])
}

const all = (conflicts: JoinConflict[], side: JoinSide): Record<string, JoinSide> =>
  Object.fromEntries(conflicts.map(c => [c.key, c.options.includes(side) ? side : 'space']))
const forks = (): () => string => {
  let n = 0
  return () => `f${++n}`
}
const row = (state: LedgerState, id: string): JsonObject | undefined => state.life.todos.find(r => r.id === id)

test('join: every §10.3 difference is a conflict, identical items are not', () => {
  const {space, mine} = scenario()
  const conflicts = joinConflicts(space, mine)
  assert.deepEqual(conflicts.map(c => c.key), ['about', 'diary:2026-11-01', 'diary:2026-11-02', 'diary:2026-11-03',
    `todos:${ROW_DIFF}`, 'memory:e-diff', 'memory:e-sdel', 'memory:e-mdel'])
  assert.deepEqual(conflicts.map(c => c.options.length), [3, 3, 2, 2, 3, 3, 2, 2])
  assert.equal(joinConflicts(mine, mine).length, 0)
  assert.throws(() => joinPlan(space, mine, {}), /join_choice_missing:about/)
})

test('join: keep the Space\'s, keep mine and keep both replay as chosen', () => {
  const {a, space, mine} = scenario()
  const conflicts = joinConflicts(space, mine)

  const kept = joined(a, joinPlan(space, mine, all(conflicts, 'space'), forks()))
  assert.deepEqual(kept.entries['e-diff']!.content, {text: 'space text'})
  assert.equal(kept.entries['e-sdel']!.deleted, 'user')
  assert.equal(kept.entries['e-new']!.deleted, null)
  assert.equal(row(kept, ROW_DIFF)!.title, 'space title')
  assert.equal(row(kept, ROW_NEW)!.title, 'new')
  assert.deepEqual(kept.life.profile, {about: 'space about', version: 1})
  assert.equal(kept.diary.entries['2026-11-03']!.text, 'space keeps')
  assert.deepEqual(Object.keys(kept.diary.closed).sort(), ['2026-11-02', '2026-11-06'])

  const minePlan = joinPlan(space, mine, all(conflicts, 'mine'), forks())
  assert.deepEqual(minePlan.forget, ['e-mdel'])
  assert.deepEqual(minePlan.days, ['2026-11-03'])
  assert.deepEqual((minePlan.merge!.replace as JsonObject).todos, {[ROW_DIFF]: 1})
  const ours = joined(a, minePlan)
  assert.deepEqual(ours.entries['e-diff']!.content, {text: 'mine text'})
  assert.deepEqual(ours.entries['e-sdel']!.content, {text: 'still mine'})
  assert.equal(ours.entries['e-mdel']!.deleted, 'user')
  assert.equal(row(ours, ROW_DIFF)!.version, 2)
  assert.deepEqual(ours.life.profile, {about: 'my about', version: 2})
  assert.equal(ours.diary.entries['2026-11-01']!.text, 'my day')
  assert.equal(ours.diary.entries['2026-11-02']!.text, 'mine kept')
  assert.deepEqual(Object.keys(ours.diary.closed).sort(), ['2026-11-03', '2026-11-06'])

  const both = joined(a, joinPlan(space, mine, all(conflicts, 'both'), forks()))
  assert.deepEqual(both.entries['e-diff~f1']!.content, {text: 'mine text'})
  assert.equal(row(both, `${ROW_DIFF}~f2`)!.title, 'mine title')
  assert.deepEqual(both.life.profile, {about: 'space about\n\nmy about', version: 2})
  assert.equal(both.diary.entries['2026-11-01']!.text, 'space day\n\nmy day')

  const random = joinPlan(space, mine, all(conflicts, 'both'))
  assert.match((random.merge!.memory as JsonObject[])[0]!.id as string, /^e-diff~[A-Za-z0-9_-]{8}$/)
  assert.equal(hasJoinContent(mine), true)
  assert.equal(hasJoinContent(replay('m', [])), false)
})

test('§10.3: a memory whose source this device forgot is neither asked about nor brought; a retired Space copy is replaced unasked', () => {
  const a = new Device('A').put('e-shared', 'space side')
  const space = replay('s', a.ops)
  // A model memory the Space retired, under an id this device's user memory also has (keyed ids can meet).
  space.entries['e-retired'] = {...space.entries['e-shared']!, id: 'e-retired', written_by: 'model', deleted: 'system', content: {}, op: 'A:9'}
  const mine = replay('m', new Device('B').put('e-retired', 'mine now').put('e-shared', 'my side').put('e-src', 'kept').ops)
  // e-shared's source was forgotten here (through another memory of the same source): replay would skip it anyway.
  const hash = 'f'.repeat(64)
  mine.entries['e-shared']!.hashes = [hash]
  mine.forgotten[hash] = true
  assert.deepEqual(joinConflicts(space, mine).map(c => c.key), [])
  const plan = joinPlan(space, mine, {})
  assert.deepEqual((plan.merge!.memory as JsonObject[]).map(e => e.id).sort(), ['e-retired', 'e-src'])
  assert.deepEqual(plan.merge!.replace, {memory: {'e-retired': 'A:9'}})
  assert.equal((joined(a, plan).entries['e-shared']!.content as {text: string}).text, 'space side')
})
