import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'

test('confirmation uses a fixed natural orb and a compact text-section capsule', async () => {
  const css = await readFile(new URL('../src/renderer/index.css', import.meta.url), 'utf8')

  assert.doesNotMatch(css, /#shell:has\(#codex-label\[data-mode='confirmation'\]\)[\s\S]{0,220}clamp\(/u)
  assert.doesNotMatch(css, /@media \(max-height:[\s\S]{0,260}#orb[\s\S]{0,100}display:\s*none/u)
  assert.match(css, /#codex-label\[data-mode='confirmation'\]\s*\{[^}]*height:\s*48px;[^}]*border-radius:\s*999px;/su)
  assert.match(css, /#codex-label\[data-mode='confirmation'\] #codex-operation\s*\{[^}]*white-space:\s*nowrap;[^}]*text-overflow:\s*ellipsis;/su)
  assert.match(css, /#shell:has\(#codex-label\[data-mode='confirmation'\]\) #state-label\s*\{[^}]*display:\s*none;/su)
})
