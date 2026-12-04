import {createHash} from 'node:crypto'
import {cutText, opBudget, type LogModel, type LoggedOp, type Obj} from '../ledger-v2/op-log.js'
import {createConversation, nextConversationTitle, type Conversation, type ConversationsState} from './conversations.js'

// 14-conversation-sync-spec.md §2: the `conversations` log over the desktop's conversation state.
// The state stays the store; the model remembers which messages are synced, the formal order of
// the confirmed ones, and full bodies the desktop cannot show (tool messages, calls, long text).
// Mirrors clients/flutter/lib/sync/conversation_sync.dart.

export const TOOL_TEXT_LIMIT = 16000
const DESKTOP_TEXT_LIMIT = 16000
const MAIN = 'chat:main'
const SYNCED_KINDS = new Set<Conversation['kind']>(['chat', 'topic'])

export interface DesktopConversations {
  state(): Readonly<ConversationsState>
  edit(change: (state: ConversationsState) => void): Promise<void>
}

type Message = Conversation['messages'][number]
/** `[text hash, interrupted, feedback, confirmed]` of one message. */
type Known = [string, boolean, string | null, boolean]
/** `p`: the placeholder ("Chat 2") this desktop gave a session created without a title; never sent as a rename. */
interface SessionState {title: string | null, m: Record<string, Known>, o: string[], x: Record<string, Obj>, p?: string}
interface ModelState {sessions: Record<string, SessionState>, deleted: string[]}

const hash = (text: string): string => createHash('sha256').update(text, 'utf8').digest('hex').slice(0, 16)
const clip = (text: string, limit: number): string => {
  const points = [...text]
  return points.length > limit ? points.slice(0, limit).join('') : text
}
const utf8 = (value: unknown): number => Buffer.byteLength(JSON.stringify(value), 'utf8')

function validMessage(m: unknown): m is Obj {
  if (typeof m !== 'object' || m === null) return false
  const v = m as Obj
  return typeof v.id === 'string' && v.id.length > 0 && v.id.length <= 128 && ['user', 'assistant', 'tool'].includes(v.role) &&
    typeof v.text === 'string' && typeof v.at === 'string' &&
    (v.tool_calls === undefined || (Array.isArray(v.tool_calls) && v.tool_calls.every((c: Obj) => typeof c?.id === 'string' && typeof c.name === 'string' && typeof c.arguments === 'string'))) &&
    (v.tool_call_id === undefined || typeof v.tool_call_id === 'string') && (v.feedback === undefined || v.feedback === null || typeof v.feedback === 'string')
}

export function validConversationOp(op: Obj): boolean {
  if (typeof op.session !== 'string' || op.session.length === 0 || op.session.length > 128) return false
  switch (op.type) {
    case 'session.create': return op.title === undefined || op.title === null || typeof op.title === 'string'
    case 'session.rename': return typeof op.title === 'string'
    case 'session.delete': return true
    case 'message.append': return validMessage(op.message)
    case 'message.more': return typeof op.message === 'string' && typeof op.text === 'string'
    case 'message.mark': return typeof op.message === 'string' && typeof op.set === 'object' && op.set !== null &&
      Object.keys(op.set).every(k => ['text', 'interrupted', 'feedback', 'removed'].includes(k))
    default: return false
  }
}

/** The synced form of a desktop message (14 §2.1). */
export function syncedMessage(message: Message): Obj {
  return {
    id: message.id, role: message.role, text: message.text, at: message.created_at,
    ...(message.delivery === 'interrupted' || message.generation_status === 'interrupted' ? {interrupted: true} : {}),
  }
}

/** Whether the desktop shows this synced message; tool messages and bare calls are kept only in the model. */
const visible = (synced: Obj): boolean => synced.role !== 'tool' && !(synced.text === '' && Array.isArray(synced.tool_calls))
/** Whether the desktop message holds all of it. */
const representable = (synced: Obj): boolean => visible(synced) && synced.tool_calls === undefined && synced.tool_call_id === undefined &&
  (synced.feedback === undefined || synced.feedback === null) && synced.voice === undefined && [...(synced.text as string)].length <= DESKTOP_TEXT_LIMIT

function isoOrNow(at: string): string {
  const time = Date.parse(at)
  return Number.isFinite(time) ? new Date(time).toISOString() : new Date().toISOString()
}

function desktopMessage(conversation: string, synced: Obj): Message {
  return {
    id: synced.id, conversation_id: conversation, role: synced.role as 'user' | 'assistant',
    text: clip(synced.text as string, DESKTOP_TEXT_LIMIT), created_at: isoOrNow(synced.at as string),
    ...(synced.interrupted === true ? {delivery: 'interrupted' as const} : {}),
  }
}

