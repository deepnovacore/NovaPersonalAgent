import assert from 'node:assert/strict'
import { test } from 'node:test'
import { requireSelectedCascadedRealtimeConfig } from '../src/config/cascaded-realtime-config.js'
import { ConfigurationError, loadSettings, requireVolcengineRealtime, type Settings } from '../src/config/config.js'
import { volcengineTtsResourceForVoice } from '../src/config/volcengine-tts-resource.js'

const VOICE_1 = 'zh_female_tianmeitaozi_mars_bigtts'
const VOICE_2 = 'zh_female_vv_uranus_bigtts'

test('stock TTS resource follows the voice generation', () => {
  assert.equal(volcengineTtsResourceForVoice('seed-tts-2.0', VOICE_1), 'seed-tts-1.0')
  assert.equal(volcengineTtsResourceForVoice('seed-tts-2.0', 'zh_female_example_moon_bigtts'), 'seed-tts-1.0')
  assert.equal(volcengineTtsResourceForVoice('seed-tts-1.0', VOICE_2), 'seed-tts-2.0')
  assert.equal(volcengineTtsResourceForVoice('seed-tts-1.0', 'saturn_zh_female_example'), 'seed-tts-2.0')
  assert.equal(volcengineTtsResourceForVoice('seed-tts-2.0', VOICE_2), 'seed-tts-2.0')
})

test('surrounding whitespace is judged the way requiredSetting strips it', () => {
  assert.equal(volcengineTtsResourceForVoice('\u001cseed-tts-2.0\u0085', `\u001c${VOICE_1}\u0085`), 'seed-tts-1.0')
  // U+FEFF is not whitespace there, so this is a custom resource rather than a stock one.
  assert.equal(volcengineTtsResourceForVoice('﻿seed-tts-2.0', VOICE_1), '﻿seed-tts-2.0')
})

test('custom or blank resources and unknown voices are left as configured', () => {
  assert.equal(volcengineTtsResourceForVoice('seed-icl-2.0', VOICE_1), 'seed-icl-2.0')
  assert.equal(volcengineTtsResourceForVoice('', VOICE_2), '')
  assert.equal(volcengineTtsResourceForVoice('seed-tts-2.0', 'S_my_cloned_voice'), 'seed-tts-2.0')
  assert.equal(volcengineTtsResourceForVoice('seed-tts-1.0', 'zh_female_example_jupiter_bigtts'), 'seed-tts-1.0')
})

const resolvers: readonly [string, (settings: Settings) => readonly [resource: string, voice: string]][] = [
  ['requireVolcengineRealtime', settings => {
    const config = requireVolcengineRealtime(settings)
    return [config.ttsResourceId, config.ttsVoice]
  }],
  ['requireSelectedCascadedRealtimeConfig', settings => {
    const {tts} = requireSelectedCascadedRealtimeConfig(settings)
    assert.ok('resourceId' in tts)
    return [tts.resourceId, tts.voice]
  }],
]

function settingsWith(environment: NodeJS.ProcessEnv): Settings {
  return loadSettings({
    PIPELINE_MODE: 'cascaded',
    CASCADE_LLM_PROVIDER: 'ark',
    ARK_API_KEY: 'ark-key',
    DOUBAO_BIGMODEL_API_KEY: 'tts-key',
    ...environment,
  })
}

for (const [name, resolve] of resolvers) {
  test(`${name}: a 2.0 voice corrects an explicit 1.0 resource`, () => {
    assert.deepEqual(
      resolve(settingsWith({DOUBAO_TTS_VOICE: VOICE_2, DOUBAO_TTS_RESOURCE_ID: 'seed-tts-1.0'})),
      ['seed-tts-2.0', VOICE_2],
    )
  })

  test(`${name}: a 1.0 voice corrects the default 2.0 resource`, () => {
    assert.deepEqual(resolve(settingsWith({DOUBAO_TTS_VOICE: VOICE_1})), ['seed-tts-1.0', VOICE_1])
  })

  test(`${name}: a custom resource is kept for either generation`, () => {
    for (const voice of [VOICE_1, VOICE_2]) {
      assert.deepEqual(
        resolve(settingsWith({DOUBAO_TTS_VOICE: voice, DOUBAO_TTS_RESOURCE_ID: 'seed-icl-2.0'})),
        ['seed-icl-2.0', voice],
      )
    }
  })

  test(`${name}: a blank resource is still reported as missing`, () => {
    for (const resource of ['', ' \u001c']) {
      for (const voice of [VOICE_1, VOICE_2]) {
        assert.throws(
          () => resolve(settingsWith({DOUBAO_TTS_VOICE: voice, DOUBAO_TTS_RESOURCE_ID: resource})),
          error => error instanceof ConfigurationError && error.message === 'DOUBAO_TTS_RESOURCE_ID 不能为空',
        )
      }
    }
  })
}
