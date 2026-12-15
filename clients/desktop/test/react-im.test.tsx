import test, { afterEach } from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import { JSDOM } from 'jsdom'
const dom = new JSDOM('<!doctype html><html><body></body></html>', { url: 'http://localhost' })
Object.assign(globalThis, { window: dom.window, document: dom.window.document, HTMLElement: dom.window.HTMLElement, HTMLInputElement: dom.window.HTMLInputElement, MutationObserver: dom.window.MutationObserver, IS_REACT_ACT_ENVIRONMENT: true })
const { render, fireEvent, waitFor, cleanup } = await import('@testing-library/react')
const { ImPanel, yuanRange } = await import('../src/renderer/react/settings/im.tsx')
afterEach(() => cleanup())

const ZERO_COUNTS = { pending: 0, sending: 0, accepted: 0, retry_wait: 0, blocked: 0, unknown: 0, cancelled: 0, expired: 0, superseded: 0 }
function feishuState(extra: any = {}) {
  return {
    available: true, configured: true, state: 'ready', account_id: 'account-fixture', account_name: 'NearSide 用户',
    app_id: 'cli_fixture', scope_configured: true, notification_ready: true, notification_enabled: true,
    bot_enabled: true, sync: { enabled: true, history_days: 14, organize: true }, chats: [], history_complete: true, processing_consent_required: false,
    last_sync: '2026-10-28 09:00', ...extra,
  }
}
function deliverySnapshot(extra: any = {}) {
  return {
    primary_binding_id: 'feishu', route_revision: 1, local: true, configured: true,
    bindings: [{ id: 'feishu', provider: 'feishu', user_scope: 'scope-fixture', generation: 1, status: 'ready' }],
    counts: { ...ZERO_COUNTS }, deliveries: [], ...extra,
  }
}
function bridge(feishu: any, snapshot: any) {
  const calls: any[] = []
  const api = {
    feishuCommand: async (method: string, params: any) => {
      calls.push([method, structuredClone(params ?? {})])
      if (method === 'feishu.status')
        return structuredClone(feishu)
      if (method === 'notifications.status')
        return structuredClone(snapshot)
      return { ok: true }
    },
    openFeishuVerification: async () => { },
  }
  return { api, calls }
}
const card = (container: HTMLElement) => container.querySelectorAll('article.im-card')

test('the Feishu card hosts the proactive subsection before any separate card', async () => {
  const b = bridge(feishuState(), deliverySnapshot({ counts: { ...ZERO_COUNTS, accepted: 25, cancelled: 15 } }))
  const v = render(<ImPanel api={b.api}/>)
  await waitFor(() => assert.ok(v.getByText('主动消息'), 'proactive subsection should render'))
  const cards = card(v.container)
  assert.equal(cards.length, 1, 'there is no standalone 主动消息 card')
  const feishu = cards[0] as HTMLElement
  assert.equal(feishu.querySelector('h3')?.textContent, '飞书')
  const proactive = feishu.querySelector('h4')
  assert.ok(proactive, 'proactive subsection heading should be inside the Feishu card')
  const text = feishu.textContent ?? ''
  assert.ok(text.indexOf('飞书') < text.indexOf('主动消息'), 'the Feishu heading must come before 主动消息')
})

test('delivery counts are localized chips and never leak raw status keys', async () => {
  const b = bridge(feishuState(), deliverySnapshot({ counts: { ...ZERO_COUNTS, accepted: 25, cancelled: 15, expired: 0 } }))
  const v = render(<ImPanel api={b.api}/>)
  await waitFor(() => assert.ok(v.getByText('已取消')))
  const cancelled = v.getByText('已取消').closest('li') as HTMLElement
  assert.equal(cancelled.getAttribute('data-status'), 'cancelled')
  assert.equal(cancelled.textContent, '已取消 15')
  const accepted = v.getByText('平台已接收').closest('li') as HTMLElement
  assert.equal(accepted.textContent, '平台已接收 25')
  assert.equal(v.queryByText('已过期'), null, 'zero counts should not render a chip')
  const text = v.container.textContent ?? ''
  assert.doesNotMatch(text, /cancelled:\s*\d/)
  assert.ok(!text.includes('cancelled'), 'raw delivery status keys must never reach the UI')
})

