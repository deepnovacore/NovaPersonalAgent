import test from 'node:test'
import assert from 'node:assert/strict'
import {autoVoiceModel} from '../src/renderer/react/settings/models.tsx'

const gemini = {provider: 'gemini', model: 'gemini-4-hydrogen'}

test('auto voice shows Gemini with a key, and the support lane without one', () => {
  assert.deepEqual(autoVoiceModel({}, true, {provider: 'deepseek', model: 'deepseek-flash'}), gemini)
  assert.deepEqual(autoVoiceModel({support: {provider: 'qwen', model: 'qwen-max'}}, false, {provider: 'deepseek', model: 'deepseek-flash'}), {provider: 'qwen', model: 'qwen-max'})
})

test('a self-hosted support lane keeps auto voice off Gemini, as the runtime does', () => {
  assert.deepEqual(autoVoiceModel({support: {provider: 'self-hosted', model: 'llama'}}, true, {provider: 'deepseek', model: 'x'}), {provider: 'self-hosted', model: 'llama'})
  assert.deepEqual(autoVoiceModel({}, true, {provider: 'self-hosted', model: 'qwen3'}), {provider: 'self-hosted', model: 'qwen3'})
})
