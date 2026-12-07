import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import {resolve} from 'node:path'
import {NOTICE_MAX_BYTES, clip, openNotice, sealNotice, type Notice} from '../src/ledger-v2/push-notice.js'

// 12-hub-spec §2.7.1 on the desktop: the shared notice vectors (the phone runs the same file).

interface Vectors {key: string, vectors: {name: string, notice: Notice, iv: string, plaintext: string, compact: string}[], rejects: {name: string, key?: string, compact: string}[]}
const vectorsPath = resolve(import.meta.dirname, '../../../tests/fixtures/push-notice/v1/vectors.json')
const bytes = (text: string) => Buffer.from(text, 'base64url')

test('shared vectors: the same notice and iv give the same JWE, which opens to the clipped notice', async () => {
  const {key, vectors, rejects} = JSON.parse(await readFile(vectorsPath, 'utf8')) as Vectors
  assert.ok(vectors.length >= 5 && rejects.length >= 5)
  for (const v of vectors) {
    assert.equal(sealNotice(bytes(key), v.notice, bytes(v.iv)), v.compact, v.name)
    assert.deepEqual(openNotice(bytes(key), v.compact), JSON.parse(v.plaintext), v.name)
    assert.ok(v.compact.length <= NOTICE_MAX_BYTES)
  }
  for (const r of rejects) assert.equal(openNotice(bytes(r.key ?? key), r.compact), null, r.name)
})

test('a fresh iv each time; the longest content still fits the gateway', () => {
  const key = new Uint8Array(32).fill(1), notice: Notice = {kind: 'approval', title: '需'.repeat(500), body: '😀'.repeat(3000)}
  const a = sealNotice(key, notice), b = sealNotice(key, notice)
  assert.notEqual(a, b)
  assert.ok(a.length <= NOTICE_MAX_BYTES)
  // Escapes count: a body of newlines or control characters still fits.
  for (const body of ['\n'.repeat(1024), '\u0001'.repeat(1024), '"'.repeat(1024)]) assert.ok(sealNotice(key, {kind: 'result', title: 'x'.repeat(120), body}).length <= NOTICE_MAX_BYTES)
  assert.throws(() => sealNotice(new Uint8Array(16), notice), /invalid_notice_key/)
  assert.throws(() => sealNotice(key, {...notice, kind: 'other' as never}), /invalid_notice/)
  // Every optional field at its longest still fits, on the longest kind.
  const id = '~'.repeat(128), full: Notice = {...notice, tag: 'x'.repeat(64), conversation: id, message: id}
  const opened = openNotice(key, sealNotice(key, full))!
  assert.deepEqual([opened.tag, opened.conversation, opened.message], [full.tag, id, id])
  for (const bad of ['', 'x'.repeat(129), 'a"b', 'a\\b', 'a b', 'é'])
    for (const field of ['conversation', 'message'] as const) assert.throws(() => sealNotice(key, {...notice, [field]: bad}), /invalid_notice/, `${field} ${JSON.stringify(bad)}`)
})

test('clip never splits a surrogate pair and marks the cut', () => {
  assert.equal(clip('abc', 3, 10), 'abc')
  assert.equal(clip('abcd', 3, 10), 'ab…')
  assert.equal(clip('😀😀😀', 4, 100), '😀…')
  assert.equal(clip('长长长长', 10, 9), '长长…')
})
