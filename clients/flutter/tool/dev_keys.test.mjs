import { test } from 'node:test';
import assert from 'node:assert/strict';
import { devDefines, parseEnv } from './dev_keys.mjs';

test('parses .env lines, quotes and comments', () => {
  const values = parseEnv('# c\nA=1\nexport B="two words"\nC=x # note\nbad line\n');
  assert.deepEqual(values, { A: '1', B: 'two words', C: 'x' });
});

test('environment wins, unknown and empty names are dropped', () => {
  const defines = devDefines(
    { DEEPSEEK_API_KEY: 'file', ARK_API_KEY: 'ark', TAVILY_API_KEY: 't' },
    { DEEPSEEK_API_KEY: 'env', OPENAI_API_KEY: ' ' },
  );
  assert.deepEqual(defines, {
    NOVA_DEV_KEYS: 'true',
    NOVA_DEV_TOOLS: 'true',
    NOVA_DEV_DEEPSEEK_API_KEY: 'env',
    NOVA_DEV_ARK_API_KEY: 'ark',
  });
});
