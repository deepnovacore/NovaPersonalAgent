import assert from 'node:assert/strict'
import {test} from 'node:test'
import {chatTimeLabel, needsChatTime} from '../src/renderer/chat-time.mjs'

const zone = 'Asia/Shanghai', now = new Date('2026-12-09T13:45:00Z') // 21:45 in Shanghai, a Wednesday
const at = local => new Date(local + '+08:00')

test('labels say only as much of the date as is needed, in the configured timezone', () => {
  assert.equal(chatTimeLabel(at('2026-12-09T18:52'), now, zone, 'zh-CN'), '18:52')
  assert.equal(chatTimeLabel(at('2026-12-09T08:05'), now, zone, 'zh-CN'), '08:05')
  assert.equal(chatTimeLabel(at('2026-12-08T21:03'), now, zone, 'zh-CN'), '昨天 21:03')
  assert.equal(chatTimeLabel(at('2026-12-07T09:10'), now, zone, 'zh-CN'), '周一 09:10')
  assert.equal(chatTimeLabel(at('2026-11-08T09:10'), now, zone, 'zh-CN'), '11月8日 09:10')
  assert.equal(chatTimeLabel(at('2025-12-08T09:10'), now, zone, 'zh-CN'), '2025年12月8日 09:10')
  assert.equal(chatTimeLabel(at('2026-12-08T21:03'), now, zone, 'en'), 'Yesterday 21:03')
  assert.equal(chatTimeLabel(at('2025-12-08T09:10'), now, zone, 'en'), 'Dec 8, 2025 09:10')
  // The same instant is still "today" in New York, where it is 08:45.
  assert.equal(chatTimeLabel(new Date('2026-12-09T13:45:00Z'), now, 'America/New_York', 'zh-CN'), '08:45')
})

test('a time line goes above the first message, a 10-minute gap and a new day', () => {
  assert.equal(needsChatTime(null, at('2026-12-09T18:52'), zone), true)
  assert.equal(needsChatTime(at('2026-12-09T18:52'), at('2026-12-09T19:01'), zone), false)
  assert.equal(needsChatTime(at('2026-12-09T18:52'), at('2026-12-09T19:02'), zone), true)
  assert.equal(needsChatTime(at('2026-12-08T23:58'), at('2026-12-09T00:01'), zone), true)
})
