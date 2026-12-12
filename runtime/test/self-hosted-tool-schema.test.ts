import assert from 'node:assert/strict'
import {test} from 'node:test'
import {compileToolSchema} from '../src/core/tool-schema.js'
import type {JsonValue} from '../src/core/events.js'
import {createChatCompletionsLlmFactory} from '../src/realtime/cascaded/chat-completions-llm.js'
import {selfHostedToolArguments, selfHostedToolParameters} from '../src/realtime/cascaded/self-hosted-tool-schema.js'

interface Scorer {
  schemaViolations: (schema: JsonValue, value: JsonValue) => string[]
  scoreCase: (testCase: unknown, observation: unknown, schemas: Map<string, JsonValue>) => {passed: boolean; selected: string | null; failures: string[]}
}
// Compiled tests run from dist/test; the evaluation scorer is plain JavaScript under eval/.
const scorerUrl = new URL('../../eval/local-tools/score.mjs', import.meta.url).href
const loadScorer = async (): Promise<Scorer> => await import(scorerUrl) as Scorer

function parametersOf(name: string): JsonValue {
  const tools = compileToolSchema([], {includeSchedules: true, includeTasks: true})
  const fn = tools.schemas.find(schema => (schema.function as {name: string}).name === name)?.function as {parameters: JsonValue}
  return fn.parameters
}

test('self-hosted schedule and task schemas keep their fields once llama.cpp cannot express the alternatives', () => {
  for (const name of ['schedule', 'task']) {
    const original = parametersOf(name) as Record<string, JsonValue>
    const adapted = selfHostedToolParameters(original) as Record<string, JsonValue>
    assert.ok(Array.isArray(original.oneOf), `${name} declares its operations as alternatives`)
    assert.equal(adapted.oneOf, undefined)
    const withoutOrigin = (keys: readonly string[]) => keys.filter(key => key !== 'origin_ref')
    assert.deepEqual(Object.keys(adapted.properties as object), withoutOrigin(Object.keys(original.properties as object)))
    const branches = (original.oneOf as {required: string[]}[]).map(branch => branch.required)
    const everyBranch = branches[0]!.filter(key => branches.every(required => required.includes(key)))
    assert.deepEqual([...adapted.required as string[]].sort(), withoutOrigin([...new Set([...original.required as string[], ...everyBranch])]).sort())
    assert.ok((adapted.required as string[]).includes('operation'))
  }
  const properties = (selfHostedToolParameters(parametersOf('schedule')) as {properties: Record<string, {description?: string}>}).properties
  assert.match(properties.expected_revision?.description ?? '', /仅 operation 为 update\/pause\/resume\/delete\/run_now 时填写/u)
  assert.match(properties.input?.description ?? '', /create\/update/u)
  assert.equal(properties.origin_ref, undefined, 'the host supplies origin_ref itself')
  assert.equal(((selfHostedToolParameters(parametersOf('schedule')) as {required: string[]}).required).includes('origin_ref'), false)
  const schedule = JSON.stringify(selfHostedToolParameters(parametersOf('schedule')))
  assert.equal(schedule.includes('\\\\d'), false, 'no pattern relies on \\d')
  assert.ok(schedule.includes('^(?:[01][0-9]|2[0-3]):[0-5][0-9]$'))
})

test('the adapted schema accepts what the full schema accepts', async () => {
  const {schemaViolations} = await loadScorer()
  const call = {operation: 'create', origin_ref: 'conversation:1', source_refs: ['conversation:1'], input: {
    title: '每日科技新闻', goal: '总结当天科技新闻', acceptance: ['包含重要新闻'],
    rule: {kind: 'daily', timezone: 'Asia/Shanghai', time: '08:00'},
    context: {todos: false, goals: false, tasks: false, memory: false, knowledge: false, messages: false, search: true},
  }}
  assert.deepEqual(schemaViolations(parametersOf('schedule'), call), [])
  const {origin_ref: _host, ...sent} = call
  assert.deepEqual(schemaViolations(selfHostedToolParameters(parametersOf('schedule')), sent), [])
  assert.notDeepEqual(schemaViolations(parametersOf('schedule'), {origin_ref: 'conversation:1'}), [], 'an empty call is not a valid operation')
})

