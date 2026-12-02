import {ENGLISH_MESSAGES} from './messages.en.mjs'
export function preferredLanguage(languages = []) {
  return /^zh(?:[-_]|$)/i.test(languages[0] ?? '') ? 'zh-CN' : 'en'
}
const bridge = () => globalThis.window?.novaPersonalAgentDesktop ?? globalThis.window?.visor ?? globalThis.window?.computerOverlay
let language = bridge()?.language ?? 'zh-CN'
const listeners = new Set()
export function setLanguage(value) {
  const next = value === 'en' ? 'en' : 'zh-CN'
  if (next === language) return
  language = next
  for (const listener of [...listeners]) listener(next)
}
export function currentLanguage() { return language }
/** Called after every in-place language switch; returns the unsubscribe. */
export function subscribeLanguage(listener) {
  listeners.add(listener)
  return () => { listeners.delete(listener) }
}

let sources = null
/**
 * A message that was translated before a language switch and kept as text (a save status,
 * say) is shown again in the current language. Text that is not a whole message from the
 * table (user content, composed sentences) comes back unchanged.
 */
export function relocalize(text) {
  if (typeof text !== 'string' || text === '') return text
  if (Object.hasOwn(ENGLISH_MESSAGES, text)) return t(text)
  sources ??= new Map(Object.entries(ENGLISH_MESSAGES).map(([source, english]) => [english, source]))
  return sources.has(text) ? t(sources.get(text)) : text
}

/**
 * A message kept in state as its source and values rather than as translated text, so it
 * reads in whatever language is current when shown. Values may be messages too, or lists
 * of them; render with shown().
 */
export function message(source, ...values) { return Object.freeze({source, values}) }
export function shown(value) {
  if (Array.isArray(value)) return value.map(shown).join(language === 'en' ? ', ' : '、')
  if (value && typeof value === 'object' && typeof value.source === 'string') return t(value.source, ...value.values.map(shown))
  return relocalize(value)
}

/** Window titles are "page · product"; each part is translated on its own. */
export function translateTitle(source) {
  return String(source).split(' · ').map(part => t(part)).join(' · ')
}

const followed = new WeakSet()
/**
 * Keeps this renderer in the language main last saved, switching in place: no reload,
 * so drafts, unsaved edits and the window's presentation stay as they are. Besides the
 * pushed change, it asks main once on start and whenever the window regains focus, so a
 * window that missed the push (its preload not listening yet, say) still catches up.
 */
export function followInterfaceLanguage(target = bridge(), win = globalThis.window) {
  if (typeof target?.onLanguageChanged !== 'function' || followed.has(target)) return
  followed.add(target)
  // Only the newest word counts: a push, or a later question, outdates any answer still in flight.
  let latest = 0
  const ask = () => {
    const asked = ++latest
    void Promise.resolve(target.interfaceLanguage?.()).then(value => {
      if (asked === latest && (value === 'en' || value === 'zh-CN')) setLanguage(value)
    }, () => {})
  }
  target.onLanguageChanged(value => { latest += 1; setLanguage(value) })
  win?.addEventListener?.('focus', ask)
  ask()
}
export function t(source, ...values) {
  const text = language === 'en' ? ENGLISH_MESSAGES[source] ?? source : source
  return text.replace(/\{(\d+)\}/g, (match, index) => index < values.length ? String(values[index]) : match)
}
// Only the initial, developer-owned HTML. Never walk chat messages or imported content.
export function localizeDocument(document) {
  document.documentElement.lang = language
  const walker = document.createTreeWalker(document.documentElement, 4)
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    if (['SCRIPT', 'STYLE'].includes(node.parentElement?.tagName)) continue
    const source = node.textContent.trim()
    if (Object.hasOwn(ENGLISH_MESSAGES, source)) node.textContent = node.textContent.replace(source, t(source))
  }
  for (const node of document.querySelectorAll('[title], [placeholder], [aria-label], [alt]')) {
    for (const attribute of ['title', 'placeholder', 'aria-label', 'alt']) {
      if (node.hasAttribute(attribute)) node.setAttribute(attribute, t(node.getAttribute(attribute)))
    }
  }
}
