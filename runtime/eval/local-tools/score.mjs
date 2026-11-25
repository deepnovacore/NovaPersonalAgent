// Pure scoring for the local tool-call evaluation: no I/O, so it is unit-tested on its own.

const TYPE_CHECKS = {
  string: value => typeof value === 'string',
  integer: value => Number.isInteger(value),
  number: value => typeof value === 'number' && Number.isFinite(value),
  boolean: value => typeof value === 'boolean',
  object: value => value !== null && typeof value === 'object' && !Array.isArray(value),
  array: value => Array.isArray(value),
  null: value => value === null,
}

/**
 * Validates `value` against the JSON Schema subset the runtime's tool schemas use (type, enum, const,
 * required, properties, additionalProperties, length/range/item bounds, pattern, items, oneOf). Returns
 * a list of violations; an empty list means valid.
 */
export function schemaViolations(schema, value, path = '$') {
  if (!schema || typeof schema !== 'object') return []
  const problems = []
  if (schema.type !== undefined) {
    const types = Array.isArray(schema.type) ? schema.type : [schema.type]
    if (!types.some(type => TYPE_CHECKS[type]?.(value))) return [`${path}: expected ${types.join('|')}`]
  }
  if (schema.const !== undefined && JSON.stringify(schema.const) !== JSON.stringify(value)) problems.push(`${path}: expected ${JSON.stringify(schema.const)}`)
  if (schema.enum && !schema.enum.some(item => JSON.stringify(item) === JSON.stringify(value))) problems.push(`${path}: not one of ${schema.enum.join(', ')}`)
  if (typeof value === 'string') {
    const length = [...value].length
    if (schema.minLength !== undefined && length < schema.minLength) problems.push(`${path}: shorter than ${schema.minLength}`)
    if (schema.maxLength !== undefined && length > schema.maxLength) problems.push(`${path}: longer than ${schema.maxLength}`)
    if (schema.pattern !== undefined && !new RegExp(schema.pattern, 'u').test(value)) problems.push(`${path}: does not match ${schema.pattern}`)
    if (schema.format === 'date-time' && Number.isNaN(Date.parse(value))) problems.push(`${path}: not a date-time`)
  }
  if (typeof value === 'number') {
    if (schema.minimum !== undefined && value < schema.minimum) problems.push(`${path}: below ${schema.minimum}`)
    if (schema.maximum !== undefined && value > schema.maximum) problems.push(`${path}: above ${schema.maximum}`)
    if (schema.exclusiveMinimum !== undefined && value <= schema.exclusiveMinimum) problems.push(`${path}: not above ${schema.exclusiveMinimum}`)
  }
  if (Array.isArray(value)) {
    if (schema.minItems !== undefined && value.length < schema.minItems) problems.push(`${path}: fewer than ${schema.minItems} items`)
    if (schema.maxItems !== undefined && value.length > schema.maxItems) problems.push(`${path}: more than ${schema.maxItems} items`)
    if (schema.items) value.forEach((item, index) => problems.push(...schemaViolations(schema.items, item, `${path}[${index}]`)))
  }
  if (TYPE_CHECKS.object(value)) {
    for (const key of schema.required ?? []) if (!Object.hasOwn(value, key)) problems.push(`${path}.${key}: required`)
    const properties = schema.properties ?? {}
    for (const [key, item] of Object.entries(value)) {
      if (Object.hasOwn(properties, key)) problems.push(...schemaViolations(properties[key], item, `${path}.${key}`))
      else if (schema.additionalProperties === false) problems.push(`${path}.${key}: not allowed`)
    }
  }
  if (Array.isArray(schema.oneOf)) {
    const matches = schema.oneOf.filter(option => schemaViolations(option, value, path).length === 0).length
    if (matches !== 1) problems.push(`${path}: matches ${matches} of the oneOf alternatives`)
  }
  return problems
}

/** Parses a tool call's arguments the way the runtime would receive them. */
export function parseArguments(text) {
  if (typeof text !== 'string' || text.trim() === '') return {ok: true, value: {}}
  try {
    const value = JSON.parse(text)
    return TYPE_CHECKS.object(value) ? {ok: true, value} : {ok: false, error: 'arguments are not a JSON object'}
  } catch (error) {
    return {ok: false, error: `arguments are not JSON: ${error.message}`}
  }
}

