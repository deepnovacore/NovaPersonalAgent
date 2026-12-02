// Renderers read the interface language once, when their preload runs, and the launch
// argument a window was created with never changes. A saved language therefore reaches
// an open window as `nova:language:changed`: its preload keeps the value in the tab's
// session storage and reloads, and the next load reads it from there.

export const LANGUAGE_CHANGED_CHANNEL = 'nova:language:changed'

const normalized = language => language === 'en' ? 'en' : 'zh-CN'

export function languageArgument(language) {
  return `--nova-language=${normalized(language)}`
}

/**
 * Applies `language` to main and tells every live renderer to reload in it when it differs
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
