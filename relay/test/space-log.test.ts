import assert from 'node:assert/strict';
import {mkdtempSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {test} from 'node:test';
import {RelayError, type RelayPrincipal, type SpaceLogAuthority, type SpaceLogEntry, type SpaceLogSnapshot} from '../src/protocol.js';
import {SpaceLogStore, type SpaceLogOptions} from '../src/space-log.js';

const phone: RelayPrincipal = {space: 's1', device: 'phone', epoch: 1};
const desktop: RelayPrincipal = {space: 's1', device: 'desktop', epoch: 1};
const other: RelayPrincipal = {space: 's2', device: 'tablet', epoch: 1};

const entry = (t: number, p = phone, body = 'YQ=='): SpaceLogEntry =>
  ({v: 1, space: p.space, id: `r-${t}`, from: p.device, epoch: 1, body, sig: 'Yg=='});
const snapshot = (snapshotSeq: number, parts: string[] = ['c25hcA=='], p = desktop): SpaceLogSnapshot =>
  ({v: 1, space: p.space, snapshotSeq, from: p.device, epoch: 1, parts, sig: 'c2ln'});

function setup(options: SpaceLogOptions = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'relay-space-log-'));
  const members = new Map<string, Set<string>>([['s1', new Set(['phone', 'desktop'])], ['s2', new Set(['tablet'])]]);
  let clock = 1_000_000;
  const authority: SpaceLogAuthority = {
    assertActive(p) {
      if (!members.get(p.space)?.has(p.device) || p.epoch !== 1) throw new RelayError('device_inactive');
    },
    assertCanAppendLog() {},
    assertCanWriteSnapshot() {},
    isSoleMember: p => members.get(p.space)!.size === 1,
  };
  const path = join(dir, 'log.sqlite');
  let store = new SpaceLogStore(path, authority, {now: () => clock, ...options});
  return {
    get store() {
      return store;
    },
    members,
    tick(ms: number) {
      clock += ms;
    },
    restart() {
      store.close();
      store = new SpaceLogStore(path, authority, {now: () => clock, ...options});
    },
    close() {
      store.close();
      rmSync(dir, {recursive: true, force: true});
    },
  };
}

test('dedup: a new t is ok, the same record is duplicate, a different one is conflict, a compacted one is compacted', () => {
  const f = setup();
  try {
    assert.deepEqual(f.store.append(phone, 'ledger', entry(5)), {status: 'ok', seq: 1});
    assert.deepEqual(f.store.append(desktop, 'ledger', entry(5, desktop)), {status: 'ok', seq: 2});
    assert.deepEqual(f.store.append(phone, 'ledger', entry(9)), {status: 'ok', seq: 3});
    f.restart();
    assert.deepEqual(f.store.append(phone, 'ledger', entry(5)), {status: 'duplicate', seq: 1});
    assert.deepEqual(f.store.append(phone, 'ledger', entry(5, phone, 'Yw==')), {status: 'conflict'});
    // Below the sender's maximum and never stored: the hub cannot tell, so it refuses to write it.
    assert.deepEqual(f.store.append(phone, 'ledger', entry(7)), {status: 'compacted'});
    assert.equal(f.store.putSnapshot(desktop, 'ledger', snapshot(2), 2), 'ok');
    assert.deepEqual(f.store.append(phone, 'ledger', entry(5)), {status: 'compacted'});
    assert.deepEqual(f.store.append(phone, 'ledger', entry(9)), {status: 'duplicate', seq: 3});
    assert.deepEqual(f.store.status(phone, 'ledger').maxT, {phone: 9, desktop: 5});
    assert.throws(() => f.store.append(phone, 'ledger', {...entry(1), id: 'e1'}), /invalid_log_entry/);
    assert.throws(() => f.store.append(phone, 'ledger', {...entry(1), from: 'desktop'}), /sender_mismatch/);
  } finally {
    f.close();
  }
});

test('compaction expires old cursors, drops dedup rows, and stale snapshots are refused', () => {
  const f = setup();
  try {
    for (let t = 1; t <= 4; t++) f.store.append(phone, 'ledger', entry(t));
    assert.throws(() => f.store.putSnapshot(desktop, 'ledger', snapshot(5), 0), /invalid_snapshot_seq/);
    assert.throws(() => f.store.putSnapshot(desktop, 'ledger', snapshot(2), 3), /invalid_cursor/);
    assert.equal(f.store.putSnapshot(desktop, 'ledger', snapshot(3, ['YQ==', 'Yg==']), 3), 'ok');
    f.restart();
    assert.throws(() => f.store.read(phone, 'ledger', {after: 2}), /cursor_expired/);
    const page = f.store.read(phone, 'ledger', {after: 3});
    assert.deepEqual(page.entries.map(e => e.seq), [4]);
    assert.equal(page.lastSeq, 4);
    assert.equal(page.hasMore, false);
    assert.equal(f.store.putSnapshot(desktop, 'ledger', snapshot(2), 0), 'stale');
    assert.deepEqual(f.store.getSnapshot(phone, 'ledger')?.parts, ['YQ==', 'Yg==']);
    const status = f.store.status(phone, 'ledger');
    assert.deepEqual({...status, maxT: undefined}, {lastSeq: 4, floorSeq: 3, snapshotSeq: 3, maxT: undefined, tailBytes: status.tailBytes, overQuota: false});
    assert.ok(status.tailBytes > 0);
  } finally {
    f.close();
  }
});

