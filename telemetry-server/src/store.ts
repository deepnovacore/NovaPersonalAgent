import {DatabaseSync} from 'node:sqlite';
import {chmodSync} from 'node:fs';
import type {Envelope, TelemetryEvent} from './validate.js';

export const RETENTION_DAYS = 400;
const dayOf = (ms: number) => new Date(ms).toISOString().slice(0, 10);
export const retentionCutoff = (now: number) => dayOf(now - RETENTION_DAYS * 86400_000);

/**
 * Daily aggregates only. `active` holds one row per day and install; `events` holds summed counts per
 * day, platform, app version, event and fields. `event_receipts` records which installs already
 * delivered a day's events, so a retry after a lost response is not counted twice.
 * No address, time of day or request metadata is stored.
 */
export class TelemetryStore {
  readonly db: DatabaseSync;
  constructor(path: string) {
    this.db = new DatabaseSync(path);
    if (path !== ':memory:') chmodSync(path, 0o600);
    this.db.exec(`PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA busy_timeout=5000;
      CREATE TABLE IF NOT EXISTS active(day TEXT NOT NULL,install_id TEXT NOT NULL,platform TEXT NOT NULL,app_version TEXT NOT NULL,
        os_major INTEGER NOT NULL,lang TEXT NOT NULL,form TEXT NOT NULL,PRIMARY KEY(day,install_id)) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS events(day TEXT NOT NULL,platform TEXT NOT NULL,app_version TEXT NOT NULL,event TEXT NOT NULL,
        dims TEXT NOT NULL,count INTEGER NOT NULL,PRIMARY KEY(day,platform,app_version,event,dims)) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS event_receipts(day TEXT NOT NULL,install_id TEXT NOT NULL,PRIMARY KEY(day,install_id)) WITHOUT ROWID;`);
  }
  close() {this.db.close();}
  private transaction<T>(work: () => T): T {
    this.db.exec('BEGIN IMMEDIATE');
    try {const result = work(); this.db.exec('COMMIT'); return result;} catch (error) {this.db.exec('ROLLBACK'); throw error;}
  }
  /** False when this install was already counted that day. */
  recordActive(e: Envelope): boolean {
    return Number(this.db.prepare('INSERT OR IGNORE INTO active(day,install_id,platform,app_version,os_major,lang,form) VALUES(?,?,?,?,?,?,?)')
      .run(e.day, e.install_id, e.platform, e.app_version, e.os_major, e.lang, e.form).changes) === 1;
  }
  /** Adds one install's counts for a day, once; false for a repeat delivery. */
  recordEvents(e: Envelope, events: TelemetryEvent[]): boolean {
    return this.transaction(() => {
      if (Number(this.db.prepare('INSERT OR IGNORE INTO event_receipts(day,install_id) VALUES(?,?)').run(e.day, e.install_id).changes) !== 1) return false;
      const add = this.db.prepare('INSERT INTO events(day,platform,app_version,event,dims,count) VALUES(?,?,?,?,?,?) ON CONFLICT(day,platform,app_version,event,dims) DO UPDATE SET count=count+excluded.count');
      for (const event of events) add.run(e.day, e.platform, e.app_version, event.e, event.dims, event.count);
      return true;
    });
  }
  /** Drops every day older than the retention window. */
  prune(now: number) {
    const cutoff = retentionCutoff(now);
    this.transaction(() => {for (const table of ['active', 'events', 'event_receipts']) this.db.prepare(`DELETE FROM ${table} WHERE day<?`).run(cutoff);});
  }
}
