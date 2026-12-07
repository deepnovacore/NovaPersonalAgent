import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readdirSync, readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {canonical, emptyCheckpoint, emptyState, fingerprint, isCheckpoint, replayFrom, type Checkpoint, type Seen, fold, h, isDay, isKind, isTimestamp, keyedId, lifeId, redact, replay, same, squash, textHash, type Json} from '../src/ledger-v2/index.js'

const root = resolve(import.meta.dirname, '../../../tests/fixtures/personal-agent/v1/contract/ledger')
const read = (name: string): unknown => JSON.parse(readFileSync(resolve(root, name), 'utf8'))
const scenarioFiles = readdirSync(root).filter(name => name.endsWith('.json') && name !== 'primitives.json' && name !== 'checkpoint.json').sort()

interface Case {name: string, space: string, ops: unknown[], state: unknown, redacted_ops?: unknown[], equivalent_ops?: unknown[]}
interface InOut<I, O> {in: I, out: O}
interface Primitives {
  squash: InOut<string, string>[]
  fold: InOut<string, string>[]
  h: InOut<string, string>[]
  textHash: {space: string, text: string, folded: string, out: string}[]
  keyedId: {kind: string, key: string, folded: string, out: string}[]
  lifeId: {request: string, out: string}[]
  fingerprint: {value: Json, canonical: string, out: string}[]
  same: {a: Json, b: Json, out: boolean}[]
  timestamp: InOut<unknown, boolean>[]
  day: InOut<unknown, boolean>[]
  kind: InOut<unknown, boolean>[]
}

test('primitives match the hand-written vectors', () => {
  const v = read('primitives.json') as Primitives
  for (const c of v.squash) assert.equal(squash(c.in), c.out, JSON.stringify(c.in))
  for (const c of v.fold) assert.equal(fold(c.in), c.out, JSON.stringify(c.in))
  for (const c of v.h) assert.equal(h(c.in), c.out)
  for (const c of v.textHash) {
    assert.equal(fold(c.text), c.folded)
    assert.equal(textHash(c.space, c.text), c.out)
  }
  for (const c of v.keyedId) {
    assert.equal(fold(c.key), c.folded)
    assert.equal(keyedId(c.kind, c.key), c.out)
  }
  for (const c of v.lifeId) assert.equal(lifeId(c.request), c.out)
  for (const c of v.fingerprint) {
    assert.equal(canonical(c.value), c.canonical)
    assert.equal(fingerprint(c.value), c.out)
  }
  for (const c of v.same) assert.equal(same(c.a, c.b), c.out, JSON.stringify(c))
  for (const c of v.timestamp) assert.equal(isTimestamp(c.in), c.out, JSON.stringify(c.in))
  for (const c of v.day) assert.equal(isDay(c.in), c.out, JSON.stringify(c.in))
  for (const c of v.kind) assert.equal(isKind(c.in), c.out, JSON.stringify(c.in))
})

test('every scenario vector replays to its expected state', () => {
  assert.ok(scenarioFiles.length >= 8)
  for (const file of scenarioFiles) {
    const {description, cases} = read(file) as {description: string, cases: Case[]}
    assert.ok(description.length > 0 && cases.length > 0, file)
    for (const c of cases) {
      const label = `${file}: ${c.name}`
      assert.deepEqual(replay(c.space, c.ops), c.state, label)
      if (c.redacted_ops) assert.deepEqual(replay(c.space, c.redacted_ops), c.state, `${label} (redacted)`)
      if (c.equivalent_ops) assert.deepEqual(replay(c.space, c.equivalent_ops), c.state, `${label} (equivalent)`)
    }
  }
})

test('§6 redact(ops) matches the hand-written redacted logs exactly', () => {
  let checked = 0
  for (const file of scenarioFiles) {
    for (const c of (read(file) as {cases: Case[]}).cases) {
      if (!c.redacted_ops) continue
      assert.deepEqual(redact(c.ops), c.redacted_ops, `${file}: ${c.name}`)
      checked += 1
    }
  }
  assert.ok(checked >= 15)
})

