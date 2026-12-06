import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mentionGoal,mentionReply,parseDeviceMention} from '../src/personal-agent/device-mention.js'

const targets=[{device:'d-mac',name:'MacBook',kind:'desktop' as const},{device:'d-mac-pro',name:'MacBook Pro',kind:'desktop' as const},{device:'d-phone',name:'小米手机',kind:'phone' as const}]

test('a message that opens with @device names that device and keeps the rest as the goal', () => {
  assert.deepEqual(parseDeviceMention('@MacBook 跑一下测试',targets),{target:targets[0],goal:'跑一下测试'})
  assert.deepEqual(parseDeviceMention('  ＠macbook pro，整理下载目录',targets),{target:targets[1],goal:'整理下载目录'},'full-width @, case and the longest name win')
  assert.deepEqual(parseDeviceMention('@小米手机：明早 8 点提醒我',targets),{target:targets[2],goal:'明早 8 点提醒我'})
})

test('anything else is an ordinary message', () => {
  assert.equal(parseDeviceMention('帮 @MacBook 跑测试',targets),null,'only at the start')
  assert.equal(parseDeviceMention('@MacBookAir 跑测试',targets),null,'a longer word is not the name')
  assert.equal(parseDeviceMention('@MacBook',targets),null,'no instruction')
  assert.equal(parseDeviceMention('@Windows 跑测试',targets),null,'unknown device')
  assert.equal(parseDeviceMention('@MacBook 跑测试',[]),null,'no Space')
})

test('the goal carries recent conversation for context and stays within the task limit', () => {
  assert.equal(mentionGoal('跑测试',[]),'跑测试')
  const goal=mentionGoal('把刚才那个改好',[{role:'user',text:'login 页报错'},{role:'assistant',text:'是空指针'}])
  assert.match(goal,/^把刚才那个改好\n\n对话背景/u)
  assert.match(goal,/用户：login 页报错\n助手：是空指针$/u)
  const long=mentionGoal('fix it',Array.from({length:6},()=>({role:'user' as const,text:'x'.repeat(2000)})))
  assert.ok(long.length<=4000)
  assert.match(mentionReply('跑测试','MacBook'),/已交给 MacBook/u)
  assert.match(mentionReply('run tests','MacBook','device_not_found'),/Couldn't hand this to MacBook \(device_not_found\)/u)
})
