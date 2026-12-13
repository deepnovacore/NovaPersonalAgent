import test from 'node:test'
import assert from 'node:assert/strict'
import {pinyinTokens, wakeKeywordsFor} from '../src/main/wake-word/keywords.mjs'
import {WakeWordRuntime} from '../src/main/wake-word/runtime.mjs'

test('the wake phrases follow the assistant name in both languages', () => {
  assert.deepEqual(wakeKeywordsFor('Nova').phrases, ['你好诺诺', 'Hi Nova'])
  // The stored default wakes as 诺诺 / Nova.
  assert.deepEqual(wakeKeywordsFor('NearSide').phrases, ['你好诺诺', 'Hi Nova'])
  assert.deepEqual(wakeKeywordsFor('nova').phrases, ['你好诺诺', 'Hi Nova'])
  assert.deepEqual(wakeKeywordsFor('芽芽').phrases, ['你好芽芽', 'Hi Sprig'])
  assert.equal(wakeKeywordsFor('Pip').keywords, 'n ǐ h ǎo j iū j iū @你好啾啾\nHH AY1 P IH1 P @HI_PIP\n')
  assert.doesNotMatch(wakeKeywordsFor('Nova').keywords, /星核/)
})

test('any Chinese name becomes a wake phrase, spelled in the model\'s pinyin units', () => {
  assert.equal(wakeKeywordsFor('小星').keywords, 'n ǐ h ǎo x iǎo x īng @你好小星\n')
  assert.deepEqual(wakeKeywordsFor('小星').phrases, ['你好小星'])
  assert.equal(wakeKeywordsFor('绿绿').keywords, 'n ǐ h ǎo l ǜ l ǜ @你好绿绿\n', 'ü finals keep their own token')
  assert.equal(wakeKeywordsFor('阿乐').keywords, 'n ǐ h ǎo ā l è @你好阿乐\n', 'a syllable without an initial is one unit')
  assert.match(wakeKeywordsFor('贾维斯').keywords, /j iǎ w éi s ī @你好贾维斯/)
  assert.equal(pinyinTokens('Jarvis'), null)
  assert.equal(pinyinTokens('小Nova'), null)
  assert.equal(pinyinTokens('一二三四五六七八九'), null, 'longer than a name')
})

test('a name without a known pronunciation falls back to the default and says so', () => {
  for (const name of ['Jarvis', '小Nova']) {
    const value = wakeKeywordsFor(name)
    assert.equal(value.fallback, true)
    assert.equal(value.name, name)
    assert.deepEqual(value.phrases, ['你好诺诺', 'Hi Nova'])
  }
  assert.equal(wakeKeywordsFor('').fallback, false)
})

test('renaming rebuilds a running detector with the new phrases and no app restart', () => {
  const workers = []
  class FakeWorker { constructor(url, options) { this.options = options; this.terminated = false; workers.push(this) } on() {} postMessage() {} terminate() { this.terminated = true } }
  const changes = []
  const runtime = new WakeWordRuntime({modelRoot: '/tmp/none', WorkerClass: FakeWorker, changed: value => changes.push(value)})
  runtime.configure({wakeWordEnabled: true, autoHideSeconds: 60})
  assert.equal(workers.length, 1)
  assert.match(workers[0].options.workerData.keywords, /@HI_NOVA/)
  runtime.setName('棉棉')
  assert.equal(workers[0].terminated, true)
  assert.equal(workers.length, 2)
  assert.match(workers[1].options.workerData.keywords, /@你好棉棉/)
  assert.deepEqual(runtime.snapshot().phrases, ['你好棉棉', 'Hi Mallow'])
  runtime.setName('Mallow')
  assert.equal(workers.length, 2, 'the same character under its other name keeps the detector')
})

test('names that are also object properties are just names', () => {
  for (const name of ['constructor', 'toString', '__proto__', 'hasOwnProperty']) {
    const value = wakeKeywordsFor(name)
    assert.equal(value.fallback, true)
    assert.deepEqual(value.phrases, ['你好诺诺', 'Hi Nova'])
  }
})

test('a new unsupported name shows without rebuilding the detector', () => {
  const workers = []
  class FakeWorker { constructor(url, options) { this.options = options; workers.push(this) } on() {} postMessage() {} terminate() {} }
  const runtime = new WakeWordRuntime({modelRoot: '/tmp/none', WorkerClass: FakeWorker})
  runtime.configure({wakeWordEnabled: true, autoHideSeconds: 60})
  runtime.setName('Alex')
  runtime.setName('Robin')
  assert.equal(runtime.snapshot().name, 'Robin')
  assert.equal(workers.length, 1)
})
