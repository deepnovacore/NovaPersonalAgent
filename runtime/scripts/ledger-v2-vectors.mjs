// Writes the ledger v1 vectors in tests/fixtures/personal-agent/v1/contract/ledger/
// (docs/design/unified-space/09-ledger-spec.md §9). Reads a compiled build so it
// never touches a shared runtime/dist:
//   node runtime/scripts/ledger-v2-vectors.mjs --dist <isolated-root>/runtime/dist
// primitives.json is written from hand-derived expectations: only node:crypto's
// sha256 is used, never the ledger implementation. Scenario files carry hand-written
// ops; their `state` comes from the reference replay and must be reviewed by hand
// whenever it changes (life states must agree with the Dart reduceLife).
import {createHash} from 'node:crypto'
import {writeFileSync} from 'node:fs'
import {isAbsolute, resolve} from 'node:path'

const args = process.argv.slice(2)
const dist = args[args.indexOf('--dist') + 1]
if (!args.includes('--dist') || !dist || !isAbsolute(dist)) {
  console.error('Usage: node runtime/scripts/ledger-v2-vectors.mjs --dist /absolute/isolated/runtime/dist')
  process.exit(2)
}
const L = await import(resolve(dist, 'src/ledger-v2/index.js'))
const OUT = resolve(import.meta.dirname, '../../tests/fixtures/personal-agent/v1/contract/ledger')
const writeJson = (name, value) => {
  // Escape everything outside printable ASCII so whitespace code points stay visible.
  const text = JSON.stringify(value, null, 1).replace(/[\u007f-￿]/g, c => `\\u${c.charCodeAt(0).toString(16).padStart(4, '0')}`)
  writeFileSync(resolve(OUT, name), text + '\n')
}

