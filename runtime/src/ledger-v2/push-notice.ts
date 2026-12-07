import {createCipheriv, createDecipheriv, randomBytes} from 'node:crypto'

// 12-hub-spec §2.7.1: a notification's content, encrypted to one phone's own notification key as a compact JWE
// (`dir`/`A256GCM`). The hub forwards it with a wake, the gateway passes it on, and only that phone's notification
// service extension (iOS) or messaging service (Android) opens it. Mirrors clients/flutter/lib/sync/push_notice.dart;
// shared vectors in tests/fixtures/push-notice/v1/vectors.json.

/**
 * The kinds of notice (board B ⑤): a result, a request to confirm, a reminder that a slot is due, and a message
 * in a conversation.
 */
export type NoticeKind = 'result' | 'approval' | 'reminder' | 'message'
/**
 * `tag` names what the notice replaces or withdraws on the phone (a schedule's reminder). It travels inside the
 * ciphertext: the copy beside it is only routing, and a hub or gateway could put any value there. `conversation`
 * and `message` name what opening the notice shows.
 */
export interface Notice {kind: NoticeKind, title: string, body: string, tag?: string, conversation?: string, message?: string}
export const NOTICE_TAG = /^[A-Za-z0-9_-]{1,64}$/u
/** A conversation or message id: printable ASCII that JSON leaves unescaped, so its bytes are its length. */
export const NOTICE_ID = /^[\x21\x23-\x5B\x5D-\x7E]{1,128}$/u

/** The one protected header, spelled one way on every end so the same input gives the same bytes. */
const HEADER = Buffer.from('{"alg":"dir","enc":"A256GCM"}').toString('base64url')
/** What the gateway and both phones accept. */
export const NOTICE_MAX_BYTES = 3000
/** Limits the phones enforce on the opened content (UTF-16 units), and byte caps keeping the JWE under 3000 bytes. */
export const TITLE_MAX = 120
export const BODY_MAX = 1024
const TITLE_BYTES = 360
const BODY_BYTES = 1400
const KINDS = new Set<string>(['result', 'approval', 'reminder', 'message'])
const optional = (value: unknown, pattern: RegExp): boolean => value === undefined || (typeof value === 'string' && pattern.test(value))

/** UTF-8 bytes of [text] as it stands inside the JSON plaintext (escapes counted), so the JWE stays under the cap. */
const jsonBytes = (text: string): number => Buffer.byteLength(JSON.stringify(text)) - 2

/**
 * [text] cut on a code point so it has at most [units] UTF-16 units and [bytes] UTF-8 bytes once JSON-escaped, an
 * ellipsis marking the cut (inside both limits). Both ends cut the same way.
 */
export function clip(text: string, units: number, bytes: number): string {
  if (text.length <= units && jsonBytes(text) <= bytes) return text
  let out = '', n = 0, b = 0
  for (const point of text) {
    const u = point.length, w = jsonBytes(point)
    if (n + u > units - 1 || b + w > bytes - 3) break
    out += point
    n += u
    b += w
  }
  return out + '…'
}

/** The plaintext, clipped, as the JSON both ends produce: keys in this order, no spaces. */
export function noticePlaintext(notice: Notice): string {
  const {kind, tag, conversation, message} = notice
  if (!KINDS.has(kind) || !optional(tag, NOTICE_TAG) || !optional(conversation, NOTICE_ID) || !optional(message, NOTICE_ID)) throw Error('invalid_notice')
  return JSON.stringify({kind, title: clip(notice.title, TITLE_MAX, TITLE_BYTES), body: clip(notice.body, BODY_MAX, BODY_BYTES), tag, conversation, message})
}

/** Encrypts [notice] to a phone's 32-byte notification key; [iv] is for the shared vectors only. */
export function sealNotice(key: Uint8Array, notice: Notice, iv: Uint8Array = randomBytes(12)): string {
  if (key.length !== 32 || iv.length !== 12) throw Error('invalid_notice_key')
  const cipher = createCipheriv('aes-256-gcm', key, iv)
  cipher.setAAD(Buffer.from(HEADER, 'ascii'))
  const ciphertext = Buffer.concat([cipher.update(noticePlaintext(notice), 'utf8'), cipher.final()])
  const compact = `${HEADER}..${Buffer.from(iv).toString('base64url')}.${ciphertext.toString('base64url')}.${cipher.getAuthTag().toString('base64url')}`
  if (compact.length > NOTICE_MAX_BYTES) throw Error('notice_too_large')
  return compact
}

/** Opens a notice as a phone would (tests and the vectors); null when anything is off. */
export function openNotice(key: Uint8Array, compact: string): Notice | null {
  try {
    const parts = compact.split('.')
    if (compact.length > NOTICE_MAX_BYTES || parts.length !== 5 || parts[1] !== '') return null
    const header = JSON.parse(Buffer.from(parts[0]!, 'base64url').toString()) as Record<string, unknown>
    if (Object.keys(header).length !== 2 || header.alg !== 'dir' || header.enc !== 'A256GCM') return null
    const iv = Buffer.from(parts[2]!, 'base64url'), tag = Buffer.from(parts[4]!, 'base64url')
    if (iv.length !== 12 || tag.length !== 16) return null
    const decipher = createDecipheriv('aes-256-gcm', key, iv)
    decipher.setAAD(Buffer.from(parts[0]!, 'ascii'))
    decipher.setAuthTag(tag)
    const plain = JSON.parse(Buffer.concat([decipher.update(Buffer.from(parts[3]!, 'base64url')), decipher.final()]).toString('utf8')) as Record<string, unknown>
    const {kind, title, body, tag: noticeTag, conversation, message} = plain
    if (typeof kind !== 'string' || !KINDS.has(kind) || typeof title !== 'string' || typeof body !== 'string' || title.length > TITLE_MAX || body.length > BODY_MAX) return null
    if (!optional(noticeTag, NOTICE_TAG) || !optional(conversation, NOTICE_ID) || !optional(message, NOTICE_ID)) return null
    return {kind: kind as NoticeKind, title, body, ...(noticeTag === undefined ? {} : {tag: noticeTag as string}), ...(conversation === undefined ? {} : {conversation: conversation as string}), ...(message === undefined ? {} : {message: message as string})}
  } catch {
    return null
  }
}
