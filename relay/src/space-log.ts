import {createHash} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import {
  assertLogName,
  assertPrincipal,
  encodeLogEntry,
  encodeLogSnapshot,
  RelayError,
  validateLogEntry,
  validateLogSnapshot,
  type LogName,
  type RelayPrincipal,
  type SpaceLogAuthority,
  type SpaceLogEntry,
  type SpaceLogSnapshot,
} from './protocol.js';

/** Log v2 (12-hub-spec §2): several blind logs per Space, per-sender dedup, quota with grace, multipart snapshots. */

export interface SpaceLogOptions {
  maxEntryBytes?: number;
  maxSnapshotBytes?: number;
  quotaBytes?: number;
  graceBytes?: number;
  appendsPerMinute?: number;
  snapshotsPerMinute?: number;
  maxPageSize?: number;
  now?: () => number;
}

export type AppendResult =
  | {status: 'ok' | 'duplicate'; seq: number; overQuota?: boolean}
  | {status: 'compacted' | 'conflict' | 'capacity' | 'rate'};

export interface SpaceLogPage {
  entries: {seq: number; entry: SpaceLogEntry}[];
  lastSeq: number;
  hasMore: boolean;
}

export interface SpaceLogStatus {
  lastSeq: number;
  floorSeq: number;
  snapshotSeq: number;
  maxT: Record<string, number>;
  tailBytes: number;
  overQuota: boolean;
}

interface Meta {last_seq: number; floor_seq: number; snapshot_seq: number; snapshot_payload: string | null}

const defaults = {
  maxEntryBytes: 65_536,
  maxSnapshotBytes: 32 * 1024 * 1024,
  quotaBytes: 256 * 1024 * 1024,
  graceBytes: 1024 * 1024,
  appendsPerMinute: 600,
  snapshotsPerMinute: 6,
  maxPageSize: 100,
};

const entryT = (id: string) => Number(id.slice(2));

export class SpaceLogStore {
  private readonly db: DatabaseSync;
  readonly limits: typeof defaults;
  private readonly clock: () => number;
  private readonly rates = new Map<string, {start: number; count: number}>();

  constructor(
    path: string,
    private readonly authority: SpaceLogAuthority,
    options: SpaceLogOptions = {},
  ) {
    if (!authority || typeof authority.assertActive !== 'function' || typeof authority.isSoleMember !== 'function') {
      throw new RelayError('authority_required');
    }
    this.limits = {...defaults};
    for (const key of Object.keys(defaults) as (keyof typeof defaults)[]) {
      const value = options[key] ?? defaults[key];
      if (!Number.isSafeInteger(value) || value < 1) throw new RelayError('invalid_options');
      this.limits[key] = value;
    }
    this.clock = options.now ?? Date.now;
    this.db = new DatabaseSync(path);
    this.db.exec(`PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA busy_timeout=5000;
      CREATE TABLE IF NOT EXISTS log_meta (
        space TEXT NOT NULL, log TEXT NOT NULL,
        last_seq INTEGER NOT NULL DEFAULT 0, floor_seq INTEGER NOT NULL DEFAULT 0, snapshot_seq INTEGER NOT NULL DEFAULT 0,
        snapshot_payload TEXT, snapshot_bytes INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(space, log));
      CREATE TABLE IF NOT EXISTS log_entries (
        space TEXT NOT NULL, log TEXT NOT NULL, seq INTEGER NOT NULL,
        sender TEXT NOT NULL, t INTEGER NOT NULL, digest TEXT NOT NULL, payload TEXT NOT NULL, bytes INTEGER NOT NULL,
        PRIMARY KEY(space, log, seq));
      CREATE UNIQUE INDEX IF NOT EXISTS log_entries_sender ON log_entries(space, log, sender, t);
      CREATE TABLE IF NOT EXISTS log_senders (
        space TEXT NOT NULL, log TEXT NOT NULL, sender TEXT NOT NULL, max_t INTEGER NOT NULL,
        PRIMARY KEY(space, log, sender));`);
  }

