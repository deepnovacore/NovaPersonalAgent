import assert from 'node:assert/strict'
import {test} from 'node:test'
import {existsSync, readFileSync} from 'node:fs'
import {dirname, join} from 'node:path'
import {fileURLToPath} from 'node:url'
import {endpointPricing, normalizeUsageReport, type UsageReport} from '../src/realtime/usage.js'
import {endpointProvider} from '../src/usage/model-call.js'
import {PRICE_DATE, priceUsage} from '../src/usage/pricing.js'
import {createChatCompletionsLlmFactory} from '../src/realtime/cascaded/chat-completions-llm.js'
import {usageVendor} from '../src/usage/device-usage.js'

// docs/specs/usage-cross-device.md §4: the price cases shared with clients/flutter/test. Both price tables must give
// these amounts; a price changed on one side changes the fixture, and the other side's test fails until it follows.

interface PriceCase {
  name: string, provider: string, host: string, service: UsageReport['service'], model: string, at?: string,
  inputTokens?: number, cachedTokens?: number, outputTokens?: number, reasoningTokens?: number, audioMs?: number, characters?: number, textBytes?: number,
  inputTextTokens?: number, inputAudioTokens?: number, outputTextTokens?: number, outputAudioTokens?: number, reportedCostUsd?: number,
  expect: {cny: number, usd: number} | null
}
function fixture(): {priceDate: string, cases: PriceCase[]} {
  for (let dir = dirname(fileURLToPath(import.meta.url)); dirname(dir) !== dir; dir = dirname(dir)) {
    const path = join(dir, 'docs/specs/fixtures/usage-price-cases.json')
    if (existsSync(path)) return JSON.parse(readFileSync(path, 'utf8')) as {priceDate: string, cases: PriceCase[]}
  }
  throw Error('usage-price-cases.json not found')
}

/** A case as the runtime would report it: provider and price list from the endpoint host, as every call site does. */
function report(c: PriceCase): UsageReport | null {
  const endpoint = 'https://' + c.host + '/v1'
  const realtime = c.service === 'realtime'
  return normalizeUsageReport({
    id: c.name, service: c.service, provider: endpointProvider(endpoint), model: c.model, status: 'complete', ...endpointPricing(endpoint),
    timestamp: c.at ?? '2026-12-11T04:00:00Z',
    ...Object.fromEntries((['inputTokens', 'cachedTokens', 'outputTokens', 'reasoningTokens', 'characters', 'textBytes', 'inputTextTokens', 'inputAudioTokens',
      'outputTextTokens', 'outputAudioTokens', 'reportedCostUsd'] as const).filter(key => c[key] !== undefined).map(key => [key, c[key]])),
    ...(c.audioMs === undefined ? {} : {audioDurationMs: c.audioMs}),
    // Realtime vendors report the totals beside the per-modality counts.
    ...(realtime ? {inputTokens: (c.inputTextTokens ?? 0) + (c.inputAudioTokens ?? 0), outputTokens: (c.outputTextTokens ?? 0) + (c.outputAudioTokens ?? 0)} : {}),
  })
}

const {priceDate, cases} = fixture()
test('the runtime price table is dated as the shared fixture', () => {
  assert.equal(PRICE_DATE, priceDate)
})
for (const c of cases) {
  test(`shared price case: ${c.name}`, () => {
    const value = report(c)
    assert.ok(value, 'the case is a valid report')
    if (c.provider !== 'custom') assert.notEqual(value.provider, 'custom', 'the host identifies the vendor')
    const price = priceUsage(value)
    if (c.expect === null) {
      assert.equal(price.costCny, null)
      assert.equal(price.costUsd, undefined)
      return
    }
    assert.ok(price.costCny !== null || price.costUsd !== undefined, 'priced')
    assert.ok(Math.abs((price.costCny ?? 0) - c.expect.cny) < 1e-9, `cny ${price.costCny} != ${c.expect.cny}`)
    assert.ok(Math.abs((price.costUsd ?? 0) - c.expect.usd) < 1e-9, `usd ${price.costUsd} != ${c.expect.usd}`)
  })
}

