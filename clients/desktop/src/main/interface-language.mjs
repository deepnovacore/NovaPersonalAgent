// Renderers apply the interface language in place (see followInterfaceLanguage in
// renderer/locale.mjs): main pushes `nova:language:changed` to every open window, and each
// window also asks `nova:language:get` on start and on focus. The launch argument only
// seeds a window's first render.

export const LANGUAGE_CHANGED_CHANNEL = 'nova:language:changed'

const normalized = language => language === 'en' ? 'en' : 'zh-CN'

export function languageArgument(language) {
  return `--nova-language=${normalized(language)}`
}

/**
 * Applies `language` to main and tells every live renderer to switch to it when it differs
 * from the language main is using. Returns whether anything changed; a repeat is a no-op.
 */
export function syncInterfaceLanguage({language, current, setLanguage, contents = [], onChanged = () => {}}) {
  const next = normalized(language)
  if (next === current()) return false
  setLanguage(next)
  onChanged(next)
  for (const webContents of new Set(contents)) {
    if (!webContents || webContents.isDestroyed?.()) continue
    webContents.send(LANGUAGE_CHANGED_CHANNEL, next)
  }
  return true
}
