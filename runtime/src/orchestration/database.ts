import {existsSync} from 'node:fs'
import {DatabaseSync} from 'node:sqlite'
import {preparePrivateDatabasePath} from '../storage/private-database.js'

export class OrchDatabase {
  readonly db: DatabaseSync
  #closed=false
  #depth=0
  protected get inTransaction():boolean {return this.#depth>0}
  constructor(path: string) {
    this.db=new DatabaseSync(preparePrivateDatabasePath(path),{allowExtension:false})
    this.db.exec(`PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON; PRAGMA busy_timeout=1000;
      CREATE TABLE IF NOT EXISTS records(kind TEXT NOT NULL,id TEXT NOT NULL,json TEXT NOT NULL,at TEXT NOT NULL,PRIMARY KEY(kind,id));
      CREATE TABLE IF NOT EXISTS inbox(provider TEXT NOT NULL,account TEXT NOT NULL,event_id TEXT NOT NULL,payload TEXT,at TEXT NOT NULL,PRIMARY KEY(provider,account,event_id));
      CREATE TABLE IF NOT EXISTS thread(seq INTEGER PRIMARY KEY AUTOINCREMENT,worker_id TEXT NOT NULL,json TEXT NOT NULL,at TEXT NOT NULL);
      CREATE INDEX IF NOT EXISTS thread_worker ON thread(worker_id,seq);
      CREATE TABLE IF NOT EXISTS audit(seq INTEGER PRIMARY KEY AUTOINCREMENT,kind TEXT NOT NULL,ref TEXT NOT NULL,at TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
      CREATE TRIGGER IF NOT EXISTS immutable_mandate BEFORE UPDATE ON records WHEN OLD.kind='mandate' BEGIN SELECT RAISE(ABORT,'mandate_immutable'); END;
      INSERT OR IGNORE INTO meta VALUES('revision','0');`)
    this.#migrate()
  }
  #migrate():void {
    const version=Number(this.db.prepare('PRAGMA user_version').get()!.user_version)
    if(version>1){this.db.close();throw Error('orch_database_version_unsupported')}
    // Version 0 already has the initial schema; future migrations start here.
    if(version===0)this.db.exec('PRAGMA user_version=1')
  }
  close(): void {if(!this.#closed){this.#closed=true;this.db.close()}}
  transaction<T>(operation:()=>T): T {
    if(this.#depth>0){
      const savepoint=`nested_${this.#depth++}`
      this.db.exec(`SAVEPOINT ${savepoint}`)
      try {const result=operation();this.db.exec(`RELEASE ${savepoint}`);return result}
      catch(error){this.db.exec(`ROLLBACK TO ${savepoint}; RELEASE ${savepoint}`);throw error}
      finally {this.#depth--}
    }
    this.db.exec('BEGIN IMMEDIATE')
    this.#depth++
    try {
      const result=operation()
      this.db.exec("UPDATE meta SET value=CAST(value AS INTEGER)+1 WHERE key='revision'; COMMIT")
      return result
    } catch(error) {this.db.exec('ROLLBACK');throw error}
    finally {this.#depth--}
  }
  get<T>(kind:string,id:string): T|null {
    const row=this.db.prepare('SELECT json FROM records WHERE kind=? AND id=?').get(kind,id)
    return row?JSON.parse(String(row.json)) as T:null
  }
  list<T>(kind:string,limit=500): T[] {
    return this.db.prepare('SELECT json FROM records WHERE kind=? ORDER BY at,id LIMIT ?').all(kind,limit).map(row=>JSON.parse(String(row.json)) as T)
  }
  put(kind:string,id:string,value:unknown,at=new Date().toISOString()): void {
    const json=JSON.stringify(value)
    if(Buffer.byteLength(json)>128*1024)throw Error('orch_record_capacity')
    this.db.prepare('INSERT INTO records VALUES(?,?,?,?) ON CONFLICT(kind,id) DO UPDATE SET json=excluded.json,at=excluded.at').run(kind,id,json,at)
  }
  remove(kind:string,id:string):void {this.db.prepare('DELETE FROM records WHERE kind=? AND id=?').run(kind,id)}
  cursor(key:string): string|null {return this.db.prepare('SELECT value FROM meta WHERE key=?').get(key)?.value as string|undefined??null}
  setCursor(key:string,value:string):void {
    if(key==='revision'||key.length>512||value.length>8192)throw Error('orch_cursor_invalid')
    this.db.prepare('INSERT INTO meta VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value').run(key,value)
  }
  audit(kind:string,ref:string,at=new Date().toISOString()):void {this.db.prepare('INSERT INTO audit(kind,ref,at) VALUES(?,?,?)').run(kind,ref,at)}
  prune(now=Date.now()):void {
    const before=(days:number)=>new Date(now-days*86400_000).toISOString()
    this.transaction(()=>{
      this.db.prepare('UPDATE inbox SET payload=NULL WHERE at<?').run(before(30))
      this.db.prepare('DELETE FROM inbox WHERE at<?').run(before(180))
      this.db.prepare('DELETE FROM audit WHERE at<?').run(before(180))
      // The directory itself is kept for inspection; once something else removed it, the bookkeeping row goes too.
      for(const row of this.db.prepare("SELECT id,json FROM records WHERE kind='worktree'").all()){
        let path:unknown;try{path=(JSON.parse(String(row.json)) as {path?:unknown}).path}catch{ /* unreadable row: drop it */ }
        if(typeof path!=='string'||!existsSync(path))this.db.prepare("DELETE FROM records WHERE kind='worktree' AND id=?").run(String(row.id))
      }
      this.db.prepare("DELETE FROM records WHERE kind='card' AND at<?").run(before(90))
      this.db.prepare('DELETE FROM thread WHERE at<?').run(before(180))
      this.db.prepare("DELETE FROM records WHERE kind IN ('mandate','session','permission_context','run_binding') AND at<?").run(before(180))
      this.db.prepare("DELETE FROM records WHERE kind='worker' AND at<? AND json_extract(json,'$.state') NOT IN ('queued','working','waiting','unknown')").run(before(180))
      this.db.prepare("DELETE FROM meta WHERE key LIKE 'budget:%' AND substr(key,8,10)<?").run(before(180).slice(0,10))
      this.db.prepare("DELETE FROM meta WHERE key LIKE 'feishu:participated:%' AND CAST(value AS INTEGER)<?").run(now-86400_000)
      this.db.prepare("DELETE FROM meta WHERE key LIKE 'feishu:thread:%' AND value NOT IN (SELECT id FROM records WHERE kind='card')").run()
    })
  }
}