test('a gateway labelled with a vendor name and coding plans have no list price', () => {
  const base: UsageReport = {id: 'x', service: 'llm', provider: 'deepseek', model: 'deepseek-flash', status: 'complete', inputTokens: 10, outputTokens: 10}
  assert.equal(priceUsage({...base, host: 'gateway.example'}).costCny, null)
  assert.equal(priceUsage({...base, host: 'api.deepseek.com'}).costCny !== null, true)
  const plan = {...base, provider: 'zhipu' as const, model: 'glm-4.5-air', ...endpointPricing('https://open.bigmodel.cn/api/coding/paas/v4')}
  assert.deepEqual(priceUsage(plan), {costCny: null, source: null, unbilled: true})
  assert.equal(endpointPricing('https://api.kimi.com/coding/v1').pricingRegion, 'plan')
  assert.equal(endpointPricing('http://api.moonshot.ai/v1').pricingRegion, 'unknown')
  assert.equal(endpointProvider('https://user:pw@api.openai.com/v1'), 'custom')
})

test('qwen-plus is thinking when asked for or when reasoning tokens came back', () => {
  const plus: UsageReport = {id: 'p', service: 'llm', provider: 'qwen', model: 'qwen-plus', status: 'complete', pricingRegion: 'cn-beijing', inputTokens: 1000, outputTokens: 100}
  assert.equal(priceUsage(plus).costCny, .001)
  assert.equal(priceUsage({...plus, reasoningMode: 'enabled'}).costCny, .0016)
  assert.equal(priceUsage({...plus, reasoningTokens: 3}).costCny, .0016)
})

async function chatUsage(options: {provider: 'qwen' | 'self-hosted', baseUrl: string, model: string, reasoning: 'enabled' | 'disabled'}): Promise<UsageReport> {
  const reports: UsageReport[] = []
  const frames = [{id: 'r', choices: [{delta: {content: 'ok'}, finish_reason: 'stop'}]}, {id: 'r', choices: [], usage: {prompt_tokens: 1000, completion_tokens: 100}}]
  const factory = createChatCompletionsLlmFactory({provider: options.provider, apiKey: 'synthetic', baseUrl: options.baseUrl, model: options.model, instructions: 'Plan',
    onUsage: report => reports.push(report),
    fetchImpl: () => Promise.resolve(new Response(frames.map(f => 'data: ' + JSON.stringify(f) + '\n\n').join('') + 'data: [DONE]\n\n', {headers: {'content-type': 'text/event-stream'}}))})
  const session = factory.open()
  try { for await (const frame of session.stream({inputs: [{kind: 'user_text', text: 'hi'}], tools: [], reasoning: options.reasoning, signal: new AbortController().signal})) void frame /* drain */ }
  finally { await session.close() }
  assert.equal(reports.length, 1)
  return reports[0]!
}

test('a qwen-plus call that asked for thinking is priced as thinking with no reasoning tokens back', async () => {
  const thinking = await chatUsage({provider: 'qwen', baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1', model: 'qwen-plus', reasoning: 'enabled'})
  assert.equal(thinking.reasoningMode, 'enabled')
  assert.equal(thinking.reasoningTokens, undefined)
  assert.equal(priceUsage(thinking).costCny, .0016)
  const plain = await chatUsage({provider: 'qwen', baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1', model: 'qwen-plus', reasoning: 'disabled'})
  assert.equal(priceUsage(plain).costCny, .001)
})

test('a local llama-server call stays out of the cross-device summary', async () => {
  const local = await chatUsage({provider: 'self-hosted', baseUrl: 'http://127.0.0.1:8080/v1', model: 'qwen3-8b', reasoning: 'disabled'})
  assert.equal(local.provider, 'custom')
  assert.equal(local.host, '127.0.0.1')
  assert.equal(usageVendor(local), null)
})

test('DeepSeek is half price off peak and on weekends, Beijing time', () => {
  const flash: UsageReport = {id: 'd', service: 'llm', provider: 'deepseek', model: 'deepseek-flash', status: 'complete', host: 'api.deepseek.com', inputTokens: 1e6, outputTokens: 0}
  // Monday 2026-12-14: 11:59 peak, 12:00 lunch, 14:00 peak, 18:00 evening (UTC+8).
  for (const [at, cny] of [['2026-12-14T03:59:00Z', 2], ['2026-12-14T04:00:00Z', 1], ['2026-12-14T06:00:00Z', 2], ['2026-12-14T10:00:00Z', 1], ['2026-12-12T03:00:00Z', 1]] as const)
    assert.equal(priceUsage({...flash, timestamp: at}).costCny, cny, at)
})