export class ConversationSyncModel implements LogModel {
  readonly #state: ModelState
  constructor(readonly store: DesktopConversations, state?: Obj | null, readonly budget = opBudget()) {
    this.#state = (state as ModelState | undefined) ?? {sessions: {}, deleted: []}
  }

  get state(): Obj { return this.#state as unknown as Obj }
  valid(op: Obj): boolean { return validConversationOp(op) }
  erases(op: Obj): boolean { return op.type === 'session.delete' || (op.type === 'message.mark' && op.set?.removed === true) }

  #session(id: string): SessionState {
    return this.#state.sessions[id] ??= {title: null, m: {}, o: [], x: {}}
  }

  // ---- send (14 §2.4) ----

  async changes(): Promise<Obj[]> {
    const ops: Obj[] = [], live = new Set<string>()
    for (const item of this.store.state().items) {
      if (!SYNCED_KINDS.has(item.kind) || this.#state.deleted.includes(item.id)) continue
      live.add(item.id)
      const title = item.id === MAIN ? null : item.title
      if (!this.#state.sessions[item.id]) {
        ops.push({type: 'session.create', session: item.id, title})
        this.#session(item.id).title = title
      } else if (title !== null && title !== clip(this.#session(item.id).title ?? '', 120) &&
        !(this.#session(item.id).title === null && title === this.#session(item.id).p)) {
        ops.push({type: 'session.rename', session: item.id, title})
        this.#session(item.id).title = title
      }
      const session = this.#session(item.id), seen = new Set<string>()
      for (const message of item.messages) {
        const synced = syncedMessage(message)
        seen.add(message.id)
        const known = session.m[message.id]
        if (!known) {
          ops.push(...this.#append(item.id, synced))
          session.m[message.id] = [hash(message.text), synced.interrupted === true, null, false]
          continue
        }
        const set: Obj = {}
        if (hash(message.text) !== known[0]) set.text = message.text
        if ((synced.interrupted === true) !== known[1]) set.interrupted = synced.interrupted === true
        if (Object.keys(set).length > 0) {
          ops.push(...this.#mark(item.id, message.id, set))
          session.m[message.id] = [hash(message.text), synced.interrupted === true, known[2], known[3]]
          if (session.x[message.id]) Object.assign(session.x[message.id]!, set)
        }
      }
      // Hidden messages are never "missing": the desktop does not show them.
      for (const id of Object.keys(session.m)) {
        if (seen.has(id) || session.x[id] && !visible(session.x[id]!)) continue
        ops.push({type: 'message.mark', session: item.id, message: id, set: {removed: true}})
        this.#forget(session, id)
      }
    }
    for (const id of Object.keys(this.#state.sessions)) {
      if (live.has(id) || id === MAIN) continue
      ops.push({type: 'session.delete', session: id})
      delete this.#state.sessions[id]
      this.#state.deleted.push(id)
    }
    return ops
  }

  #forget(session: SessionState, id: string): void {
    delete session.m[id]
    delete session.x[id]
    session.o = session.o.filter(other => other !== id)
  }

  #append(session: string, synced: Obj): Obj[] {
    const op = {type: 'message.append', session, message: synced}
    if (utf8(op) <= this.budget) return [op]
    const room = this.budget - utf8({...op, message: {...synced, text: ''}}) - 512
    const pieces = cutText(synced.text as string, piece => utf8(piece) <= room)
    return [
      {type: 'message.append', session, message: {...synced, text: pieces[0]}},
      ...pieces.slice(1).map(text => ({type: 'message.more', session, message: synced.id, text})),
    ]
  }

  /** `message.mark`, with `message.more` for a new text past one record. */
  #mark(session: string, message: string, set: Obj): Obj[] {
    const op = {type: 'message.mark', session, message, set}
    if (utf8(op) <= this.budget) return [op]
    const room = this.budget - utf8({...op, set: {...set, text: ''}}) - 512
    const pieces = cutText(set.text as string, piece => utf8(piece) <= room)
    return [
      {...op, set: {...set, text: pieces[0]}},
      ...pieces.slice(1).map(text => ({type: 'message.more', session, message, text})),
    ]
  }

  /** The store edit is all or nothing; so is the model's state with it. */
  async #edit(change: (state: ConversationsState) => void): Promise<void> {
    const saved = structuredClone(this.#state)
    try {
      await this.store.edit(change)
    } catch (error) {
      this.#state.sessions = saved.sessions
      this.#state.deleted = saved.deleted
      throw error
    }
  }

  // ---- receive ----

  #body(conversation: Conversation | undefined, session: SessionState, id: string): Obj | undefined {
    if (session.x[id]) return session.x[id]
    const message = conversation?.messages.find(m => m.id === id)
    return message ? syncedMessage(message) : undefined
  }

  /** 14 §2.3 on the formal order: tool results follow their call, everything else goes last. */
  #place(conversation: Conversation | undefined, session: SessionState, synced: Obj): void {
    const call = synced.tool_call_id
    let at = session.o.length
    if (synced.role === 'tool' && typeof call === 'string') {
      const index = session.o.findIndex(id => {
        const body = this.#body(conversation, session, id)
        return body?.role === 'assistant' && Array.isArray(body.tool_calls) && body.tool_calls.some((c: Obj) => c.id === call)
      })
      if (index >= 0) {
        at = index + 1
        while (at < session.o.length && this.#body(conversation, session, session.o[at]!)?.role === 'tool') at++
      }
    }
    session.o.splice(at, 0, synced.id as string)
  }

  /** Confirmed visible messages in formal order, then this device's unconfirmed ones. */
  #order(conversation: Conversation, session: SessionState): void {
    const byId = new Map(conversation.messages.map(m => [m.id, m]))
    const formal = session.o.map(id => byId.get(id)).filter((m): m is Message => m !== undefined)
    const confirmed = new Set(formal.map(m => m.id))
    conversation.messages = [...formal, ...conversation.messages.filter(m => !confirmed.has(m.id))]
  }

  #conversation(state: ConversationsState, id: string, title: string | null): Conversation {
    let item = state.items.find(i => i.id === id)
    if (!item) {
      item = createConversation('chat', title ?? nextConversationTitle(state.items), null, id)
      state.items.push(item)
    }
    return item
  }

