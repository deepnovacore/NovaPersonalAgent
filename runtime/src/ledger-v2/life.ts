import {isDay, isMoment, lifeId, trimWhitespace, type Json, type JsonObject} from './primitives.js'

// §5.5: a line-by-line mirror of reduceLife in
// clients/flutter/lib/personal/life_reducer.dart, with the §5.5 deltas marked.
// Any rejection throws Rejected; replay turns that into `dropped += 1`.

export class Rejected extends Error {}

export function fail(reason: string): never {
  throw new Rejected(reason)
}

export interface LifeState {
  todos: JsonObject[]
  ideas: JsonObject[]
  goals: JsonObject[]
  profile: JsonObject
}

export interface LifeContext {
  /** The life.apply request; new rows take lifeId(request). */
  request: string
  /** The op's `at`; replaces the Dart clock (§5.5 delta). */
  at: string
  /** `by === 'user'` skips expected_version for update and profile (§5.5 delta). */
  byUser: boolean
}

const ALLOWED: Record<string, readonly string[]> = {
  create: ['op', 'kind', 'title', 'note', 'importance', 'goal_id', 'due', 'remind_at', 'success_criteria'],
  update: ['op', 'kind', 'id', 'expected_version', 'title', 'note', 'importance', 'status', 'goal_id', 'due', 'remind_at', 'success_criteria'],
  convert: ['op', 'id', 'target', 'expected_version'],
  undo_create: ['op', 'kind', 'id', 'expected_version'],
  profile: ['op', 'about', 'expected_version'],
}

/** Dart `map[key]`: a missing key reads as null. */
export function get(object: JsonObject, key: string): Json {
  return Object.hasOwn(object, key) ? object[key]! : null
}

/** Dart `==` on decoded JSON: primitives by value, maps and lists never equal. */
function dartEq(a: Json, b: Json): boolean {
  return (a === null || typeof a !== 'object') && a === b
}