test('Feishu is a mirror: turning it on and off keeps the existing notification commands', async () => {
  const toNova = bridge(feishuState(), deliverySnapshot({ primary_binding_id: 'feishu', local: true }))
  const first = render(<ImPanel api={toNova.api}/>)
  await waitFor(() => assert.ok(first.getByText('主动提醒在 NearSide 和飞书都会收到')))
  fireEvent.click(first.getByRole('button', { name: '停止发到飞书' }))
  await waitFor(() => assert.ok(toNova.calls.some(([method, params]) => method === 'notifications.configure' && params.binding_id === 'nova')))

  const toFeishu = bridge(feishuState({ notification_enabled: false, notification_ready: true }), deliverySnapshot({ primary_binding_id: 'nova', local: true }))
  const second = render(<ImPanel api={toFeishu.api}/>)
  await waitFor(() => assert.ok(second.getByText('主动提醒只在 NearSide')))
  fireEvent.click(second.getByRole('button', { name: '同时发到飞书' }))
  await waitFor(() => {
    assert.deepEqual(toFeishu.calls.find(([method]) => method === 'feishu.notification.configure')?.[1], { enabled: true })
    assert.ok(toFeishu.calls.some(([method, params]) => method === 'notifications.configure' && params.binding_id === 'feishu'))
  })
})

test('connection steps render only while Feishu is not connected', async () => {
  const disconnected = bridge(feishuState({ configured: false, state: 'unauthorized', app_setup: {} }), deliverySnapshot())
  const first = render(<ImPanel api={disconnected.api}/>)
  await waitFor(() => assert.equal(first.container.querySelectorAll('.im-steps li').length, 3), 'the 1/2/3 steps should show before a connection exists')
  assert.ok(first.getByText('连接应用'))

  const ready = bridge(feishuState(), deliverySnapshot())
  const second = render(<ImPanel api={ready.api}/>)
  await waitFor(() => assert.ok(second.getByText('主动消息')))
  assert.equal(second.container.querySelector('.im-steps'), null, 'steps should disappear once Feishu is connected')
})

test('with the phone\'s login, this computer points to the phone instead of offering to sign in', async () => {
  const b = bridge(feishuState({ state: 'unauthorized', signed_in: false, auth_issue: 'expired', notification_ready: false, login_from_phone: true }), deliverySnapshot({ primary_binding_id: 'nova', local: true }))
  const v = render(<ImPanel api={b.api}/>)
  await waitFor(() => assert.ok(v.getByText('这台电脑使用手机上的飞书登录。请在手机 NearSide 的「设置 → 飞书」中重新登录，登录后会自动同步过来。')))
  assert.ok(v.getByText('这台电脑使用手机上的飞书登录，暂不能在电脑上授权飞书消息接收。'))
  for (const name of ['登录飞书', '重新授权飞书', '授权飞书消息接收'])
    assert.equal(v.queryByRole('button', { name }), null, name + ' should not be offered')
})

test('with a working phone login and sync off, nothing asks to sign in again and Feishu delivery is not offered', async () => {
  const b = bridge(feishuState({ state: 'disconnected', signed_in: false, notification_ready: true, notification_enabled: false, login_from_phone: true, sync: { enabled: false, history_days: 14, organize: false } }), deliverySnapshot({ primary_binding_id: 'nova', local: true }))
  const v = render(<ImPanel api={b.api}/>)
  await waitFor(() => assert.ok(v.getByText('这台电脑使用手机上的飞书登录，无需在电脑上登录。')))
  assert.equal(v.queryByText('这台电脑使用手机上的飞书登录。请在手机 NearSide 的「设置 → 飞书」中重新登录，登录后会自动同步过来。'), null)
  assert.equal(v.queryByRole('button', { name: '同时发到飞书' }), null)
})

test('unavailable runtime still renders one Feishu card without setup controls', async () => {
  const b = bridge({ available: false, error: 'lark-cli 不可用' }, deliverySnapshot({ primary_binding_id: 'nova', local: true }))
  const v = render(<ImPanel api={b.api}/>)
  await waitFor(() => assert.ok(v.getByText('lark-cli 不可用')))
  assert.equal(v.queryByText('当前运行环境尚未启用飞书连接。'), null)
  assert.equal(card(v.container).length, 1)
  assert.equal(card(v.container)[0].querySelector('h3')?.textContent, '飞书')
  assert.equal(v.container.querySelector('.im-steps'), null)
  assert.equal(v.queryByRole('button', { name: '创建飞书应用' }), null)
})

test('uncertain deliveries keep the resend confirmation and localized title', async () => {
  const snapshot = deliverySnapshot({
    counts: { ...ZERO_COUNTS, unknown: 1 },
    deliveries: [{ id: 'delivery-fixture', title: '每日简报', status: 'unknown', error: 'timeout', binding_id: 'feishu', updated_at: '2026-10-28T01:00:00.000Z' }],
  })
  const b = bridge(feishuState(), snapshot)
  const v = render(<ImPanel api={b.api}/>)
  await waitFor(() => assert.ok(v.container.querySelector('.im-delivery-row')))
  assert.equal(v.container.querySelector('.im-delivery-title')?.textContent, '每日简报 · 发送结果不确定')
  assert.ok(v.getByText('对方可能已经收到，请先在接收渠道核实。再次发送可能产生重复消息。'))
  fireEvent.click(v.getByRole('button', { name: '确认可能重复，仍重新发送' }))
  await waitFor(() => assert.ok(b.calls.some(([method, params]) => method === 'notifications.retry' && params.id === 'delivery-fixture' && params.confirm_unknown === true)))
})

