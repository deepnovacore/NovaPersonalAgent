import assert from 'node:assert/strict'
import test from 'node:test'
import {CHAT_DENIED_TOOLS, chatToolAllowed, LOCAL_MODEL_TOOLS, LOCAL_TOOL_SCOPE, localExecutorScope, localMemoryTools, localModelToolAllowed, usesLocalToolProfile} from '../src/personal-agent/conversation-tool-policy.js'
import {FULL_MEMORY_TOOLS} from '../src/memory/tool-capabilities.js'

const readonly = new Set(['search__search', 'mcp__nova_knowledge__recall'])
const binding = (kind: 'delegate' | 'query' | 'host', executor: string | null = null, op: string | null = null) => ({kind, logical_name: 'test', executor, op, sync_result: false})

test('Chat keeps read-only retrieval and the user own memory tools', () => {
  assert.equal(chatToolAllowed('memory__recall', binding('host'), readonly), true)
  assert.equal(chatToolAllowed('memory__remember', binding('host'), readonly), true)
  assert.equal(chatToolAllowed('memory__forget', binding('host'), readonly), true)
  assert.equal(chatToolAllowed('app__context', binding('query'), readonly), true)
  assert.equal(chatToolAllowed('memory__evidence', binding('query'), readonly), true)
  assert.equal(chatToolAllowed('search__search', binding('delegate', 'search', 'search'), readonly), true)
  assert.equal(chatToolAllowed('mcp__nova_knowledge__recall', binding('delegate', 'knowledge', 'recall'), readonly), true)
})

test('Chat rejects work-creating tools even if a stale provider asks for them', () => {
  for (const name of ['dispatch', 'cancel', 'task', 'confirm', 'publish_plan', 'finish_build']) {
    assert.equal(CHAT_DENIED_TOOLS.has(name), true, name)
    assert.equal(chatToolAllowed(name, binding('host'), readonly), false, name)
  }
  assert.equal(chatToolAllowed('watch__start', binding('delegate', 'watch', 'start'), readonly), false)
  assert.equal(chatToolAllowed('unknown__write', binding('delegate', 'unknown', 'write'), readonly), false)
})

test('enter_plan_mode is not a Chat tool anymore', () => {
  assert.equal(chatToolAllowed('enter_plan_mode', binding('host'), readonly), false)
})

test('scheduling is a Chat tool: its rules are judged on creation and its runs only read', () => {
  assert.equal(CHAT_DENIED_TOOLS.has('schedule'), false)
  assert.equal(chatToolAllowed('schedule', binding('host'), readonly), true)
})

test('local models get one fixed tool set, and Chat still narrows it', () => {
  for (const name of ['search__search', 'memory__remember', 'memory__lookup', 'dispatch', 'cancel', 'publish_plan', 'file_read', 'file_write', 'file_edit', 'shell_execute', 'finish_build']) assert.equal(localModelToolAllowed(name), true, name)
  for (const name of ['schedule', 'task', 'confirm', 'memory__recall', 'memory__evidence', 'app__context', 'computer_click', 'monitor']) assert.equal(localModelToolAllowed(name), false, name)
  const chat = [...LOCAL_MODEL_TOOLS].filter(name => chatToolAllowed(name, binding(name === 'search__search' ? 'delegate' : 'host', name === 'search__search' ? 'search' : null), readonly))
  assert.deepEqual(chat, ['search__search', 'memory__remember', 'memory__lookup'])
  assert.deepEqual(localMemoryTools(FULL_MEMORY_TOOLS), {...FULL_MEMORY_TOOLS, recall: false, evidence: false, sourceFilter: false})
})

test('the local profile covers live text and cascaded voice, not scheduled runs or integrated cloud voice', () => {
  const local = (pipeline_mode: string) => ({conversation_tool_profile: 'local' as const, pipeline_mode})
  assert.equal(usesLocalToolProfile(local('integrated'), 'text', false), true)
  assert.equal(usesLocalToolProfile(local('cascaded'), 'voice', false), true)
  assert.equal(usesLocalToolProfile(local('integrated'), 'voice', false), false, 'integrated voice runs on its own cloud model')
  assert.equal(usesLocalToolProfile(local('cascaded'), 'text', true), false, 'a scheduled run keeps its own scope')
  assert.equal(usesLocalToolProfile({conversation_tool_profile: 'full', pipeline_mode: 'cascaded'}, 'text', false), false)
})

test('a local conversation cannot dispatch to computer, browser or phone executors', () => {
  const adapter = (name: string) => ({manifest: {name}})
  const scope = localExecutorScope({settings: {executors: ['codex', 'computer', 'browser', 'mobile'], language: 'zh-CN'},
    executors: [adapter('computer'), adapter('mobile'), adapter('vision')], agentDescriptors: [{name: 'computer', ownedChannels: ['computer']}, {name: 'desktop-agent', ownedChannels: ['mobile']}, {name: 'claude', ownedChannels: ['claude']}]})
  assert.deepEqual([scope.settings.executors, scope.settings.language], [['codex'], 'zh-CN'])
  const layered = Object.create({executors: ['computer'], model_routes: {}}) as {executors: string[]; model_routes: object}
  assert.deepEqual(localExecutorScope({settings: layered}).settings.model_routes, {}, 'assembly settings inherit most values; none may be lost')
  assert.deepEqual(scope.executors.map(item => item.manifest.name), ['vision'])
  assert.deepEqual(scope.agentDescriptors.map(item => item.name), ['claude'])
})

test('a shared graph on a local model refuses computer targets even though their controllers stay registered', () => {
  assert.equal(LOCAL_TOOL_SCOPE.toolGate('dispatch', {executor: 'codex'}), true)
  for (const executor of ['computer', 'browser', 'mobile']) assert.deepEqual([LOCAL_TOOL_SCOPE.toolGate('dispatch', {executor}), LOCAL_TOOL_SCOPE.toolGate('cancel', {executor})], [false, true])
  assert.equal(LOCAL_TOOL_SCOPE.toolGate('memory__recall', {}), false)
})
