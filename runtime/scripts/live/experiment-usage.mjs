/**
 * Prices the experiment cost ledger (NOVA_USAGE_LEDGER, written by the live scripts through appendUsage).
 *
 *   node runtime/scripts/live/experiment-usage.mjs [--ledger <dataset>/usage-ledger.jsonl] [--json]
 *
 * DeepSeek bills by Beijing time: peak is 09:00-12:00 and 14:00-18:00 on weekdays, everything else is off-peak at half
 * price (public holidays are not modelled). A row with unknown cached tokens is priced as all cache misses (an upper
 * bound) and flagged; estimated rows are flagged too. Prices per 1M tokens, CNY.
 */
import {existsSync, readFileSync} from 'node:fs'
import {homedir} from 'node:os'
import {join, resolve} from 'node:path'
import {parseArgs} from 'node:util'
import {fail} from './timeline-profile-common.mjs'

const PRICES = {'deepseek-flash': {source: 'https://api-docs.deepseek.com/zh-cn/quick_start/pricing (read 2026-12-05)', peak: {hit: 0.04, miss: 2, output: 8}, offpeak: {hit: 0.02, miss: 1, output: 4}}}
const {values} = parseArgs({options: {ledger: {type: 'string'}, json: {type: 'boolean', default: false}}})
const path = resolve(values.ledger ?? process.env.NOVA_USAGE_LEDGER ?? join(homedir(), 'nova-experiments/timeline-profile-dataset/usage-ledger.jsonl'))
if (!existsSync(path)) fail('no ledger at ' + path)
const rows = readFileSync(path, 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line))

function peak(at) {
  const beijing = new Date(Date.parse(at) + 8 * 3_600_000), day = beijing.getUTCDay(), hour = beijing.getUTCHours()
  return day >= 1 && day <= 5 && (hour >= 9 && hour < 12 || hour >= 14 && hour < 18)
}
const priced = rows.map(row => {
  const price = PRICES[row.model]
  if (!price) return {...row, cost: null, unpriced: true}
  const tier = peak(row.started_at ?? row.at) ? price.peak : price.offpeak, cached = row.cached_tokens ?? 0
  const cost = ((row.input_tokens - cached) * tier.miss + cached * tier.hit + row.output_tokens * tier.output) / 1e6
  return {...row, tier: tier === price.peak ? 'peak' : 'offpeak', cost, upper_bound: row.cached_tokens == null}
})
const group = key => {
  const out = new Map()
  for (const row of priced) { const name = key(row), sum = out.get(name) ?? {calls: 0, input_tokens: 0, cached_tokens: 0, output_tokens: 0, cost: 0, estimated: false, upper_bound: false}
    sum.calls += row.calls ?? 0; sum.input_tokens += row.input_tokens ?? 0; sum.cached_tokens += row.cached_tokens ?? 0; sum.output_tokens += row.output_tokens ?? 0; sum.cost += row.cost ?? 0
    sum.estimated ||= !!row.estimated; sum.upper_bound ||= !!row.upper_bound; out.set(name, sum) }
  return out
}
const bySide = group(row => row.side), byRun = group(row => `${row.side} ${row.label}`), total = group(() => 'total').get('total')
if (values.json) { console.log(JSON.stringify({ledger: path, prices: PRICES, total, by_side: Object.fromEntries(bySide), by_run: Object.fromEntries(byRun)}, null, 2)); process.exit(0) }
const n = value => value.toLocaleString('en-US'), yuan = value => '¥' + value.toFixed(2)
const flag = sum => (sum.estimated ? ' 估' : '') + (sum.upper_bound ? ' 上限' : '')
const table = (title, map) => {
  console.log(`\n${title}\n${'项目'.padEnd(40)}${'调用'.padStart(7)}${'输入'.padStart(13)}${'缓存命中'.padStart(13)}${'输出'.padStart(12)}${'费用'.padStart(10)}`)
  for (const [name, sum] of map) console.log(`${name.padEnd(40)}${String(sum.calls).padStart(7)}${n(sum.input_tokens).padStart(13)}${n(sum.cached_tokens).padStart(13)}${n(sum.output_tokens).padStart(12)}${yuan(sum.cost).padStart(10)}${flag(sum)}`)
}
table('按运行', byRun); table('按类别', bySide)
console.log(`\n合计：${total.calls} 次调用，输入 ${n(total.input_tokens)}（缓存命中 ${n(total.cached_tokens)}），输出 ${n(total.output_tokens)}，约 ${yuan(total.cost)}${flag(total)}`)
console.log(`价格：${PRICES['deepseek-flash'].source}；「估」＝报告被覆盖后按同口径估算，「上限」＝缓存命中不详、按未命中计价。`)
