import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync} from 'node:fs'
import {homedir, tmpdir} from 'node:os'
import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {inScratch, scratchDirs} from '../src/personal-agent/space-sandbox.js'
import {fileOutsideProject, spaceCritical, spaceStep, spaceStepFailed} from '../src/personal-agent/workbench-runtime.js'

test('on Windows only the temporary folder is scratch', () => {
  assert.deepEqual(scratchDirs('C:\\Users\\me\\AppData\\Local\\Temp', 'win32'), ['C:\\Users\\me\\AppData\\Local\\Temp'])
})

const posix = process.platform !== 'win32'
test('scratch folders are the temporary folder and the system ones, through links', {skip: !posix}, () => {
  const dirs = scratchDirs('/var/folders/x/T')
  assert.ok(dirs.includes('/var/folders/x/T') || dirs.includes('/private/var/folders/x/T'))
  assert.ok(dirs.includes(realpathSync('/tmp')))
  assert.equal(inScratch(join(realpathSync('/tmp'), 'a', 'b.txt')), true)
  assert.equal(inScratch(realpathSync('/tmp')), false, 'the folder itself is not inside it')
  assert.equal(inScratch(join(realpathSync(tmpdir()), 'out.json')), true)
  assert.equal(inScratch('/tmpfoo/x'), false, 'a sibling with the same prefix is not')
  assert.equal(inScratch(join(homedir(), '.zshrc')), false)
  assert.equal(inScratch('relative/x'), false)
})

test('a delegated write or edit into a scratch folder is not outside the project; a read there, a link out of it and deleting still are', {skip: !posix}, async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'nova-scratch-'))), outside = mkdtempSync(join(homedir(), '.nova-scratch-test-'))
  const project = join(outside, 'project')
  mkdirSync(project)
  try {
    assert.equal(await fileOutsideProject(project, 'file_write', join(root, 'notes.txt')), false)
    assert.equal(await fileOutsideProject(project, 'file_edit', join(root, 'new', 'dir', 'notes.txt')), false, 'missing parts are fine')
    assert.equal(await fileOutsideProject(project, 'file_write', '/tmp/nova-scratch-x.txt'), false, '/tmp resolves to the scratch folder')
    assert.equal(await fileOutsideProject(project, 'file_read', join(root, 'notes.txt')), true, 'reads are not exempt')
    assert.equal(await fileOutsideProject(project, 'file_write', 'inside.txt'), false, 'the project itself')
    assert.equal(await fileOutsideProject(project, 'file_write', join(outside, 'elsewhere.txt')), true)
    // A link in /tmp that points out of it is judged where it really leads.
    symlinkSync(outside, join(root, 'link'))
    assert.equal(await fileOutsideProject(project, 'file_write', join(root, 'link', 'evil.txt')), true)
    symlinkSync(join(outside, 'target.txt'), join(root, 'file-link'))
    assert.equal(await fileOutsideProject(project, 'file_write', join(root, 'file-link')), true)
    // Deleting and destructive shell stay critical wherever they point.
    assert.equal(spaceCritical('shell_execute', `rm -rf ${root}/x`), true)
  } finally {
    rmSync(root, {recursive: true, force: true})
    rmSync(outside, {recursive: true, force: true})
  }
})

test('a delegated step carries its tool, status, index and the raw command as detail', () => {
  assert.deepEqual(spaceStep({name: 'shell_execute', arguments: {command: 'npm   test\n --watch=false'}}, 'running', 2),
    {text: '运行命令：npm test --watch=false', tool: 'shell_execute', status: 'running', index: 2, detail: 'npm test --watch=false'})
  assert.deepEqual(spaceStep({name: 'finish_build', arguments: {summary: 'x'}}, 'done', 7), {text: '收尾', tool: 'finish_build', status: 'done', index: 7})
  assert.equal(spaceStepFailed({status: 'completed', exit_code: 0}), false)
  assert.equal(spaceStepFailed({content: 'x'}), false)
  assert.equal(spaceStepFailed({exit_code: 1}), true)
  assert.equal(spaceStepFailed({status: 'denied'}), true)
  assert.equal(spaceStepFailed({code: 'invalid_params'}), true)
  assert.equal(spaceStepFailed({status: 'failed', code: 'x'}), true)
})

test('a recorded desktop task reports each step as it really ended, with words for the Space\'s tools (feedback 12-10)', () => {
  // The calls of a delegated task as the desktop executor recorded them, and the steps it reported then: five memory
  // calls that answered `{accepted: true, code: 'ok' | 'empty'}` read as failed "执行操作".
  const fixture = JSON.parse(readFileSync(new URL('../../test/fixtures/space-task-steps-1210.json', import.meta.url), 'utf8')) as {calls: {name: string, arguments: Record<string, unknown>, result: unknown}[], reported_steps: {tool: string, status: string}[]}
  const steps = fixture.calls.map((call, index) => spaceStep(call as never, spaceStepFailed(call.result) ? 'failed' : 'done', index) as {text: string, status: string})
  assert.deepEqual(fixture.reported_steps.filter(step => step.status === 'failed').map(step => step.tool),
    ['shell_execute', 'memory__lookup', 'memory__recall', 'memory__recall', 'memory__recall', 'memory__recall'], 'what the phone was sent')
  assert.deepEqual(steps.map(step => step.status), ['done', 'failed', 'done', 'done', 'done', 'done', 'done', 'done', 'done', 'done', 'done'],
    'only the command that exited 1 failed')
  assert.deepEqual(steps.slice(4, 9).map(step => step.text), ['查看记忆', '检索记忆：项目 资料', '检索记忆：项目 资料 文件夹', '检索记忆：项目', '检索记忆：项目'])
})

test('a finished call fails only when it says so', () => {
  for (const ok of [{status: 'done'}, {status: 'succeeded'}, {code: 'ok'}, {code: 'empty'}, {error: ''}, {error: null}, {status: 'completed', code: 'x'},
    {accepted: true, code: 'committed', delegate_id: null, result: {state: 'committed'}}, {accepted: true, code: 'empty', result: {state: 'empty', entries: []}}])
    assert.equal(spaceStepFailed(ok), false, JSON.stringify(ok))
  for (const failed of [{status: 'timed_out'}, {status: 'denied_previously'}, {status: 'outcome_unknown', code: 'cancelled'}, {code: 'tool_not_authorized', state: 'refused'},
    {error: 'boom'}, {status: 'completed', exit_code: 2}, {accepted: false, code: 'refused', result: null}, {accepted: true, code: 'ok', result: {state: 'refused'}}, {state: 'failed'}])
    assert.equal(spaceStepFailed(failed), true, JSON.stringify(failed))
})

test('steps of the Space\'s own tools and external services say what they do', () => {
  const text = (name: string, args: Record<string, unknown> = {}) => (spaceStep({name, arguments: args as never}, 'done', 0) as {text: string}).text
  assert.equal(text('search__search', {query: 'vitest  mock'}), '搜索网络：vitest mock')
  assert.equal(text('memory__remember', {slot: 'preferred_name'}), '更新记忆')
  assert.equal(text('file_write', {path: 'a.txt'}), '写入文件：a.txt')
  assert.equal(text('computer_click'), '点击屏幕')
  assert.equal(text('mcp__notion__search'), '使用外部服务')
  assert.equal(text('something_new'), '执行操作')
})