  apply(ops: LoggedOp[]): Promise<void> {
    return this.#edit(state => {
      const touched = new Set<string>()
      for (const {op, own} of ops) this.#applyOne(state, op, own, touched)
      for (const id of touched) {
        const item = state.items.find(i => i.id === id)
        if (item) this.#order(item, this.#session(id))
      }
    })
  }

  #applyOne(state: ConversationsState, op: Obj, own: boolean, touched: Set<string>): void {
    const id = op.session as string
    if (this.#state.deleted.includes(id)) return
    const existing = state.items.find(i => i.id === id)
    if (existing && !SYNCED_KINDS.has(existing.kind)) return
    switch (op.type) {
      case 'session.create': {
        if (this.#state.sessions[id]) return
        const item = this.#conversation(state, id, id === MAIN ? null : op.title ?? null)
        const session = this.#session(id)
        session.title = id === MAIN ? null : (op.title as string | null) ?? null
        if (id !== MAIN && session.title === null) session.p = item.title
        return
      }
      case 'session.rename': {
        if (!existing || id === MAIN) return
        const session = this.#session(id)
        // A local rename not sent yet is sent next and wins; the model keeps the formal title.
        if (existing.title === clip(session.title ?? '', 120) || (session.title === null && existing.title === session.p)) existing.title = clip(op.title as string, 120) || existing.title
        session.title = op.title as string
        return
      }
      case 'session.delete': {
        if (id === MAIN) return
        state.items = state.items.filter(i => i.id !== id)
        if (state.selected_id === id) state.selected_id = MAIN
        if (state.voice_id === id) state.voice_id = null
        delete this.#state.sessions[id]
        this.#state.deleted.push(id)
        return
      }
      case 'message.append': {
        const synced = {...op.message as Obj}
        const isNew = !this.#state.sessions[id]
        const item = this.#conversation(state, id, null)
        const session = this.#session(id)
        if (isNew) session.title = id === MAIN ? null : item.title
        const mid = synced.id as string, known = session.m[mid]
        touched.add(id)
        if (known) {
          if (known[3]) return
          known[3] = true
          this.#place(item, session, synced)
          return
        }
        if (own) return // removed here since it was sent
        session.m[mid] = [hash(clip(synced.text as string, DESKTOP_TEXT_LIMIT)), synced.interrupted === true, (synced.feedback as string | undefined) ?? null, true]
        if (!representable(synced)) session.x[mid] = synced
        if (visible(synced)) item.messages.push(desktopMessage(id, synced))
        this.#place(item, session, synced)
        return
      }
      case 'message.more': {
        // Never creates a session: an orphan op is dropped.
        const session = this.#state.sessions[id]
        if (own || !existing || !session) return
        const mid = op.message as string, known = session.m[mid]
        if (!known) return
        const message = existing.messages.find(m => m.id === mid)
        // A local edit not sent yet is sent next and wins.
        if (message && hash(message.text) !== known[0]) return
        const full = `${session.x[mid]?.text ?? message?.text ?? ''}${op.text as string}`
        if (message) message.text = clip(full, DESKTOP_TEXT_LIMIT)
        if (session.x[mid] || [...full].length > DESKTOP_TEXT_LIMIT) {
          session.x[mid] = {...(session.x[mid] ?? (message ? syncedMessage(message) : {})), text: full}
        }
        known[0] = hash(clip(full, DESKTOP_TEXT_LIMIT))
        return
      }
      case 'message.mark': {
        // Own marks are already in place; an orphan mark is dropped.
        const session = this.#state.sessions[id]
        if (own || !session) return
        const mid = op.message as string, known = session.m[mid], set = op.set as Obj
        const message = existing?.messages.find(m => m.id === mid)
        if (set.removed === true) {
          if (existing) existing.messages = existing.messages.filter(m => m.id !== mid)
          this.#forget(session, mid)
          return
        }
        if (!known) return
        if (typeof set.text === 'string') {
          if (message && hash(message.text) === known[0]) message.text = clip(set.text, DESKTOP_TEXT_LIMIT)
          known[0] = hash(clip(set.text, DESKTOP_TEXT_LIMIT))
          // The full body stays for snapshots when the desktop shows only part of it.
          if (!session.x[mid] && message && [...set.text].length > DESKTOP_TEXT_LIMIT) session.x[mid] = syncedMessage(message)
        }
        if (typeof set.interrupted === 'boolean') {
          if (message && ((message.delivery === 'interrupted') === known[1])) {
            if (set.interrupted) message.delivery = 'interrupted'
            else delete message.delivery
          }
          known[1] = set.interrupted
        }
        if ('feedback' in set) known[2] = (set.feedback as string | null) ?? null
        if (session.x[mid]) Object.assign(session.x[mid]!, set)
        else if ('feedback' in set && set.feedback !== null && message) session.x[mid] = {...syncedMessage(message), feedback: set.feedback}
        return
      }
    }
  }

  // ---- snapshots (14 §6) ----

  snapshot(): Obj {
    const items = this.store.state().items
    return {
      sessions: Object.entries(this.#state.sessions).map(([id, session]) => {
        const item = items.find(i => i.id === id)
        return {id, title: session.title, messages: session.o.map(mid => this.#body(item, session, mid)).filter(m => m !== undefined)}
      }),
      deleted: [...this.#state.deleted],
    }
  }

  restore(snapshot: Obj): Promise<void> {
    return this.#edit(state => {
      for (const id of (snapshot.deleted as string[] | undefined) ?? []) {
        if (id === MAIN) continue
        state.items = state.items.filter(i => i.id !== id)
        if (state.selected_id === id) state.selected_id = MAIN
        if (state.voice_id === id) state.voice_id = null
        delete this.#state.sessions[id]
        if (!this.#state.deleted.includes(id)) this.#state.deleted.push(id)
      }
      for (const s of (snapshot.sessions as Obj[] | undefined) ?? []) {
        const id = s.id
        if (typeof id !== 'string' || this.#state.deleted.includes(id)) continue
        const existing = state.items.find(i => i.id === id)
        if (existing && !SYNCED_KINDS.has(existing.kind)) continue
        const item = this.#conversation(state, id, id === MAIN ? null : (s.title as string | null) ?? null)
        const session = this.#session(id)
        if (id !== MAIN && typeof s.title === 'string' && (item.title === clip(session.title ?? '', 120) || (session.title === null && item.title === session.p))) item.title = clip(s.title, 120) || item.title
        const fresh = existing === undefined
        session.title = id === MAIN ? null : (s.title as string | null) ?? null
        if (id !== MAIN && session.title === null && fresh) session.p = item.title
        const incoming = ((s.messages as unknown[] | undefined) ?? []).filter(validMessage)
        const ids = new Set(incoming.map(m => m.id as string))
        // Confirmed here but gone from the formal state: removed.
        for (const [mid, known] of Object.entries(session.m)) {
          if (known[3] && !ids.has(mid)) {
            item.messages = item.messages.filter(m => m.id !== mid)
            this.#forget(session, mid)
          }
        }
        session.o = []
        for (const synced of incoming) {
          const mid = synced.id as string
          const local = item.messages.find(m => m.id === mid), known = session.m[mid]
          if (local) {
            // Local edits not sent yet are sent next and win.
            if (!known || hash(local.text) === known[0]) local.text = clip(synced.text as string, DESKTOP_TEXT_LIMIT)
            if (synced.interrupted === true && (!known || (local.delivery === 'interrupted') === known[1])) local.delivery = 'interrupted'
          } else if (visible(synced)) {
            item.messages.push(desktopMessage(id, synced))
          }
          if (!representable(synced)) session.x[mid] = synced
          else delete session.x[mid]
          session.m[mid] = [hash(clip(synced.text as string, DESKTOP_TEXT_LIMIT)), synced.interrupted === true, (synced.feedback as string | undefined) ?? null, true]
          session.o.push(mid)
        }
        this.#order(item, session)
      }
    })
  }
}