test('a multipart snapshot replaces the previous one whole and each part stays within the record limit', () => {
  const f = setup({maxEntryBytes: 120, maxSnapshotBytes: 200});
  try {
    f.store.append(phone, 'ledger', entry(1));
    f.store.append(phone, 'ledger', entry(2));
    assert.equal(f.store.putSnapshot(desktop, 'ledger', snapshot(1, ['YWFh', 'YmJi', 'Y2Nj']), 0), 'ok');
    assert.equal(f.store.putSnapshot(desktop, 'ledger', snapshot(2, ['ZGRk']), 1), 'ok');
    assert.deepEqual(f.store.getSnapshot(desktop, 'ledger')?.parts, ['ZGRk']);
    assert.throws(() => f.store.putSnapshot(desktop, 'ledger', snapshot(2, ['YWFh'.repeat(31)]), 1), /message_too_large/);
    assert.throws(() => f.store.putSnapshot(desktop, 'ledger', snapshot(2, ['YWFh'.repeat(26), 'YWFh'.repeat(26)]), 1), /message_too_large/);
    // Many tiny parts are refused by count before any of them is decoded.
    const many = Array.from({length: 9}, () => 'YWFh');
    assert.throws(() => f.store.putSnapshot(desktop, 'ledger', snapshot(2, many), 1), /invalid_log_snapshot/);
    assert.throws(() => f.store.putSnapshot(desktop, 'ledger', snapshot(2, []), 1), /invalid_log_snapshot/);
    assert.throws(() => f.store.putSnapshot(desktop, 'ledger', snapshot(2, ['not base64!']), 1), /invalid_encoding/);
    assert.deepEqual(f.store.getSnapshot(desktop, 'ledger')?.parts, ['ZGRk']);
  } finally {
    f.close();
  }
});

test('quota: within the grace a write is accepted with overQuota, past it capacity; a snapshot is still accepted', () => {
  const big = 'YWFh'.repeat(20);
  const size = JSON.stringify(entry(1, phone, big)).length;
  const f = setup({quotaBytes: size * 2, graceBytes: size});
  try {
    assert.deepEqual(f.store.append(phone, 'ledger', entry(1, phone, big)), {status: 'ok', seq: 1});
    assert.deepEqual(f.store.append(phone, 'conversations', entry(2, phone, big)), {status: 'ok', seq: 1});
    assert.deepEqual(f.store.append(phone, 'ledger', entry(3, phone, big)), {status: 'ok', seq: 2, overQuota: true});
    assert.equal(f.store.status(phone, 'settings').overQuota, true);
    assert.deepEqual(f.store.append(phone, 'ledger', entry(4, phone, big)), {status: 'capacity'});
    // The refused record never moved the sender's maximum, so it can be sent again later.
    assert.deepEqual(f.store.status(phone, 'ledger').maxT, {phone: 3});
    assert.deepEqual(f.store.append(other, 'ledger', entry(1, other, big)), {status: 'ok', seq: 1});
    assert.equal(f.store.putSnapshot(desktop, 'ledger', snapshot(2), 2), 'ok');
    assert.equal(f.store.status(phone, 'ledger').overQuota, false);
    assert.equal(f.store.append(phone, 'ledger', entry(4, phone, big)).status, 'ok');
  } finally {
    f.close();
  }
});

test('snapshot writes are rate limited per Space, even rewriting the same seq', () => {
  const f = setup({snapshotsPerMinute: 2});
  try {
    f.store.append(phone, 'ledger', entry(1));
    assert.equal(f.store.putSnapshot(desktop, 'ledger', snapshot(1), 0), 'ok');
    assert.equal(f.store.putSnapshot(desktop, 'ledger', snapshot(1), 0), 'ok');
    assert.throws(() => f.store.putSnapshot(desktop, 'ledger', snapshot(1), 0), /rate_limited/);
    assert.equal(f.store.putSnapshot(other, 'ledger', snapshot(0, undefined, other), 0), 'ok');
    f.tick(60_000);
    assert.equal(f.store.putSnapshot(desktop, 'ledger', snapshot(1), 1), 'ok');
  } finally {
    f.close();
  }
});

test('a snapshot that grows a Space past quota and grace is refused; one that frees space is taken', () => {
  const big = 'YWFh'.repeat(20);
  const size = JSON.stringify(entry(1, phone, big)).length;
  const f = setup({quotaBytes: size * 2, graceBytes: 1});
  try {
    f.store.append(phone, 'ledger', entry(1, phone, big));
    f.store.append(phone, 'ledger', entry(2, phone, big));
    assert.throws(() => f.store.putSnapshot(desktop, 'ledger', snapshot(2, [big]), 0), /capacity_exceeded/);
    assert.equal(f.store.putSnapshot(desktop, 'ledger', snapshot(2, [big]), 2), 'ok');
  } finally {
    f.close();
  }
});

