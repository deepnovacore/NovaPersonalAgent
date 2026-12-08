/** Self-test fixtures for timeline-profile.mjs: a deterministic local model stub and a synthetic data root. No network, no personal data. */
import {join} from 'node:path'
import {pathToFileURL} from 'node:url'
import {createHash} from 'node:crypto'

export const SYNTHETIC = {userId: 'synthetic-tp-live', fingerprint: 'synthetic-tp-extraction', model: 'synthetic-stub'}
const prefix = 'personal:' + createHash('sha256').update(SYNTHETIC.userId).digest('hex') + ':'

/** Answers by the requested JSON schema; cites only keys present in the prompt and quotes their text verbatim. */
function reply(request) {
  const keys = Object.keys(request.jsonSchema?.properties ?? {}), prompt = JSON.parse(request.prompt)
  const original = prompt.original ? JSON.parse(prompt.original) : prompt
  const entries = original.inputs ?? original.entries ?? original.messages ?? []
  const ids = entries.map(entry => entry.key ?? entry.id)
  const has = key => keys.includes(key)
  // Builds differ in schema shape; answer only with fields the requested schema declares (strict schemas reject extras).
  const itemFields = key => Object.keys(request.jsonSchema?.properties?.[key]?.items?.properties ?? {})
  if (has('topics')) return {topics: [{title: 'Synthetic orchid exhibit', refs: ids}]}
  if (has('new_groups')) return {attach: [], new_groups: original.topics.map(topic => ({members: [topic.id]}))}
  if (has('cards')) {
    if (original.cards) return {cards: original.cards}
    const first = entries[0], companion = itemFields('cards').includes('question')
    return {cards: first ? [{temporal: {kind: 'event', dates: []}, kind: 'progress', status_label: '已确认', people: [], category: '合成展览', title: '合成兰花展布置已确认',
      why_now: '展览布置方案已有明确结论。', facts: [{label: '布置', tone: 'positive', text: '布置方案已确认。', quote: first.text.slice(0, 12), ref: first.key}],
      next_steps: [], uncertainty: '灯光是否还要调整未定。', actions: [{label: '讨论布置', kind: 'discuss'}], refs: [first.key],
      ...(companion ? {question: {text: '灯光还要再调整吗？', options: [{label: '要调整'}, {label: '不用了'}]}} : {})}] : [],
      ...(has('opening') ? {opening: '合成兰花展的布置这周有了结论。'} : {})}
  }
  if (has('observations')) {
    const observations = ids.length >= 2 ? [{kind: 'work', relevance: 'ongoing_work', text: '你在筹备合成兰花展。', refs: [ids[0]]}, {kind: 'style', relevance: 'repeated_pattern', text: '你习惯提前确认安排。', refs: [ids[0], ids[1]]}] : []
    if (!has('candidates')) return {observations}
    // The same work and keyword every batch (so later batches exercise dedup) plus one interest only the first batch proposes.
    const known = original.existing?.work?.length ?? 0
    return {observations, candidates: ids.length ? {work: [{title: '合成兰花展', text: '你在筹备合成兰花展的布置。', refs: [ids[0]]}],
      interests: known ? [] : [{label: '展览布置', detail: '你反复关注展台与灯光安排。', refs: ids.slice(0, 2)}], keywords: [{text: '兰花展', refs: [ids[0]]}]} : {work: [], interests: [], keywords: []}}
  }
  if (has('about') && itemFields('interests').includes('label')) {
    // Compaction: keep every stored entry by its own id, add nothing new.
    const stored = original.stored ?? {work: [], interests: [], keywords: []}
    return {about: {text: '你在筹备一场合成兰花展，习惯提前确认布置。', refs: ids.slice(0, 2)},
      work: stored.work.map(item => ({title: item.title, text: item.text, refs: [], from: [item.id]})),
      interests: stored.interests.map(item => ({label: item.label, detail: item.detail, refs: [], from: [item.id]})),
      keywords: stored.keywords.map(item => ({text: item.text, refs: [], from: [item.id]}))}
  }
  if (has('facts')) return {facts: ids.slice(0, 2).map(id => ({text: '【事】筹备合成兰花展', refs: [id]}))}
  if (has('sources')) return {sources: ids.map(id => ({id, relevance: 'ongoing_work'}))}
  const narrative = {about: {paragraphs: [{text: '你在筹备一场合成兰花展，习惯提前确认布置。', refs: ids.slice(0, 2)}]}, work: [{title: '合成兰花展', text: '你负责筹备合成兰花展的布置。', refs: ids.slice(0, 2)}],
    interests: [{text: '展览布置', refs: ids.slice(0, 2)}], keywords: [{text: '兰花展', refs: ids.slice(0, 2)}]}
  if (has('review_notes') && !has('profile')) return {review_notes: []}
  if (has('profile')) return {profile: original.profile ?? narrative, review_notes: []}
  if (has('about')) return narrative
  if (has('claims')) return {claims: original.claims.map(claim => ({id: claim.id, assessment: '合成原文支持。', verdict: 'supported'}))}
  throw Object.assign(Error('stub_unhandled_schema'), {code: 'stub_unhandled_schema'})
}

