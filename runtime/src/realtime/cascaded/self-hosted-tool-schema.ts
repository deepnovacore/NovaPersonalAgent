import type {JsonValue} from '../../core/events.js'
import type {PromptLanguage} from '../prompt-language.js'

/** The notes added to schema descriptions, in the prompt language. */
const NOTES = {
  'zh-CN': {
    onlyOperations: (operations: string) => `仅 operation 为 ${operations} 时填写，其他操作不要填`,
    requiredOperations: (operations: string) => `operation 为 ${operations} 时必填`,
    onlyKinds: (key: string, kinds: string) => `仅 ${key} 为 ${kinds} 时填写`,
    requiredKinds: (key: string, kinds: string) => `${key} 为 ${kinds} 时必填`,
    join: '；', append: (description: string, note: string) => `${description}（${note}）`,
  },
  en: {
    onlyOperations: (operations: string) => `only when operation is ${operations}; leave it out otherwise`,
    requiredOperations: (operations: string) => `required when operation is ${operations}`,
    onlyKinds: (key: string, kinds: string) => `only when ${key} is ${kinds}`,
    requiredKinds: (key: string, kinds: string) => `required when ${key} is ${kinds}`,
    join: '; ', append: (description: string, note: string) => `${description} (${note})`,
  },
} as const

type JsonRecord = Readonly<Record<string, JsonValue>>

