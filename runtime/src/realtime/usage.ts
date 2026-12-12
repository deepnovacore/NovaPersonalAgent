import {safeUsageContext, type UsageContext} from '../usage/context.js'
/** Out-of-band metering; reporting must never interrupt a voice response. */
export type UsageService = 'realtime' | 'llm' | 'asr' | 'tts' | 'embedding' | 'agent'
export interface UsageReport extends UsageContext {
  readonly id: string
  readonly service: UsageService
  readonly provider: UsageProvider
  readonly model: string
  readonly status: 'complete' | 'missing'
  /**
   * Which price list applies, from the endpoint host: `cn-beijing` (mainland, yuan), `singapore` (DashScope intl),
   * `global` (a vendor's international site, dollars), `plan` (a coding plan: no price per call).
   */
  readonly pricingRegion?: UsagePricingRegion
  /** The endpoint's host; custom services are summarised by it (`custom:<host>`). */
  readonly host?: string
  readonly outputModality?: 'audio' | 'text'
  readonly inputTokens?: number
  readonly outputTokens?: number
  readonly inputTextTokens?: number
  readonly inputAudioTokens?: number
  readonly outputTextTokens?: number
  readonly outputAudioTokens?: number
  readonly cachedTokens?: number
  readonly reasoningTokens?: number
  readonly audioDurationMs?: number
  readonly timestamp?: string
  readonly durationMs?: number
  readonly outcome?: 'success' | 'error' | 'cancelled'
  readonly providerRequestId?: string
  readonly reportedCostUsd?: number
  readonly reasoningMode?: 'enabled' | 'disabled'
  readonly characters?: number
  /** UTF-8 bytes of synthesized text, for vendors that bill by bytes (SiliconFlow). */
  readonly textBytes?: number
}
export const USAGE_PROVIDERS = ['qwen', 'stepfun', 'ark', 'deepseek', 'volcengine', 'openai', 'gemini', 'openrouter', 'moonshot', 'zhipu', 'minimax',
  'anthropic', 'mistral', 'xai', 'siliconflow', 'groq', 'together', 'elevenlabs', 'agnes', 'hunyuan', 'qianfan', 'custom', 'codex', 'acp'] as const
export type UsageProvider = typeof USAGE_PROVIDERS[number]
export const USAGE_PRICING_REGIONS = ['cn-beijing', 'singapore', 'global', 'plan', 'unknown'] as const
export type UsagePricingRegion = typeof USAGE_PRICING_REGIONS[number]
const HOST = /^(?:[a-z0-9-]{1,63}\.)*[a-z0-9-]{1,63}$|^\[[0-9a-f:.]{2,45}\]$/u
export type UsageReporter = (report: UsageReport) => void
const meters = ['inputTokens', 'outputTokens', 'inputTextTokens', 'inputAudioTokens',
  'outputTextTokens', 'outputAudioTokens', 'cachedTokens', 'reasoningTokens',
  'audioDurationMs', 'characters', 'textBytes', 'durationMs'] as const

export function normalizeUsageReport(value: unknown): UsageReport | null {
  if (!value || typeof value !== 'object') return null
  const report = value as UsageReport
  if (!(USAGE_PROVIDERS as readonly string[]).includes(report.provider)
    || !['llm', 'realtime', 'asr', 'tts', 'embedding', 'agent'].includes(report.service)
    || typeof report.id !== 'string' || !report.id || report.id.length > 256
    || typeof report.model !== 'string' || !report.model || report.model.length > 256 || !['complete','missing'].includes(report.status)) return null
  const counts: Partial<Record<typeof meters[number], number>> = {}
  let complete = report.status === 'complete'
  for (const key of meters) {
    const value = report[key]
    if (value === undefined || value === null) continue
    if (!Number.isSafeInteger(value) || value < 0) complete = false
    else counts[key] = value
  }
  const required = report.service === 'embedding' ? ['inputTokens'] as const : report.service === 'asr' ? ['audioDurationMs'] as const
    : report.service === 'tts' ? ['characters'] as const : ['inputTokens', 'outputTokens'] as const
  if (required.some(key => counts[key] === undefined)) complete = false
  return Object.freeze({id:report.id,service:report.service,provider:report.provider,model:report.model,
    status:complete?'complete':'missing',...counts,...safeUsageContext(report),
    ...((USAGE_PRICING_REGIONS as readonly string[]).includes(report.pricingRegion!)?{pricingRegion:report.pricingRegion!}:{}),
    ...(typeof report.host==='string'&&report.host.length<=253&&HOST.test(report.host)?{host:report.host}:{}),
    ...(['audio','text'].includes(report.outputModality!)?{outputModality:report.outputModality!}:{}),
    ...(typeof report.timestamp==='string'&&Number.isFinite(Date.parse(report.timestamp))?{timestamp:new Date(report.timestamp).toISOString()}:{}),
    ...(['success','error','cancelled'].includes(report.outcome!)?{outcome:report.outcome!}:{}),
    ...(typeof report.providerRequestId==='string'&&/^[\w.:/-]{1,256}$/u.test(report.providerRequestId)?{providerRequestId:report.providerRequestId}:{}),
    ...(['enabled','disabled'].includes(report.reasoningMode!)?{reasoningMode:report.reasoningMode!}:{}),
    ...(report.provider==='openrouter'&&typeof report.reportedCostUsd==='number'&&Number.isFinite(report.reportedCostUsd)&&report.reportedCostUsd>=0?{reportedCostUsd:report.reportedCostUsd}:{}),
  })
}
export function reportUsage(reporter:UsageReporter|undefined,report:UsageReport):void {
 if(!reporter)return
 const value=normalizeUsageReport(report)
 if(value)try{reporter(value)}catch{/* Observability never changes generation or cancellation. */}
}
export function bindUsageReporter(reporter:UsageReporter|undefined,context:UsageContext):UsageReporter|undefined {
 return reporter?report=>reportUsage(reporter,{...context,...report,feature:report.feature&&report.feature!=='other'?report.feature:context.feature??'other'}):undefined
}