// ---------------- primitives (hand-derived) ----------------
{
  const H = s => createHash('sha256').update(s, 'utf8').digest('hex')
  const WS = [0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0xa0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff]
  const squash = [
    ['', ''], ['   ', ''], ['a', 'a'], [' a  b ', 'a b'], ['a\t\n　  b', 'a b'],
    ['a\u0085b', 'a\u0085b'], [' \u0085 ', '\u0085'], ['a​b', 'a​b'], ['a᠎b', 'a᠎b'],
    ['\u{1F600}  \u{1F600}', '\u{1F600} \u{1F600}'], ['ＡＢ', 'ＡＢ'], ['﻿﻿x﻿', 'x'],
    ...WS.map(w => { const c = String.fromCodePoint(w); return [`${c}x${c}${c}y${c}`, 'x y'] }),
  ]
  const fold = [
    ['ＡＢＣ', 'abc'], ['Ｈｅｌｌｏ　Ｗｏｒｌｄ', 'hello world'],
    ['！', '!'], ['～', '~'], ['＀', '＀'], ['｟', '｟'], ['ＺＡ', 'za'],
    ['＠［｀｛', '@[`{'], ['@[`{AZ', '@[`{az'], ['ÉCOLE', 'École'], ['İSTANBUL', 'İstanbul'],
    ['Σσς Α', 'Σσς Α'], ['ПРИВЕТ World', 'ПРИВЕТ world'],
    ['  Ｇｏ  　 Lang\n', 'go lang'], ['\u0085A', '\u0085a'], ['\u{1D400}B', '\u{1D400}b'], ['Ａ　　Ｂ', 'a b'],
    ['ＡＢＣ﻿', 'abc'], ['K', 'K'],
  ]
  const h = ['', 'abc', '中文', '\u{1F600}', 'a\u0000b', 's1:i like green tea'].map(s => ({in: s, out: H(s)}))
  if (h[0].out !== 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855') throw Error('sha256 sanity')
  const textHash = [
    ['s1', '  Ｉ ｌｉｋｅ　Green Tea ', 'i like green tea'],
    ['s2', '喜欢　绿茶', '喜欢 绿茶'],
    ['s1', 'ÉTÉ', 'ÉtÉ'],
  ].map(([space, text, folded]) => ({space, text, folded, out: H(`${space}:${folded}`)}))
  const keyedId = [
    ['fact', 'Ｆａｖｏｒｉｔｅ　Ｄｒｉｎｋ', 'favorite drink'],
    ['preference', 'İstanbul TRIP', 'İstanbul trip'],
    ['fact', 'favorite drink', 'favorite drink'],
  ].map(([kind, key, folded]) => ({kind, key, folded, out: `k:${H(`${kind}:${folded}`).slice(0, 32)}`}))
  const lifeId = ['req-1', '', '中文'].map(request => ({request, out: H(request)}))
  // Canonical texts are written by hand: keys in UTF-16 code-unit order, so the
  // astral key (D83D DE00) precedes U+FF01, unlike code-point order.
  const fingerprint = [
    [{b: 1, a: [true, null, 'x']}, '{"a":[true,null,"x"],"b":1}'],
    [{z: {y: 2, x: 1}, a: {}}, '{"a":{},"z":{"x":1,"y":2}}'],
    [{q: 'say "hi"', bs: 'a\\b', ctl: '\u0000\u0001\u001f\u007f', nl: 'a\nb\tc\r\b\f', ls: '  ', slash: '/'},
      '{"bs":"a\\\\b","ctl":"\\u0000\\u0001\\u001f\u007f","ls":"  ","nl":"a\\nb\\tc\\r\\b\\f","q":"say \\"hi\\"","slash":"/"}'],
    [{'！': 1, '\u{1F600}': 2, a: 3, B: 4, 'é': 5, '': 6}, '{"":6,"B":4,"a":3,"é":5,"\u{1F600}":2,"！":1}'],
    [{'': 1, '\u{10000}': 2}, '{"\u{10000}":2,"":1}'],
    [{t: '绿茶 é \u{1F600}'}, '{"t":"绿茶 é \u{1F600}"}'],
    [[{b: [], a: -1}, 0, 9007199254740991, -9007199254740991], '[{"a":-1,"b":[]},0,9007199254740991,-9007199254740991]'],
    ['abc', '"abc"'], [null, 'null'],
    [{op: 'create', kind: 'todo', title: 'Buy milk'}, '{"kind":"todo","op":"create","title":"Buy milk"}'],
  ].map(([value, canonical]) => ({value, canonical, out: H(canonical)}))
  const same = [
    ['a  b', ' a b ', true], [{t: 'x　y'}, {t: 'x y'}, true], [{t: 'Ａ'}, {t: 'a'}, false],
    [{'a b': 1}, {'a  b': 1}, false], [['a', 'b'], ['b', 'a'], false], [{x: 1, y: 2}, {y: 2, x: 1}, true],
    ['1', 1, false], ['a\u0085', 'a', false], [null, null, true], [{}, [], false], [{a: null}, {}, false],
    ['a​b', 'ab', false], [['  x', {k: ['y  z']}], ['x', {k: ['y z']}], true], ['Hello', 'hello', false],
    [{text: '喜欢　绿茶\n'}, {text: '喜欢 绿茶'}, true], [true, 'true', false], [1, 1, true],
  ].map(([a, b, out]) => ({a, b, out}))
  const io = pairs => pairs.map(([input, out]) => ({in: input, out}))
  writeJson('primitives.json', {
    description: 'Ledger v1 primitives (09-ledger-spec.md §2). Expected values are written by hand from the rules and hashed with sha256 only; they are not generated by any ledger implementation. squash/fold/same work on code points and never call platform case, whitespace or normalization functions. Whitespace is exactly U+0009-U+000D, U+0020, U+00A0, U+1680, U+2000-U+200A, U+2028, U+2029, U+202F, U+205F, U+3000, U+FEFF (U+0085, U+180E and U+200B are not whitespace). fold maps U+FF01-U+FF5E down by 0xFEE0, squashes, then lower-cases only U+0041-U+005A. fingerprint sorts object keys by UTF-16 code unit (as the phone\'s lifeFingerprint does, so an astral key sorts before U+E000-U+FFFF) and uses compact JSON escaping only quote, backslash and U+0000-U+001F; \'canonical\' is the exact UTF-8 text hashed.',
    whitespace: WS,
    squash: io(squash), fold: io(fold), h, textHash, keyedId, lifeId, fingerprint, same,
    timestamp: io([['2026-12-02T08:00:00Z', true], ['2026-12-02T08:00:00.000Z', true], ['2026-12-02T08:00:00.123456Z', true],
      ['2026-12-02T08:00:00.1234567Z', false], ['2026-12-02T08:00:00+00:00', false], ['2026-12-02 08:00:00Z', false],
      ['2026-12-02T08:00:00z', false], ['2026-12-02T08:00:00.Z', false], ['２026-12-02T08:00:00Z', false],
      ['2026-13-45T99:99:99Z', true], ['', false], [' 2026-12-02T08:00:00Z', false], [20261202, false]]),
    day: io([['2024-02-29', true], ['2023-02-29', false], ['1900-02-29', false], ['2000-02-29', true], ['2026-04-31', false],
      ['2026-04-30', true], ['2026-00-01', false], ['2026-01-00', false], ['0000-01-01', true], ['9999-12-31', true],
      ['2026-1-01', false], ['２026-01-01', false], ['2026-12-02T00:00:00Z', false], ['2026-12-32', false], [null, false]]),
    kind: io([['fact', true], ['a_b', true], ['', false], ['Fact', false], ['a'.repeat(32), true], ['a'.repeat(33), false],
      ['fact1', false], ['é', false], ['fact-x', false]]),
  })
}

// ---------------- scenarios ----------------
const at = n => `2026-12-02T08:${String(Math.floor(n / 60)).padStart(2, '0')}:${String(n % 60).padStart(2, '0')}.000Z`
const mk = device => {
  let n = 0
  return (by, type, body, extra = {}) => {
    n += 1
    return {id: `${device}:${n}`, device, n, at: at(n), by, type, body, ...extra}
  }
}
const src = text => L.textHash('s1', text)
const S1 = src('我喜欢绿茶'), S2 = src('我住在杭州'), S3 = src('我不喝咖啡'), S4 = src('今天跑了五公里')
const K_TEA = L.keyedId('preference', '绿茶'), K_CITY = L.keyedId('fact', 'home city'), K_COFFEE = L.keyedId('preference', 'coffee')

function file(name, description, cases) {
  const out = {description, cases: cases.map(c => {
    const state = L.replay(c.space ?? 's1', c.ops)
    const v = {name: c.name, space: c.space ?? 's1', ops: c.ops}
    if (c.redacted_ops) {
      v.redacted_ops = c.redacted_ops
      const again = L.replay(c.space ?? 's1', c.redacted_ops)
      if (JSON.stringify(again) !== JSON.stringify(state)) throw Error(`redaction changed state in ${c.name}`)
      if (JSON.stringify(L.redact(c.ops)) !== JSON.stringify(c.redacted_ops)) throw Error(`redact() disagrees with the hand-written log in ${c.name}`)
    }
    if (c.equivalent_ops) {
      v.equivalent_ops = c.equivalent_ops
      if (JSON.stringify(L.replay(c.space ?? 's1', c.equivalent_ops)) !== JSON.stringify(state)) throw Error(`equivalent_ops differ in ${c.name}`)
    }
    v.state = state
    return v
  })}
  writeJson(`${name}.json`, out)
}
const put = (entry, kind, origin, content, evidence, extra = {}) => ({entry, kind, origin, content, evidence, ...extra})

// ---------------- envelope ----------------
{
  const good = {entry: 'e1', kind: 'fact', origin: 'stated', content: {text: 'x'}, evidence: []}
  const base = {id: 'd1:1', device: 'd1', n: 1, at: at(1), by: 'user', type: 'entry.put', body: good}
  const extraEnvelopeCases = []
  const variant = (patch, drop) => { const o = {...base, ...patch}; if (drop) delete o[drop]; return o }
  const nest = levels => levels === 1 ? {x: 1} : {a: nest(levels - 1)}
  const deepPut = (id, n, levels) => ({...base, id, n, body: {...good, content: nest(levels)}})
  extraEnvelopeCases.push(
    {name: 'nesting: the envelope is level 1, body 2, content 3; an op 32 levels deep is accepted, 33 is an invalid envelope that does not take its id', ops: [
      deepPut('d1:1', 1, 30),
      deepPut('d1:2', 2, 31),
      {...base, id: 'd1:2', n: 2, body: {...good, entry: 'e2'}},
    ]},
    {name: 'nesting: a put 40 levels deep is invalid, so the following forget finds no entry and is refused', ops: [
      {...deepPut('d1:1', 1, 38)},
      {...base, id: 'd1:2', n: 2, type: 'entry.forget', body: {entry: 'e1'}},
    ]},
    {name: 'lone surrogates in a value, a key, a request or an unknown type\'s body make the envelope invalid; a surrogate pair is fine', ops: [
      {...base, body: {...good, content: {text: 'a\ud800'}}},
      {...base, body: {...good, content: {['\udc00']: 'x'}}},
      {...base, type: 'life.apply', body: {request: '\ud800', input: {op: 'create', kind: 'todo', title: 'one'}}},
      {...base, type: 'life.apply', body: {request: '\ud801', input: {op: 'create', kind: 'todo', title: 'two'}}},
      {...base, type: 'future.thing', body: {note: '\ude00\ud83d'}},
      {...base, body: {...good, content: {text: '\ud83d\ude00', ['\ud83d\ude00']: 'pair'}}},
    ]},
  )
  file('envelope', '§3 processing steps 1-5. Step 1: an envelope that breaks §3 (device pattern, n an integer 1..2^53-1, id === device + ":" + n, at a §2 timestamp, by one of user/model/system, type a string, exactly the seven envelope keys, every JSON number in the whole op an integer with |n| <= 2^53-1, at most 32 levels of objects/arrays counting the envelope as level 1, no unpaired UTF-16 surrogate in any key or string) adds one to dropped and does not take its id, so a later valid op with that id still applies. Step 2: a repeated id is skipped silently, even when the first op with that id was later refused. Step 4: an unknown type is skipped silently but its id is taken. Step 5: a by outside the type\'s allowed set, or a body that breaks the type\'s shape, adds one to dropped and still takes the id.', [
    {name: 'invalid envelopes are dropped and do not take their id', ops: [
      variant({device: 'd 1', id: 'd 1:1'}),
      variant({device: ''}),
      variant({n: 0, id: 'd1:0'}),
      variant({n: 1.5, id: 'd1:1.5'}),
      variant({n: 9007199254740992, id: 'd1:9007199254740992'}),
      variant({id: 'd1:01'}),
      variant({id: 'd2:1'}),
      variant({at: '2026-12-02T08:00:01+00:00'}),
      variant({at: '2026-12-02T08:00:01.1234567Z'}),
      variant({by: 'admin'}),
      variant({type: 7}),
      variant({}, 'body'),
      variant({}, 'at'),
      variant({extra: true}),
      variant({body: {...good, content: {text: 'x', score: 0.5}}}),
      variant({body: {...good, content: {text: 'x', big: 9007199254740992}}}),
      'not an op', 42, null, [base],
      variant({}),
    ]},
    {name: 'the largest n is accepted', ops: [
      {...base, n: 9007199254740991, id: 'd1:9007199254740991'},
    ]},
    {name: 'duplicate ids are skipped without counting', ops: [
      variant({}),
      variant({body: {...good, content: {text: 'second'}}}),
      variant({id: 'd1:2', n: 2, by: 'model', type: 'entry.forget', body: {entry: 'e1'}}),
      variant({id: 'd1:2', n: 2, type: 'entry.forget', body: {entry: 'e1'}}),
    ]},
    {name: 'unknown types are skipped but take their id', ops: [
      variant({type: 'entry.archive', body: 'anything'}),
      variant({}),
      variant({id: 'd1:2', n: 2, type: 'Entry.Put'}),
      variant({id: 'd1:3', n: 3, type: 'entry.put', body: {...good, entry: 'e3'}}),
    ]},
    {name: 'by not allowed and invalid bodies are dropped', ops: [
      variant({by: 'model', type: 'entry.forget', body: {entry: 'e1'}}),
      variant({id: 'd1:2', n: 2, by: 'user', type: 'entry.retire', body: {entry: 'e1', base: 'd1:1'}}),
      variant({id: 'd1:3', n: 3, by: 'user', type: 'extract.commit', body: {sources: [{ref: 'r', hash: S1}], puts: []}}),
      variant({id: 'd1:4', n: 4, by: 'user', type: 'diary.write', body: {day: '2026-12-01', text: 't', sources: [], generated_at: at(4)}}),
      variant({id: 'd1:5', n: 5, by: 'model', type: 'diary.delete', body: {day: '2026-12-01'}}),
      variant({id: 'd1:6', n: 6, by: 'model', type: 'diary.drop', body: {day: '2026-12-01', write: 'x:1'}}),
      variant({id: 'd1:7', n: 7, by: 'user', type: 'import', body: {memory: []}}),
      variant({id: 'd1:8', n: 8, body: {...good, unknown: 1}}),
      variant({id: 'd1:9', n: 9, body: {...good, entry: ''}}),
      variant({id: 'd1:10', n: 10, body: {...good, kind: 'Fact'}}),
      variant({id: 'd1:11', n: 11, body: {...good, origin: 'guessed'}}),
      variant({id: 'd1:12', n: 12, body: {...good, content: 'x'}}),
      variant({id: 'd1:13', n: 13, body: {...good, evidence: [{quote: 'only a quote'}]}}),
      variant({id: 'd1:14', n: 14, body: {...good, evidence: [{ref: 'r', hash: 'ABC'}]}}),
      variant({id: 'd1:15', n: 15, body: {...good, evidence: [{ref: 'r', note: 'x'}]}}),
      variant({id: 'd1:16', n: 16, body: {...good, valid_until: '2026-12-31'}}),
      variant({id: 'd1:17', n: 17, body: {...good, base: null}}),
      variant({id: 'd1:18', n: 18, body: null}),
      variant({id: 'd1:18', n: 18, body: good}),
      variant({id: 'd1:19', n: 19, body: {...good, valid_until: null, evidence: [{ref: 'r'}, {hash: S1, quote: 'q'}]}}),
    ]},
    ...extraEnvelopeCases,
  ])
}

// ---------------- memory put ----------------
{
  const d1 = mk('d1')
  const ev = (ref, hash, quote) => [{ref, hash, quote}]
  const cases = []
  {
    const o = mk('d1')
    cases.push({name: 'row 1: a user write must be stated', ops: [
      o('user', 'entry.put', put('e1', 'fact', 'inferred', {text: '喜欢绿茶'}, [])),
    ]})
  }
  {
    const o = mk('d1')
    const a = o('user', 'entry.put', put('e1', 'fact', 'stated', {text: '喜欢绿茶'}, []))
    cases.push({name: 'row 2: a different kind is refused for any writer', ops: [
      a,
      o('user', 'entry.put', put('e1', 'preference', 'stated', {text: '喜欢绿茶'}, [])),
      o('model', 'entry.put', put('e1', 'preference', 'stated', {text: '喜欢绿茶'}, [], {base: a.id})),
    ]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, ev('local:chat:c1:1', S1, '我喜欢绿茶')))
    cases.push({name: 'row 3: guarded writes must name the current op as base', ops: [
      o('model', 'entry.put', put(K_CITY, 'fact', 'stated', {text: '杭州'}, [], {base: 'd1:99'})),
      a,
      o('model', 'entry.put', put(K_TEA, 'preference', 'stated', {text: '爱喝绿茶'}, [])),
      o('system', 'entry.put', put(K_TEA, 'preference', 'stated', {text: '爱喝绿茶'}, [], {base: 'd9:1'})),
      o('user', 'entry.put', put(K_TEA, 'preference', 'stated', {text: '用户说的'}, [], {base: 'd9:1'})),
    ]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, ev('local:chat:c1:1', S1, '我喜欢绿茶')))
    const f = o('user', 'entry.forget', {entry: K_TEA})
    cases.push({name: 'row 4: a guarded write citing a forgotten source hash is refused, even for a new entry', ops: [
      a, f,
      o('model', 'entry.put', put('k:other', 'preference', 'inferred', {text: '绿茶'}, [{ref: 'local:chat:c9:1', hash: S1}])),
      o('system', 'entry.put', put('k:other', 'preference', 'stated', {text: '绿茶'}, [{hash: S1}])),
      o('model', 'entry.put', put('k:other', 'preference', 'inferred', {text: '红茶'}, [{ref: 'local:chat:c9:2', hash: S3}])),
    ]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, ev('local:chat:c1:1', S1, '我喜欢绿茶')))
    const f = o('user', 'entry.forget', {entry: K_TEA})
    cases.push({name: 'row 5: a guarded write to an entry the user forgot is refused', ops: [
      a, f,
      o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c2:1', hash: S2}], {base: f.id})),
    ]})
  }
  {
    const o = mk('d1')
    const a = o('user', 'entry.put', put('d1:1', 'fact', 'stated', {text: '住在杭州'}, []))
    cases.push({name: 'row 6: a guarded write cannot overwrite a live user entry', ops: [
      a,
      o('model', 'entry.put', put('d1:1', 'fact', 'stated', {text: '住在上海'}, [{ref: 'r', hash: S2}], {base: a.id})),
    ]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_CITY, 'fact', 'stated', {text: '住在杭州'}, ev('local:chat:c1:2', S2, '我住在杭州')))
    cases.push({name: 'row 7: a guarded inferred write cannot replace a live stated entry; stated over inferred is fine', ops: [
      a,
      o('model', 'entry.put', put(K_CITY, 'fact', 'inferred', {text: '大概住在上海'}, [], {base: a.id})),
      o('model', 'entry.put', put(K_COFFEE, 'preference', 'inferred', {text: '可能不喝咖啡'}, [])),
      o('model', 'entry.put', put(K_COFFEE, 'preference', 'stated', {text: '不喝咖啡'}, ev('local:chat:c1:3', S3, '我不喝咖啡'), {base: 'd1:3'})),
    ]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢 绿茶'}, ev('local:chat:c1:1', S1, '我喜欢绿茶'), {valid_until: null}))
    cases.push({name: 'row 8: same content (after squash), origin, valid_until, evidence and writer only moves op and merges hashes', ops: [
      a,
      o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: ' 喜欢　绿茶\n'}, ev('local:chat:c1:1', S1, '我喜欢绿茶'), {base: a.id})),
    ]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'stated', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1}]))
    const b = o('user', 'entry.put', put(K_TEA, 'preference', 'stated', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1}]))
    cases.push({name: 'row 8 vs 9: a user confirming identical model content is a write (writer changes); a repeat by the user is unchanged', ops: [
      a, b,
      o('user', 'entry.put', put(K_TEA, 'preference', 'stated', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1}])),
    ]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, ev('local:chat:c1:1', S1, '我喜欢绿茶')))
    const b = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, ev('local:chat:c1:1', S1, '我喜欢绿茶'), {base: a.id, valid_until: '2027-01-01T00:00:00Z'}))
    const c = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, ev('local:chat:c3:1', S4, '绿茶真好'), {base: b.id, valid_until: '2027-01-01T00:00:00Z'}))
    const d = o('system', 'entry.put', put(K_TEA, 'preference', 'stated', {text: 'Likes green tea'}, [], {base: c.id}))
    cases.push({name: 'row 9: other differences write; created_at stays, hashes accumulate, system writes record written_by model', ops: [a, b, c, d]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, ev('local:chat:c1:1', S1, '我喜欢绿茶')))
    const r = o('system', 'entry.retire', {entry: K_TEA, base: a.id})
    cases.push({name: 'a retired entry is not protected by rows 6-7 and can be rewritten by the model', ops: [
      a, r,
      o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, ev('local:chat:c1:1', S1, '我喜欢绿茶'), {base: r.id})),
    ]})
  }
  {
    const p = mk('phone'), t = mk('tablet')
    const a = p('model', 'entry.put', put(K_CITY, 'fact', 'stated', {text: '住在杭州'}, ev('local:chat:c1:2', S2, '我住在杭州')))
    const fromPhone = p('model', 'entry.put', put(K_CITY, 'fact', 'stated', {text: '住在杭州西湖区'}, [], {base: a.id}))
    const fromTablet = t('model', 'entry.put', put(K_CITY, 'fact', 'stated', {text: '住在杭州滨江区'}, [], {base: a.id}))
    cases.push({name: 'two devices write from the same state; the later model write arrives stale', ops: [a, fromTablet, fromPhone]})
  }
  file('memory-put', '§5.1 entry.put decision table, every row, judged in order and stopping at the first hit. Guarded rows (3-7) apply only when by is not user. Row 3 compares base with cur.op and treats "both absent" as equal (an absent entry has no op). Row 8 compares content with same(), and origin, valid_until (absent = null), evidence and the would-be writer with plain equality; it only moves op and merges source hashes (updated_at unchanged). A write clears deleted, sets written_by user for by=user and model otherwise, unions source hashes (sorted by code point), keeps created_at and sets updated_at and op. Source hashes of an entry.put are its evidence[].hash values. Expected states were generated by the reference implementation and checked by hand.', cases)
}