test('§6 redact treats a checkpoint-shaped base that does not hold as the empty checkpoint', () => {
  const c = (read('merge.json') as {cases: Case[]}).cases.find(item => item.redacted_ops && item.ops.some(op => (op as {type: string}).type === 'merge'))!
  for (const base of [{state: {}, seen: {}}, {state: {space: 's1'}, seen: {}}, {state: emptyState('s1'), seen: 'x'}]) {
    assert.deepEqual(redact(c.ops, base as unknown as Checkpoint), c.redacted_ops)
  }
})

test('§6 redaction is idempotent and never changes replay, for every vector case', () => {
  let redactedSomething = false
  for (const file of scenarioFiles) {
    for (const c of (read(file) as {cases: Case[]}).cases) {
      const label = `${file}: ${c.name}`
      const redacted = redact(c.ops)
      redactedSomething ||= JSON.stringify(redacted) !== JSON.stringify(c.ops)
      assert.deepEqual(replay(c.space, redacted), replay(c.space, c.ops), label)
      assert.deepEqual(redact(redacted), redacted, `${label} (idempotent)`)
    }
  }
  assert.ok(redactedSomething)
})

test('replay never throws and counts garbage as dropped', () => {
  const deep: Record<string, unknown> = {}
  let cursor = deep
  for (let index = 0; index < 100_000; index += 1) {
    const next: Record<string, unknown> = {}
    cursor.next = next
    cursor = next
  }
  const cyclic: Record<string, unknown> = {id: 'd1:1', device: 'd1', n: 1, at: '2026-12-02T08:00:00Z', by: 'user', type: 'entry.put'}
  cyclic.body = cyclic
  const garbage: unknown[] = [
    undefined, null, 0, -1, 1.5, Number.NaN, Infinity, 2 ** 64, 'op', true, [], [1], {}, () => 1, Symbol('x'), 10n,
    new Date(0), new Map(), Object.create(null), deep, cyclic,
    {id: 'd1:1'},
    {id: 'd1:1', device: 'd1', n: 1, at: '2026-12-02T08:00:00Z', by: 'user', type: 'entry.put', body: undefined},
    {id: 'd1:1', device: 'd1', n: 1.0000001, at: '2026-12-02T08:00:00Z', by: 'user', type: 'entry.put', body: {}},
    {id: 'd1:1', device: 'd1', n: 1, at: '2026-12-02T08:00:00Z', by: 'user', type: 'entry.put', body: {x: 1e300}},
  ]
  const state = replay('s1', garbage)
  assert.equal(state.dropped, garbage.length)
  assert.deepEqual(state.entries, {})
  assert.equal(replay('s1', 'not an array').dropped, 0)
  assert.deepEqual(redact(garbage), garbage)
  assert.deepEqual(redact('not an array'), [])
})

test('replay and redact never mutate their input, and the returned state shares nothing with it', () => {
  const ops: unknown[] = [
    {id: 'd1:1', device: 'd1', n: 1, at: '2026-12-02T08:00:01Z', by: 'user', type: 'entry.put',
      body: {entry: 'e1', kind: 'fact', origin: 'stated', content: {text: 'x', nested: {list: [1]}}, evidence: [{ref: 'r', quote: 'q'}]}},
    {id: 'd1:2', device: 'd1', n: 2, at: '2026-12-02T08:00:02Z', by: 'user', type: 'life.apply',
      body: {request: 'r1', input: {op: 'create', kind: 'todo', title: '  Buy milk  '}}},
    {id: 'd1:3', device: 'd1', n: 3, at: '2026-12-02T08:00:03Z', by: 'user', type: 'entry.forget', body: {entry: 'e1'}},
    {id: 'd1:4', device: 'd1', n: 4, at: '2026-12-02T08:00:04Z', by: 'user', type: 'entry.put',
      body: {entry: 'e2', kind: 'fact', origin: 'stated', content: {text: 'y', nested: {list: [2]}}, evidence: []}},
  ]
  const before = JSON.stringify(ops)
  const state = replay('s1', ops)
  redact(ops)
  assert.equal(JSON.stringify(ops), before)
  const e2 = state.entries.e2!
  ;((e2.content as {nested: {list: number[]}}).nested.list).push(99)
  state.life.todos[0]!.title = 'changed'
  assert.equal(JSON.stringify(ops), before)
  assert.deepEqual(replay('s1', ops).entries.e2!.content, {text: 'y', nested: {list: [2]}})
})

