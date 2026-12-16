import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {DatabaseSync} from 'node:sqlite'
import {initializeMemory, memoryOperation} from '../src/memory-substrate/store.js'
import {derivedResults, type DerivedSource} from '../src/personal-agent/derived-results.js'
import {derivedOpSchema} from '../src/ledger-v2/derived-log.js'
import {profileContract, timelineCardContract} from '../src/personal-agent/display-contract.js'
import {repoFile} from './support/repo-file.js'

// docs/specs/space-source-sync.md Phase 3 (D13): what the `derived` log carries is display text and cited ids only.

/** Shared with clients/flutter/test/sync/derived_log_test.dart. */
const derivedFixture = JSON.parse(readFileSync(repoFile('clients/flutter/test/sync/fixtures/derived-ops.json'), 'utf8')) as {from: string, ops: Record<string, unknown>[], later: Record<string, unknown>[]}

const hasQuote = (value: unknown): boolean => Array.isArray(value) ? value.some(hasQuote) :
  value !== null && typeof value === 'object' ? Object.entries(value).some(([key, item]) => key === 'quote' || hasQuote(item)) : false

test('the shared fixture holds one op of each kind, each valid, authored by its publisher, with no quote', () => {
  assert.deepEqual(derivedFixture.ops.map(op => op.type).sort(), ['derived.card.delete', 'derived.card.set', 'derived.profile.set', 'derived.timeline.set'])
  for (const op of derivedFixture.ops) {
    assert.ok(derivedOpSchema.safeParse(op).success, `${String(op.type)} meets the op shape`)
    assert.equal(op.publisher, derivedFixture.from)
  }
  assert.equal(hasQuote(derivedFixture.ops), false)
  // Applied after `ops`: the publisher's profile is cleared.
  assert.deepEqual(derivedFixture.later.map(op => op.type), ['derived.profile.clear'])
  for (const op of derivedFixture.later) assert.ok(derivedOpSchema.safeParse(op).success && op.publisher === derivedFixture.from)
  const card = derivedFixture.ops.find(op => op.type === 'derived.card.set')!
  assert.ok(timelineCardContract.safeParse(card.card).success, 'a card is a display-contract card')
  assert.match(JSON.stringify(card.card), /\{user\}/u)
  const profile = derivedFixture.ops.find(op => op.type === 'derived.profile.set')!
  assert.ok(profileContract.safeParse(profile.profile).success, 'a profile is a display-contract profile')
})

test('an op with a quote is not a valid derived op', () => {
  const card = structuredClone(derivedFixture.ops.find(op => op.type === 'derived.card.set')!) as {card: {facts: Record<string, unknown>[], people?: Record<string, unknown>[]}}
  card.card.facts[0]!.quote = '明天下午和小林去看房'
  assert.equal(derivedOpSchema.safeParse(card).success, false)
  const person = structuredClone(derivedFixture.ops.find(op => op.type === 'derived.card.set')!) as typeof card
  person.card.people = [{name: '小林', quote: '明天下午和小林去看房'}]
  assert.equal(derivedOpSchema.safeParse(person).success, false)
})

const time = {kind: 'event', anchor_date: '2026-12-11', anchor_basis: 'scheduled', occurred_on: null, started_on: null, due_on: null, scheduled_on: '2026-12-11', last_reported_on: '2026-12-10', evidence_from: '2026-12-10', evidence_to: '2026-12-10', as_of: '2026-12-10'}
const storedCard = (id: string, refs: string[], extra: Record<string, unknown> = {}) => ({id, version: 'v', artifact_scope: 'local', policy_revision: 1, sources: [], sources_checking: false, sources_available: true, historical: false,
  kind: 'deadline', category: '装修', status_label: '明天', title: '{user}明天要去看房', refs,
  facts: [{text: '{user}约了小林看房。', label: '约定', tone: 'neutral', quote: '明天下午和小林去看房', ref: refs[0]}],
  why_now: '就在明天。', next_steps: [], uncertainty: '', people: [{name: '小林', quote: '明天下午和小林去看房', ref: refs[0]}], actions: [], time, observed_at: '2026-12-10T07:00:00.000Z', ...extra})
const draft = {about: {text: '{user}在筹备搬家。', refs: [{entry_id: 'ev-phone', version: 1}]},
  work: [{id: 'w_1', title: '装机评审', text: '负责装机评审。', added_at: '2026-12-09T08:00:00.000Z', refs: [{entry_id: 'ev-phone', version: 1}, {entry_id: 'ev-file', version: 1}]}],
  interests: [{id: 'i_1', label: '看房', detail: '常去看房。', text: '看房：常去看房。', refs: [{entry_id: 'ev-feishu', version: 1}]}],
  keywords: [{text: '搬家', refs: [{entry_id: 'ev-phone', version: 1}]}]}
const source = (over: Partial<DerivedSource> = {}): DerivedSource => ({
  timeline: () => ({opening: '{user}明天有两件事。', cards: [storedCard('c1', ['ev-phone', 'ev-feishu', 'memory:m1']), storedCard('legacy', ['ev-phone'], {time: undefined})]}),
  profile: () => draft,
  localDate: () => '2026-12-10',
  refs: async () => ({phone: {'ev-phone': 'local:chat:c1:2026-12-10T07:00:00.000Z'}, feishu: {'ev-feishu': 'om_1'}}),
  ...over,
})