test('other schemas pass through unchanged apart from digit classes', () => {
  const plain = {type: 'object', properties: {query: {type: 'string', pattern: '^\\d+$'}}, required: ['query'], anyOf: [{required: ['query']}]}
  assert.deepEqual(selfHostedToolParameters(plain), {type: 'object', properties: {query: {type: 'string', pattern: '^[0-9]+$'}}, required: ['query']})
  const union = {anyOf: [{type: 'string'}, {type: 'null'}]}
  assert.deepEqual(selfHostedToolParameters(union), union, 'a schema without top-level properties keeps its alternatives')
})

test('evaluation summaries map to the three task-execution levels', async () => {
  const {taskExecutionLevel} = await import(scorerUrl) as {taskExecutionLevel: (summary: object) => string}
  assert.equal(taskExecutionLevel({passRate: 0.94, selectionAccuracy: 0.98, argumentValidity: 0.96, falseToolRate: 0.05}), 'recommended')
  assert.equal(taskExecutionLevel({passRate: 0.94, selectionAccuracy: 0.98, argumentValidity: 0.94, falseToolRate: 0.05}), 'experimental')
  assert.equal(taskExecutionLevel({passRate: 0.3, selectionAccuracy: 0.33, argumentValidity: 0.76, falseToolRate: 0.2}), 'unsupported')
})

test('the local tool-call scorer separates tool choice, argument validity and outcome checks', async () => {
  const {scoreCase} = await loadScorer()
  const schemas = new Map<string, JsonValue>([['search__search', {type: 'object', properties: {query: {type: 'string', minLength: 1}}, required: ['query'], additionalProperties: false}]])
  const testCase = {id: 'weather', category: 'search', expect: {tools: ['search__search'], check: (args: {query?: string}) => args.query?.includes('天气') ? [] : ['query should mention 天气']}}
  assert.equal(scoreCase(testCase, {content: '', toolCalls: [{name: 'search__search', arguments: '{"query":"上海天气"}'}]}, schemas).passed, true)
  assert.deepEqual(scoreCase(testCase, {content: '', toolCalls: [{name: 'search__search', arguments: '{}'}]}, schemas).failures,
    ['schema $.query: required'], 'outcome checks run only on arguments the host would accept')
  const remember = {id: 'remember', category: 'memory', turns: [{role: 'user', content: '记住，我对花生过敏'}], expect: {tools: ['memory__remember']}}
  const memorySchemas = new Map<string, JsonValue>([['memory__remember', {type: 'object', properties: {quote: {type: 'string'}}}]])
  assert.equal(scoreCase(remember, {content: '', toolCalls: [{name: 'memory__remember', arguments: '{"quote":"我对花生过敏"}'}]}, memorySchemas).passed, true)
  assert.deepEqual(scoreCase(remember, {content: '', toolCalls: [{name: 'memory__remember', arguments: '{"quote":"用户花生过敏"}'}]}, memorySchemas).failures,
    ['schema quote is not taken from the current user turn'], 'the host refuses a quote the user never said')
  assert.equal(scoreCase(testCase, {content: '你好', toolCalls: []}, schemas).selected, null)
  const ask = {id: 'clarify', category: 'clarify', expect: {tools: [], ask: true}}
  assert.equal(scoreCase(ask, {content: '想几点提醒你？', toolCalls: []}, schemas).passed, true)
  assert.equal(scoreCase(ask, {content: '好的。', toolCalls: []}, schemas).passed, false)
})

