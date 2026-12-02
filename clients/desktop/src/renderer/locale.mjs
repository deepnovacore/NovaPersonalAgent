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

let following = false
/**
 * Keeps this renderer in the language main last saved, switching in place: no reload,
 * so drafts, unsaved edits and the window's presentation stay as they are. Besides the
 * pushed change, it asks main once on start and whenever the window regains focus, so a
 * window that missed the push (its preload not listening yet, say) still catches up.
 */
export function followInterfaceLanguage(target = bridge(), win = globalThis.window) {
  if (following || typeof target?.onLanguageChanged !== 'function') return
  following = true
  const ask = () => { void Promise.resolve(target.interfaceLanguage?.()).then(value => { if (value === 'en' || value === 'zh-CN') setLanguage(value) }, () => {}) }
  target.onLanguageChanged(setLanguage)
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