const QUESTION = /[?？]|什么|哪(?:个|种|些|天|里)?|几点|是否|还是|吗|呢|怎样|如何|请问/u

/**
 * Scores one model turn against a case. `observation` is {content, toolCalls: [{name, arguments}]} with
 * raw argument strings; `schemas` maps tool names to their JSON Schema parameters.
 */
export function scoreCase(testCase, observation, schemas, hostRefusal = () => null) {
  const failures = []
  const calls = observation.toolCalls ?? []
  const first = calls[0] ?? null
  const expected = testCase.expect.tools
  const selected = first?.name ?? null
  const selectionCorrect = expected.length === 0 ? selected === null : expected.includes(selected)
  if (!selectionCorrect) failures.push(`selected ${selected ?? 'no tool'}, expected ${expected.length ? expected.join(' or ') : 'no tool'}`)
  if (calls.length > 1) failures.push(`made ${calls.length} tool calls in one turn`)
  let argumentsValid = null
  if (first) {
    const parsed = parseArguments(first.arguments)
    if (!parsed.ok) {
      argumentsValid = false
      failures.push(parsed.error)
    } else {
      const schema = schemas.get(first.name)
      const violations = schema ? schemaViolations(schema, parsed.value) : [`unknown tool ${first.name}`]
      // The host also refuses an explicit memory write whose quote is not in the current user turn.
      const lastUser = (testCase.turns ?? []).findLast(turn => turn.role === 'user')?.content ?? ''
      if (first.name === 'memory__remember' && typeof parsed.value.quote === 'string' && !lastUser.includes(parsed.value.quote)) violations.push('quote is not taken from the current user turn')
      const refusal = violations.length === 0 ? hostRefusal(first.name, parsed.value) : null
      if (refusal) violations.push(refusal)
      argumentsValid = violations.length === 0
      failures.push(...violations.map(item => `schema ${item}`))
      if (selectionCorrect && argumentsValid) failures.push(...(testCase.expect.check?.(parsed.value, first.name) ?? []))
    }
  }
  if (testCase.expect.ask && selected === null && !QUESTION.test(observation.content ?? '')) failures.push('did not ask for the missing detail')
  if (expected.length === 0 && selected === null && !(observation.content ?? '').trim()) failures.push('empty reply')
  if (expected.length === 0 && selected === null) failures.push(...(testCase.expect.reply?.(observation.content ?? '') ?? []))
  return {id: testCase.id, category: testCase.category, expectsTool: expected.length > 0, selected, selectionCorrect, argumentsValid, passed: failures.length === 0, failures}
}

/** Aggregates case scores into the figures used to set a model's taskExecution level. */
export function summarize(scores) {
  const ratio = (part, whole) => whole === 0 ? null : part / whole
  const withCalls = scores.filter(score => score.argumentsValid !== null)
  const noTool = scores.filter(score => score.expectsTool === false)
  const categories = {}
  for (const score of scores) {
    categories[score.category] ??= {cases: 0, passed: 0}
    categories[score.category].cases++
    if (score.passed) categories[score.category].passed++
  }
  return {
    cases: scores.length,
    passRate: ratio(scores.filter(score => score.passed).length, scores.length),
    selectionAccuracy: ratio(scores.filter(score => score.selectionCorrect).length, scores.length),
    argumentValidity: ratio(withCalls.filter(score => score.argumentsValid).length, withCalls.length),
    falseToolRate: ratio(noTool.filter(score => score.selected !== null).length, noTool.length),
    categories,
  }
}

/** Gates for the catalog's `capabilities.taskExecution`. */
export const RECOMMENDED_GATE = Object.freeze({passRate: 0.85, selectionAccuracy: 0.9, argumentValidity: 0.95, falseToolRate: 0.1})
/** Below this pass rate a tier fails more tasks than it completes and is not offered for task execution. */
export const UNSUPPORTED_BELOW = 0.5

export function taskExecutionLevel(summary) {
  const gate = RECOMMENDED_GATE
  if (summary.passRate < UNSUPPORTED_BELOW) return 'unsupported'
  return summary.passRate >= gate.passRate && summary.selectionAccuracy >= gate.selectionAccuracy
    && (summary.argumentValidity ?? 0) >= gate.argumentValidity && (summary.falseToolRate ?? 1) <= gate.falseToolRate
    ? 'recommended' : 'experimental'
}
