import type {UsageReport} from '../realtime/usage.js'
import type {UsageFeature} from './context.js'
import {PRICE_DATE} from './pricing.js'
import type {UsageRow} from './summary.js'

// docs/specs/usage-cross-device.md: each device's monthly summary, published as `device.<id>.usage` in the settings log.
// Mirrors clients/flutter/lib/usage; the validator must agree with the phone's rule for rule.

export interface UsageTotals {cny: number, usd: number, calls: number, unpriced: number}
export interface UsageModelTotals extends UsageTotals {id: string}
export interface UsageVendorTotals extends UsageTotals {id: string, models?: UsageModelTotals[]}
export interface UsageMonthTotals extends UsageTotals {month: string, vendors: UsageVendorTotals[], features: UsageModelTotals[]}
export interface DeviceUsage {v: 1, updatedAt: string, priceDate: string, months: UsageMonthTotals[]}

export const DEVICE_USAGE_MAX_BYTES = 8192
const MONTH = /^\d{4}-(0[1-9]|1[0-2])$/u
const isRecord = (v: unknown): v is Record<string, unknown> => v !== null && typeof v === 'object' && !Array.isArray(v)
const label = (v: unknown, max: number, min = 0): v is string => typeof v === 'string' && v.length >= min && v.length <= max
const totals = (v: Record<string, unknown>): boolean => [v.cny, v.usd].every(n => typeof n === 'number' && Number.isFinite(n) && n >= 0) &&
  [v.calls, v.unpriced].every(n => Number.isSafeInteger(n) && (n as number) >= 0)
const entry = (v: unknown): v is Record<string, unknown> => isRecord(v) && label(v.id, 128, 1) && totals(v)
// Only vendor lines carry models; a model line or a feature line with `models` breaks the contract.
const leaf = (v: unknown): boolean => entry(v) && !Object.hasOwn(v, 'models')
const vendorLine = (v: unknown): boolean => entry(v) && (v.models === undefined || list(v.models, 20, leaf))
const list = (v: unknown, max: number, each: (item: unknown) => boolean): boolean => Array.isArray(v) && v.length <= max && v.every(each)
export const usageBytes = (value: unknown): number => Buffer.byteLength(JSON.stringify(value), 'utf8')

/** A member's `device.<id>.usage`, or null when any rule of the contract fails: the whole value is dropped. */
export function deviceUsage(v: unknown): DeviceUsage | null {
  try {
    if (!isRecord(v) || v.v !== 1 || !label(v.updatedAt, 40) || !Number.isFinite(Date.parse(v.updatedAt)) || !label(v.priceDate, 40)
      || !Array.isArray(v.months) || v.months.length > 3) return null
    let previous: string | null = null
    for (const month of v.months) {
      if (!isRecord(month) || typeof month.month !== 'string' || !MONTH.test(month.month) || !totals(month)) return null
      // Newest first, no repeats.
      if (previous !== null && month.month >= previous) return null
      previous = month.month
      if (!list(month.vendors, 40, vendorLine)) return null
      if (!list(month.features, 12, leaf)) return null
    }
    return usageBytes(v) <= DEVICE_USAGE_MAX_BYTES ? v as unknown as DeviceUsage : null
  } catch {
    return null
  }
}

/** Loopback and private-network hosts: a model on this machine or the LAN, like on-device calls (§1). */
export function localHost(host: string | undefined): boolean {
  if (host === undefined) return false
  const h = host.toLowerCase().replace(/^\[|\]$/gu, '')
  if (h === 'localhost' || h.endsWith('.localhost') || h.endsWith('.local') || h === '::1' || h === '::') return true
  if (/^(?:fc|fd)[0-9a-f]{0,2}:/u.test(h) || /^fe[89ab][0-9a-f]?:/u.test(h)) return true
  const v4 = /^(?:::ffff:)?(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}$/u.exec(h)
  if (v4 === null) return false
  const [a, b] = [Number(v4[1]), Number(v4[2])]
  return a === 127 || a === 10 || a === 0 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 169 && b === 254)
}

