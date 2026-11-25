import {normalizeSettings} from './settings-store.mjs'
import {SECRET_ENV_MAP, ttsEnvironment, ttsSecretKey} from './backend.mjs'
import {CONTROL_CHARACTERS} from './settings-defaults.mjs'
import {TTS_DRAFT_FIELDS} from '../renderer/voice-preset.mjs'

// Mirrors the runtime's SPEECH_ERROR_CODES (a test keeps them equal); anything else is reported as speech_failed.
export const PREVIEW_ERROR_CODES = Object.freeze(['speech_not_configured', 'speech_auth', 'speech_voice', 'speech_timeout', 'speech_network', 'speech_failed'])
export const PREVIEW_MAX_CHARACTERS = 200
const MAX_KEY_LENGTH = 4096
// Operator-set Volcengine endpoint overrides are not settings; the real backend reads them from the launch environment too.
const OPERATOR_TTS_ENVIRONMENT = Object.freeze(['DOUBAO_TTS_ENDPOINT', 'DOUBAO_TTS_RESOURCE_ID', 'DOUBAO_TTS_OUTPUT_SAMPLE_RATE'])

const record = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const fail = code => Object.freeze({ok: false, code})

/** The address a service key is sent to (one trailing slash aside, like the runtime: `/tts//` is another route); services with a fixed address are identified by their provider. */
function endpointOf(provider, settings) {
  const raw = provider === 'openai-compatible' ? settings.compatibleTtsBaseUrl : provider === 'self-hosted' ? settings.selfHostedTtsUrl : null
  if (raw === null) return provider
  try { const url = new URL(raw); return `${url.protocol}//${url.host}${url.pathname.replace(/\/$/u, '')}` } catch { return '' }
}

/**
 * Builds the environment of one preview from an unsaved form. A key is used only when it was typed here, or when it is the saved
 * one and the draft still points at the saved address: a changed address never receives a stored or inherited key.
 * Returns {ok:true, environment} or {ok:false, code}.
 */
export function previewEnvironment({draft, saved, secrets, operatorEnvironment = {}}) {
  if (!record(draft)) return fail('speech_not_configured')
  const picked = {}
  for (const field of TTS_DRAFT_FIELDS) if (Object.hasOwn(draft, field)) picked[field] = typeof draft[field] === 'string' ? draft[field].trim() : draft[field]
  const base = normalizeSettings(saved)
  const settings = normalizeSettings({...base, ...picked}, base)
  // The normalizer falls back to the saved value for anything invalid; a preview must not silently test something else.
  if (Object.keys(picked).some(field => settings[field] !== picked[field])) return fail('speech_not_configured')
  const provider = settings.cascadedTtsProvider
  const secret = ttsSecretKey(settings)
  const typed = draft.key
  let key = ''
  if (typed !== undefined) {
    if (typeof typed !== 'string' || typed.length > MAX_KEY_LENGTH || CONTROL_CHARACTERS.test(typed)) return fail('speech_not_configured')
    key = typed.trim()
  } else if (endpointOf(provider, settings) !== '' && endpointOf(provider, settings) === endpointOf(provider, base)) {
    const stored = secrets?.[secret]
    if (typeof stored === 'string' && !CONTROL_CHARACTERS.test(stored)) key = stored.trim()
  }
  const environment = {...ttsEnvironment(settings)}
  for (const name of OPERATOR_TTS_ENVIRONMENT) if (typeof operatorEnvironment[name] === 'string' && operatorEnvironment[name].trim()) environment[name] = operatorEnvironment[name]
  if (key) environment[SECRET_ENV_MAP[secret]] = key
  return Object.freeze({ok: true, environment})
}

function errorCode(error) {
  if (error?.name === 'AbortError') return 'cancelled'
  return PREVIEW_ERROR_CODES.includes(error?.code) ? error.code : 'speech_failed'
}

/**
 * One preview at a time: a new request, `cancel()` or `dispose()` aborts the one in flight, which then answers {ok:false, code:'cancelled'}.
 * Replies carry audio or a closed code, never a key or provider text.
 */
export function createVoicePreviewService({previewSpeech, saved, savedWithSecrets, operatorEnvironment = () => ({})}) {
  let active = null
  const cancel = () => { active?.abort(); active = null }
  async function preview(draft, text) {
    cancel()
    if (typeof text !== 'string' || text.trim() === '' || [...text].length > PREVIEW_MAX_CHARACTERS || CONTROL_CHARACTERS.test(text)) return fail('speech_failed')
    const controller = new AbortController()
    active = controller
    // A key on the form replaces the saved one, so the credential store stays closed.
    const typed = record(draft) && draft.key !== undefined
    try {
      // Settings and keys come from one read: a save in between must not pair the old address with the new key.
      const current = typed ? {settings: saved(), secrets: {}} : await savedWithSecrets()
      const request = previewEnvironment({draft, saved: current.settings, secrets: current.secrets, operatorEnvironment: operatorEnvironment()})
      if (!request.ok) return request
      if (controller.signal.aborted) return fail('cancelled')
      const {pcm, sample_rate} = await previewSpeech({environment: request.environment, text: text.trim(), signal: controller.signal})
      return controller.signal.aborted ? fail('cancelled') : Object.freeze({ok: true, pcm, sample_rate})
    } catch (error) {
      return fail(controller.signal.aborted ? 'cancelled' : errorCode(error))
    } finally {
      if (active === controller) active = null
    }
  }
  return Object.freeze({preview, cancel, dispose: cancel})
}
