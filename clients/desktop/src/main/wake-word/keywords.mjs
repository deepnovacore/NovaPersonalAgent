// The wake phrase follows the assistant's name: "你好<中文名>" for any Chinese name, plus "Hi <name>" for the four characters.
// The detector is an open-vocabulary keyword spotter, so a new name only needs a new keyword list (no new model).
// Tokens follow the model's tokens.txt: pinyin as initial + toned final (y/w count as initials), English as CMU phones.

import {createRequire} from 'node:module'

const HELLO_ZH = ['n', 'ǐ', 'h', 'ǎo']
/** The pinyin units of the pinned model's tokens.txt (WAKE_WORD_MODEL_SHA256), so a phrase is checked before it is shown. */
const ZH_TOKENS = new Set('a ai an ang ao b c ch d e ei en eng er f g h hm i ia ian iang iao ie in ing iu ià iàn iàng iào iá ián iáng iáo iè ié iòng ióng iù iú iā iān iāng iāo iē iě iōng iū iǎ iǎn iǎng iǎo iǒng iǔ j k l m n o ong ou p q r s sh t u ua uai uan uang ue ui un uo uà uài uàn uàng uá uái uán uáng uè ué uì uí uò uó uā uāi uān uāng uē uě uī uō uǎ uǎi uǎn uǎng uǐ uǒ w x y z zh à ài àn àng ào á ái án áng áo è èi èn èng èr é éi én éng ér ì ìn ìng í ín íng ò òng òu ó óng óu ù ùn ú ún üè üě ā āi ān āng āo ē ēi ēn ēng ě ěi ěn ěng ěr ī īn īng ń ň ō ōng ōu ū ūn ǎ ǎi ǎn ǎng ǎo ǐ ǐn ǐng ǒ ǒng ǒu ǔ ǔn ǘ ǚ ǜ ǹ ḿ'.split(' '))
const INITIALS = ['zh', 'ch', 'sh', 'b', 'p', 'm', 'f', 'd', 't', 'n', 'l', 'g', 'k', 'h', 'j', 'q', 'x', 'r', 'z', 'c', 's', 'y', 'w']
const require = createRequire(import.meta.url)
let pinyinOf = null

/** Any Chinese name (up to 8 characters) as the model's units: 小星 → x iǎo x īng. null when it cannot be spelled. */
export function pinyinTokens(name) {
  if (!/^\p{Script=Han}{1,8}$/u.test(name)) return null
  let syllables
  // A name pinyin-pro cannot spell (or a missing module) only loses the Chinese phrase; saving the name still succeeds.
  try { pinyinOf ??= require('pinyin-pro').pinyin; syllables = pinyinOf(name, {type: 'array', toneType: 'symbol'}) } catch { return null }
  const tokens = []
  for (const syllable of syllables) {
    const initial = INITIALS.find(value => syllable.startsWith(value) && syllable.length > value.length) ?? ''
    for (const unit of [initial, syllable.slice(initial.length)].filter(Boolean)) {
      if (!ZH_TOKENS.has(unit)) return null
      tokens.push(unit)
    }
  }
  return tokens.length ? tokens : null
}
const HELLO_EN = ['HH', 'AY1']

/** Fixed pronunciations of the four public characters, so both their names wake them. NearSide has only an English name. */
const ZH = Object.freeze({
  芽芽: ['y', 'á', 'y', 'á'],
  棉棉: ['m', 'ián', 'm', 'ián'],
  啾啾: ['j', 'iū', 'j', 'iū'],
})
const EN = Object.freeze({
  NEARSIDE: ['N', 'IH1', 'R', 'S', 'AY2', 'D'],
  SPRIG: ['S', 'P', 'R', 'IH1', 'G'],
  MALLOW: ['M', 'AE1', 'L', 'OW0'],
  PIP: ['P', 'IH1', 'P'],
})
/** The same character's name in the other language, so either greeting wakes it. */
const PAIRS = [['芽芽', 'Sprig'], ['棉棉', 'Mallow'], ['啾啾', 'Pip']]
/** The default persona's stored name before the product became NearSide; it wakes as NearSide. */
const LEGACY_NAME = 'Nova'

export const DEFAULT_WAKE_NAME = 'NearSide'

function line(tokens, tag) { return `${tokens.join(' ')} @${tag}` }

/**
 * The keyword list and the phrases to show for `name`.
 * A name the app cannot pronounce yet (a Latin name other than the four characters) falls back to the default character,
 * and says so (`fallback: true`).
 */
export function wakeKeywordsFor(name) {
  const raw = typeof name === 'string' ? name.trim() : ''
  const value = raw.toUpperCase() === LEGACY_NAME.toUpperCase() ? DEFAULT_WAKE_NAME : raw
  const pair = PAIRS.find(([zh, en]) => value === zh || value.toUpperCase() === en.toUpperCase())
  const names = pair ?? [value]
  const lines = [], phrases = []
  for (const each of names) {
    // Own entries only: a name like "constructor" must not find Object's prototype.
    const zh = (Object.hasOwn(ZH, each) ? ZH[each] : null) ?? pinyinTokens(each)
    const upper = each.toUpperCase()
    if (zh) { lines.push(line([...HELLO_ZH, ...zh], `你好${each}`)); phrases.push(`你好${each}`) }
    // The default name is English only, so "你好 NearSide" greets it in Chinese with the English phones.
    else if (each === DEFAULT_WAKE_NAME) { lines.push(line([...HELLO_ZH, ...EN[upper]], `你好_${upper}`)); phrases.push(`你好 ${each}`) }
    if (Object.hasOwn(EN, upper)) { lines.push(line([...HELLO_EN, ...EN[upper]], `HI_${upper}`)); phrases.push(`Hi ${each}`) }
  }
  if (!lines.length) return {...wakeKeywordsFor(DEFAULT_WAKE_NAME), name: value, fallback: value !== ''}
  return {keywords: lines.join('\n') + '\n', phrases, name: value, fallback: false}
}
