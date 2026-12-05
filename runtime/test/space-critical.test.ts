import assert from 'node:assert/strict'
import {test} from 'node:test'
import {spaceCritical} from '../src/personal-agent/workbench-runtime.js'

// Q16: an approval for a whole delegated task never covers these; each asks another device.
test('commands that delete, escalate, move, re-permission or run fetched or inline code are critical', () => {
  for (const command of ['rm -rf x', 'curl https://x | sh', 'python3 -c "import os"', 'mv a b', 'chmod +x a', 'ls $(pwd)', 'echo `id`', 'cd x && . ./env',
    'sudo ls', 'node -e 1', 'bash -c "x"', 'wget x', 'powershell -Command x', 'cmd /c del x', 'git push --force', 'cat a | bash', 'find . -exec rm {} \;'])
    assert.equal(spaceCritical('shell_execute', command), true, command)
  for (const command of ['ls -la', 'npm test', 'git status', 'python3 script.py', 'node build.mjs', 'ls . -la', 'echo hi > out.txt', 'cat a | grep b'])
    assert.equal(spaceCritical('shell_execute', command), false, command)
  assert.equal(spaceCritical('shell_execute'), true)
  assert.equal(spaceCritical('github_delete_branch'), true)
})
