import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {backgroundAllows, backgroundOwner, cachedOwns, type SeenDevice} from '../src/ledger-v2/background-owner.js'
import {parseRecoveryCode, newRecoveryCode} from '../src/ledger-v2/sync-crypto.js'

// S7, mirroring clients/flutter/test/sync/background_owner_test.dart.

const now = 1_000_000_000_000
const minutes = (n: number) => n * 60_000
const seen = (entries: Record<string, [number, string | null]>) =>
  new Map<string, SeenDevice>(Object.entries(entries).map(([d, [ago, kind]]) => [d, {at: now - ago, kind}]))

test('auto prefers the lowest recently seen desktop, else the lowest phone', () => {
  const s = seen({p1: [minutes(1), 'phone'], d2: [minutes(5), 'desktop'], d1: [minutes(40), 'desktop']})
  const members = ['p1', 'd1', 'd2']
  assert.equal(backgroundOwner({members, seen: s, preference: 'auto', now, work: 'extraction'}), 'd2')
  // d1 is within two days for the rest of the work.
  assert.equal(backgroundOwner({members, seen: s, preference: 'auto', now, work: 'all'}), 'd1')
  const phones = seen({p2: [minutes(1), 'phone'], p1: [minutes(2), 'phone']})
  assert.equal(backgroundOwner({members: ['p2', 'p1'], seen: phones, preference: 'auto', now, work: 'extraction'}), 'p1')
})

test('a preferred member owns while seen within the window; nobody fresh means no owner', () => {
  const s = seen({p1: [minutes(10), 'phone'], d1: [minutes(1), 'desktop']})
  assert.equal(backgroundOwner({members: ['p1', 'd1'], seen: s, preference: 'p1', now, work: 'extraction'}), 'p1')
  const stale = seen({p1: [minutes(31), 'phone'], d1: [minutes(1), 'desktop']})
  assert.equal(backgroundOwner({members: ['p1', 'd1'], seen: stale, preference: 'p1', now, work: 'extraction'}), 'd1')
  // A preference outside the members does not count.
  assert.equal(backgroundOwner({members: ['d1'], seen: seen({x: [0, 'desktop'], d1: [0, 'desktop']}), preference: 'x', now, work: 'all'}), 'd1')
  assert.equal(backgroundOwner({members: ['p1'], seen: seen({p1: [minutes(31), 'phone']}), preference: 'auto', now, work: 'extraction'}), null)
})

test('a desktop that learns no memories never owns extraction, even when chosen; the rest of the work stays its', () => {
  // A desktop without memory models stays online to sync: it must not take extraction from the phone that has them.
  const s = seen({p1: [0, 'phone'], d1: [minutes(1), 'desktop']})
  const off = new Set(['d1'])
  assert.equal(backgroundOwner({members: ['p1', 'd1'], seen: s, preference: 'auto', now, work: 'extraction', extractionOff: off}), 'p1')
  assert.equal(backgroundOwner({members: ['p1', 'd1'], seen: s, preference: 'd1', now, work: 'extraction', extractionOff: off}), 'p1')
  assert.equal(backgroundOwner({members: ['p1', 'd1'], seen: s, preference: 'auto', now, work: 'all', extractionOff: off}), 'd1')
  // Alone, nobody can extract.
  assert.equal(backgroundOwner({members: ['d1'], seen: s, preference: 'auto', now, work: 'extraction', extractionOff: off}), null)
})

test('the cached decision expires with the takeover window and allows everything when never synced', t => {
  const dir = mkdtempSync(join(tmpdir(), 'nova-owner-'))
  t.after(() => rmSync(dir, {recursive: true, force: true}))
  assert.equal(cachedOwns(dir, 'all'), null)
  assert.equal(backgroundAllows(dir, 'all'), true)
  assert.equal(backgroundAllows(null, 'extraction'), true)
  writeFileSync(join(dir, 'sync-owner.json'), JSON.stringify({extraction: true, all: false, at: now}))
  assert.equal(cachedOwns(dir, 'extraction', now + minutes(29)), true)
  assert.equal(cachedOwns(dir, 'extraction', now + minutes(31)), false)
  assert.equal(cachedOwns(dir, 'all', now), false)
  // Offline grace is the shortest takeover for every kind of work; a sole member keeps everything.
  writeFileSync(join(dir, 'sync-owner.json'), JSON.stringify({extraction: true, all: true, at: now}))
  assert.equal(cachedOwns(dir, 'all', now + minutes(31)), false)
  writeFileSync(join(dir, 'sync-owner.json'), JSON.stringify({extraction: true, all: true, sole: true, at: now}))
  assert.equal(cachedOwns(dir, 'all', now + minutes(60 * 24 * 7)), true)
  writeFileSync(join(dir, 'sync-owner.json'), '{broken')
  assert.equal(cachedOwns(dir, 'all'), false)
})

test('recovery codes use 31 letters without L, and old codes with L still parse', () => {
  for (let i = 0; i < 50; i += 1) assert.match(newRecoveryCode(), /^[A-HJKMNP-Z2-9]{24}$/u)
  assert.equal(parseRecoveryCode('abcd-efgh-jklm-npqr-stuv-wxyz'), 'ABCDEFGHJKLMNPQRSTUVWXYZ')
  assert.equal(parseRecoveryCode('ABCD-EFGH-JKIM-NPQR-STUV-WXYZ'), null)
})
