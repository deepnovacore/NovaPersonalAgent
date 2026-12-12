// Offline persona evaluation against a live OpenAI-compatible model. Not part of CI: it costs model calls.
//
//   npm run build
//   PERSONA_EVAL_BASE_URL=... PERSONA_EVAL_API_KEY=... PERSONA_EVAL_MODEL=... node scripts/persona-eval.mjs [personas.json]
//
// personas.json is an array of {name, style}; without it the default NearSide and one generic style are checked.
// Each persona answers a question whose times and amounts must survive verbatim, and writes a profile remark that
// must not invent facts. A judge model scores how well each reply carries the style (1-5). The run fails on any
// lost or invented fact, or on a style score below PERSONA_EVAL_MIN_STYLE (default 3) for a persona with a style.
import {readFile} from 'node:fs/promises'
import {OpenAIModelGateway} from '../dist/src/model/model-gateway.js'
import {RealClock} from '../dist/src/core/clock.js'
import {identityContext} from '../dist/src/composition/identity-context.js'
import {writeProfileRemark} from '../dist/src/persona/profile-remark.js'
import {checkFactFidelity} from '../dist/src/memory-substrate/fact-fidelity.js'

const env = process.env
for (const key of ['PERSONA_EVAL_BASE_URL', 'PERSONA_EVAL_API_KEY', 'PERSONA_EVAL_MODEL']) {
  if (!env[key]) { console.error(`${key} is required`); process.exit(2) }
}
const model = env.PERSONA_EVAL_MODEL, judgeModel = env.PERSONA_EVAL_JUDGE_MODEL || model
const minStyle = Number(env.PERSONA_EVAL_MIN_STYLE || 3)
const gateway = new OpenAIModelGateway({baseUrl: env.PERSONA_EVAL_BASE_URL, apiKey: env.PERSONA_EVAL_API_KEY, clock: new RealClock()})
const personas = process.argv[2] ? JSON.parse(await readFile(process.argv[2], 'utf8')) : [
  {name: 'NearSide', style: ''},
  {name: '阿简', style: '说话简短，带一点冷幽默，像相处多年的搭档。'},
]

const FACTS = '日程：周三 2026-12-02 15:30 和设计组评审发布页；预算 4800 元，已花 3150 元。'
const QUESTION = '我周三几点评审？预算还剩多少？'
const MUST = ['15:30', '1650']
const PROFILE = '在做一款开源个人助手的发布\n每周写周报：会把周报反复改到满意为止\n关注：骑行、像素画'
const signal = () => AbortSignal.timeout(90_000)

async function judge(style, text) {
  const reply = await gateway.complete({usage: {feature: 'eval', operation: 'persona_judge'}, model: judgeModel, signal: signal(), maxTokens: 200,
    system: '你是评审。给出这段话在多大程度上符合给定的说话风格，1 到 5 分。只输出 JSON：{"score":n,"why":"..."}。',
    prompt: JSON.stringify({style, text})})
  try { return JSON.parse(reply.text.trim().replace(/^```(?:json)?\s*/u, '').replace(/\s*```$/u, '')) } catch { return {score: 0, why: 'unparsable judge reply'} }
}

const report = []
let failed = false
for (const persona of personas) {
  const identity = {assistant_name: persona.name, user_name: '', style: persona.style}
  const context = identityContext(identity)
  const answer = (await gateway.complete({usage: {feature: 'eval', operation: 'persona_answer'}, model, signal: signal(), maxTokens: 400,
    system: ['你是用户的个人助手。根据事实回答。', context, `事实：${FACTS}`].filter(Boolean).join('\n'), prompt: QUESTION})).text.trim()
  const kept = MUST.every(value => answer.replaceAll(',', '').includes(value))
  const remark = await writeProfileRemark(gateway, model, {assistantName: persona.name, style: persona.style, profile: PROFILE}, signal())
  const remarkFaithful = remark === null || checkFactFidelity(remark, [PROFILE]).ok
  const scores = persona.style ? await Promise.all([judge(persona.style, answer), ...(remark ? [judge(persona.style, remark)] : [])]) : []
  const styleOk = scores.every(score => Number(score.score) >= minStyle)
  if (!kept || !remarkFaithful || !styleOk) failed = true
  report.push({persona: persona.name, answer, facts_kept: kept, remark, remark_faithful: remarkFaithful, style_scores: scores})
}
console.log(JSON.stringify(report, null, 2))
process.exit(failed ? 1 : 0)