export async function createTestModels({onUsage}) {
  const gateway = {
    async *stream() { throw Error('stream unsupported') },
    async complete(request) {
      const text = JSON.stringify(reply(request))
      onUsage({inputTokens: Math.ceil(request.prompt.length / 4), outputTokens: Math.ceil(text.length / 4)})
      return {text, finish_reason: 'stop'}
    },
  }
  return {userId: SYNTHETIC.userId, userPrefix: prefix, secrets: [], conversationProviders: [],
    support: {gateway, model: SYNTHETIC.model, label: {model: SYNTHETIC.model, provider: 'stub'}},
    extraction: {gateway, model: SYNTHETIC.model, fingerprint: SYNTHETIC.fingerprint, llm: {baseUrl: 'stub://local', apiKey: ''}, label: {model: SYNTHETIC.model}}}
}

/** Writes a tiny synthetic ledger (neutral fictional IM and mail) through the production resource. */
export async function seedSyntheticDataRoot(directory, dist) {
  const load = name => import(pathToFileURL(join(dist, 'src', name + '.js')).href)
  const [{MemoryLedgerClient}, {SubstrateMemoryResource}] = await Promise.all([load('memory-ledger/store-client'), load('memory-substrate/resource')])
  const reject = {async *stream() { throw Error('unexpected model call') }, complete() { return Promise.reject(Error('unexpected model call')) }}
  const memory = new SubstrateMemoryResource({client: new MemoryLedgerClient(join(directory, 'workspace-graph.sqlite')), userId: SYNTHETIC.userId, gateway: reject,
    model: SYNTHETIC.model, extractionFingerprint: SYNTHETIC.fingerprint, inputConsent: true, personalMemoryEnabled: false, consolidation: {enabled: false}})
  await memory.open({deferBackground: true})
  try {
    const at = hours => new Date(Date.now() - hours * 3600000).toISOString(), grant = memory.processingGrant(true)
    const im = (id, sender, text, hours) => ({sourceId: 'synthetic-chat', locator: 'synthetic:' + id, text, observedAt: at(hours), kind: 'im', processingConsent: grant,
      im: {sender_type: 'user', sender_id: sender, recipient_id: 'u-self', account_id: 'synthetic-account', provider: 'synthetic', message_id: id, chat_id: 'synthetic-chat', sender_name: sender === 'u-self' ? '我' : '合成同事'}})
    await memory.ingestEvidenceBatch([
      im('m1', 'u-self', '合成兰花展的布置方案我已经确认，周五前完成摆放。', 30),
      im('m2', 'u-colleague', '收到，合成兰花展的展台我来对接。', 29),
      im('m3', 'u-self', '合成兰花展的灯光再提前确认一次，避免当天调整。', 6),
      {sourceId: 'synthetic-mail', locator: 'synthetic:mail-1', text: '合成兰花展场地预约已通过，请按时布展。', observedAt: at(20), kind: 'mail', processingConsent: grant,
        im: {sender_id: 'u-venue', account_id: 'synthetic-account', provider: 'synthetic-mail'}},
    ])
    for (const source of ['synthetic-chat', 'synthetic-mail']) await memory.setProcessingConsent(memory.prefix + source, grant)
  } finally { await memory.close() }
}

// CLI for the contract test (a child process, so the ledger worker never inherits test-runner flags):
//   node timeline-profile-stub.mjs <owner-only data dir> <runtime dist>
if (process.argv[1] === import.meta.filename) {
  const [directory, dist] = process.argv.slice(2)
  if (!directory || !dist) throw Error('usage: timeline-profile-stub.mjs <data-dir> <dist>')
  await seedSyntheticDataRoot(directory, dist)
}
