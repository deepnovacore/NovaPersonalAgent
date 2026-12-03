import {t} from './locale.mjs'
export const CUSTOM_VOICE_VALUE = '__custom__'

export const QWEN_VOICES = Object.freeze([
  Object.freeze({ value: 'longanqian', get label() { return t("Longan Qian（默认）") } }),
  Object.freeze({ value: 'longanlingxin', label: 'Longan Lingxin' }),
  Object.freeze({ value: 'longanlingxi', label: 'Longan Lingxi' }),
  Object.freeze({ value: 'longanxiaoxin', label: 'Longan Xiaoxin' }),
  Object.freeze({ value: 'longanlufeng', label: 'Longan Lufeng' }),
])

export const QWEN_31_VOICES = Object.freeze([
  Object.freeze({ value: 'longanqian_v3.1', get label() { return t("Longan Qian 3.1（默认）") } }),
])

export const STEPFUN_VOICES = Object.freeze([
  Object.freeze({value: 'default', get label() { return t('StepFun 默认音色') }}),
])

// Public Volcengine voices; the runtime picks the matching resource (2.0 for *_uranus_bigtts, 1.0 for *_mars_ / *_moon_bigtts).
export const VOLCENGINE_TTS_VOICES = Object.freeze([
  Object.freeze({ value: 'zh_female_vv_uranus_bigtts', get label() { return t("Vivi 2.0 · 中文女（默认）") } }),
  Object.freeze({ value: 'zh_female_xiaohe_uranus_bigtts', get label() { return t("小何 2.0 · 中文女") } }),
  Object.freeze({ value: 'zh_male_m191_uranus_bigtts', get label() { return t("云舟 2.0 · 中文男") } }),
  Object.freeze({ value: 'zh_male_taocheng_uranus_bigtts', get label() { return t("小天 2.0 · 中文男") } }),
  Object.freeze({ value: 'zh_female_cancan_uranus_bigtts', get label() { return t("知性灿灿 2.0 · 中文女") } }),
  Object.freeze({ value: 'zh_female_qingxinnvsheng_uranus_bigtts', get label() { return t("清新女声 2.0 · 中文女") } }),
  Object.freeze({ value: 'zh_female_shuangkuaisisi_uranus_bigtts', get label() { return t("爽快思思 2.0 · 中文女") } }),
  Object.freeze({ value: 'zh_male_yangguangqingnian_uranus_bigtts', get label() { return t("阳光青年 2.0 · 中文男") } }),
  Object.freeze({ value: 'zh_female_tianmeitaozi_mars_bigtts', get label() { return t("甜美桃子 · 中文女") } }),
  Object.freeze({ value: 'zh_male_wenrouxiaoge_mars_bigtts', get label() { return t("温柔小哥 · 中文男") } }),
  Object.freeze({ value: 'en_female_amanda_mars_bigtts', get label() { return t("Amanda · 英语女") } }),
  Object.freeze({ value: 'en_male_jackson_mars_bigtts', get label() { return t("Jackson · 英语男") } }),
])

// Gemini's prebuilt voices speak every supported language; the gender follows Google's published voice list.
const GEMINI_FEMALE = ['Kore', 'Achernar', 'Aoede', 'Autonoe', 'Callirrhoe', 'Despina', 'Erinome', 'Gacrux', 'Laomedeia', 'Leda', 'Pulcherrima', 'Sulafat', 'Vindemiatrix', 'Zephyr']
const GEMINI_MALE = ['Achird', 'Algenib', 'Algieba', 'Alnilam', 'Charon', 'Enceladus', 'Fenrir', 'Iapetus', 'Orus', 'Puck', 'Rasalgethi', 'Sadachbia', 'Sadaltager', 'Schedar', 'Umbriel', 'Zubenelgenubi']
export const GEMINI_TTS_VOICES = Object.freeze([
  ...GEMINI_FEMALE.map(name => [name, t('多语言女')]),
  ...GEMINI_MALE.map(name => [name, t('多语言男')]),
].map(([value, kind]) => Object.freeze({ value, label: value === 'Kore' ? `Kore · ${kind}${t('（默认）')}` : `${value} · ${kind}` })))

// Suggestions for the free-text voice of an OpenAI-compatible service: OpenAI's own voices plus each preset's default.
export const COMPATIBLE_TTS_VOICE_SUGGESTIONS = Object.freeze([
  'alloy', 'ash', 'ballad', 'coral', 'echo', 'fable', 'nova', 'onyx', 'sage', 'shimmer', 'verse', 'marin', 'cedar',
  'cixingnansheng', 'tara', 'af_alloy', 'tongtong', 'FunAudioLLM/CosyVoice2-0.5B:alex',
])

export function resolveVoiceChoice(value, presets) {
  const voice = typeof value === 'string' ? value : ''
  if (voice && presets.some(preset => preset.value === voice)) {
    return { selected: voice, custom: '' }
  }
  return { selected: CUSTOM_VOICE_VALUE, custom: voice }
}