// ---------------- forget / retire ----------------
{
  const cases = []
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1, quote: '我喜欢绿茶'}]))
    cases.push({name: '§5.2 forget: missing entry refused; first forget seals hashes and clears text; second forget is a no-op', ops: [
      o('user', 'entry.forget', {entry: 'nope'}),
      a,
      o('user', 'entry.forget', {entry: K_TEA}),
      o('user', 'entry.forget', {entry: K_TEA}),
    ]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1}]))
    const u = o('user', 'entry.put', put('d1:2', 'fact', 'stated', {text: '住在杭州'}, []))
    const r1 = o('system', 'entry.retire', {entry: K_TEA, base: 'd1:9'})
    const r2 = o('model', 'entry.retire', {entry: 'd1:2', base: u.id})
    const r3 = o('model', 'entry.retire', {entry: 'missing', base: a.id})
    const r4 = o('model', 'entry.retire', {entry: K_TEA, base: a.id})
    const r5 = o('system', 'entry.retire', {entry: K_TEA, base: r4.id})
    cases.push({name: '§5.3 retire: refused when missing, deleted, user-written or base mismatched; otherwise clears text, keeps hashes, leaves forgotten alone', ops: [a, u, r1, r2, r3, r4, r5]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1}]))
    const r = o('system', 'entry.retire', {entry: K_TEA, base: a.id})
    cases.push({name: 'retire then forget: the retired entry\'s historical source hashes still enter forgotten', ops: [a, r, o('user', 'entry.forget', {entry: K_TEA})]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1}]))
    const f = o('user', 'entry.forget', {entry: K_TEA})
    const m1 = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c5:1', hash: S4}], {base: f.id}))
    const m2 = o('model', 'entry.put', put('k:elsewhere', 'preference', 'inferred', {text: '绿茶'}, [{ref: 'local:chat:c1:1', hash: S1}]))
    const m3 = o('model', 'entry.retire', {entry: K_TEA, base: f.id})
    const u = o('user', 'entry.put', put(K_TEA, 'preference', 'stated', {text: '其实我喜欢绿茶'}, []))
    const m4 = o('model', 'entry.put', put(K_TEA, 'preference', 'stated', {text: '喜欢绿茶'}, [], {base: u.id}))
    const f2 = o('user', 'entry.forget', {entry: K_TEA})
    const m5 = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: 'x'}, [], {base: f2.id}))
    cases.push({name: 'rewrites after forget: model to same entry (row 5), model citing the hash elsewhere (row 4), retire refused, user re-remembers, model blocked by row 6, forget again, model still blocked', ops: [a, f, m1, m2, m3, u, m4, f2, m5]})
  }
  file('memory-forget-retire', '§5.2 entry.forget (by user) and §5.3 entry.retire (by model or system), plus rewrites after a forget. Forget: a missing entry is refused; an entry already deleted by the user is left unchanged (not counted as dropped); otherwise every hash in hashes enters forgotten and content={}, evidence=[], deleted="user", written_by="user", updated_at=at, op=id, hashes kept. Retire: refused when missing, already deleted, written by the user, or base !== cur.op; otherwise content={}, evidence=[], deleted="system", updated_at=at, op=id, hashes kept, forgotten untouched. Expected states were generated by the reference implementation and checked by hand.', cases)
}