function isObject(value: Json): value is JsonObject {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

function collection(state: LifeState, kind: Json): JsonObject[] {
  if (kind === 'todo') return state.todos
  if (kind === 'idea') return state.ideas
  if (kind === 'goal') return state.goals
  return fail('invalid_kind')
}

function lifeRow(state: LifeState, id: string): JsonObject | null {
  if (id === 'profile') return state.profile
  for (const rows of [state.todos, state.ideas, state.goals]) {
    for (const row of rows) if (dartEq(get(row, 'id'), id)) return row
  }
  return null
}

function nextVersion(row: JsonObject): number {
  const version = get(row, 'version')
  if (typeof version !== 'number' || !Number.isSafeInteger(version + 1)) return fail('invalid_version')
  return version + 1
}

/** Mutates `state` (already a private copy) and returns the result object. */
export function reduceLife(state: LifeState, input: JsonObject, context: LifeContext): JsonObject {
  const p: JsonObject = {...input}
  const op = get(p, 'op')
  const allowed = typeof op === 'string' && Object.hasOwn(ALLOWED, op) ? ALLOWED[op]! : fail('unsupported_local_operation')
  if (Object.keys(p).some(key => !allowed.includes(key))) fail('invalid_field')

  const text = (key: string, max: number, required = false, trim = false): void => {
    if (!Object.hasOwn(p, key) && !required) return
    const raw = get(p, key)
    if (typeof raw !== 'string') fail(`invalid_${key}`)
    // Dart String.trim differs from §2 whitespace only at U+0085; §2 wins here.
    const value = trim ? trimWhitespace(raw) : raw
    // Dart String.length counts UTF-16 code units, as JS does.
    if (value.length > max || (required && value === '')) fail(`invalid_${key}`)
    p[key] = value
  }
  text('title', 200, op === 'create' || Object.hasOwn(p, 'title'), true)
  text('note', 4000)
  text('success_criteria', 2000)
  text('about', 5000)
  if (Object.hasOwn(p, 'importance') && p.importance !== 'normal' && p.importance !== 'high') fail('invalid_importance')
  if (get(p, 'due') !== null && !isDay(p.due)) fail('invalid_due')
  if (get(p, 'remind_at') !== null && !isMoment(p.remind_at)) fail('invalid_remind_at')

  const kind = get(p, 'kind')
  if (kind !== null && typeof kind !== 'string') fail('invalid_kind')
  if (kind !== null) {
    collection(state, kind)
    if (kind !== 'todo' && get(p, 'due') !== null) fail('due_only_for_todo')
    if (kind !== 'todo' && Object.hasOwn(p, 'remind_at')) fail('remind_only_for_todo')
    const criteria = get(p, 'success_criteria')
    if (kind !== 'goal' && criteria !== null && criteria !== '') fail('criteria_only_for_goal')
    if (kind === 'goal' && get(p, 'goal_id') !== null) fail('goal_cannot_parent')
    const goalId = get(p, 'goal_id')
    if (goalId !== null) {
      let previous: Json = null
      if (op === 'update') {
        const id = get(p, 'id')
        if (typeof id !== 'string') fail('invalid_id')
        const row = lifeRow(state, id)
        previous = row === null ? null : get(row, 'goal_id')
      }
      const found = state.goals.some(goal =>
        dartEq(get(goal, 'id'), goalId) && (!dartEq(get(goal, 'status'), 'archived') || dartEq(previous, goalId)))
      if (!found) fail('goal_not_found')
    }
  }

  const base = (title: Json, note: Json): JsonObject => {
    if (typeof title !== 'string' || typeof note !== 'string') return fail('invalid_row')
    const row: JsonObject = {
      id: lifeId(context.request),
      version: 1,
      title,
      note,
      created_at: context.at,
      updated_at: context.at,
    }
    const importance = get(p, 'importance')
    if (importance !== null) row.importance = importance
    return row
  }

  let result: JsonObject
  // A conversion that made a new row, which only this operation may undo.
  let created = false
  if (op === 'profile') {
    if (typeof p.about !== 'string') fail('invalid_about')
    // §5.5 delta: users skip expected_version; the new version is current + 1.
    if (!context.byUser && !dartEq(get(state.profile, 'version'), get(p, 'expected_version'))) fail('version_conflict')
    state.profile = {about: p.about, version: nextVersion(state.profile)}
    result = {id: 'profile', version: state.profile.version!}
  } else if (op === 'create') {
    const row = base(get(p, 'title'), get(p, 'note') ?? '')
    if (kind === 'todo') Object.assign(row, {status: 'open', due: get(p, 'due'), goal_id: get(p, 'goal_id'), idea_id: null}, get(p, 'remind_at') === null ? {} : {remind_at: p.remind_at})
    else if (kind === 'idea') Object.assign(row, {status: 'active', goal_id: get(p, 'goal_id')})
    else Object.assign(row, {status: 'active', success_criteria: get(p, 'success_criteria') ?? '', idea_id: null})
    collection(state, kind).push(row)
    result = row
  } else if (op === 'convert') {
    const target = get(p, 'target')
    if (target !== 'todo' && target !== 'goal') fail('invalid_target')
    const id = get(p, 'id')
    const idea = state.ideas.find(row => dartEq(get(row, 'id'), id)) ?? fail('idea_not_found')
    const rows = collection(state, target)
    const existing = rows.find(row => {
      if (dartEq(get(row, 'idea_id'), id)) return true
      const ideaSource = get(idea, 'news_source')
      if (ideaSource === null) return false
      // Dart indexes `news_source` as a map; anything else throws there.
      const rowSource = get(row, 'news_source')
      if (rowSource !== null && !isObject(rowSource)) fail('invalid_news_source')
      if (!isObject(ideaSource)) fail('invalid_news_source')
      return dartEq(rowSource === null ? null : get(rowSource, 'article_id'), get(ideaSource, 'article_id'))
    })
    if (existing !== undefined) {
      result = existing
    } else {
      // §5.5 delta: users skip expected_version.
      if (!context.byUser && !dartEq(get(idea, 'version'), get(p, 'expected_version'))) fail('version_conflict')
      if (dartEq(get(idea, 'status'), 'archived')) fail('idea_archived')
      const row = base(get(idea, 'title'), get(idea, 'note'))
      for (const key of ['provenance_refs', 'sources', 'news_source']) {
        const value = get(idea, key)
        if (value !== null) row[key] = structuredClone(value)
      }
      if (target === 'todo') Object.assign(row, {status: 'open', due: null, goal_id: get(idea, 'goal_id'), idea_id: get(idea, 'id')})
      else Object.assign(row, {status: 'active', success_criteria: '', idea_id: get(idea, 'id')})
      rows.push(row)
      result = row
      created = true
    }
  } else {
    if (op === 'undo_create' && kind !== 'todo' && kind !== 'goal' && kind !== null) fail('invalid_kind')
    if (op !== 'undo_create' && kind === null) fail('invalid_kind')
    const rows = collection(state, kind ?? 'todo')
    const index = rows.findIndex(row => dartEq(get(row, 'id'), get(p, 'id')))
    const row = rows[index] ?? fail('item_not_found')
    if (op === 'undo_create') {
      // §5.5 delta: the row must be at version 1 now; the request's version is ignored.
      if (!dartEq(get(row, 'version'), 1)) fail('version_conflict')
      if (kind === 'goal' && [...state.todos, ...state.ideas].some(other => dartEq(get(other, 'goal_id'), get(row, 'id')))) {
        fail('goal_has_links')
      }
      rows.splice(index, 1)
      result = row
    } else {
      // §5.5 delta: users skip expected_version; the new version is current + 1.
      if (!context.byUser && !dartEq(get(row, 'version'), get(p, 'expected_version'))) fail('version_conflict')
      const states = kind === 'todo'
        ? ['open', 'doing', 'waiting', 'done', 'cancelled']
        : kind === 'idea' ? ['active', 'archived'] : ['active', 'paused', 'completed', 'archived']
      if (Object.hasOwn(p, 'status') && !states.some(status => dartEq(get(p, 'status'), status))) fail('invalid_status')
      if ((kind !== 'todo' && (Object.hasOwn(p, 'due') || Object.hasOwn(p, 'remind_at'))) ||
        (kind !== 'goal' && Object.hasOwn(p, 'success_criteria')) ||
        (kind === 'goal' && Object.hasOwn(p, 'goal_id'))) {
        fail('invalid_field')
      }
      for (const key of Object.keys(p)) {
        if (!['op', 'kind', 'id', 'expected_version'].includes(key)) row[key] = p[key]!
      }
      row.version = nextVersion(row)
      row.updated_at = context.at
      result = row
    }
  }
  if (state.todos.length > 1000 || state.ideas.length > 1000 || state.goals.length > 200) fail('store_capacity')
  const out: JsonObject = {id: get(result, 'id'), version: get(result, 'version')}
  if (created) out.created = true
  return out
}
