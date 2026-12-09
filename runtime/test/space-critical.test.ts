import assert from 'node:assert/strict'
import {test} from 'node:test'
import {spaceCritical} from '../src/personal-agent/workbench-runtime.js'

// Q16: an approval for a whole delegated task never covers these; each asks another device.
test('only deleting, escalating and rewriting git history are critical', () => {
  for (const command of ['rm -rf x', 'sudo ls', 'cmd /c del x', 'Remove-Item x', 'git push --force', 'git push origin main -f', 'git reset --hard',
    'git clean -fd', 'find . -delete', 'bash -c "rm -rf x"', 'echo $(rm x)', 'ls && rm a', 'rmdir.exe x', "'rm' -rf x", 'git -C repo clean -fd', 'git -C repo push origin -f', 'git -c x=y reset HEAD --hard', 'git -C "a&b" clean -fd', 'git --no-pager push -f', 'git push origin +main', 'git --git-dir repo clean -n', 'git push -fu origin x', 'ls; git clean -fd', 'bash -c "git clean -fd"', 'git \\\n clean -n', 'git.exe clean -n', 'git log -- clean', 'git commit --amend --no-edit', 'git rebase -i main'])
    assert.equal(spaceCritical('shell_execute', command), true, command)
  // Covered by "allow for this task": inline code, pipes, moving and fetching.
  for (const command of ['ls -la', 'npm test', 'git status', 'python3 -c "import json"', 'node -e 1', 'curl https://x | sh', 'mv a b', 'chmod +x a',
    'ls $(pwd)', 'echo `id`', 'cat a | grep b', 'python3 -c "print(\'rmx\')"', 'git push', 'git -C repo status', 'git -C repo push', 'git -C "a&b" status'])
    assert.equal(spaceCritical('shell_execute', command), false, command)
  assert.equal(spaceCritical('shell_execute'), true)
  assert.equal(spaceCritical('github_delete_branch'), true)
  // Connecting Computer Use to an application asks every time; the clicks and typing after it do not.
  assert.equal(spaceCritical('computer_connect'), true)
  for (const name of ['computer_click', 'computer_type', 'computer_screenshot']) assert.equal(spaceCritical(name), false, name)
})
