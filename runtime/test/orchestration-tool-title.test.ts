import assert from 'node:assert/strict'
import test from 'node:test'
import {toolTitle} from '../src/orchestration/tool-title.js'

test('tool rows show a short label and file basename, never raw JSON or absolute paths', () => {
  const raw=JSON.stringify({type:'acpToolCall',title:'write',kind:'edit',status:'completed',input:JSON.stringify({path:'/private/var/x/repo/a.txt'}),output:'ok'})
  assert.equal(toolTitle(raw),'修改 · a.txt')
  assert.equal(toolTitle(JSON.stringify({type:'acpToolCall',kind:'read',status:'failed',input:{filePath:'/Users/me/r/README.md'}})),'读取 · README.md · 失败')
  assert.equal(toolTitle(JSON.stringify({type:'commandExecution',command:'cat /Users/me/secret',output:'x'})),'执行命令')
  assert.equal(toolTitle('reading /Users/me/proj/file.ts now'),'reading file.ts now')
})
