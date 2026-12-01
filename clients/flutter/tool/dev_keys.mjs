#!/usr/bin/env node
// Writes the API keys a development build should start with, for
//   flutter build ios --release --config-only --dart-define-from-file=<out>
// Keys come from the repository's .env and this shell's environment (the
// environment wins). Only the providers the app knows are taken; the file is
// written with owner-only permissions and must stay outside the repository,
// in the build directory namespaced for this worktree and chat. Release
// archives (tool/ios/archive_testflight.sh) refuse any NOVA_DEV_ define.
// It also copies the private demo seeds in (tool/dev_seeds.mjs).
//
// usage: node tool/dev_keys.mjs <output.json>
import { chmodSync, existsSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { defaultPacksDir, syncSeeds } from './dev_seeds.mjs';

const names = [
  'DASHSCOPE_API_KEY',
  'DEEPSEEK_API_KEY',
  'ARK_API_KEY',
  'DOUBAO_BIGMODEL_API_KEY',
  'OPENROUTER_API_KEY',
  'GEMINI_API_KEY',
  'OPENAI_API_KEY',
  'STEPFUN_API_KEY',
];

export function parseEnv(text) {
  const values = {};
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line.startsWith('#')) continue;
    const match = /^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$/.exec(line);
    if (!match) continue;
    let value = match[2].trim();
    if (/^(['"]).*\1$/.test(value)) value = value.slice(1, -1);
    else value = value.replace(/\s+#.*$/, '');
    values[match[1]] = value;
  }
  return values;
}

export function devDefines(fileValues, environment) {
  const defines = { NOVA_DEV_KEYS: 'true', NOVA_DEV_TOOLS: 'true' };
  for (const name of names) {
    const value = (environment[name] || fileValues[name] || '').trim();
    if (value) defines[`NOVA_DEV_${name}`] = value;
  }
  return defines;
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const out = process.argv[2];
  if (!out) {
    console.error('usage: node tool/dev_keys.mjs <output.json>');
    process.exit(64);
  }
  const repo = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
  if (resolve(out).startsWith(repo + '/')) {
    console.error('Refusing to write keys inside the repository; use the namespaced build directory.');
    process.exit(65);
  }
  const envFile = join(repo, '.env');
  const fileValues = existsSync(envFile) ? parseEnv(readFileSync(envFile, 'utf8')) : {};
  const defines = devDefines(fileValues, process.env);
  writeFileSync(out, JSON.stringify(defines, null, 2) + '\n', { mode: 0o600 });
  chmodSync(out, 0o600);
  const found = Object.keys(defines).filter((k) => k !== 'NOVA_DEV_KEYS' && k !== 'NOVA_DEV_TOOLS');
  console.log(`Wrote ${found.length} key(s) to ${out}: ${found.map((k) => k.slice(9)).join(', ') || 'none'}`);
  const packs = defaultPacksDir();
  const seeds = syncSeeds(packs);
  console.log(`Copied ${seeds.length} demo seed(s) from ${packs}: ${seeds.join(', ') || 'none'}`);
}