test('a self-hosted call keeps only the fields of the operation it chose', () => {
  const schedule = parametersOf('schedule')
  const call = {origin_ref: 'conversation:1', operation: 'create', id: '', expected_revision: 1, source_refs: ['conversation:1'], input: {title: 't'}}
  assert.deepEqual(selfHostedToolArguments(schedule, call), {origin_ref: 'conversation:1', operation: 'create', source_refs: ['conversation:1'], input: {title: 't'}})
  assert.deepEqual(selfHostedToolArguments(schedule, {operation: 'list', origin_ref: 'r', cursor: null}), {operation: 'list', origin_ref: 'r'})
  const unknown = {operation: 'archive', id: 'x'}
  assert.equal(selfHostedToolArguments(schedule, unknown), unknown, 'an operation the schema does not know is left for the host to refuse')
  const plain = {query: 'q', extra: 1}
  assert.deepEqual(selfHostedToolArguments({type: 'object', properties: {query: {type: 'string'}}}, plain), plain)
})

test('a nested rule becomes one object with an enum, and a call keeps only its kind\'s fields', async () => {
  const {schemaViolations} = await loadScorer()
  const schedule = parametersOf('schedule')
  const input = (selfHostedToolParameters(schedule) as {properties: {input: {properties: {rule: Record<string, JsonValue>}}}}).properties.input
  const rule = input.properties.rule as {oneOf?: unknown; properties: Record<string, {enum?: string[]; description?: string}>; required: string[]}
  assert.equal(rule.oneOf, undefined)
  assert.deepEqual(rule.properties.kind?.enum, ['once', 'daily', 'weekly'])
  assert.match(rule.properties.weekdays?.description ?? '', /仅 kind 为 weekly 时填写/u)
  assert.match(rule.properties.date?.description ?? '', /kind 为 once 时必填/u)
  assert.deepEqual(rule.required, ['kind', 'timezone', 'time'])
  const context = {todos: false, goals: false, tasks: false, memory: false, knowledge: false, messages: false, search: true}
  const sent = {operation: 'create', source_refs: ['conversation:1'], id: null, input: {title: '每日科技新闻', goal: '总结', acceptance: ['完成'],
    rule: {kind: 'daily', timezone: 'Asia/Shanghai', time: '08:00', weekdays: [1, 2, 3, 4, 5]}, context}}
  const received = selfHostedToolArguments(schedule, sent)
  assert.deepEqual(received, {operation: 'create', source_refs: ['conversation:1'], input: {...sent.input, rule: {kind: 'daily', timezone: 'Asia/Shanghai', time: '08:00'}}})
  assert.deepEqual(schemaViolations(schedule, {...received, origin_ref: 'conversation:1'}), [], 'the host accepts it once it adds origin_ref')
  const once = selfHostedToolArguments(schedule, {...sent, input: {...sent.input, rule: {kind: 'once', timezone: 'Asia/Shanghai', time: '15:00'}}})
  assert.deepEqual((once.input as {rule: object}).rule, {kind: 'once', timezone: 'Asia/Shanghai', time: '15:00'}, 'a missing date is not invented')
  const unknownKind = {kind: 'recurring', time: '08:00'}
  assert.deepEqual((selfHostedToolArguments(schedule, {...sent, input: {...sent.input, rule: unknownKind}}).input as {rule: object}).rule, unknownKind)
})

test('only a blank cursor counts as left out; every other blank field reaches the host', () => {
  const schema = (name: string) => (compileToolSchema([], {includeSchedules: true, includeExplicitMemory: true, includeMemoryRecall: true,
    agentDescriptors: [{name: 'codex', summary: 'coding', ownedChannels: []}]}).schemas.find(item => (item.function as {name: string}).name === name)?.function as {parameters: JsonValue}).parameters
  for (const cursor of ['', null]) {
    assert.deepEqual(selfHostedToolArguments(schema('schedule'), {operation: 'list', cursor}), {operation: 'list'})
    assert.deepEqual(selfHostedToolArguments(schema('memory__lookup'), {slot: 'reply_style', cursor}), {slot: 'reply_style'})
  }
  // Dropping any of these would widen the read or the action.
  for (const [name, call] of [
    ['memory__lookup', {slot: null}], ['memory__lookup', {slot: ''}], ['memory__lookup', {id: ''}],
    ['memory__recall', {query: 'budget', scope: 'any', source_filter: {kind: 'mail', since: null}}],
    ['cancel', {executor: 'codex', task_id: ''}], ['cancel', {executor: 'codex', task_id: null}],
  ] as [string, Record<string, JsonValue>][]) assert.deepEqual(selfHostedToolArguments(schema(name), call), call, name)
})