  private transaction<T>(operation: () => T): T {
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const result = operation();
      this.db.exec('COMMIT');
      return result;
    } catch (error) {
      this.db.exec('ROLLBACK');
      throw error;
    }
  }

  private active(p: RelayPrincipal, log: string): asserts log is LogName {
    this.authority.assertActive(p);
    assertPrincipal(p);
    assertLogName(log);
  }

  private meta(space: string, log: string): Meta {
    const row = this.db
      .prepare('SELECT last_seq, floor_seq, snapshot_seq, snapshot_payload FROM log_meta WHERE space=? AND log=?')
      .get(space, log) as unknown as Meta | undefined;
    return row ?? {last_seq: 0, floor_seq: 0, snapshot_seq: 0, snapshot_payload: null};
  }

  /** Bytes the Space holds: records and snapshots of all its logs. */
  private used(space: string): number {
    const entries = this.db.prepare('SELECT coalesce(sum(bytes), 0) AS n FROM log_entries WHERE space=?').get(space)!;
    const snapshots = this.db.prepare('SELECT coalesce(sum(snapshot_bytes), 0) AS n FROM log_meta WHERE space=?').get(space)!;
    return Number(entries.n) + Number(snapshots.n);
  }

  private rate(key: string, limit = this.limits.appendsPerMinute): boolean {
    const now = this.clock();
    let bucket = this.rates.get(key);
    if (!bucket || now - bucket.start >= 60_000) {
      bucket = {start: now, count: 0};
      this.rates.set(key, bucket);
    }
    return ++bucket.count <= limit;
  }

  append(p: RelayPrincipal, log: string, entry: SpaceLogEntry): AppendResult {
    this.active(p, log);
    validateLogEntry(entry, p, this.limits.maxEntryBytes);
    this.authority.assertCanAppendLog(p, entry);
    const payload = encodeLogEntry(entry);
    const bytes = Buffer.byteLength(payload);
    const digest = createHash('sha256').update(payload).digest('base64url');
    const t = entryT(entry.id);
    return this.transaction((): AppendResult => {
      const sender = this.db
        .prepare('SELECT max_t FROM log_senders WHERE space=? AND log=? AND sender=?')
        .get(p.space, log, p.device);
      const maxT = sender ? Number(sender.max_t) : 0;
      if (t <= maxT) {
        const kept = this.db
          .prepare('SELECT seq, digest FROM log_entries WHERE space=? AND log=? AND sender=? AND t=?')
          .get(p.space, log, p.device, t);
        if (!kept) return {status: 'compacted'};
        return kept.digest === digest ? {status: 'duplicate', seq: Number(kept.seq)} : {status: 'conflict'};
      }
      if (!this.rate(p.space)) return {status: 'rate'};
      const after = this.used(p.space) + bytes;
      if (after > this.limits.quotaBytes + this.limits.graceBytes) return {status: 'capacity'};
      this.db.prepare('INSERT OR IGNORE INTO log_meta(space, log) VALUES (?, ?)').run(p.space, log);
      const seq = this.meta(p.space, log).last_seq + 1;
      this.db.prepare('UPDATE log_meta SET last_seq=? WHERE space=? AND log=?').run(seq, p.space, log);
      this.db
        .prepare('INSERT INTO log_entries VALUES (?, ?, ?, ?, ?, ?, ?, ?)')
        .run(p.space, log, seq, p.device, t, digest, payload, bytes);
      this.db
        .prepare('INSERT INTO log_senders VALUES (?, ?, ?, ?) ON CONFLICT DO UPDATE SET max_t=excluded.max_t')
        .run(p.space, log, p.device, t);
      return after > this.limits.quotaBytes ? {status: 'ok', seq, overQuota: true} : {status: 'ok', seq};
    });
  }

  read(p: RelayPrincipal, log: string, options: {after?: number; limit?: number; maxBytes?: number} = {}): SpaceLogPage {
    this.active(p, log);
    const after = options.after ?? 0;
    if (!Number.isSafeInteger(after) || after < 0) throw new RelayError('invalid_cursor');
    // A larger page than the hub serves is clamped; hasMore tells the reader to continue.
    const asked = options.limit ?? this.limits.maxPageSize;
    if (!Number.isSafeInteger(asked) || asked < 1) throw new RelayError('invalid_limit');
    const limit = Math.min(asked, this.limits.maxPageSize);
    const maxBytes = options.maxBytes ?? Number.MAX_SAFE_INTEGER;
    const meta = this.meta(p.space, log);
    if (after < meta.floor_seq) throw new RelayError('cursor_expired');
    const entries: SpaceLogPage['entries'] = [];
    let bytes = 0;
    let last = after;
    for (const row of this.db
      .prepare('SELECT seq, payload FROM log_entries WHERE space=? AND log=? AND seq>? ORDER BY seq LIMIT ?')
      .iterate(p.space, log, after, limit)) {
      const size = String(row.payload).length + 32;
      if (entries.length && bytes + size > maxBytes) break;
      bytes += size;
      entries.push({seq: Number(row.seq), entry: JSON.parse(String(row.payload)) as SpaceLogEntry});
      last = Number(row.seq);
    }
    return {entries, lastSeq: meta.last_seq, hasMore: last < meta.last_seq};
  }

  status(p: RelayPrincipal, log: string): SpaceLogStatus {
    this.active(p, log);
    const meta = this.meta(p.space, log);
    const maxT: Record<string, number> = {};
    for (const row of this.db.prepare('SELECT sender, max_t FROM log_senders WHERE space=? AND log=?').all(p.space, log)) {
      maxT[String(row.sender)] = Number(row.max_t);
    }
    const tail = this.db
      .prepare('SELECT coalesce(sum(bytes), 0) AS n FROM log_entries WHERE space=? AND log=? AND seq>?')
      .get(p.space, log, meta.snapshot_seq)!;
    return {
      lastSeq: meta.last_seq,
      floorSeq: meta.floor_seq,
      snapshotSeq: meta.snapshot_seq,
      maxT,
      tailBytes: Number(tail.n),
      overQuota: this.used(p.space) > this.limits.quotaBytes,
    };
  }

  /**
   * Atomically replaces the snapshot and drops records (and their dedup rows) up to compactThrough. `kind` is what the
   * device says it is (x-nova-device-kind): only a desktop holds the `sources` log's state (docs/specs/space-source-sync.md),
   * so a snapshot of it from anything else (an older phone writing an empty one) would compact the phones' inputs away.
   */
  putSnapshot(p: RelayPrincipal, log: string, snapshot: SpaceLogSnapshot, compactThrough: number, kind: string | null = null): 'ok' | 'stale' {
    if (log === 'sources' && kind !== 'desktop') throw new RelayError('snapshot_not_allowed');
    this.active(p, log);
    validateLogSnapshot(snapshot, p, this.limits.maxEntryBytes, Math.min(this.limits.maxSnapshotBytes, this.limits.quotaBytes));
    this.authority.assertCanWriteSnapshot(p, snapshot);
    if (!Number.isSafeInteger(compactThrough) || compactThrough < 0 || compactThrough > snapshot.snapshotSeq) {
      throw new RelayError('invalid_cursor');
    }
    const payload = encodeLogSnapshot(snapshot);
    const bytes = Buffer.byteLength(payload);
    return this.transaction(() => {
      this.db.prepare('INSERT OR IGNORE INTO log_meta(space, log) VALUES (?, ?)').run(p.space, log);
      const meta = this.meta(p.space, log);
      if (snapshot.snapshotSeq > meta.last_seq) throw new RelayError('invalid_snapshot_seq');
      if (snapshot.snapshotSeq < meta.snapshot_seq) return 'stale';
      // Each write may move up to maxSnapshotBytes: a Space gets a few per minute, not the append rate.
      if (!this.rate(`snapshot:${p.space}`, this.limits.snapshotsPerMinute)) throw new RelayError('rate_limited');
      // Snapshots count toward the quota. Over it, one is still taken when it does not grow the Space (it frees space).
      const before = this.used(p.space);
      const old = this.db.prepare('SELECT snapshot_bytes AS n FROM log_meta WHERE space=? AND log=?').get(p.space, log)!;
      const freed = this.db
        .prepare('SELECT coalesce(sum(bytes), 0) AS n FROM log_entries WHERE space=? AND log=? AND seq<=?')
        .get(p.space, log, compactThrough)!;
      const after = before - Number(old.n) - Number(freed.n) + bytes;
      if (after > before && after > this.limits.quotaBytes + this.limits.graceBytes) throw new RelayError('capacity_exceeded');
      this.db.prepare('DELETE FROM log_entries WHERE space=? AND log=? AND seq<=?').run(p.space, log, compactThrough);
      this.db
        .prepare('UPDATE log_meta SET floor_seq=max(floor_seq, ?), snapshot_seq=?, snapshot_payload=?, snapshot_bytes=? WHERE space=? AND log=?')
        .run(compactThrough, snapshot.snapshotSeq, payload, bytes, p.space, log);
      return 'ok';
    });
  }

  getSnapshot(p: RelayPrincipal, log: string): SpaceLogSnapshot | null {
    this.active(p, log);
    const meta = this.meta(p.space, log);
    return meta.snapshot_payload ? (JSON.parse(meta.snapshot_payload) as SpaceLogSnapshot) : null;
  }

  /** Turning sync off (12-hub-spec §2.6). The member chain stays. Idempotent. */
  deleteLog(p: RelayPrincipal, log: string, expectLastSeq: number): 'ok' | 'changed' | 'not_sole' {
    this.active(p, log);
    if (!Number.isSafeInteger(expectLastSeq) || expectLastSeq < 0) throw new RelayError('invalid_cursor');
    return this.transaction(() => {
      if (!this.authority.isSoleMember(p)) return 'not_sole';
      if (this.meta(p.space, log).last_seq > expectLastSeq) return 'changed';
      for (const table of ['log_entries', 'log_senders', 'log_meta']) {
        this.db.prepare(`DELETE FROM ${table} WHERE space=? AND log=?`).run(p.space, log);
      }
      return 'ok';
    });
  }

  close(): void {
    this.db.close();
  }
}
