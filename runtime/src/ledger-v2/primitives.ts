import {createHash} from 'node:crypto'

// Ledger v1 basic definitions (09-ledger-spec.md §2). Every function walks code
// points; none calls the platform's case, whitespace or normalization helpers,
// so the Dart mirror can match byte for byte.

export type Json = null | boolean | number | string | Json[] | JsonObject
export interface JsonObject {[key: string]: Json}

/** §2 whitespace. U+0085 is deliberately absent. */
export function isWhitespace(point: number): boolean {
  return (point >= 0x09 && point <= 0x0d) || point === 0x20 || point === 0xa0 ||
    point === 0x1680 || (point >= 0x2000 && point <= 0x200a) || point === 0x2028 ||
    point === 0x2029 || point === 0x202f || point === 0x205f || point === 0x3000 ||
    point === 0xfeff
}

function codePoints(s: string): number[] {
  const points: number[] = []
  for (const character of s) points.push(character.codePointAt(0)!)
  return points
}

function fromPoints(points: readonly number[]): string {
  return points.map(point => String.fromCodePoint(point)).join('')
}

/** §2: each run of whitespace becomes one U+0020, then leading/trailing U+0020 go. */
export function squash(s: string): string {
  const out: number[] = []
  let pendingSpace = false
  for (const point of codePoints(s)) {
    if (isWhitespace(point)) {
      pendingSpace = true
      continue
    }
    if (pendingSpace && out.length > 0) out.push(0x20)
    pendingSpace = false
    out.push(point)
  }
  return fromPoints(out)
}

/** Strips leading and trailing §2 whitespace only; interior runs are kept. */
export function trimWhitespace(s: string): string {
  const points = codePoints(s)
  let start = 0
  let end = points.length
  while (start < end && isWhitespace(points[start]!)) start += 1
  while (end > start && isWhitespace(points[end - 1]!)) end -= 1
  return fromPoints(points.slice(start, end))
}

/** §2 fold: full-width ASCII to ASCII, squash, then lower-case ASCII letters only. */
export function fold(s: string): string {
  const narrowed = codePoints(s).map(point => point >= 0xff01 && point <= 0xff5e ? point - 0xfee0 : point)
  const squashed = squash(fromPoints(narrowed))
  return fromPoints(codePoints(squashed).map(point => point >= 0x41 && point <= 0x5a ? point + 0x20 : point))
}

export function h(s: string): string {
  return createHash('sha256').update(s, 'utf8').digest('hex')
}

export function textHash(space: string, text: string): string {
  return h(`${space}:${fold(text)}`)
}

export function keyedId(kind: string, key: string): string {
  return `k:${h(`${kind}:${fold(key)}`).slice(0, 32)}`
}

export function lifeId(request: string): string {
  return h(request)
}

export function compareCodePoints(left: string, right: string): number {
  const a = codePoints(left)
  const b = codePoints(right)
  const length = Math.min(a.length, b.length)
  for (let index = 0; index < length; index += 1) {
    const difference = a[index]! - b[index]!
    if (difference !== 0) return difference
  }
  return a.length - b.length
}

/** UTF-16 code-unit order, as Dart's List<String>.sort() and JS `<` use. */
export function compareCodeUnits(left: string, right: string): number {
  return left < right ? -1 : left > right ? 1 : 0
}

/**
 * Compact JSON with object keys sorted by UTF-16 code unit (§2 fingerprint),
 * so migrated receipts hashed by the phone's lifeFingerprint keep matching.
 */
export function canonical(value: Json): string {
  if (value === null || typeof value !== 'object') return JSON.stringify(value)
  if (Array.isArray(value)) return `[${value.map(canonical).join(',')}]`
  const keys = Object.keys(value).sort(compareCodeUnits)
  return `{${keys.map(key => `${JSON.stringify(key)}:${canonical(value[key]!)}`).join(',')}}`
}

export function fingerprint(value: Json): string {
  return h(canonical(value))
}

/** §2 same: structural equality after squashing every string value (not keys). */
export function same(a: Json, b: Json): boolean {
  return equalJson(a, b, true)
}

/** Plain structural equality of JSON values; with `squashing`, strings compare via `same`. */
export function equalJson(a: Json, b: Json, squashing = false): boolean {
  if (typeof a === 'string' && typeof b === 'string') return squashing ? squash(a) === squash(b) : a === b
  if (a === null || b === null || typeof a !== 'object' || typeof b !== 'object') return a === b
  if (Array.isArray(a) || Array.isArray(b)) {
    if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length) return false
    return a.every((item, index) => equalJson(item, b[index]!, squashing))
  }
  const keys = Object.keys(a)
  if (keys.length !== Object.keys(b).length) return false
  return keys.every(key => Object.hasOwn(b, key) && equalJson(a[key]!, b[key]!, squashing))
}

const TIMESTAMP = /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,6})?Z$/
const DAY = /^([0-9]{4})-([0-9]{2})-([0-9]{2})$/
const KIND = /^[a-z_]{1,32}$/

const MOMENT = /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})$/

/** A todo's reminder: a wall-clock second with its offset, e.g. 2026-12-08T15:00:00+08:00. */
export function isMoment(value: unknown): value is string {
  return typeof value === 'string' && MOMENT.test(value) && isDay(value.slice(0, 10)) &&
    Number(value.slice(11, 13)) < 24 && Number(value.slice(14, 16)) < 60 && Number(value.slice(17, 19)) < 60 &&
    (value.endsWith('Z') || (Number(value.slice(20, 22)) < 24 && Number(value.slice(23, 25)) < 60))
}

export function isTimestamp(value: unknown): value is string {
  return typeof value === 'string' && TIMESTAMP.test(value)
}

/** §2 calendar day: proleptic Gregorian, pure arithmetic, years 0000-9999. */
export function isDay(value: unknown): value is string {
  if (typeof value !== 'string') return false
  const match = DAY.exec(value)
  if (!match) return false
  const year = Number(match[1])
  const month = Number(match[2])
  const day = Number(match[3])
  if (month < 1 || month > 12 || day < 1) return false
  const leap = (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0
  const lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
  return day <= lengths[month - 1]!
}

export function isKind(value: unknown): value is string {
  return typeof value === 'string' && KIND.test(value)
}
