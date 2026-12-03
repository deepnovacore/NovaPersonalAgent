import test from 'node:test'
import assert from 'node:assert/strict'
import {errorText} from '../src/renderer/react/orchestration/ui.tsx'

test('errorText maps known codes and never shows absolute paths', () => {
  assert.match(errorText(new Error('workspace_unavailable')), /重新绑定/)
  const text = errorText(new Error("ENOENT: no such file or directory, stat '/private/var/x/repo-gh-1'"))
  assert.doesNotMatch(text, /\/private\/|\/Users\//)
  assert.match(text, /repo-gh-1/)
})
