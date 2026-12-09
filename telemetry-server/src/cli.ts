#!/usr/bin/env node
import {createServer} from 'node:http';
import {parseArgs} from 'node:util';
import {TelemetryStore} from './store.js';
import {createTelemetryHandler} from './server.js';

/** Every setting comes from a flag or, failing that, its environment variable; nothing names a deployment. */
const settings = {
  db: ['NOVA_TELEMETRY_DB', undefined],
  port: ['NOVA_TELEMETRY_PORT', '8799'],
  bind: ['NOVA_TELEMETRY_BIND', '127.0.0.1'],
  'trusted-proxies': ['NOVA_TELEMETRY_TRUSTED_PROXIES', ''],
  'per-minute': ['NOVA_TELEMETRY_PER_MINUTE', '60'],
  'global-per-minute': ['NOVA_TELEMETRY_GLOBAL_PER_MINUTE', '20000'],
} as const;
type Name = keyof typeof settings;
const {values} = parseArgs({options: Object.fromEntries(Object.keys(settings).map(name => [name, {type: 'string'}])) as Record<Name, {type: 'string'}>, strict: true});
function setting(name: Name): string {
  const [env, fallback] = settings[name];
  const value = values[name] ?? process.env[env] ?? fallback;
  if (value === undefined || value === '' && fallback === undefined) throw new Error(`missing --${name} or ${env}`);
  return value;
}
function integer(name: Name, min: number, max: number): number {
  const value = Number(setting(name));
  if (!Number.isSafeInteger(value) || value < min || value > max) throw new Error(`invalid --${name}`);
  return value;
}

const store = new TelemetryStore(setting('db'));
const handler = createTelemetryHandler(store, {
  trustedProxies: setting('trusted-proxies').split(',').map(value => value.trim()).filter(Boolean),
  perMinute: integer('per-minute', 1, 1_000_000),
  globalPerMinute: integer('global-per-minute', 1, 10_000_000),
});
const prune = () => {try {store.prune(Date.now());} catch (error) {console.error('telemetry prune failed:', error instanceof Error ? error.message : 'unknown');}};
prune();
const pruneTimer = setInterval(prune, 3600_000);
pruneTimer.unref();

const server = createServer({requestTimeout: 15_000, headersTimeout: 10_000, maxHeaderSize: 8192}, (req, res) => {void handler(req, res);});
server.maxHeadersCount = 32;
server.maxConnections = 1024;
server.listen(integer('port', 1, 65535), setting('bind'), () => console.log('telemetry ingest listening'));
let stopping = false;
for (const signal of ['SIGINT', 'SIGTERM'] as const) process.on(signal, () => {
  if (stopping) return;
  stopping = true;
  clearInterval(pruneTimer);
  server.close(() => {store.close(); process.exit(0);});
  server.closeIdleConnections();
});
