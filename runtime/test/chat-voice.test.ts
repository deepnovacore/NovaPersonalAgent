import assert from 'node:assert/strict'
import {test} from 'node:test'

import {loadSettings, resolveVoiceRoute} from '../src/config/config.js'
import {chatVoice, chatVoicePrompt, checkChatVoice, type ChatVoiceInput} from '../src/personal-agent/chat-voice.js'

const report = [
  '我是芽芽。已查看港股互联网股票的最新价格并做了买入时机分析，报告写入 港股互联网行情与买入时机_2026-12-12.md。',
  '一、最新价格（事实）行情来自腾讯行情源，延迟约 15 分钟，非官方数据。最新为 2026-12-11 16:08 收盘价，traded_today=false。',
  '| 美团 03690 | 71.90 | +6.13% |',
  '| 腾讯 00700 | 347.20 | -0.63% |',
  '二、买入时机：美团放量突破，可小仓位分批买入；腾讯等回调。',
].join('\n')

const input = (overrides: Partial<ChatVoiceInput> = {}): ChatVoiceInput => ({
  source: 'schedule', title: '港股盯盘', report, intent: '每个交易日盯一下港股互联网股的价格和买入时机',
  persona: null, recent: [], language: 'zh-CN', ...overrides,
})

const good = '昨天收盘的数（行情延迟约 15 分钟）：美团涨了 6.13%，收在 71.90；腾讯小跌到 347.20。美团像是要往上走，可以考虑小仓位分批，只是参考，不构成投资建议。完整表格在任务里～'

test('a faithful chat-voice message passes the guard', () => {
  assert.deepEqual(checkChatVoice(report, good), {ok: true})
})

test('the guard rejects report language, invented numbers, dropped staleness and dropped risk lines', () => {
  assert.deepEqual(checkChatVoice(report, '覆盖说明：' + good), {ok: false, code: 'report_language'})
  assert.deepEqual(checkChatVoice(report, '我是芽芽。' + good), {ok: false, code: 'report_language'})
  assert.deepEqual(checkChatVoice(report, good.replace('71.90', '72.90')), {ok: false, code: 'number_not_in_report'})
  assert.deepEqual(checkChatVoice(report, '美团涨了 6.13%，收在 71.90，可以考虑小仓位分批，只是参考，不构成投资建议。'), {ok: false, code: 'staleness_dropped'})
  assert.deepEqual(checkChatVoice(report, '昨天收盘：美团涨了 6.13%，收在 71.90，可以小仓位分批买。'), {ok: false, code: 'risk_dropped'})
  assert.deepEqual(checkChatVoice(report, good + '要不要？还是等等？'), {ok: false, code: 'too_many_questions'})
  assert.deepEqual(checkChatVoice(report, ''), {ok: false, code: 'empty'})
})

test('a lesson needs no staleness or risk line', () => {
  const lesson = '今天的 3 个表达：1. call it a day ... 2. touch base ... 3. on the same page ... 小测：用英文说“我们今天就到这吧”。'
  assert.deepEqual(checkChatVoice(lesson, '早～今天学 call it a day、touch base、on the same page。小测：“我们今天就到这吧”用英文怎么说？'), {ok: true})
})

test('chatVoice falls back on a failing or unfaithful writer and reports why', async () => {
  const codes: string[] = []
  const signal = new AbortController().signal
  assert.equal(await chatVoice(input(), undefined, signal, code => codes.push(code)), undefined)
  assert.equal(await chatVoice(input(), async () => { throw new Error('arrears') }, signal, code => codes.push(code)), undefined)
  assert.equal(await chatVoice(input(), async () => 'traded_today=false，美团 71.90', signal, code => codes.push(code)), undefined)
  assert.equal(await chatVoice(input(), async () => '```\n' + good + '\n```', signal, code => codes.push(code)), good)
  assert.deepEqual(codes, ['no_writer', 'provider_failed', 'report_language'])
})

test('chatVoice propagates a cancelled host signal', async () => {
  const controller = new AbortController()
  const pending = chatVoice(input(), (_input, signal) => new Promise((_, reject) => signal.addEventListener('abort', () => reject(signal.reason as Error))), controller.signal)
  controller.abort()
  await assert.rejects(pending)
})

test('the prompt carries persona, intent, recent turns and fenced report', () => {
  const {system, prompt} = chatVoicePrompt(input({persona: '<user_role_setting>芽芽</user_role_setting>', recent: [{role: 'user', text: '早'}]}))
  assert.match(system, /直接上课/)
  assert.match(prompt, /＜user_role_setting＞芽芽/)
  assert.match(prompt, /<intent>\n每个交易日/)
  assert.match(prompt, /用户: 早/)
  assert.match(prompt, /<report>\n我是芽芽/)
})

test('the voice lane: explicit route, then the recommended Gemini model, else the support lane', () => {
  assert.equal(resolveVoiceRoute(loadSettings({})), null)
  const gemini = resolveVoiceRoute(loadSettings({GEMINI_API_KEY: 'test-key'}))
  assert.equal(gemini?.provider, 'gemini')
  assert.equal(gemini?.model, 'gemini-4-hydrogen')
  const routed = resolveVoiceRoute(loadSettings({GEMINI_API_KEY: 'test-key', DEEPSEEK_API_KEY: 'test-key', MODEL_ROUTES: JSON.stringify({voice: {provider: 'deepseek', model: 'deepseek-flash'}})}))
  assert.equal(routed?.provider, 'deepseek')
  assert.equal(routed?.model, 'deepseek-flash')
})

test('a lesson may quiz; only the closing paragraph is held to one question', () => {
  const lesson = '今天的 3 个表达：call it a day、touch base、on the same page。'
  const quiz = '早～今天学三个表达。\n\n小测：1. “收工吧”怎么说？2. “保持联系”怎么说？\n\n明天还是 7:30 吗？'
  assert.deepEqual(checkChatVoice(lesson + '7:30', quiz), {ok: true})
  assert.deepEqual(checkChatVoice(lesson, '学完了。\n\n要不要加难度？还是换主题？'), {ok: false, code: 'too_many_questions'})
})

test('English gets room, plain words about coverage pass, and full-width digits match', () => {
  const report = 'Your travel insurance coverage starts on 2026-12-20 and costs 128.50 USD.'
  assert.deepEqual(checkChatVoice(report, 'Good news: your insurance coverage starts on 2026-12-20, for 128.50 USD. ' + 'Enjoy the trip. '.repeat(50)), {ok: true})
  assert.deepEqual(checkChatVoice(report, 'Coverage note: starts on 2026-12-20.'), {ok: false, code: 'report_language'})
  assert.deepEqual(checkChatVoice('定金 １２８.５０ 元', '定金 128.50 元，记得带上。'), {ok: true})
})

test('the voice lane follows a self-hosted support lane instead of picking Gemini', () => {
  const local = resolveVoiceRoute(loadSettings({GEMINI_API_KEY: 'test-key', SELF_HOSTED_LLM_BASE_URL: 'http://127.0.0.1:8080/v1', MODEL_ROUTES: JSON.stringify({support: {provider: 'self-hosted', model: 'qwen3'}})}))
  assert.equal(local, null)
})