// ---------------- extract.commit ----------------
{
  const cases = []
  const tea = (extra = {}) => put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', quote: '我喜欢绿茶'}], extra)
  const city = (extra = {}) => put(K_CITY, 'fact', 'stated', {text: '住在杭州'}, [{ref: 'local:chat:c1:2', quote: '我住在杭州'}], extra)
  const sources12 = [{ref: 'local:chat:c1:1', hash: S1}, {ref: 'local:chat:c1:2', hash: S2}]
  {
    const o = mk('d1')
    const c1 = o('model', 'extract.commit', {sources: sources12, puts: [tea(), city()]})
    cases.push({name: 'a batch writes entries with hashes taken from sources and receipts every source; a resubmission is refused', ops: [
      c1,
      o('model', 'extract.commit', {sources: sources12, puts: [tea({base: c1.id}), city({base: c1.id})]}),
      o('model', 'extract.commit', {sources: [{ref: 'local:chat:c1:1', hash: S1}], puts: []}),
    ]})
  }
  {
    const o = mk('d1')
    const c1 = o('model', 'extract.commit', {sources: [{ref: 'local:chat:c1:1', hash: S1}], puts: [tea()]})
    const stale = o('model', 'extract.commit', {sources: [{ref: 'local:chat:c1:2', hash: S2}, {ref: 'local:chat:c1:3', hash: S3}], puts: [
      city(),
      put(K_TEA, 'preference', 'stated', {text: '很喜欢绿茶'}, [{ref: 'local:chat:c1:3'}]),
    ]})
    const retry = o('model', 'extract.commit', {sources: [{ref: 'local:chat:c1:2', hash: S2}, {ref: 'local:chat:c1:3', hash: S3}], puts: [
      city(),
      put(K_TEA, 'preference', 'stated', {text: '很喜欢绿茶'}, [{ref: 'local:chat:c1:3'}], {base: c1.id}),
    ]})
    cases.push({name: 'one stale put rejects the whole batch with no receipts; resubmitting against the latest state succeeds', ops: [c1, stale, retry]})
  }
  {
    const o = mk('d1')
    const u = o('user', 'entry.put', put('d1:1', 'fact', 'stated', {text: '住在杭州'}, []))
    const f0 = o('model', 'entry.put', put('k:sealed', 'fact', 'inferred', {text: 'x'}, [{ref: 'r0', hash: S4}]))
    const f = o('user', 'entry.forget', {entry: 'k:sealed'})
    const k = o('model', 'entry.put', put('k:kinded', 'fact', 'inferred', {text: 'k'}, []))
    const c = o('model', 'extract.commit', {sources: [{ref: 'local:chat:c2:1', hash: S1}, {ref: 'local:chat:c2:2', hash: S4}], puts: [
      put('d1:1', 'fact', 'stated', {text: '住在上海'}, [{ref: 'local:chat:c2:1'}], {base: u.id}),
      put('k:sealed', 'fact', 'inferred', {text: 'x'}, [{ref: 'local:chat:c2:1'}], {base: f.id}),
      put('k:new', 'fact', 'inferred', {text: '跑步'}, [{ref: 'local:chat:c2:2'}]),
      put('k:fresh', 'fact', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c2:1'}]),
      put('k:kinded', 'preference', 'inferred', {text: 'kind clash'}, [{ref: 'local:chat:c2:1'}], {base: k.id}),
    ]})
    cases.push({name: 'puts refused by rows 4-7 are final: the batch still commits receipts; a kind clash (row 2) is final too', ops: [u, f0, f, k, c]})
  }
  {
    const o = mk('d1')
    const c = o('model', 'extract.commit', {sources: [{ref: 'local:chat:c1:1', hash: S1}, {ref: 'local:chat:c1:2', hash: S2}], puts: []})
    cases.push({name: 'an empty puts list records that the sources were read', ops: [c]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'extract.commit', {sources: [{ref: 'r1', hash: S1}, {ref: 'r2', hash: S2}], puts: [put('k:a', 'fact', 'inferred', {text: 'a'}, [{ref: 'r1'}, {ref: 'r2'}])]})
    const b = o('model', 'extract.commit', {sources: [{ref: 'r2', hash: S2}, {ref: 'r3', hash: S3}], puts: [put('k:b', 'fact', 'inferred', {text: 'b'}, [{ref: 'r3'}])]})
    const c = o('model', 'extract.commit', {sources: [{ref: 'r3', hash: S3}], puts: [put('k:b', 'fact', 'inferred', {text: 'b'}, [{ref: 'r3'}])]})
    cases.push({name: 'crossing source batches: a batch overlapping an earlier receipt is refused whole and its other sources stay pending', ops: [a, b, c]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'extract.commit', {sources: [{ref: 'r1', hash: S1}], puts: [put('k:a', 'fact', 'inferred', {text: '喜欢 绿茶'}, [{ref: 'r1', quote: 'q'}])]})
    const b = o('model', 'extract.commit', {sources: [{ref: 'r2', hash: S2}], puts: [put('k:a', 'fact', 'inferred', {text: '喜欢　绿茶'}, [{ref: 'r1', quote: 'q'}], {base: a.id})]})
    cases.push({name: 'commit evidence must name a source of the same batch, even one receipted earlier', ops: [a, b]})
  }
  {
    const o = mk('d1')
    const a = o('model', 'extract.commit', {sources: [{ref: 'r1', hash: S1}], puts: [put('k:a', 'fact', 'inferred', {text: '喜欢 绿茶'}, [{ref: 'r1', quote: 'q'}])]})
    const b = o('model', 'entry.put', put('k:a', 'fact', 'inferred', {text: '喜欢　绿茶'}, [{ref: 'r1', quote: 'q', hash: S1}], {base: a.id}))
    cases.push({name: 'stored commit evidence carries the source hash, so an entry.put repeating it is row 8 (unchanged)', ops: [a, b]})
  }
  {
    const o = mk('d1')
    const t = (sources, puts) => o('model', 'extract.commit', {sources, puts})
    const s = [{ref: 'r1', hash: S1}]
    cases.push({name: 'invalid batch bodies are dropped and leave no receipts', ops: [
      t([], []),
      t([{ref: 'r1', hash: S1}, {ref: 'r1', hash: S2}], []),
      t(s, [put('k:a', 'fact', 'inferred', {text: 'a'}, [{ref: 'r9'}])]),
      t(s, [put('k:a', 'fact', 'inferred', {text: 'a'}, [{ref: 'r1', hash: S1}])]),
      t(s, [put('k:a', 'fact', 'inferred', {text: 'a'}, [])]),
      t(s, [put('k:a', 'fact', 'inferred', {text: 'a'}, [{ref: 'r1'}]), put('k:a', 'fact', 'inferred', {text: 'b'}, [{ref: 'r1'}])]),
      t([{ref: 'r1', hash: 'nothex'}], []),
      t([{ref: 'r1'}], []),
      o('model', 'extract.commit', {sources: s}),
    ]})
  }
  {
    const o = mk('d1')
    const k = o('model', 'entry.put', put('k:kc', 'fact', 'inferred', {text: 'k'}, []))
    const c = o('model', 'extract.commit', {sources: [{ref: 'r1', hash: S1}, {ref: 'r2', hash: S2}], puts: [
      put('k:kc', 'preference', 'inferred', {text: 'clash'}, [{ref: 'r1'}], {base: 'd9:9'}),
      put('k:sibling', 'fact', 'inferred', {text: 'sibling'}, [{ref: 'r2'}]),
    ]})
    cases.push({name: 'a put that is both a kind clash and stale hits row 2 first: terminal, so the sibling is written and every source receipted', ops: [k, c]})
  }
  {
    const o = mk('d1')
    const g = o('model', 'entry.put', put('k:gone', 'fact', 'inferred', {text: 'g'}, [{ref: 'r0', hash: S1}]))
    const f = o('user', 'entry.forget', {entry: 'k:gone'})
    const st = o('model', 'entry.put', put('k:st', 'fact', 'inferred', {text: 's'}, [{ref: 'r9', hash: S4}]))
    const c = o('model', 'extract.commit', {sources: [{ref: 'r1', hash: S1}, {ref: 'r2', hash: S2}], puts: [
      put('k:st', 'fact', 'inferred', {text: 'stale and sealed'}, [{ref: 'r1'}], {base: 'd9:9'}),
      put('k:sibling', 'fact', 'inferred', {text: 'sibling'}, [{ref: 'r2'}]),
    ]})
    cases.push({name: 'a put that is both stale and cites a forgotten hash hits row 3 first: the whole batch is stale, no sibling, no receipts', ops: [g, f, st, c]})
  }
  {
    const o = mk('d1')
    const g = o('model', 'entry.put', put('k:gone', 'fact', 'inferred', {text: 'g'}, [{ref: 'r0', hash: S1}]))
    const f = o('user', 'entry.forget', {entry: 'k:gone'})
    const sources = [{ref: 'r1', hash: S2}, {ref: 'r2', hash: S3}]
    const revive = put('k:gone', 'fact', 'inferred', {text: 'the forgotten text again'}, [{ref: 'r1', quote: 'forgotten quote'}], {base: f.id})
    const fresh = put('k:fresh', 'fact', 'inferred', {text: 'fresh'}, [{ref: 'r2'}])
    const c = o('model', 'extract.commit', {sources, puts: [revive, fresh]})
    cases.push({name: 'writer duty (§5.4): a commit with a terminally refused put and the same commit with that put stripped replay to the same state', ops: [g, f, c], equivalent_ops: [g, f, {...c, body: {sources, puts: [fresh]}}]})
  }
  file('extract-commit', '§5.4 extract.commit (by model). Body: sources non-empty with distinct refs, each {ref, hash}; puts may be empty, have distinct entries, and every evidence item names a ref in sources and carries no hash (the reference also requires at least one evidence item per put). Rule 1: any source ref already in receipts refuses the whole batch. Rule 2: each put is judged by the §5.1 table as by=model against the state before the batch. Rule 3: any stale (row 3) put refuses the whole batch and writes no receipts. Rule 4: otherwise passing puts are applied with op = this op id, puts refused by rows 2 and 4-7 are final (rows are judged in order, so a put that is both a kind clash and stale is final), and every source ref enters receipts with this op id. When a case has equivalent_ops, replaying them must give the same state. Stored evidence items gain the hash of the source they name. Expected states were generated by the reference implementation and checked by hand.', cases)
}

// ---------------- life ----------------
{
  const cases = []
  const life = (o, by, request, input) => o(by, 'life.apply', {request, input})
  const id = r => L.lifeId(r)
  {
    const o = mk('d1')
    cases.push({name: 'create a todo, an idea and a goal; trim the title; fresh ids from lifeId(request)', ops: [
      life(o, 'user', 'r-todo', {op: 'create', kind: 'todo', title: '  Buy milk　', note: ' 2L ', importance: 'high', due: '2026-12-05'}),
      life(o, 'model', 'r-idea', {op: 'create', kind: 'idea', title: 'Learn Go', success_criteria: '', due: null}),
      life(o, 'system', 'r-goal', {op: 'create', kind: 'goal', title: 'Run 10k', success_criteria: 'under 60 min', importance: 'normal'}),
      life(o, 'user', 'r-todo2', {op: 'create', kind: 'todo', title: 'Shoes', goal_id: id('r-goal')}),
      life(o, 'user', 'r-idea2', {op: 'create', kind: 'idea', title: 'Trail run', goal_id: id('r-goal'), note: ''}),
    ]})
  }
  {
    const o = mk('d1')
    const long = 'x'.repeat(201), astral = '\u{1F600}'.repeat(101)
    cases.push({name: 'create validation failures are dropped', ops: [
      life(o, 'user', 'a1', {op: 'create', kind: 'todo', title: 'ok', extra: 1}),
      life(o, 'user', 'a2', {op: 'create', kind: 'todo', title: ' 　\t '}),
      life(o, 'user', 'a3', {op: 'create', kind: 'todo', title: long}),
      life(o, 'user', 'a4', {op: 'create', kind: 'todo', title: astral}),
      life(o, 'user', 'a5', {op: 'create', kind: 'todo', title: 'ok', importance: null}),
      life(o, 'user', 'a6', {op: 'create', kind: 'todo', title: 'ok', due: '2026-02-30'}),
      life(o, 'user', 'a7', {op: 'create', kind: 'idea', title: 'ok', due: '2026-12-01'}),
      life(o, 'user', 'a8', {op: 'create', kind: 'todo', title: 'ok', success_criteria: 'x'}),
      life(o, 'user', 'a9', {op: 'create', kind: 'goal', title: 'ok', goal_id: 'g'}),
      life(o, 'user', 'a10', {op: 'create', kind: 'todo', title: 'ok', goal_id: 'missing'}),
      life(o, 'user', 'a11', {op: 'create', kind: 'task', title: 'ok'}),
      life(o, 'user', 'a12', {op: 'create', title: 'ok'}),
      life(o, 'user', 'a13', {op: 'delete', kind: 'todo', id: 'x'}),
      life(o, 'user', 'a14', {kind: 'todo', title: 'ok'}),
      life(o, 'user', 'a15', {op: 'create', kind: 'todo', title: 'ok', note: null}),
      life(o, 'user', 'a16', {op: 'create', kind: 'todo'}),
      life(o, 'user', 'a17', {op: 'create', kind: 'todo', title: 'ok', importance: 'low'}),
      life(o, 'user', 'a18', {op: 'create', kind: 7, title: 'ok'}),
      o('user', 'life.apply', {request: '', input: {op: 'create', kind: 'todo', title: 'ok'}}),
      o('user', 'life.apply', {request: 'a19', input: []}),
      o('user', 'life.apply', {request: 'a20', input: {op: 'create', kind: 'todo', title: 'ok'}, extra: 1}),
      life(o, 'user', 'a21', {op: 'create', kind: 'todo', title: '\u{1F600}'.repeat(100)}),
      life(o, 'user', 'a22', {op: 'create', kind: 'todo', title: '\u0085Tea\u0085'}),
    ]})
  }
  {
    const o = mk('d1')
    const input = {op: 'create', kind: 'todo', title: 'Buy milk'}
    cases.push({name: 'a repeated request with the same input fingerprint is a no-op; with a different input it is refused', ops: [
      life(o, 'user', 'r1', input),
      life(o, 'user', 'r1', {title: 'Buy milk', kind: 'todo', op: 'create'}),
      life(o, 'user', 'r1', {op: 'create', kind: 'todo', title: 'Buy bread'}),
      life(o, 'model', 'r1', {op: 'create', kind: 'todo', title: ' Buy milk'}),
    ]})
  }
  {
    const o = mk('d1')
    const t = id('t1')
    cases.push({name: 'update: users skip expected_version, others must match; version is current + 1; updated fields are copied', ops: [
      life(o, 'user', 't1', {op: 'create', kind: 'todo', title: 'Buy milk'}),
      life(o, 'model', 'u1', {op: 'update', kind: 'todo', id: t, expected_version: 1, status: 'doing'}),
      life(o, 'user', 'u2', {op: 'update', kind: 'todo', id: t, expected_version: 1, title: ' Buy oat milk ', importance: 'high', due: '2026-12-24', note: 'n'}),
      life(o, 'model', 'u3', {op: 'update', kind: 'todo', id: t, expected_version: 2, status: 'done'}),
      life(o, 'user', 'u4', {op: 'update', kind: 'todo', id: t, status: 'waiting', due: null}),
      life(o, 'system', 'u5', {op: 'update', kind: 'todo', id: t, expected_version: 4, status: 'cancelled'}),
    ]})
  }
  {
    const o = mk('d1')
    const t = id('t1'), i = id('i1'), g = id('g1')
    cases.push({name: 'update validation failures are dropped', ops: [
      life(o, 'user', 't1', {op: 'create', kind: 'todo', title: 'Buy milk'}),
      life(o, 'user', 'i1', {op: 'create', kind: 'idea', title: 'Idea'}),
      life(o, 'user', 'g1', {op: 'create', kind: 'goal', title: 'Goal'}),
      life(o, 'user', 'v1', {op: 'update', kind: 'todo', id: t, status: 'active'}),
      life(o, 'user', 'v2', {op: 'update', kind: 'idea', id: i, due: null}),
      life(o, 'user', 'v3', {op: 'update', kind: 'todo', id: t, success_criteria: ''}),
      life(o, 'user', 'v4', {op: 'update', kind: 'goal', id: g, goal_id: null}),
      life(o, 'user', 'v5', {op: 'update', id: t, status: 'done'}),
      life(o, 'user', 'v6', {op: 'update', kind: 'idea', id: t, status: 'archived'}),
      life(o, 'user', 'v7', {op: 'update', kind: 'todo', id: 'missing', status: 'done'}),
      life(o, 'user', 'v8', {op: 'update', kind: 'todo', id: t, title: '  '}),
      life(o, 'user', 'v9', {op: 'update', kind: 'todo', id: t, status: null}),
      life(o, 'user', 'v10', {op: 'update', kind: 'idea', id: i, status: 'archived', goal_id: null}),
      life(o, 'user', 'v11', {op: 'update', kind: 'goal', id: g, status: 'completed', success_criteria: 'done when done'}),
    ]})
  }
  {
    const o = mk('d1')
    const g = id('g1'), t = id('t1')
    cases.push({name: 'an archived goal may stay a todo\'s goal on update but cannot be newly linked', ops: [
      life(o, 'user', 'g1', {op: 'create', kind: 'goal', title: 'Goal'}),
      life(o, 'user', 't1', {op: 'create', kind: 'todo', title: 'Linked', goal_id: g}),
      life(o, 'user', 'ga', {op: 'update', kind: 'goal', id: g, status: 'archived'}),
      life(o, 'user', 'u1', {op: 'update', kind: 'todo', id: t, goal_id: g, title: 'Still linked'}),
      life(o, 'user', 't2', {op: 'create', kind: 'todo', title: 'New', goal_id: g}),
      life(o, 'user', 'i2', {op: 'create', kind: 'idea', title: 'New idea', goal_id: g}),
    ]})
  }
  {
    const o = mk('d1')
    const i = id('i1'), g = id('g1')
    cases.push({name: 'convert: a fresh conversion reports created; a model convert must match the idea version, a user convert ignores it; converting again returns the existing row without created and without a version check; an archived idea cannot be freshly converted', ops: [
      life(o, 'user', 'g1', {op: 'create', kind: 'goal', title: 'Goal'}),
      life(o, 'user', 'i1', {op: 'create', kind: 'idea', title: 'Write a blog', note: 'about ledgers', importance: 'high', goal_id: g}),
      life(o, 'model', 'c-stale', {op: 'convert', id: i, target: 'todo', expected_version: 2}),
      life(o, 'model', 'c1', {op: 'convert', id: i, target: 'todo', expected_version: 1}),
      life(o, 'model', 'c2', {op: 'convert', id: i, target: 'todo', expected_version: 99}),
      life(o, 'user', 'iv', {op: 'update', kind: 'idea', id: i, title: 'Write a blog post'}),
      life(o, 'user', 'c3', {op: 'convert', id: i, target: 'goal', expected_version: 1}),
      life(o, 'user', 'c4', {op: 'convert', id: i, target: 'idea', expected_version: 1}),
      life(o, 'user', 'c5', {op: 'convert', id: 'missing', target: 'todo', expected_version: 1}),
      life(o, 'user', 'ia', {op: 'update', kind: 'idea', id: i, status: 'archived'}),
      life(o, 'user', 'c6', {op: 'convert', id: i, target: 'todo', expected_version: 1}),
      life(o, 'user', 'i2', {op: 'create', kind: 'idea', title: 'Archived idea'}),
      life(o, 'user', 'i2a', {op: 'update', kind: 'idea', id: id('i2'), status: 'archived'}),
      life(o, 'user', 'c7', {op: 'convert', id: id('i2'), target: 'todo', expected_version: 1}),
    ]})
  }
  {
    const o = mk('d1')
    const t = id('t1'), g = id('g1')
    cases.push({name: 'undo_create: the request version is ignored; the row must be at version 1 now and a goal must have no links', ops: [
      life(o, 'user', 't1', {op: 'create', kind: 'todo', title: 'Undo me'}),
      life(o, 'user', 't2', {op: 'create', kind: 'todo', title: 'Edited'}),
      life(o, 'user', 'e2', {op: 'update', kind: 'todo', id: id('t2'), title: 'Edited once'}),
      life(o, 'user', 'x2', {op: 'undo_create', kind: 'todo', id: id('t2'), expected_version: 1}),
      life(o, 'model', 'x1', {op: 'undo_create', id: t, expected_version: 7}),
      life(o, 'user', 'g1', {op: 'create', kind: 'goal', title: 'Goal'}),
      life(o, 'user', 'i1', {op: 'create', kind: 'idea', title: 'Linked idea', goal_id: g}),
      life(o, 'user', 'xg', {op: 'undo_create', kind: 'goal', id: g, expected_version: 1}),
      life(o, 'user', 'xi', {op: 'undo_create', kind: 'idea', id: id('i1'), expected_version: 1}),
      life(o, 'user', 'xm', {op: 'undo_create', kind: 'todo', id: t, expected_version: 1}),
      life(o, 'user', 'g2', {op: 'create', kind: 'goal', title: 'Lonely goal'}),
      life(o, 'user', 'xg2', {op: 'undo_create', kind: 'goal', id: id('g2')}),
    ]})
  }
  {
    const o = mk('d1')
    cases.push({name: 'profile: users skip expected_version; others must match; version is current + 1', ops: [
      life(o, 'user', 'p1', {op: 'profile', about: '  I run. ', expected_version: 7}),
      life(o, 'model', 'p2', {op: 'profile', about: 'stale', expected_version: 0}),
      life(o, 'model', 'p3', {op: 'profile', about: 'Runner', expected_version: 1}),
      life(o, 'user', 'p4', {op: 'profile', about: 'Runner and reader'}),
      life(o, 'user', 'p5', {op: 'profile', expected_version: 3}),
      life(o, 'user', 'p6', {op: 'profile', about: 5, expected_version: 3}),
      life(o, 'user', 'p7', {op: 'profile', about: 'x'.repeat(5001)}),
      life(o, 'system', 'p8', {op: 'profile', about: ''}),
    ]})
  }
  {
    const o = mk('d1')
    const goals = Array.from({length: 200}, (_, k) => ({id: `g${k}`, version: 1, status: 'active'}))
    cases.push({name: 'store capacity: a 201st goal is refused', ops: [
      o('system', 'import', {life: {state: {todos: [], ideas: [], goals, profile: {about: '', version: 0}}, receipts: {}}}),
      life(o, 'user', 'one-more', {op: 'create', kind: 'goal', title: 'Too many'}),
      life(o, 'user', 'todo-ok', {op: 'create', kind: 'todo', title: 'Fine', goal_id: 'g199'}),
    ]})
  }
  {
    const o = mk('d1')
    const row = (kindFields, extra) => ({version: 1, title: 't', note: '', created_at: at(0), updated_at: at(0), ...kindFields, ...extra})
    cases.push({name: 'convert matches an existing row by news_source.article_id and copies provenance fields on a fresh conversion; Dart null == null quirk: an idea whose news_source lacks article_id matches any target row without one', ops: [
      o('system', 'import', {life: {state: {
        todos: [
          row({status: 'open', due: null, goal_id: null, idea_id: null}, {id: 'todo-news', news_source: {article_id: 'a1', title: 'News'}}),
          row({status: 'open', due: null, goal_id: null, idea_id: null}, {id: 'todo-plain'}),
        ],
        ideas: [
          row({status: 'active', goal_id: null}, {id: 'idea-news', news_source: {article_id: 'a1'}}),
          row({status: 'active', goal_id: null}, {id: 'idea-prov', title: 'Prov', note: 'n', provenance_refs: ['m1'], sources: [{kind: 'chat', id: 'c1'}], news_source: {article_id: 'a2'}}),
          row({status: 'active', goal_id: null}, {id: 'idea-no-article', news_source: {}}),
        ],
        goals: [], profile: {about: '', version: 0}}, receipts: {}}}),
      life(o, 'user', 'cn', {op: 'convert', id: 'idea-news', target: 'todo', expected_version: 1}),
      life(o, 'user', 'cp', {op: 'convert', id: 'idea-prov', target: 'goal', expected_version: 1}),
      life(o, 'user', 'cq', {op: 'convert', id: 'idea-no-article', target: 'goal', expected_version: 1}),
      life(o, 'user', 'cr', {op: 'convert', id: 'idea-no-article', target: 'todo', expected_version: 1}),
    ]})
  }
  file('life', '§5.5 life.apply {request, input}. A request already in life_receipts is a no-op when fingerprint(input) matches the stored hash and is refused otherwise. Otherwise input is reduced exactly as reduceLife in clients/flutter/lib/personal/life_reducer.dart, with the §5.5 deltas: created_at/updated_at come from the op\'s at; new ids are lifeId(request); update, profile and convert skip expected_version when by=user; update and profile always set version = current + 1; undo_create ignores the request version and requires the row to be at version 1 now (and a goal to have no linked todos/ideas); convert of an already converted idea returns the existing row without created; there is no inner receipts object. A fresh convert reports created: true. Title trimming uses the §2 whitespace set. Any refusal adds one to dropped and leaves life and life_receipts unchanged. Expected states follow the Dart reducer and were checked against its source by hand.', cases)
}

// ---------------- diary ----------------
{
  const cases = []
  const w = (o, day, text, extra = {}) => o('model', 'diary.write', {day, text, sources: ['local:chat:c1:1'], generated_at: '2026-12-02T07:00:00Z', ...extra})
  {
    const p = mk('phone'), t = mk('tablet')
    const a = w(p, '2026-12-01', 'Phone wrote this', {mood: 'calm'})
    const b = w(t, '2026-12-01', 'Tablet wrote this')
    cases.push({name: 'two writes for one day: first wins; a drop naming the losing write is refused; a drop naming the winner removes it without closing the day', ops: [
      a, b,
      t('system', 'diary.drop', {day: '2026-12-01', write: b.id}),
      p('system', 'diary.drop', {day: '2026-12-01', write: a.id}),
      w(t, '2026-12-01', 'Rewritten after drop'),
    ]})
  }
  {
    const o = mk('d1')
    const a = w(o, '2026-11-30', 'To be deleted')
    cases.push({name: 'delete removes the entry and closes the day; deleting an empty day only closes it; closed days refuse writes', ops: [
      a,
      o('user', 'diary.delete', {day: '2026-11-30'}),
      w(o, '2026-11-30', 'Again'),
      o('user', 'diary.delete', {day: '2026-11-29'}),
      w(o, '2026-11-29', 'Never'),
      o('user', 'diary.delete', {day: '2026-11-30'}),
      o('system', 'diary.drop', {day: '2026-11-28', write: 'd1:1'}),
    ]})
  }
  {
    const o = mk('d1')
    cases.push({name: 'invalid diary bodies are dropped', ops: [
      w(o, '2026-02-30', 'bad day'),
      w(o, '2026-12-01', 5),
      w(o, '2026-12-01', 't', {generated_at: 'yesterday'}),
      o('model', 'diary.write', {day: '2026-12-01', text: 't', sources: ['s']}),
      w(o, '2026-12-01', 't', {mood: null}),
      w(o, '2026-12-01', 't', {sources: [1]}),
      w(o, '2026-12-01', 't', {extra: true}),
      o('user', 'diary.delete', {day: '2026-12-01', extra: 1}),
      o('system', 'diary.drop', {day: '2026-12-01'}),
      w(o, '2026-12-01', '', {sources: []}),
    ]})
  }
  file('diary', '§5.6 diary. diary.write (by model) is refused when the day is closed or already has an entry (first write wins); otherwise it stores {id: "diary:<day>", day, text, mood?, sources, generated_at, op}. diary.delete (by user) removes the day\'s entry if any and always adds the day to closed. diary.drop (by system) removes the entry only when its op equals body.write and is refused otherwise; it does not close the day. Expected states were generated by the reference implementation and checked by hand.', cases)
}

// ---------------- import ----------------
{
  const cases = []
  const mem = (id, extra = {}) => ({id, kind: 'fact', origin: 'stated', written_by: 'user', deleted: null, content: {text: id}, evidence: [], hashes: [], valid_until: null, created_at: '2026-01-01T00:00:00Z', updated_at: '2026-01-02T00:00:00Z', ...extra})
  const lifeState = {todos: [{id: 'old-todo', version: 3, title: 'Old', note: '', created_at: '2026-01-01T00:00:00.000Z', updated_at: '2026-01-03T00:00:00.000Z', status: 'open', due: null, goal_id: null, idea_id: null}], ideas: [], goals: [], profile: {about: 'Old about', version: 2}}
    // Old data: sha256 of the hand-written canonical text {"kind":"todo","op":"create","title":"Old"}
  // (computed with shasum, not with the implementation).
  const lifeReceipts = {'old-request': {hash: '0953cd1cde716458bab74005f50e72d7ba175e8d89a0f108841b757b4ee9c0d5', result: {id: 'old-todo', version: 1}}}
  {
    const o = mk('d1')
    const imp = o('system', 'import', {
      memory: [
        mem('persona:bio'),
        mem('old-model', {origin: 'inferred', written_by: 'model', evidence: [{ref: 'local:chat:c0:1', quote: 'old quote'}], hashes: [S2], op: 'legacy'}),
        mem('old-forgotten', {written_by: 'user', deleted: 'user', content: {}, evidence: [], hashes: [S1, S3].sort()}),
        mem('old-retired', {written_by: 'model', origin: 'inferred', deleted: 'system', content: {}, evidence: [], hashes: []}),
      ],
      life: {state: lifeState, receipts: lifeReceipts},
      diary: {entries: [{id: 'legacy-diary-1', day: '2026-11-01', text: 'Old diary', sources: ['m1'], generated_at: '2026-11-02T00:00:00Z'}], closed: {'2026-10-31': true}},
    })
    cases.push({name: 'import fills an empty ledger and later ops build on it', ops: [
      imp,
      o('model', 'entry.put', put('old-model', 'fact', 'inferred', {text: 'updated'}, [], {base: imp.id})),
      o('model', 'entry.put', put('k:new', 'fact', 'inferred', {text: 'blocked'}, [{hash: S1}])),
      o('user', 'life.apply', {request: 'old-request', input: {op: 'create', kind: 'todo', title: 'Old'}}),
      o('model', 'life.apply', {request: 'u1', input: {op: 'update', kind: 'todo', id: 'old-todo', expected_version: 3, status: 'done'}}),
      o('model', 'life.apply', {request: 'p1', input: {op: 'profile', about: 'New about', expected_version: 2}}),
      o('system', 'diary.drop', {day: '2026-11-01', write: imp.id}),
      o('model', 'diary.write', {day: '2026-10-31', text: 'closed', sources: [], generated_at: '2026-11-02T00:00:00Z'}),
    ]})
  }
  {
    const o = mk('d1')
    cases.push({name: 'import conflicts refuse the whole import', ops: [
      o('user', 'entry.put', put('e1', 'fact', 'stated', {text: 'x'}, [])),
      o('system', 'import', {memory: [mem('e1')]}),
      o('system', 'import', {memory: [mem('a'), mem('a')]}),
      o('user', 'life.apply', {request: 'r1', input: {op: 'profile', about: 'hi'}}),
      o('system', 'import', {memory: [mem('fresh')], life: {state: lifeState, receipts: {}}}),
      o('model', 'diary.write', {day: '2026-11-01', text: 't', sources: [], generated_at: '2026-11-02T00:00:00Z'}),
      o('system', 'import', {diary: {entries: [{id: 'x', day: '2026-11-01', text: 'dup', sources: []}], closed: {}}}),
      o('user', 'diary.delete', {day: '2026-11-02'}),
      o('system', 'import', {diary: {entries: [], closed: {'2026-11-02': true}}}),
      o('system', 'import', {diary: {entries: [{id: 'y', day: '2026-11-05', text: 'x', sources: []}], closed: {'2026-11-05': true}}}),
      o('system', 'import', {memory: [mem('fresh2')], diary: {entries: [{id: 'z', day: '2026-11-06', text: 'z', sources: []}], closed: {}}}),
    ]})
  }
  {
    const o = mk('d1')
    cases.push({name: 'invalid import bodies are dropped', ops: [
      o('system', 'import', {}),
      o('system', 'import', {memory: [mem('a', {hashes: [S2, S1].sort().reverse()})]}),
      o('system', 'import', {memory: [mem('a', {deleted: 'user', content: {text: 'still here'}})]}),
      o('system', 'import', {memory: [mem('a', {evidence: [{quote: 'only quote'}]})]}),
      o('system', 'import', {memory: [mem('a', {extra: 1})]}),
      o('system', 'import', {life: {state: {...lifeState, receipts: {}}, receipts: {}}}),
      o('system', 'import', {life: {state: lifeState}}),
      o('system', 'import', {diary: {entries: [], closed: ['2026-11-01']}}),
      o('system', 'import', {other: []}),
      o('system', 'import', {memory: [mem('a', {evidence: [{ref: 'r', hash: S1}], hashes: []})]}),
      o('system', 'import', {life: {state: {...lifeState, todos: [{id: '', version: 1}]}, receipts: {}}}),
      o('system', 'import', {life: {state: {...lifeState, todos: [{id: 't', version: 0}]}, receipts: {}}}),
      o('system', 'import', {life: {state: {...lifeState, profile: {about: '', version: -1}}, receipts: {}}}),
    ]})
  }
  {
    const o = mk('d1')
    cases.push({name: 'a live imported entry whose evidence hash is missing from hashes is refused, so its source cannot slip past a later forget', ops: [
      o('system', 'import', {memory: [mem('legacy', {written_by: 'model', origin: 'inferred', evidence: [{ref: 'r', hash: S1}], hashes: []})]}),
      o('model', 'entry.put', put('k:other', 'fact', 'inferred', {text: 'x'}, [{ref: 'r2', hash: S1}])),
    ]})
  }
  {
    const o = mk('d1')
    const top = 9007199254740991
    cases.push({name: 'a life row at version 2^53-1 cannot be updated: the next version is out of range, so the op is refused with no receipt', ops: [
      o('system', 'import', {life: {state: {...lifeState, todos: [{...lifeState.todos[0], version: top}], profile: {about: '', version: top}}, receipts: {}}}),
      o('user', 'life.apply', {request: 'u-top', input: {op: 'update', kind: 'todo', id: 'old-todo', title: 'New title'}}),
      o('user', 'life.apply', {request: 'p-top', input: {op: 'profile', about: 'New about'}}),
    ]})
  }
  file('import', '§5.7 import (by system) {memory?, life?, diary?}; the reference also refuses an empty body. memory: full §4 entries (op optional and always replaced by the import op id), ids distinct and not yet in entries; hashes sorted, unique and containing every evidence hash; entries deleted by the user must already have content {} and evidence [], and their hashes enter forgotten. life: {state, receipts} with state exactly {todos, ideas, goals, profile}, rows with a non-empty string id and an integer version >= 1, profile exactly {about, version >= 0}; requires no todos/ideas/goals, profile version 0 and empty life_receipts. diary: {entries: [full entries], closed: {day: true}}; no imported day may already be an entry or closed, and imported entries and closed days must not overlap; imported diary entries keep their id and take op = the import op id. All-or-nothing. Expected states were generated by the reference implementation and checked by hand.', cases)
}

// ---------------- redaction ----------------
{
  const cases = []
  const strip = op => {
    const c = structuredClone(op)
    const r = p => { p.content = {}; p.evidence = p.evidence.map(({quote, ...rest}) => rest) }
    if (c.type === 'entry.put') r(c.body)
    return c
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1, quote: '我喜欢绿茶'}]))
    const b = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '非常喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1, quote: '我喜欢绿茶'}], {base: a.id}))
    const c = o('model', 'extract.commit', {sources: [{ref: 'local:chat:c2:1', hash: S2}], puts: [
      put(K_TEA, 'preference', 'stated', {text: '最爱绿茶'}, [{ref: 'local:chat:c2:1', quote: '绿茶是我的最爱'}], {base: b.id}),
      put(K_CITY, 'fact', 'stated', {text: '住在杭州'}, [{ref: 'local:chat:c2:1', quote: '我住在杭州'}]),
    ]})
    const stale = o('model', 'entry.put', put(K_TEA, 'preference', 'stated', {text: '过期的写入'}, [{ref: 'local:chat:c3:1', hash: S3, quote: '过期'}], {base: a.id}))
    const f = o('user', 'entry.forget', {entry: K_TEA})
    const ops = [a, b, c, stale, f]
    const red = [strip(a), strip(b), structuredClone(c), strip(stale), f]
    red[2].body.puts[0] = {...red[2].body.puts[0], content: {}, evidence: [{ref: 'local:chat:c2:1'}]}
    cases.push({name: 'forget erases text from earlier puts and commit puts; replay is identical (row 8 vs 9 no longer distinguishable but forget overwrites both)', ops, redacted_ops: red})
  }
  {
    const o = mk('d1')
    const a = o('user', 'entry.put', put('d1:1', 'fact', 'stated', {text: '电话 123'}, []))
    const f = o('user', 'entry.forget', {entry: 'd1:1'})
    const u = o('user', 'entry.put', put('d1:1', 'fact', 'stated', {text: '电话 456'}, []))
    cases.push({name: 'forget then re-remember: the redaction made at forget time leaves the later state unchanged', ops: [a, f, u], redacted_ops: [strip(a), f, u]})
  }
  {
    const o = mk('d1')
    const imp = o('system', 'import', {memory: [{id: 'legacy-1', kind: 'fact', origin: 'stated', written_by: 'user', deleted: null, content: {text: 'secret'}, evidence: [{ref: 'r', quote: 'secret quote'}], hashes: [S4], valid_until: null, created_at: '2026-01-01T00:00:00Z', updated_at: '2026-01-01T00:00:00Z'}]})
    const f = o('user', 'entry.forget', {entry: 'legacy-1'})
    const red = structuredClone(imp)
    red.body.memory[0].content = {}
    red.body.memory[0].evidence = [{ref: 'r'}]
    cases.push({name: 'forgetting an imported entry erases its text inside the import op', ops: [imp, f], redacted_ops: [red, f]})
  }
  {
    const o = mk('d1')
    const imp = o('system', 'import', {diary: {entries: [{id: 'legacy-d', day: '2026-11-01', text: 'old secret', sources: []}], closed: {}}})
    const w1 = o('model', 'diary.write', {day: '2026-11-02', text: 'secret day', sources: ['m'], generated_at: '2026-11-03T00:00:00Z'})
    const w2 = o('model', 'diary.write', {day: '2026-11-02', text: 'losing write', sources: ['m'], generated_at: '2026-11-03T00:00:00Z'})
    const d1 = o('user', 'diary.delete', {day: '2026-11-01'})
    const d2 = o('user', 'diary.delete', {day: '2026-11-02'})
    const r = [structuredClone(imp), structuredClone(w1), structuredClone(w2), d1, d2]
    r[0].body.diary.entries[0].text = ''
    r[1].body.text = ''
    r[2].body.text = ''
    cases.push({name: 'deleting a diary day erases text in that day\'s writes and imported entry', ops: [imp, w1, w2, d1, d2], redacted_ops: r})
  }
  {
    const o = mk('d1')
    const a = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1, quote: '我喜欢绿茶'}]))
    const b = o('model', 'entry.put', put(K_TEA, 'preference', 'inferred', {text: '喜欢绿茶'}, [{ref: 'local:chat:c1:1', hash: S1, quote: '我真的喜欢绿茶'}], {base: a.id}))
    const f = o('user', 'entry.forget', {entry: K_TEA})
    cases.push({name: 'two puts differing only in quote (row 9 before redaction, row 8 after) then forget: both lose their text and the state is the same', ops: [a, b, f], redacted_ops: [strip(a), strip(b), f]})
  }
  {
    const o = mk('d1')
    const bad = o('user', 'diary.write', {day: '2026-11-03', text: 'written by the wrong by', sources: [], generated_at: '2026-11-04T00:00:00Z'})
    const good = o('model', 'diary.write', {day: '2026-11-03', text: 'real diary', sources: [], generated_at: '2026-11-04T00:00:00Z'})
    const del = o('user', 'diary.delete', {day: '2026-11-03'})
    const r = [bad, structuredClone(good), del]
    r[1].body.text = ''
    cases.push({name: 'an invalid diary.write (by user) before a delete is left byte-identical; the valid one is blanked', ops: [bad, good, del], redacted_ops: r})
  }
  {
    const o = mk('d1')
    const a = o('user', 'entry.put', put('d1:1', 'fact', 'stated', {text: 'first period'}, [{ref: 'r1', quote: 'q1'}]))
    const f1 = o('user', 'entry.forget', {entry: 'd1:1'})
    const u = o('user', 'entry.put', put('d1:1', 'fact', 'stated', {text: 'second period'}, [{ref: 'r2', quote: 'q2'}]))
    const f2 = o('user', 'entry.forget', {entry: 'd1:1'})
    const m = o('model', 'entry.put', put('d1:1', 'fact', 'stated', {text: 'after, refused by row 5'}, [{ref: 'r3', quote: 'q3'}], {base: f2.id}))
    const v = o('user', 'entry.put', put('d1:1', 'fact', 'stated', {text: 'third period, still live'}, [{ref: 'r4', quote: 'q4'}]))
    cases.push({name: 'forget, re-remember, forget again: one redact() call clears both periods; puts after the last forget stay intact', ops: [a, f1, u, f2, m, v], redacted_ops: [strip(a), f1, strip(u), f2, m, v]})
  }
  {
    const o = mk('d1')
    const a = o('user', 'entry.put', put('x', 'fact', 'stated', {text: 'keep me'}, []))
    const y = o('user', 'entry.put', put('y', 'fact', 'stated', {text: 'y'}, []))
    const dupForget = {...o('user', 'entry.forget', {entry: 'x'}), id: y.id, n: y.n}
    const modelForget = o('model', 'entry.forget', {entry: 'x'})
    cases.push({name: 'a forget that replay skips (repeated id) or drops (wrong by) triggers no redaction', ops: [a, y, dupForget, modelForget], redacted_ops: [a, y, dupForget, modelForget]})
  }
  const wd = (o, day, text) => o('model', 'diary.write', {day, text, sources: ['m'], generated_at: '2026-11-20T00:00:00Z'})
  const blank = op => { const c = structuredClone(op); c.body.text = ''; return c }
  {
    const o = mk('d1')
    const w = wd(o, '2026-11-10', 'quotes a memory verbatim')
    const d = o('system', 'diary.drop', {day: '2026-11-10', write: w.id})
    cases.push({name: 'an accepted diary.drop blanks the write it names', ops: [w, d], redacted_ops: [blank(w), d]})
  }
  {
    const p = mk('phone'), t = mk('tablet')
    const w1 = wd(p, '2026-11-11', 'winner')
    const w2 = wd(t, '2026-11-11', 'loser quoting a memory')
    const d = t('system', 'diary.drop', {day: '2026-11-11', write: w2.id})
    cases.push({name: 'a diary.drop naming the write that lost first-writer-wins is refused by replay but still blanks that write; the winner stays', ops: [w1, w2, d], redacted_ops: [w1, blank(w2), d]})
  }
  {
    const o = mk('d1')
    const imp = o('system', 'import', {diary: {entries: [
      {id: 'legacy-a', day: '2026-11-12', text: 'imported prose to drop', sources: ['m']},
      {id: 'legacy-b', day: '2026-11-13', text: 'imported prose to keep', sources: ['m']},
    ], closed: {}}})
    const d = o('system', 'diary.drop', {day: '2026-11-12', write: imp.id})
    const r = structuredClone(imp)
    r.body.diary.entries[0].text = ''
    cases.push({name: 'a diary.drop naming an import blanks only that day\'s entry inside the import', ops: [imp, d], redacted_ops: [r, d]})
  }
  {
    const o = mk('d1')
    const w = wd(o, '2026-11-14', 'other day')
    const p = o('user', 'entry.put', put('e1', 'fact', 'stated', {text: 'not a diary'}, [{ref: 'r', quote: 'q'}]))
    const d1 = o('system', 'diary.drop', {day: '2026-11-15', write: w.id})
    const d2 = o('system', 'diary.drop', {day: '2026-11-14', write: p.id})
    cases.push({name: 'a diary.drop whose write names an op for a different day, or a non-diary op, blanks nothing', ops: [w, p, d1, d2], redacted_ops: [w, p, d1, d2]})
  }
  {
    const o = mk('d1')
    const w = wd(o, '2026-11-16', 'stays')
    const other = o('user', 'diary.delete', {day: '2026-11-01'})
    const dup = {...o('system', 'diary.drop', {day: '2026-11-16', write: w.id}), id: other.id, n: other.n}
    cases.push({name: 'a diary.drop with a repeated id is skipped by replay and triggers nothing', ops: [w, other, dup], redacted_ops: [w, other, dup]})
  }
  {
    const o = mk('d1')
    const w1 = wd(o, '2026-11-17', 'first, dropped')
    const d = o('system', 'diary.drop', {day: '2026-11-17', write: w1.id})
    const w2 = wd(o, '2026-11-17', 'second, live')
    cases.push({name: 'a write after the drop for the same day stays intact', ops: [w1, d, w2], redacted_ops: [blank(w1), d, w2]})
  }
  {
    const p = mk('phone'), t = mk('tablet')
    const d = t('system', 'diary.drop', {day: '2026-11-18', write: 'phone:1'})
    const w = wd(p, '2026-11-18', 'written after the drop that names it')
    cases.push({name: 'a diary.drop only reaches earlier ops: the write it names but that comes later stays intact (and live)', ops: [d, w], redacted_ops: [d, w]})
  }
  file('redaction', '§6 redaction. redact(ops) is a pure log -> log function: for every valid entry.forget, each earlier valid entry.put, extract.commit put and import memory item for that entry gets content {} and loses quote from every evidence item; for every valid diary.delete, each earlier valid diary.write and imported diary entry for that day gets text ""; for every valid diary.drop, the earlier valid op its write names gets that day\'s text blanked (a diary.write for the same day, or that day\'s entry inside an import), whether or not replay accepts the drop. Valid means §3 steps 1 and 5 (envelope, allowed by, body shape); invalid ops are left byte-identical. A forget, delete or drop triggers only as the first op with its id, since replay skips a repeated id. redact(ops) must equal redacted_ops exactly, both must replay to state, and redact is idempotent.', cases)
}