test('known types survive malformed bodies of every shape', () => {
  const types = ['entry.put', 'entry.forget', 'entry.retire', 'extract.commit', 'life.apply', 'diary.write', 'diary.delete', 'diary.drop', 'import']
  const bodies: unknown[] = [null, 1, 'x', [], {}, {entry: 1}, {sources: [null], puts: [1]}, {request: 'r', input: {op: 'update', kind: 'todo', id: 1, goal_id: 'g'}},
    {request: 'r', input: {op: 'convert', id: null, target: 'todo'}}, {day: '2026-02-29'}, {memory: [null]}, {life: {state: {todos: [1]}, receipts: {}}}, {diary: {entries: 'x', closed: {}}}]
  const ops: unknown[] = []
  let n = 0
  for (const type of types) {
    for (const by of ['user', 'model', 'system']) {
      for (const body of bodies) {
        n += 1
        ops.push({id: `d1:${n}`, device: 'd1', n, at: '2026-12-02T08:00:00Z', by, type, body})
      }
    }
  }
  // None of these bodies is valid, or (for life.apply) the reducer refuses them.
  assert.deepEqual(replay('s1', ops), {...emptyState('s1'), dropped: ops.length})
})

test('a __proto__ key is stored as plain data', () => {
  const op = JSON.parse('{"id":"d1:1","device":"d1","n":1,"at":"2026-12-02T08:00:00Z","by":"user","type":"entry.put","body":{"entry":"__proto__","kind":"fact","origin":"stated","content":{"__proto__":{"x":1}},"evidence":[]}}') as unknown
  const state = replay('s1', [op])
  assert.equal(state.dropped, 0)
  assert.deepEqual(Object.keys(state.entries), ['__proto__'])
  assert.equal(Object.getPrototypeOf(state.entries), Object.prototype)
})

interface CheckpointVectors {
  continue: {name: string, checkpoint: Checkpoint, ops: unknown[], expect: Checkpoint}[]
  redact: {name: string, seen: Seen, ops: unknown[], redacted_ops: unknown[]}[]
  valid: {name: string, space: string, checkpoint: unknown}[]
  invalid: {name: string, space: string, checkpoint: unknown}[]
}

test('§7.1 checkpoint vectors', () => {
  const v = read('checkpoint.json') as CheckpointVectors
  for (const c of v.continue) {
    const before = JSON.stringify(c.checkpoint)
    assert.deepEqual(replayFrom(c.checkpoint, c.ops), c.expect, c.name)
    assert.equal(JSON.stringify(c.checkpoint), before, `${c.name} (input untouched)`)
  }
  for (const c of v.redact) assert.deepEqual(redact(c.ops, c.seen), c.redacted_ops, c.name)
  for (const c of v.valid) assert.equal(isCheckpoint(c.space, c.checkpoint), true, c.name)
  for (const c of v.invalid) assert.equal(isCheckpoint(c.space, c.checkpoint), false, c.name)
  assert.ok(v.invalid.length >= 20)
})

test('§7.1 every cut of every scenario vector replays to the same checkpoint', () => {
  let cuts = 0
  for (const file of scenarioFiles) {
    for (const c of (read(file) as {cases: Case[]}).cases) {
      const whole = replayFrom(emptyCheckpoint(c.space), c.ops)
      assert.deepEqual(whole.state, c.state, `${file}: ${c.name}`)
      for (let k = 0; k <= c.ops.length; k += 1) {
        const head = replayFrom(emptyCheckpoint(c.space), c.ops.slice(0, k))
        assert.ok(isCheckpoint(c.space, JSON.parse(JSON.stringify(head))), `${file}: ${c.name} @${k} valid`)
        assert.deepEqual(replayFrom(head, c.ops.slice(k)), whole, `${file}: ${c.name} @${k}`)
        // Redacting only the tail, from the head it follows (its seen ids, and the state a merge compares with), replays the same.
        assert.deepEqual(replayFrom(head, redact(c.ops.slice(k), head)), whole, `${file}: ${c.name} @${k} redacted tail`)
        cuts += 1
      }
    }
  }
  assert.ok(cuts > 100)
})
