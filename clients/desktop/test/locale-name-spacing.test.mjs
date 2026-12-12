import test from 'node:test'
import assert from 'node:assert/strict'
import {setLanguage, t} from '../src/renderer/locale.mjs'

test('a Latin name meeting Chinese gets a space on that side; Chinese names and punctuation stay tight', () => {
  setLanguage('zh-CN')
  assert.equal(t('{0}现在只在这台电脑上', 'NearSide'), 'NearSide 现在只在这台电脑上')
  assert.equal(t('用手机上的{0}扫码', 'NearSide'), '用手机上的 NearSide 扫码')
  assert.equal(t('用手机上的{0}扫码', '芽芽'), '用手机上的芽芽扫码')
  assert.equal(t('你好，我是{0}', 'NearSide'), '你好，我是 NearSide')
  assert.equal(t('，{0}。', 'NearSide'), '，NearSide。')
  assert.equal(t('{0} 个工作区', 3), '3 个工作区')
  assert.equal(t('「{0}」已保存', 'Notes'), '「Notes」已保存')
})
