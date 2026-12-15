import {priceUsage} from '../../usage/pricing.js'
import {endpointPricing, hostProvider} from '../../realtime/usage.js'
import type {FeishuEstimate} from '../../personal-agent/settings-sync.js'

// Board feishu-scope-1213: what organizing Feishu messages costs, shown before the user starts it. Organizing reads each
// message about three times (read, observe, check) in batches whose instructions are shared by a handful of messages.
// These are starting values; the usage ledger's real cost per message should replace them once measured.
const READS_PER_MESSAGE = 3
/** Chinese text runs about 1.5 characters per token. */
const CHARS_PER_TOKEN = 1.5
/** Batch instructions and output format, shared out per message. */
const OVERHEAD_TOKENS = 600
const OUTPUT_TOKENS = 80
/** Messages organized per model request. */
const BATCH_MESSAGES = 40
/** The estimate is a range: the coefficients are rough. */
const SPREAD = 0.4
/** DeepSeek halves its price off-peak; the estimate prices at peak so it errs high. A Monday 10:00 in Beijing. */
const PEAK = '2026-12-14T02:00:00.000Z'

type Amounts = Omit<FeishuEstimate, 'messages' | 'chats' | 'at'>

/** Prices organizing with the model at `endpoint`; amounts are null when that model has no known price. */
export function feishuOrganizeEstimator(endpoint: string | undefined, model: string): (pending: {messages: number; chars: number}, daily: {messages: number; chars: number}) => Amounts {
  const stamp = endpoint ? endpointPricing(endpoint) : {pricingRegion: 'unknown' as const}
  // Priced one request (a batch) at a time and summed: tiered prices depend on a request's size, not the total's.
  const batch = (messages: number, chars: number): number | null => {
    const inputTokens = Math.round(chars / CHARS_PER_TOKEN * READS_PER_MESSAGE + messages * OVERHEAD_TOKENS)
    return priceUsage({id: 'feishu-estimate', service: 'llm', provider: hostProvider(stamp.host), model, status: 'complete', ...stamp,
      inputTokens, outputTokens: messages * OUTPUT_TOKENS, cachedTokens: 0, timestamp: PEAK}).costCny
  }
  const cost = (volume: {messages: number; chars: number}): number | null => {
    if (!volume.messages) return 0
    const per = batch(BATCH_MESSAGES, volume.chars / volume.messages * BATCH_MESSAGES)
    return per === null ? null : per * volume.messages / BATCH_MESSAGES
  }
  const range = (value: number | null, digits: number): [number | null, number | null] => value === null ? [null, null] : [round(value * (1 - SPREAD), digits), round(value * (1 + SPREAD), digits)]
  return (pending, daily) => {
    // Kept fine (a day's amount is multiplied before it is shown); the page rounds for display, a few fen to ¥0.1.
    const [low, high] = range(cost(pending), 3), [dailyLow, dailyHigh] = range(daily.messages ? cost(daily) : 0, 3)
    return {low, high, daily_low: dailyLow, daily_high: dailyHigh, model}
  }
}

const round = (value: number, digits: number): number => Math.round(value * 10 ** digits) / 10 ** digits