/**
 * Vendor ids of the contract (§3); null for what stays out of the summary: external agents (no price) and models served
 * from this machine or the LAN (on-device-like, a local llama-server).
 */
export function usageVendor(report: Pick<UsageReport, 'provider' | 'host'>): string | null {
  if (localHost(report.host)) return null
  switch (report.provider) {
    case 'codex': case 'acp': return null
    case 'ark': case 'volcengine': return 'volcengine'
    case 'custom': return report.host ? 'custom:' + report.host.slice(0, 120) : 'custom'
    default: return report.provider
  }
}

const FEATURES: Record<UsageFeature, string> = {
  conversation: 'chat', agent: 'chat', vision: 'chat', voice: 'call',
  profile: 'memory', timeline: 'memory', digest: 'memory', embedding: 'memory', recall: 'memory', memory: 'memory', compression: 'memory',
  understanding: 'memory', context: 'memory', verification: 'memory',
  scheduled: 'background', proactivity: 'background', news: 'background', source_processing: 'background', other: 'other', legacy: 'other',
}
/** The contract's feature id (§3) for a runtime feature. */
export const usageFeature = (feature: string): string => FEATURES[feature as UsageFeature] ?? 'other'

/** Ledger keys of the monthly summary: `month:<YYYY-MM>:v:<[vendor,model]>` and `month:<YYYY-MM>:f:<feature>`. */
export const MONTH_PREFIX = 'month:'
const pad = (n: number): string => String(n).padStart(2, '0')
/** The device's local calendar month of [timestamp]; null when it is not a date. */
export function usageMonth(timestamp: string | undefined, fallback: Date = new Date()): string | null {
  const at = timestamp === undefined ? fallback : new Date(timestamp)
  return Number.isFinite(at.getTime()) ? `${at.getFullYear()}-${pad(at.getMonth() + 1)}` : null
}
/** The last [count] local calendar months, newest first. */
export function recentMonths(now: Date, count = 3): string[] {
  return Array.from({length: count}, (_, i) => { const d = new Date(now.getFullYear(), now.getMonth() - i, 1); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}` })
}

const round6 = (n: number): number => Math.round(n * 1e6) / 1e6
/** One month's totals while they are summed: overall, per vendor and model, per feature. */
interface MonthTotals {total: UsageTotals, vendors: Map<string, {total: UsageTotals, models: Map<string, UsageTotals>}>, features: Map<string, UsageTotals>}
const empty = (): UsageTotals => ({cny: 0, usd: 0, calls: 0, unpriced: 0})
function add(into: UsageTotals, row: UsageRow): void {
  into.cny += row.costCny
  into.usd += row.costUsd
  into.calls += row.requests
  // Calls with no price: unknown model or size. Plan calls are neither priced nor unpriced.
  into.unpriced += Math.max(0, row.requests - row.pricedReports - (row.unbilledReports ?? 0))
}
const rounded = <T extends UsageTotals>(v: T): T => ({...v, cny: round6(v.cny), usd: round6(v.usd)})
const byCost = (a: UsageTotals, b: UsageTotals): number => b.cny - a.cny || b.usd - a.usd || b.calls - a.calls

/**
 * This device's `device.<id>.usage` from the ledger's month rows: every one of the last 3 local months, newest first,
 * a month without calls as zeros (a month left out is one the reader cannot vouch for), money to 6 decimals. Over 8 KB, vendors lose their models first, then the oldest months go.
 */
export function buildDeviceUsage(rows: Iterable<readonly [string, UsageRow]>, now: Date = new Date()): DeviceUsage {
  const wanted = recentMonths(now)
  const months = new Map<string, MonthTotals>()
  for (const [key, row] of rows) {
    if (!key.startsWith(MONTH_PREFIX)) continue
    const month = key.slice(MONTH_PREFIX.length, MONTH_PREFIX.length + 7), kind = key.slice(MONTH_PREFIX.length + 7, MONTH_PREFIX.length + 10)
    if (!wanted.includes(month)) continue
    let m = months.get(month)
    if (!m) months.set(month, m = {total: empty(), vendors: new Map(), features: new Map()})
    if (kind === ':v:') {
      add(m.total, row)
      const id = row.provider.slice(0, 128) || 'custom', model = (row.model || '*').slice(0, 128)
      let vendor = m.vendors.get(id)
      if (!vendor) m.vendors.set(id, vendor = {total: empty(), models: new Map()})
      add(vendor.total, row)
      let modelTotal = vendor.models.get(model)
      if (!modelTotal) vendor.models.set(model, modelTotal = empty())
      add(modelTotal, row)
    } else if (kind === ':f:') {
      const id = usageFeature(row.feature)
      let feature = m.features.get(id)
      if (!feature) m.features.set(id, feature = empty())
      add(feature, row)
    }
  }
  const out: DeviceUsage = {v: 1, updatedAt: now.toISOString(), priceDate: PRICE_DATE, months: wanted.flatMap(month => {
    const m: MonthTotals = months.get(month) ?? {total: empty(), vendors: new Map(), features: new Map()}
    const vendors = [...m.vendors].map(([id, v]) => ({id, ...v.total, models: [...v.models].map(([model, t]) => ({id: model, ...t})).sort(byCost).slice(0, 20).map(rounded)}))
      .sort(byCost).slice(0, 40).map(rounded)
    const features = [...m.features].map(([id, t]) => ({id, ...t})).sort(byCost).slice(0, 12).map(rounded)
    return [{month, ...rounded(m.total), vendors, features}]
  })}
  return fit(out)
}

/** Trims to 8 KB: models first, then the oldest months; a single month still too large keeps its biggest vendors. */
export function fit(value: DeviceUsage): DeviceUsage {
  if (usageBytes(value) <= DEVICE_USAGE_MAX_BYTES) return value
  const next: DeviceUsage = {...value, months: value.months.map(m => ({...m, vendors: m.vendors.map(v => ({...v, models: []}))}))}
  while (usageBytes(next) > DEVICE_USAGE_MAX_BYTES && next.months.length > 1) next.months.pop()
  while (usageBytes(next) > DEVICE_USAGE_MAX_BYTES && next.months[0] && next.months[0].vendors.length > 0) next.months[0].vendors.pop()
  return next
}

/** Content without `updatedAt`, for "has anything changed". */
const content = (v: DeviceUsage): string => JSON.stringify({...v, updatedAt: ''})
export const USAGE_PUBLISH_INTERVAL_MS = 30 * 60_000
/**
 * Whether to write this device's summary now (§2): never when only `updatedAt` would change, and not within 30 minutes
 * of the last write (the next round tries again). [published] is what the settings log holds for this device.
 */
export function usageDue(published: unknown, nowMs: number): boolean {
  const last = deviceUsage(published)
  if (last === null) return true
  const at = Date.parse(last.updatedAt)
  return !Number.isFinite(at) || at > nowMs || nowMs - at >= USAGE_PUBLISH_INTERVAL_MS
}
/** Unchanged totals are written again this often, so a device that is online never looks a day behind. */
export const USAGE_REFRESH_MS = 12 * 60 * 60_000
export function usageToPublish(published: unknown, next: DeviceUsage | null, nowMs: number): DeviceUsage | null {
  if (next === null || deviceUsage(next) === null) return null
  const last = deviceUsage(published)
  if (last !== null && content(last) === content(next)) {
    const at = Date.parse(last.updatedAt)
    return Number.isFinite(at) && at <= nowMs && nowMs - at < USAGE_REFRESH_MS ? null : next
  }
  return usageDue(published, nowMs) ? next : null
}