test('derivedResults publishes contract cards without quotes, with phone, Feishu and foreign refs, and keeps {user}', async () => {
  const results = await derivedResults(source())
  assert.ok(results)
  assert.deepEqual(results.cards.map(card => card.card_id), ['c1'], 'a stored card the contract rejects is left out')
  const [card] = results.cards
  assert.deepEqual({refs: card!.refs, feishu_refs: card!.feishu_refs, foreign_refs: card!.foreign_refs}, {refs: ['local:chat:c1:2026-12-10T07:00:00.000Z'], feishu_refs: ['om_1'], foreign_refs: 1})
  assert.equal(hasQuote(results), false)
  assert.ok(timelineCardContract.safeParse(card!.card).success)
  assert.deepEqual(Object.keys(card!.card).filter(key => ['id', 'refs', 'version', 'sources', 'artifact_scope', 'sources_checking'].includes(key)), [], 'host fields stay home')
  assert.equal(card!.card.title, '{user}明天要去看房')
  assert.deepEqual(results.timeline, {local_date: '2026-12-10', opening: '{user}明天有两件事。', card_ids: ['c1']})
  const profile = results.profile
  assert.ok(profile && profile !== 'cleared' && profileContract.safeParse(profile).success)
  assert.equal(profile.about, '{user}在筹备搬家。')
  assert.deepEqual(profile.work[0]!.refs, ['local:chat:c1:2026-12-10T07:00:00.000Z'])
  assert.deepEqual(profile.interests[0]!.refs, [], 'Feishu and other ids are not phone evidence')
  assert.deepEqual(profile.interests[0]!.feishu_refs, ['om_1'], 'a profile entry cites Feishu messages as a card does')
  assert.deepEqual(profile.work[0]!.feishu_refs, [])
  assert.match(profile.keywords[0]!.id, /^k_/u, 'an entry without an id gets the shared derived one')
})

test('derivedResults says nothing while the Timeline is not read, and null on any failure', async () => {
  assert.equal(await derivedResults(source({timeline: () => null})), null)
  assert.equal(await derivedResults(source({refs: async () => { throw Error('STORE_READ_FAILED') }})), null)
  assert.equal(await derivedResults(source({profile: () => { throw Error('boom') }})), null)
  const unknown = await derivedResults(source({profile: () => null}))
  assert.equal(unknown?.profile, null, 'an unknown draft: nothing said about the profile')
  assert.equal((await derivedResults(source({profile: () => 'empty'})))?.profile, 'cleared', 'a confirmed empty draft clears it')
  assert.equal((await derivedResults(source({profile: () => ({about: null, work: [], interests: [], keywords: []})})))?.profile, 'cleared', 'so does a loaded draft with no entries')
})

test('space_source_refs: phone evidence by its own id, Feishu by message id, anything else left out', () => {
  const db = new DatabaseSync(':memory:')
  initializeMemory(db)
  const prefix = 'personal:fixture:', consumer = 'desktop-model', now = new Date().toISOString()
  try {
    const apply = (op: string, input: unknown) => memoryOperation(db, 'space_source_inputs', {prefix, space: 'space', sender: 'phone', provider: '', consumer, items: [{op_id: op, input}]}) as {result?: {evidence_id?: string}, error?: string}[]
    apply('grant', {kind: 'grant', source_id: 'chat-1', revision: 1, allow_upload: true, allow_processing: true})
    const phone = apply('fact', {kind: 'source_fact', source_id: 'chat-1', grant_revision: 1, resource_id: 'local:chat:c1:1', source_version: 'v1', source_kind: 'im', group: 'chat:c1', text: 'hi', relation: 'self', occurred_at: now})[0]!.result!.evidence_id!
    const im = {source_kind: 'im', raw_text: 'hello', observed_at: now, recorded_at: now, trust: 'untrusted_external'}
    memoryOperation(db, 'append_evidence', {...im, id: prefix + 'e:feishu', source_id: prefix + 'feishu', locator: 'feishu-locator', hash: 'h1', source_metadata: {sender_id: 'ou_1', recipient_id: 'self', account_id: 'acc', provider: 'feishu', message_id: 'om_9', chat_id: 'oc_1'}})
    memoryOperation(db, 'append_evidence', {...im, id: prefix + 'e:other', source_id: prefix + 'other', locator: 'x', hash: 'h2', source_metadata: {sender_id: 'p', recipient_id: 'self', account_id: 'acc'}})
    const refs = memoryOperation(db, 'space_source_refs', {source_prefix: prefix, ids: [phone, prefix + 'e:feishu', prefix + 'e:other', 'memory:m1', 'personal:another:e:x', prefix + 'e:missing']})
    assert.deepEqual(refs, {phone: {[phone]: 'local:chat:c1:1'}, feishu: {[prefix + 'e:feishu']: 'om_9'}})
  } finally {
    db.close()
  }
})