test('long delivery copy lives in a closed details block, away from the open-platform link', async () => {
  const b = bridge(feishuState(), deliverySnapshot())
  const v = render(<ImPanel api={b.api}/>)
  await waitFor(() => assert.ok(v.getByText('投递说明')))
  const help = v.container.querySelector('.im-proactive-help') as HTMLDetailsElement
  assert.ok(help, 'delivery help should be a details element')
  assert.equal(help.open, false)
  assert.ok(help.textContent?.includes('飞书接收无需开启会话采集'))
  assert.equal(v.queryByRole('button', { name: '打开飞书开放平台' }), null, 'the open-platform link must not be a proactive action')
  assert.ok(v.getByRole('button', { name: '打开应用后台' }))
})

// Board feishu-scope-1213: the Space's Feishu switch.
test('Feishu sync is off by default: one switch and one line, no chats or sync actions', async () => {
  const b = bridge(feishuState({ sync: undefined }), deliverySnapshot())
  const v = render(<ImPanel api={b.api}/>)
  const toggle = await waitFor(() => v.getByRole('switch', { name: '飞书同步' }) as HTMLInputElement)
  assert.equal(toggle.checked, false)
  assert.ok(v.getByText('开启后先读取最近 14 天消息，整理前会显示预计花费。'))
  assert.equal(v.queryByRole('button', { name: '立即同步' }), null)
  assert.equal(v.queryByText('回补范围'), null)
  fireEvent.click(toggle)
  await waitFor(() => assert.ok(b.calls.some(([method, params]) => method === 'feishu.sync.configure' && params.enabled === true)))
})

test('read but not organized: the estimate card, then 「开始整理」 allows organizing', async () => {
  const estimate = { messages: 3214, chats: 41, low: 4.12, high: 6.87, daily_low: 0.3, daily_high: 0.8, model: 'deepseek-flash', at: '2026-12-13T12:00:00.000Z' }
  const b = bridge(feishuState({ sync: { enabled: true, history_days: 14, organize: false }, estimate, processing_consent_required: true }), deliverySnapshot())
  const v = render(<ImPanel api={b.api}/>)
  await waitFor(() => assert.ok(v.getByText('整理预计约 ¥4.1–6.9')))
  assert.ok(v.getByText('已读取 3,214 条消息，来自 41 个会话'))
  assert.ok(v.getByText('之后每天约 ¥0.3–0.8 · 按 deepseek-flash 计价'))
  assert.equal(v.queryByText('允许设置中的模型服务处理飞书内容'), null, 'the old consent checkbox is gone')
  fireEvent.click(v.getByRole('button', { name: '暂不整理' }))
  await waitFor(() => assert.ok(v.getByText(/尚未整理/)))
  fireEvent.click(v.getByRole('button', { name: '开始整理' }))
  await waitFor(() => assert.ok(b.calls.some(([method, params]) => method === 'feishu.sync.configure' && params.organize === true)))
})

test('a model without a price shows the count, not a made-up amount', async () => {
  const estimate = { messages: 1200, chats: 3, low: null, high: null, daily_low: null, daily_high: null, model: 'my-model', at: '2026-12-13T12:00:00.000Z' }
  const b = bridge(feishuState({ sync: { enabled: true, history_days: 14, organize: false }, estimate }), deliverySnapshot())
  const v = render(<ImPanel api={b.api}/>)
  await waitFor(() => assert.ok(v.getByText('约 1,200 条消息待整理，按所选模型计费')))
  assert.equal(v.queryByText(/每天约/), null)
})

test('reading further back once organized says what the extra days cost before reading', async () => {
  const b = bridge(feishuState({ sync: { enabled: true, history_days: 14, organize: true }, daily_cost: { low: 0.3, high: 0.5 } }), deliverySnapshot())
  const v = render(<ImPanel api={b.api}/>)
  await waitFor(() => assert.ok(v.getByText('回补范围')))
  fireEvent.click(v.getByRole('button', { name: '最近 30 天' }))
  await waitFor(() => assert.ok(v.getByText('预计约 ¥4.8–8')))
  assert.equal(b.calls.some(([method]) => method === 'feishu.sync.configure'), false, 'nothing changes before confirming')
  fireEvent.click(v.getByRole('button', { name: '读取并整理' }))
  await waitFor(() => assert.ok(b.calls.some(([method, params]) => method === 'feishu.sync.configure' && params.history_days === 30)))
})

test('yuanRange keeps one decimal under ¥10 and collapses equal ends', () => {
  assert.equal(yuanRange(4.12, 6.87), '¥4.1–6.9')
  assert.equal(yuanRange(12.4, 30.2), '¥12–30')
  assert.equal(yuanRange(0.3, 0.3), '¥0.3')
  assert.equal(yuanRange(null, 2), null)
})