// ---------------- reserved-looking keys ----------------
{
  const o = mk('d1')
  const odd = ['__proto__', 'constructor', '2', '10']
  const content = text => ({text, ['__proto__']: {polluted: true}, constructor: 'c', 2: 'two', 10: 'ten'})
  const ops = [
    o('user', 'entry.put', put('__proto__', 'fact', 'stated', content('proto'), [])),
    o('user', 'entry.put', put('constructor', 'fact', 'stated', content('ctor'), [])),
    o('model', 'extract.commit', {sources: odd.map((ref, k) => ({ref, hash: [S1, S2, S3, S4][k]})), puts: [
      put('2', 'fact', 'inferred', content('two'), [{ref: '__proto__'}, {ref: '10'}]),
      put('10', 'fact', 'inferred', content('ten'), [{ref: 'constructor'}, {ref: '2'}]),
    ]}),
    ...odd.map(request => o('user', 'life.apply', {request, input: {op: 'create', kind: 'todo', title: `todo ${request}`}})),
    o('user', 'life.apply', {request: '__proto__', input: {op: 'create', kind: 'todo', title: 'todo __proto__'}}),
    o('user', 'entry.forget', {entry: '__proto__'}),
    o('user', 'entry.forget', {entry: '2'}),
    o('model', 'extract.commit', {sources: [{ref: '2', hash: S1}], puts: []}),
  ]
  file('keys', 'Keys that are special in some runtimes ("__proto__", "constructor") or look numeric ("2", "10") used as entry ids, source refs, life request ids and nested content keys. They are ordinary data: entries, receipts and life_receipts are keyed by them, nested content keeps them, and a repeated request or receipted ref still behaves as usual. Implementations must not let such keys reach object prototypes or reorder semantics. Expected states were generated by the reference implementation and checked by hand.', [{name: 'reserved-looking keys are plain data', ops}])
}
console.log('ok')