test('conforming drops only fields another alternative owns; an unknown field is left for the host to refuse', () => {
  const parameters = {type: 'object', properties: {operation: {type: 'string', enum: ['get', 'delete']}, id: {type: 'string'}, cursor: {type: 'string'}},
    required: ['operation'], oneOf: [
      {properties: {operation: {const: 'get'}, id: {type: 'string'}}, required: ['operation', 'id']},
      {properties: {operation: {const: 'delete'}, id: {type: 'string'}, cursor: {type: 'string'}}, required: ['operation', 'id']},
    ]}
  assert.deepEqual(selfHostedToolArguments(parameters, {operation: 'get', id: 'a', cursor: 'c', dry_run: true}), {operation: 'get', id: 'a', dry_run: true})
})

test('the operation stays required once its alternatives are flattened', () => {
  for (const name of ['schedule', 'task']) assert.ok(((selfHostedToolParameters(parametersOf(name)) as {required?: string[]}).required ?? []).includes('operation'), name)
})

test('only the desktop\'s own engine gets adapted schemas and calls, with notes in the prompt language', async () => {
  const parameters = parametersOf('schedule')
  const call = {operation: 'list', id: '', cursor: ''}
  async function exchange(localEngine: boolean, language: 'zh-CN' | 'en') {
    let sent: JsonValue = null
    const events = [{id: 'r1', choices: [{delta: {tool_calls: [{index: 0, id: 'c1', type: 'function', function: {name: 'schedule', arguments: JSON.stringify(call)}}]}}]}, {id: 'r1', choices: [{delta: {}, finish_reason: 'tool_calls'}]}]
    const factory = createChatCompletionsLlmFactory({provider: 'self-hosted', ...(localEngine ? {localEngine} : {}), baseUrl: 'http://127.0.0.1:9/v1', apiKey: '', model: 'm', instructions: 'i',
      fetchImpl: (_url, init) => {
        sent = (JSON.parse(init?.body as string) as {tools: {function: {parameters: JsonValue}}[]}).tools[0]!.function.parameters
        return Promise.resolve(new Response(events.map(event => `data: ${JSON.stringify(event)}\n\n`).join('') + 'data: [DONE]\n\n', {headers: {'content-type': 'text/event-stream'}}))
      }})
    const calls: unknown[] = []
    for await (const event of factory.open().stream({language, inputs: [{kind: 'user_text', text: 'x'}], tools: [{name: 'schedule', parameters: parameters as Record<string, JsonValue>}], signal: new AbortController().signal})) {
      if (JSON.stringify(event).includes('schedule')) calls.push(event)
    }
    return {sent, calls: JSON.stringify(calls)}
  }
  const remote = await exchange(false, 'zh-CN')
  assert.deepEqual(remote.sent, parameters, 'a deployment the user configured keeps the full schema')
  assert.match(remote.calls, /\\"id\\":\\"\\"|"id":""/u, 'and its calls reach the host unchanged')
  const zh = await exchange(true, 'zh-CN'), en = await exchange(true, 'en')
  assert.match(JSON.stringify(zh.sent), /仅 operation 为/u)
  assert.match(JSON.stringify(en.sent), /only when operation is update\/pause/u)
  const added = JSON.stringify(selfHostedToolParameters({type: 'object', properties: {operation: {type: 'string'}, id: {type: 'string'}}, required: ['operation'], oneOf: [
    {properties: {operation: {const: 'a'}, id: {type: 'string'}}, required: ['operation', 'id']}, {properties: {operation: {const: 'b'}}, required: ['operation']}]}, 'en'))
  assert.doesNotMatch(added, /[\u4e00-\u9fff]/u, 'an English prompt gets no Chinese notes')
  assert.doesNotMatch(zh.calls, /\\"id\\":\\"\\"|"id":""/u)
})