test('more appends per minute than allowed get rate, and the next minute is open again', () => {
  const f = setup({appendsPerMinute: 2});
  try {
    assert.equal(f.store.append(phone, 'ledger', entry(1)).status, 'ok');
    assert.equal(f.store.append(desktop, 'settings', entry(1, desktop)).status, 'ok');
    assert.deepEqual(f.store.append(phone, 'ledger', entry(2)), {status: 'rate'});
    // A retry of a stored record is answered without counting.
    assert.deepEqual(f.store.append(phone, 'ledger', entry(1)), {status: 'duplicate', seq: 1});
    assert.equal(f.store.append(other, 'ledger', entry(1, other)).status, 'ok');
    f.tick(60_000);
    assert.equal(f.store.append(phone, 'ledger', entry(2)).status, 'ok');
  } finally {
    f.close();
  }
});

test('logs of a Space are independent, and unknown log names are refused', () => {
  const f = setup();
  try {
    f.store.append(phone, 'ledger', entry(1));
    f.store.append(phone, 'ledger', entry(2));
    assert.deepEqual(f.store.append(phone, 'conversations', entry(1)), {status: 'ok', seq: 1});
    f.store.putSnapshot(desktop, 'ledger', snapshot(2), 2);
    assert.deepEqual(f.store.read(phone, 'conversations').entries.map(e => e.seq), [1]);
    assert.equal(f.store.getSnapshot(phone, 'conversations'), null);
    assert.equal(f.store.status(phone, 'settings').lastSeq, 0);
    for (const log of ['sources', 'derived']) {
      assert.deepEqual(f.store.append(phone, log, entry(1)), {status: 'ok', seq: 1});
      assert.deepEqual(f.store.read(phone, log).entries.map(e => e.seq), [1]);
    }
    assert.throws(() => f.store.append(phone, 'mail', entry(3)), /invalid_log/);
    assert.throws(() => f.store.append(phone, 'source', entry(3)), /invalid_log/);
    assert.throws(() => f.store.read(phone, '../ledger'), /invalid_log/);
  } finally {
    f.close();
  }
});

test('deleteLog: not_sole while others are members, changed when the log moved on, then ok and idempotent', () => {
  const f = setup();
  try {
    f.store.append(phone, 'ledger', entry(1));
    f.store.append(phone, 'conversations', entry(1));
    assert.equal(f.store.deleteLog(phone, 'ledger', 1), 'not_sole');
    f.members.get('s1')!.delete('desktop');
    assert.equal(f.store.deleteLog(phone, 'ledger', 0), 'changed');
    assert.equal(f.store.deleteLog(phone, 'ledger', 1), 'ok');
    assert.equal(f.store.deleteLog(phone, 'ledger', 1), 'ok');
    assert.equal(f.store.status(phone, 'ledger').lastSeq, 0);
    assert.equal(f.store.status(phone, 'conversations').lastSeq, 1);
    assert.throws(() => f.store.read(desktop, 'ledger'), /device_inactive/);
  } finally {
    f.close();
  }
});

test('reads page by limit and byte budget', () => {
  const f = setup({maxPageSize: 3});
  try {
    for (let t = 1; t <= 5; t++) f.store.append(phone, 'ledger', entry(t));
    const first = f.store.read(phone, 'ledger', {after: 0});
    assert.deepEqual(first.entries.map(e => e.seq), [1, 2, 3]);
    assert.equal(first.hasMore, true);
    const tight = f.store.read(phone, 'ledger', {after: 3, maxBytes: 1});
    assert.deepEqual(tight.entries.map(e => e.seq), [4]);
    assert.deepEqual(f.store.read(phone, 'ledger', {limit: 256}).entries.length, 3);
    assert.throws(() => f.store.read(phone, 'ledger', {limit: 0}), /invalid_limit/);
  } finally {
    f.close();
  }
});

test('a sources snapshot is taken from a desktop only; its history stays when another device writes one', () => {
  const f = setup();
  try {
    f.store.append(phone, 'sources', entry(1));
    f.store.append(phone, 'sources', entry(2));
    for (const kind of ['phone', null, 'tablet']) {
      assert.throws(() => f.store.putSnapshot(phone, 'sources', snapshot(2, ['c25hcA=='], phone), 2, kind), /snapshot_not_allowed/);
    }
    assert.equal(f.store.read(phone, 'sources', {after: 0}).entries.length, 2, 'nothing was compacted');
    assert.equal(f.store.getSnapshot(phone, 'sources'), null);
    assert.equal(f.store.putSnapshot(desktop, 'sources', snapshot(2), 2, 'desktop'), 'ok');
    assert.equal(f.store.read(desktop, 'sources', {after: 2}).entries.length, 0);
    // Other logs keep their rule: any member writes their snapshots.
    f.store.append(phone, 'ledger', entry(3));
    assert.equal(f.store.putSnapshot(phone, 'ledger', snapshot(1, ['c25hcA=='], phone), 1, 'phone'), 'ok');
  } finally {
    f.close();
  }
});