function record(value: JsonValue | undefined): value is JsonRecord {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

function asciiDigits(value: JsonValue): JsonValue {
  if (Array.isArray(value)) return value.map(asciiDigits)
  if (!record(value)) return value
  return Object.fromEntries(Object.entries(value).map(([key, item]) =>
    [key, key === 'pattern' && typeof item === 'string' ? item.replaceAll('\\d', '[0-9]') : asciiDigits(item)]))
}

/**
 * Without the alternatives the grammar no longer says which fields belong to which operation, so each
 * operation-specific property says it in its description, derived from the dropped alternatives.
 */
function describeOperations(properties: JsonRecord, alternatives: readonly JsonValue[], language: PromptLanguage): JsonRecord {
  const text = NOTES[language]
  const variants = alternatives.filter(record).flatMap(alternative => {
    const operation = record(alternative.properties) && record(alternative.properties.operation) ? alternative.properties.operation.const : undefined
    if (typeof operation !== 'string' || !record(alternative.properties)) return []
    const required = Array.isArray(alternative.required) ? alternative.required : []
    return [{operation, fields: new Set(Object.keys(alternative.properties)), required: new Set(required.filter(item => typeof item === 'string'))}]
  })
  if (variants.length < 2) return properties
  return Object.fromEntries(Object.entries(properties).map(([name, property]) => {
    const usedBy = variants.filter(variant => variant.fields.has(name)).map(variant => variant.operation)
    const requiredBy = variants.filter(variant => variant.required.has(name)).map(variant => variant.operation)
    if (name === 'operation' || !record(property) || (usedBy.length === variants.length && requiredBy.length === variants.length)) return [name, property]
    const scope = usedBy.length === variants.length ? '' : text.onlyOperations(usedBy.join('/'))
    const required = requiredBy.length === 0 ? '' : text.requiredOperations(requiredBy.join('/'))
    const note = [scope, required].filter(Boolean).join(text.join)
    return [name, {...property, description: typeof property.description === 'string' ? text.append(property.description, note) : note}]
  }))
}

/** A nested `oneOf` whose object alternatives differ by one `const` field, such as schedule's rule.kind. */
function discriminated(schema: JsonRecord): {key: string; options: readonly JsonRecord[]} | null {
  const options = Array.isArray(schema.oneOf) ? schema.oneOf.filter(record) : []
  if (options.length < 2 || options.length !== (schema.oneOf as readonly JsonValue[]).length) return null
  if (!options.every(option => record(option.properties))) return null
  const first = options[0]!.properties as JsonRecord
  const key = Object.keys(first).find(name => options.every(option => record((option.properties as JsonRecord)[name]) && ((option.properties as JsonRecord)[name] as JsonRecord).const !== undefined))
  return key === undefined ? null : {key, options}
}

const strings = (value: JsonValue | undefined): readonly string[] => Array.isArray(value) ? value.filter(item => typeof item === 'string') : []

/** One object with an enum discriminator, each kind-specific field noting which kinds use or need it. */
function flattenDiscriminated(schema: JsonRecord, key: string, options: readonly JsonRecord[], language: PromptLanguage): JsonRecord {
  const text = NOTES[language]
  const constOf = (option: JsonRecord): JsonValue => ((option.properties as JsonRecord)[key] as JsonRecord).const ?? null
  const kindOf = (option: JsonRecord) => { const value = constOf(option); return typeof value === 'string' ? value : JSON.stringify(value) }
  const kinds = options.map(constOf)
  const properties: Record<string, JsonValue> = {[key]: kinds.every(kind => typeof kind === 'string') ? {type: 'string', enum: kinds} : {enum: kinds}}
  for (const option of options) {
    for (const [name, item] of Object.entries(option.properties as JsonRecord)) {
      if (name === key || Object.hasOwn(properties, name)) continue
      const usedBy = options.filter(other => Object.hasOwn(other.properties as JsonRecord, name)).map(kindOf)
      const requiredBy = options.filter(other => strings(other.required).includes(name)).map(kindOf)
      const notes = [usedBy.length === options.length ? '' : text.onlyKinds(key, usedBy.join('/')),
        requiredBy.length === 0 || requiredBy.length === options.length ? '' : text.requiredKinds(key, requiredBy.join('/'))].filter(Boolean).join(text.join)
      properties[name] = notes && record(item) ? {...item, description: typeof item.description === 'string' ? text.append(item.description, notes) : notes} : item
    }
  }
  const required = Object.keys(properties).filter(name => options.every(option => strings(option.required).includes(name)))
  const rest = Object.fromEntries(Object.entries(schema).filter(([name]) => name !== 'oneOf'))
  return {...rest, type: 'object', properties, required, additionalProperties: false}
}

function flattenNested(schema: JsonValue, language: PromptLanguage): JsonValue {
  if (!record(schema)) return schema
  const variants = discriminated(schema)
  const base = variants ? flattenDiscriminated(schema, variants.key, variants.options, language) : schema
  return Object.fromEntries(Object.entries(base).map(([name, value]) => [name,
    name === 'properties' && record(value) ? Object.fromEntries(Object.entries(value).map(([field, item]) => [field, flattenNested(item, language)]))
      : name === 'items' ? flattenNested(value, language) : value]))
}

/**
 * Tool parameters for the desktop's llama-server, which turns each schema into a sampling grammar.
 * - Its tool-call grammar cannot branch at the root: an object combining `properties` with a top-level
 *   `oneOf`/`anyOf` collapses to `{}`, so every call of such a tool (schedule, task) arrives empty. The
 *   alternatives are dropped, the merged top-level properties remain, and descriptions name the
 *   operations each field belongs to.
 * - A nested `oneOf` that differs only by a `const` field (schedule's rule.kind) is left unconstrained,
 *   so small models invent kinds. It becomes one object with an enum, which the grammar does enforce.
 * - `origin_ref` is left out: the bridge replaces it with the host's own user-turn reference anyway,
 *   and small models fill it with null or an invented ref.
 * - Patterns use `[0-9]` because the converter ignores `\d` (which JavaScript also limits to ASCII digits).
 * The host still validates arguments against the full schema.
 */
export function selfHostedToolParameters(parameters: JsonValue, language: PromptLanguage = 'zh-CN'): JsonValue {
  if (!record(parameters) || !record(parameters.properties)) return asciiDigits(parameters)
  const alternatives = [...(Array.isArray(parameters.oneOf) ? parameters.oneOf : []), ...(Array.isArray(parameters.anyOf) ? parameters.anyOf : [])]
  const rootless = Object.fromEntries(Object.entries(parameters).filter(([key]) => key !== 'oneOf' && key !== 'anyOf'))
  const properties = Object.fromEntries(Object.entries(describeOperations(parameters.properties, alternatives, language))
    .filter(([name]) => name !== 'origin_ref').map(([name, item]) => [name, flattenNested(item, language)]))
  // What every alternative requires (the operation itself) stays required once the alternatives are gone.
  const branches = (Array.isArray(parameters.oneOf) ? parameters.oneOf : Array.isArray(parameters.anyOf) ? parameters.anyOf : []).filter(record)
  const shared = branches.length === 0 ? [] : strings(branches[0]!.required).filter(name => Object.hasOwn(properties, name) && branches.every(branch => strings(branch.required).includes(name)))
  const required = [...new Set([...strings(parameters.required), ...shared])].filter(name => name !== 'origin_ref')
  return asciiDigits({...rootless, properties, ...(Array.isArray(parameters.required) || shared.length ? {required} : {})})
}

/**
 * A small model fills `cursor` with null or "" to ask for the first page, which is what leaving it out means.
 * No other blank field is dropped: an omitted selector or bound (slot, since, task_id) widens what a call
 * reads or acts on, so the host has to see the blank and refuse it.
 */
function blankCursor(name: string, value: JsonValue): boolean {
  return name === 'cursor' && (value === null || value === '')
}

/** Every field name some alternative defines; a name none of them knows is left for the host to refuse. */
function knownFields(alternatives: readonly JsonValue[]): Set<string> {
  return new Set(alternatives.flatMap(alternative => record(alternative) && record(alternative.properties) ? Object.keys(alternative.properties) : []))
}

/** Drops the fields of `value` that belong only to another nested kind than the one it chose. */
function conform(schema: JsonValue | undefined, value: JsonValue): JsonValue {
  if (!record(schema) || !record(value)) return value
  const variants = discriminated(schema)
  const chosen = variants?.options.find(option => ((option.properties as JsonRecord)[variants.key] as JsonRecord).const === value[variants.key])
  const target = chosen ?? schema
  if (!record(target.properties)) return value
  const properties = target.properties
  const known = variants ? knownFields(variants.options) : new Set<string>()
  return Object.fromEntries(Object.entries(value).flatMap(([name, item]): [string, JsonValue][] => {
    if (chosen && known.has(name) && !Object.hasOwn(properties, name)) return []
    return [[name, conform(properties[name], item)]]
  }))
}

/**
 * The flattened grammar lets a small model fill fields that do not belong to its choice: an
 * `expected_revision` on create, or `weekdays` on a daily rule.
 * The original alternatives say exactly which fields belong, so the rest are dropped before the host
 * validates the call. Values are never invented or rewritten, and an operation, kind or field the schema
 * does not know passes through for the host to refuse.
 */
export function selfHostedToolArguments(parameters: JsonValue | undefined, args: JsonRecord): JsonRecord {
  if (!record(parameters)) return args
  const alternatives = [...(Array.isArray(parameters.oneOf) ? parameters.oneOf : []), ...(Array.isArray(parameters.anyOf) ? parameters.anyOf : [])]
  const chosen = typeof args.operation === 'string' ? alternatives.find(alternative => record(alternative) && record(alternative.properties)
    && record(alternative.properties.operation) && alternative.properties.operation.const === args.operation) : undefined
  if (alternatives.length && typeof args.operation === 'string' && !chosen) return args
  const fields = record(chosen) && record(chosen.properties) ? chosen.properties : null
  const properties = record(parameters.properties) ? parameters.properties : {}
  const required = strings(record(chosen) ? chosen.required : parameters.required)
  const known = new Set([...Object.keys(properties), ...knownFields(alternatives)])
  return Object.fromEntries(Object.entries(args).flatMap(([name, item]): [string, JsonValue][] => {
    if (fields && known.has(name) && !Object.hasOwn(fields, name)) return []
    const schema = properties[name] ?? fields?.[name]
    if (!required.includes(name) && schema !== undefined && blankCursor(name, item)) return []
    return [[name, conform(schema, item)]]
  }))
}
