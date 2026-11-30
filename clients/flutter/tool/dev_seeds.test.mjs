import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { syncSeeds } from './dev_seeds.mjs';

test('copies each pack seed, replaces stale copies, rejects broken JSON', () => {
  const root = mkdtempSync(join(tmpdir(), 'dev-seeds-'));
  const packs = join(root, 'packs'), target = join(root, 'out');
  for (const pack of ['ios-launch-zh', 'ios-everyday-en']) {
    mkdirSync(join(packs, pack), { recursive: true });
    writeFileSync(join(packs, pack, 'seed.json'), '{"pack_id":"x"}');
  }
  mkdirSync(join(packs, 'Not A Pack'), { recursive: true });
  writeFileSync(join(packs, 'Not A Pack', 'seed.json'), '{}');
  mkdirSync(target);
  writeFileSync(join(target, 'old.json'), '{}');
  writeFileSync(join(target, 'README.md'), 'kept');
  assert.deepEqual(syncSeeds(packs, target), ['ios-everyday-en', 'ios-launch-zh']);
  assert.deepEqual(readdirSync(target).sort(), [
    'README.md', 'ios-everyday-en.json', 'ios-launch-zh.json',
  ]);
  writeFileSync(join(packs, 'ios-launch-zh', 'seed.json'), '{broken');
  assert.throws(() => syncSeeds(packs, target));
});

test('a missing packs folder leaves no seeds', () => {
  const root = mkdtempSync(join(tmpdir(), 'dev-seeds-'));
  const target = join(root, 'out');
  mkdirSync(target);
  writeFileSync(join(target, 'stale.json'), '{}');
  assert.deepEqual(syncSeeds(join(root, 'none'), target), []);
  assert.deepEqual(readdirSync(target), []);
});
