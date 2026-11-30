#!/usr/bin/env node
// Copies private demo packs into the development build's assets, where the
// developer test page lists them for a one-tap import:
//   <packs>/<pack>/seed.json  ->  assets/dev_seeds/<pack>.json
// The packs (with their embedded docx/pdf/xlsx/html works) stay outside Git:
// by default the main checkout's docs/demos, or NOVA_DEMO_PACKS. The copies
// are ignored by Git and tool/ios/archive_testflight.sh refuses to archive
// while any is present.
//
// usage: node tool/dev_seeds.mjs [packs-dir]   |   node tool/dev_seeds.mjs --clean
import { execFileSync } from 'node:child_process';
import {
  existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync,
} from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const flutter = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const seedsDir = join(flutter, 'assets', 'dev_seeds');
// The in-app import refuses anything larger.
export const maxSeedBytes = 2 * 1024 * 1024;

/** The packs folder: NOVA_DEMO_PACKS, else docs/demos of the main checkout. */
export function defaultPacksDir(environment = process.env) {
  if (environment.NOVA_DEMO_PACKS) return resolve(environment.NOVA_DEMO_PACKS);
  try {
    const common = execFileSync(
      'git', ['rev-parse', '--path-format=absolute', '--git-common-dir'],
      { cwd: flutter, encoding: 'utf8' },
    ).trim();
    return join(dirname(common), 'docs', 'demos');
  } catch {
    return join(flutter, '..', '..', 'docs', 'demos');
  }
}

export function clean(target = seedsDir) {
  if (!existsSync(target)) return;
  for (const name of readdirSync(target)) {
    if (name.endsWith('.json')) rmSync(join(target, name));
  }
}

/** Replaces the copied seeds with the packs found now; returns their names. */
export function syncSeeds(packs, target = seedsDir) {
  mkdirSync(target, { recursive: true });
  clean(target);
  if (!existsSync(packs)) return [];
  const copied = [];
  for (const pack of readdirSync(packs).sort()) {
    if (!/^[a-z0-9][a-z0-9-]{0,63}$/.test(pack)) continue;
    const file = join(packs, pack, 'seed.json');
    if (!existsSync(file)) continue;
    if (statSync(file).size > maxSeedBytes) {
      throw new Error(`${pack}/seed.json is larger than 2 MB`);
    }
    const text = readFileSync(file, 'utf8');
    JSON.parse(text); // a broken pack fails here, not on the phone
    writeFileSync(join(target, `${pack}.json`), text);
    copied.push(pack);
  }
  return copied;
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  if (process.argv[2] === '--clean') {
    clean();
    console.log(`Removed demo seeds from ${seedsDir}`);
  } else {
    const packs = process.argv[2] ? resolve(process.argv[2]) : defaultPacksDir();
    const copied = syncSeeds(packs);
    console.log(`Copied ${copied.length} demo seed(s) from ${packs}: ${copied.join(', ') || 'none'}`);
  }
}
