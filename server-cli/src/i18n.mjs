/**
 * The language of the terminal and of the assistant: an explicit PROMPT_LANGUAGE, else the desktop app's setting on
 * this machine, else the system locale.
 */
import {readFileSync, statSync} from 'node:fs'
import {join} from 'node:path'

const LANGUAGES = ['zh-CN', 'en']
// The profile directories of clients/desktop/src/main/desktop-identity.mjs, packaged and source, old and new.
const PROFILES = ['Nova Personal Agent', 'Nova Audio Agent Ambient Orb', '@nova-audio-agent/ambient-orb', '@nova-personal-agent/desktop']

/** The language saved by the desktop app (the most recently written profile), or undefined. Never throws. */
export function desktopLanguage(userHome, environment, platform = process.platform) {
  const root = platform === 'darwin' ? join(userHome, 'Library/Application Support') : environment.XDG_CONFIG_HOME || join(userHome, '.config')
  let newest
  for (const profile of PROFILES) {
    const file = join(root, profile, 'ambient-orb-settings.json')
    try {
      const stat = statSync(file), at = stat.mtimeMs
      // A pipe would block the read, and with it gateway startup.
      if (!stat.isFile() || (newest !== undefined && at <= newest.at)) continue
      const {language} = JSON.parse(readFileSync(file, 'utf8'))
      if (LANGUAGES.includes(language)) newest = {at, language}
    } catch { /* absent or unreadable: a language is never worth failing over */ }
  }
  return newest?.language
}

export const systemLanguage = environment =>
  /^zh/iu.test(environment.LC_ALL || environment.LC_MESSAGES || environment.LANG || '') ? 'zh-CN' : 'en'

/** `t('中文', 'English')`. */
export const translator = language => (language === 'zh-CN' ? zh => zh : (_zh, en) => en)