const HOST_PROVIDERS: Record<string, UsageProvider> = {
  'dashscope.aliyuncs.com': 'qwen', 'dashscope-intl.aliyuncs.com': 'qwen', 'coding.dashscope.aliyuncs.com': 'qwen',
  'openrouter.ai': 'openrouter', 'api.openai.com': 'openai', 'api.deepseek.com': 'deepseek', 'generativelanguage.googleapis.com': 'gemini',
  'ark.cn-beijing.volces.com': 'ark', 'openspeech.bytedance.com': 'volcengine', 'api.stepfun.com': 'stepfun',
  'api.moonshot.cn': 'moonshot', 'api.moonshot.ai': 'moonshot', 'api.kimi.com': 'moonshot',
  'open.bigmodel.cn': 'zhipu', 'api.z.ai': 'zhipu', 'api.minimax.cn': 'minimax', 'api.minimax.io': 'minimax',
  'api.anthropic.com': 'anthropic', 'api.mistral.ai': 'mistral', 'api.x.ai': 'xai', 'api.siliconflow.cn': 'siliconflow', 'api.siliconflow.com': 'siliconflow',
  'api.groq.com': 'groq', 'api.together.ai': 'together', 'api.together.xyz': 'together', 'api.elevenlabs.io': 'elevenlabs',
  'api.agnes-ai.cn': 'agnes', 'apihub.agnes-ai.com': 'agnes', 'tokenhub.tencentmaas.com': 'hunyuan', 'qianfan.baidubce.com': 'qianfan',
}
/** The vendor serving a public API host; `custom` for anything else. */
export function hostProvider(host: string | undefined): UsageProvider {
  if (host === undefined) return 'custom'
  return Object.hasOwn(HOST_PROVIDERS, host) ? HOST_PROVIDERS[host]! : /^[a-z0-9-]+\.cn-beijing\.maas\.aliyuncs\.com$/u.test(host) ? 'qwen' : 'custom'
}

/** The endpoint's host and price list; credentials, paths and ports never leave this function. */
export function endpointPricing(endpoint: string): {host?: string, pricingRegion: UsagePricingRegion} {
  try {
    const url = new URL(endpoint), host = url.hostname.toLowerCase()
    const clean = url.username === '' && url.password === '' && (!url.port || url.port === '443') && ['https:', 'wss:'].includes(url.protocol)
    let pricingRegion: UsagePricingRegion = 'unknown'
    if (clean) {
      // Coding plans are paid by subscription: no list price per call.
      if (/(^|\/)coding(\/|$)/u.test(url.pathname) || ['coding.dashscope.aliyuncs.com', 'api.kimi.com'].includes(host)) pricingRegion = 'plan'
      else if (['dashscope.aliyuncs.com', 'ark.cn-beijing.volces.com', 'openspeech.bytedance.com', 'api.moonshot.cn', 'api.minimax.cn'].includes(host)
        || /^[a-z0-9-]+\.cn-beijing\.maas\.aliyuncs\.com$/u.test(host)) pricingRegion = 'cn-beijing'
      else if (host === 'dashscope-intl.aliyuncs.com') pricingRegion = 'singapore'
      else if (['api.moonshot.ai', 'api.minimax.io'].includes(host)) pricingRegion = 'global'
    }
    return {...(host.length <= 253 && HOST.test(host) ? {host} : {}), pricingRegion}
  } catch { return {pricingRegion: 'unknown'} }
}

/** Pricing is tied to the selected host endpoint, never inferred from a model name alone. */
export function usageReporterForEndpoint(reporter: UsageReporter | undefined, endpoint: string): UsageReporter | undefined {
  if (reporter === undefined) return undefined
  const stamp = endpointPricing(endpoint)
  return report => reportUsage(reporter, {...report, ...stamp})
}
