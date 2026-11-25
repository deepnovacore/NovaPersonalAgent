import test, { afterEach } from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import { JSDOM } from 'jsdom'
const dom = new JSDOM('<!doctype html><html><body></body></html>', { url: 'http://localhost' })
Object.assign(globalThis, {
  window: dom.window,
  document: dom.window.document,
  HTMLElement: dom.window.HTMLElement,
  HTMLInputElement: dom.window.HTMLInputElement,
  MutationObserver: dom.window.MutationObserver,
  IS_REACT_ACT_ENVIRONMENT: true,
})
const { render, fireEvent, waitFor, cleanup } = await import('@testing-library/react')
const { ConnectorsPage } = await import('../src/renderer/react/settings/connectors.tsx')
const { SpaceHostPanel } = await import('../src/renderer/react/settings/space-host.tsx')
afterEach(() => cleanup())

function personalState(extra: any = {}) {
  return {
    sources: [{
      id: 'source-notes', path: '/Users/me/notes', state: 'connected',
      scanned: 3, read: 2, skipped: 1, last_sync: '今天', processing_consent_required: false,
    }],
    connectors: {
      available: true, memory_available: true, local_available: true, mail_available: true,
      connections: [
        { id: 'gmail-fixture', toolkit: 'gmail', identity: 'me@example.test', state: 'connected', scope: { kind: 'gmail', labels: ['INBOX'], pastDays: 30 }, processing_allowed: false },
        { id: 'calendar-fixture', toolkit: 'macos_calendar', identity: '本机日历', state: 'connected', scope: { kind: 'calendar', calendars: ['home'], pastDays: 30, futureDays: 90 }, processing_allowed: false },
      ],
    },
    capabilities: { sources: true },
    ...extra,
  }
}

function feishuState(extra: any = {}) {
  return {
    available: true, configured: true, state: 'ready', scope_configured: true,
    account_name: 'Nova 用户', chats: [], notification_ready: true, notification_enabled: true,
    bot_enabled: true, app_setup: { state: 'idle' }, ...extra,
  }
}

function notificationSnapshot() {
  return { primary_binding_id: 'feishu', route_revision: 1, local: false, configured: true, bindings: [], counts: {}, deliveries: [] }
}

function bridge({ personal = personalState(), feishu = feishuState(), notifications = notificationSnapshot() }: any = {}) {
  const calls: any[] = []
  const api = {
    personalCommand: async (method: string, params: any) => {
      calls.push(['personal', method, structuredClone(params ?? {})])
      if (method === 'state')
        return structuredClone(personal)
      if (method === 'connector.link')
        return { id: 'new-connection', url: 'https://auth.example/connector' }
      return { ok: true }
    },
    feishuCommand: async (method: string, params: any) => {
      calls.push(['feishu', method, structuredClone(params ?? {})])
      if (method === 'feishu.status')
        return structuredClone(feishu)
      if (method === 'notifications.status')
        return structuredClone(notifications)
      return { ok: true }
    },
    openFeishuVerification: async (url: string) => { calls.push(['openFeishu', url]) },
    openConnectorAuthorization: async (url: string) => { calls.push(['openConnector', url]) },
    chooseDirectory: async () => '/tmp/docs',
  }
  return { api, calls }
}

const cardButtons = (container: HTMLElement) => [...container.querySelectorAll<HTMLButtonElement>('.connector-card[data-connector]')]
const cardById = (container: HTMLElement, id: string) => cardButtons(container).find((card) => card.dataset.connector === id)!
const statusOf = (container: HTMLElement, id: string) => cardById(container, id).querySelector('.connector-status')?.textContent
const detailTitle = (container: HTMLElement) => container.querySelector('#connector-detail-title')?.textContent ?? ''

test('连接器入口按顺序渲染飞书、文件夹、邮件、日历、GitHub 五张图标卡片', async () => {
  const b = bridge()
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  assert.deepEqual(cardButtons(v.container).map((card) => card.dataset.connector), ['feishu', 'files', 'mail', 'calendar', 'github'])
  for (const card of cardButtons(v.container)) {
    assert.ok(card.querySelector('svg.lucide'), `${card.dataset.connector} 卡片需要 lucide 图标`)
    assert.ok(card.querySelector('.connector-card-title')?.textContent)
    assert.ok(card.querySelector('.connector-card-description')?.textContent)
  }
  assert.deepEqual(cardButtons(v.container).map((card) => card.querySelector('.connector-card-title')?.textContent), ['飞书', '文件夹', '邮件', '日历', 'GitHub'])
})

test('状态徽标来自 personal state 与飞书状态数据', async () => {
  const b = bridge()
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  for (const id of ['feishu', 'files', 'mail', 'calendar'])
    assert.equal(statusOf(v.container, id), '已连接', `${id} 应显示已连接`)
  assert.equal(cardById(v.container, 'feishu').dataset.tone, 'ok')
})

test('未连接、需要授权、异常与暂停状态映射为对应的中文徽标', async () => {
  const b = bridge({
    personal: personalState({
      sources: [{ id: 'source-paused', path: '/notes', state: 'paused' }],
      connectors: {
        available: true, memory_available: true, local_available: true, mail_available: true,
        connections: [
          { id: 'gmail-authorizing', toolkit: 'gmail', identity: null, state: 'authorizing' },
          { id: 'calendar-error', toolkit: 'macos_calendar', state: 'error', error: '同步失败' },
        ],
      },
    }),
    feishu: feishuState({ state: 'paused' }),
  })
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  assert.equal(statusOf(v.container, 'feishu'), '已暂停')
  assert.equal(statusOf(v.container, 'files'), '已暂停')
  assert.equal(statusOf(v.container, 'mail'), '需要授权')
  assert.equal(statusOf(v.container, 'calendar'), '需处理')
  assert.equal(cardById(v.container, 'mail').dataset.tone, 'warn')
  assert.equal(cardById(v.container, 'calendar').dataset.tone, 'error')
})

test('未配置飞书时显示待配置，连接器服务缺失时显示不可用', async () => {
  const b = bridge({ personal: personalState({ connectors: null }), feishu: feishuState({ configured: false, scope_configured: false, state: 'unauthorized' }) })
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  assert.equal(statusOf(v.container, 'feishu'), '待配置')
  assert.equal(statusOf(v.container, 'mail'), '不可用')
  assert.equal(statusOf(v.container, 'calendar'), '不可用')
})

test('点击飞书卡片进入详情并显示返回按钮与飞书面板，返回后回到卡片网格', async () => {
  const b = bridge()
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  fireEvent.click(cardById(v.container, 'feishu'))
  await waitFor(() => assert.ok(v.getByRole('button', { name: '返回连接器' })))
  assert.equal(detailTitle(v.container), '飞书')
  assert.ok(v.container.querySelector('.connector-detail[data-connector="feishu"]'))
  await waitFor(() => assert.ok(v.container.querySelector('.im-card'), '飞书详情应挂载现有 ImPanel'))
  assert.ok([...v.container.querySelectorAll('.im-card h3')].some((heading) => heading.textContent === '飞书'))
  assert.ok(b.calls.some((call) => call[0] === 'feishu' && call[1] === 'feishu.status'), '详情页应读取飞书状态')
  fireEvent.click(v.getByRole('button', { name: '返回连接器' }))
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  assert.equal(v.container.querySelector('.connector-detail'), null)
})

test('文件夹、邮件、日历卡片分别挂载对应详情面板', async () => {
  const b = bridge()
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))

  fireEvent.click(cardById(v.container, 'files'))
  await waitFor(() => assert.equal(detailTitle(v.container), '文件夹'))
  await waitFor(() => assert.ok(v.container.querySelector('[data-panel="files"]'), '文件夹详情应挂载本机资料面板'))
  assert.ok(v.getByText('本机目录'))
  assert.ok(v.getByText('添加授权来源'))
  fireEvent.click(v.getByRole('button', { name: '返回连接器' }))
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))

  fireEvent.click(cardById(v.container, 'mail'))
  await waitFor(() => assert.equal(detailTitle(v.container), '邮件'))
  await waitFor(() => assert.ok(v.container.querySelector('[data-panel="mail"]'), '邮件详情应挂载邮件面板'))
  assert.ok(v.getByRole('button', { name: '连接 Gmail' }))
  assert.ok(v.container.textContent?.includes('Gmail · me@example.test'))
  fireEvent.click(v.getByRole('button', { name: '返回连接器' }))
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))

  fireEvent.click(cardById(v.container, 'calendar'))
  await waitFor(() => assert.equal(detailTitle(v.container), '日历'))
  await waitFor(() => assert.ok(v.container.querySelector('[data-panel="calendar"]'), '日历详情应挂载日历面板'))
  assert.ok(v.getByRole('button', { name: '连接 Google 日历' }))
  assert.ok(v.container.textContent?.includes('本机日历'), '本机日历连接应出现在日历详情中')
})

test('邮件详情的 Gmail 授权仍走 connector.link 并打开授权页面', async () => {
  const b = bridge()
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  fireEvent.click(cardById(v.container, 'mail'))
  await waitFor(() => assert.ok(v.getByRole('button', { name: '连接 Gmail' })))
  fireEvent.click(v.getByRole('button', { name: '连接 Gmail' }))
  await waitFor(() => assert.ok(b.calls.some((call) => call[0] === 'personal' && call[1] === 'connector.link' && call[2].toolkit === 'gmail')))
  await waitFor(() => assert.ok(b.calls.some((call) => call[0] === 'openConnector' && call[1] === 'https://auth.example/connector')))
})

test('刷新状态会重新读取个人状态与飞书状态', async () => {
  const b = bridge()
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  const before = b.calls.filter((call) => call[1] === 'state' || call[1] === 'feishu.status').length
  fireEvent.click(v.getByRole('button', { name: '刷新状态' }))
  await waitFor(() => assert.ok(b.calls.filter((call) => call[1] === 'state' || call[1] === 'feishu.status').length > before))
})

test('状态数据缺失时仍渲染四张卡片、合法状态徽标且可安全进入详情', async () => {
  const api = {
    personalCommand: async () => ({}),
    feishuCommand: async () => ({}),
  }
  const v = render(<ConnectorsPage api={api as any}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  const labels = ['已连接', '待配置', '需要授权', '同步中', '已暂停', '需处理', '不可用', '未连接', '待检查', '读取失败']
  for (const card of cardButtons(v.container)) {
    const label = card.querySelector('.connector-status')?.textContent
    assert.ok(label && labels.includes(label), `${card.dataset.connector} 状态未知: ${label}`)
  }
  fireEvent.click(cardById(v.container, 'files'))
  await waitFor(() => assert.ok(v.getByRole('button', { name: '返回连接器' })))
  assert.equal(detailTitle(v.container), '文件夹')
})

test('桥接方法缺失时显示待检查而不是不可用', async () => {
  const v = render(<ConnectorsPage api={{} as any}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  await waitFor(() => assert.equal(statusOf(v.container, 'mail'), '待检查'))
  assert.equal(statusOf(v.container, 'calendar'), '待检查')
})

test('接口缺失或读取失败时给出错误提示而不是崩溃', async () => {
  const failing = {
    personalCommand: async () => { throw Error('offline') },
    feishuCommand: async () => { throw Error('offline') },
  }
  const v = render(<ConnectorsPage api={failing as any}/>)
  await waitFor(() => assert.equal(cardButtons(v.container).length, 5))
  await waitFor(() => assert.ok(v.getByRole('alert')))
  assert.match(v.getByRole('alert').textContent ?? '', /连接状态读取失败/)
  assert.match(v.getByRole('alert').textContent ?? '', /飞书状态读取失败/)
  cleanup()
  const missing = render(<ConnectorsPage/>)
  await waitFor(() => assert.equal(cardButtons(missing.container).length, 5))
})

const description = (container: HTMLElement, id: string) => cardById(container, id).querySelector('.connector-card-description')?.textContent ?? ''
const ipcError = (reason: string) => new Error(`Error invoking remote method 'nova:settings:feishu': Error: ${reason}`)

test('飞书状态读取失败只影响飞书卡片，并显示具体原因与重试', async () => {
  const b = bridge({ personal: personalState({ feishu: { available: true, configured: true, state: 'ready' } }) })
  let fail = true
  const feishuCommand = b.api.feishuCommand
  b.api.feishuCommand = async (method: string, params: any) => {
    if (method === 'feishu.status' && fail) {
      b.calls.push(['feishu', method, structuredClone(params ?? {})])
      throw ipcError('backend control busy')
    }
    return feishuCommand(method, params)
  }
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(statusOf(v.container, 'feishu'), '读取失败'))
  for (const id of ['files', 'mail', 'calendar'])
    assert.equal(statusOf(v.container, id), '已连接', `${id} 不应受飞书失败影响`)
  assert.equal(cardById(v.container, 'feishu').dataset.tone, 'error')
  const alert = v.getByRole('alert').textContent ?? ''
  assert.match(alert, /飞书状态读取失败：后台繁忙/)
  assert.doesNotMatch(alert, /连接状态读取失败/)
  assert.doesNotMatch(alert, /backend control/)
  assert.match(description(v.container, 'feishu'), /后台繁忙/)
  const before = b.calls.filter((call) => call[1] === 'feishu.status').length
  fail = false
  fireEvent.click(v.getByRole('button', { name: '重试' }))
  await waitFor(() => assert.equal(statusOf(v.container, 'feishu'), '已连接'))
  assert.ok(b.calls.filter((call) => call[1] === 'feishu.status').length > before)
  assert.equal(v.queryByRole('alert'), null)
})

test('各类读取错误映射为不同的简短原因', async () => {
  const cases: [Error | object, RegExp][] = [
    [ipcError('backend control timeout'), /请求超时/],
    [ipcError('IM connection changed'), /后台正在重启/],
    [ipcError('backend control closed'), /后台正在重启/],
    [ipcError('IM connection unavailable'), /后台尚未就绪/],
    [ipcError('backend control not ready'), /后台尚未就绪/],
    [{ error: 'unavailable' }, /后台暂不可用/],
    [{ error: 'lark-cli token=SECRET' }, /后台返回错误/],
  ]
  for (const [failure, reason] of cases) {
    const b = bridge()
    b.api.feishuCommand = async () => { if (failure instanceof Error) throw failure; return failure }
    const v = render(<ConnectorsPage api={b.api}/>)
    await waitFor(() => assert.equal(statusOf(v.container, 'feishu'), '读取失败'))
    const alert = v.getByRole('alert').textContent ?? ''
    assert.match(alert, reason, String((failure as any).message ?? (failure as any).error))
    assert.doesNotMatch(alert, /SECRET/)
    cleanup()
  }
})

test('单个接口超时时先显示已有卡片，飞书标记读取失败', async () => {
  const b = bridge()
  b.api.feishuCommand = () => new Promise(() => {})
  const v = render(<ConnectorsPage api={b.api} timeoutMs={30}/>)
  await waitFor(() => assert.equal(statusOf(v.container, 'files'), '已连接'))
  await waitFor(() => assert.equal(statusOf(v.container, 'feishu'), '读取失败'))
  assert.match(v.getByRole('alert').textContent ?? '', /飞书状态读取失败：请求超时/)
  assert.equal(statusOf(v.container, 'mail'), '已连接')
})

test('加载中显示待检查，与读取失败区分', async () => {
  const b = bridge()
  b.api.feishuCommand = () => new Promise(() => {})
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(statusOf(v.container, 'files'), '已连接'))
  assert.equal(statusOf(v.container, 'feishu'), '待检查')
  assert.equal(cardById(v.container, 'feishu').dataset.tone, 'progress')
  assert.equal(v.queryByRole('alert'), null)
})

test('页面读取飞书缓存状态，只有刷新状态才联网校验', async () => {
  const b = bridge()
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(statusOf(v.container, 'feishu'), '已连接'))
  const reads = () => b.calls.filter((call) => call[0] === 'feishu' && call[1] === 'feishu.status')
  assert.deepEqual(reads().map((call) => call[2]), [{ cached: true }])
  fireEvent.click(v.getByRole('button', { name: '刷新状态' }))
  await waitFor(() => assert.equal(reads().length, 2))
  assert.deepEqual(reads()[1]![2], {})
})

test('读取失败的卡片点击后重试而不是进入详情', async () => {
  const b = bridge()
  let fail = true
  const feishuCommand = b.api.feishuCommand
  b.api.feishuCommand = async (method: string, params: any) => {
    if (method === 'feishu.status' && fail)
      throw ipcError('backend control timeout')
    return feishuCommand(method, params)
  }
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(statusOf(v.container, 'feishu'), '读取失败'))
  assert.match(description(v.container, 'feishu'), /点此重试/)
  fail = false
  fireEvent.click(cardById(v.container, 'feishu'))
  await waitFor(() => assert.equal(statusOf(v.container, 'feishu'), '已连接'))
  assert.equal(v.container.querySelector('.connector-detail'), null)
})

test('卡片副文案说明当前状态与下一步', async () => {
  const b = bridge({
    personal: personalState({
      sources: [{ id: 'source-scan', path: '/notes', state: 'connected', scan_pending: true, indexed: 12 }],
      connectors: {
        available: true, memory_available: true, local_available: true, mail_available: true,
        connections: [
          { id: 'gmail-pending', toolkit: 'gmail', identity: 'a@example.test', state: 'connected', has_pending: true, last_complete: null },
          { id: 'calendar-error', toolkit: 'macos_calendar', state: 'error', error: '日历权限被撤销' },
        ],
      },
    }),
    feishu: feishuState({ state: 'unauthorized', auth_issue: 'expired' }),
  })
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(statusOf(v.container, 'feishu'), '需要授权'))
  assert.equal(description(v.container, 'feishu'), '登录已过期，点此重新授权')
  assert.equal(statusOf(v.container, 'files'), '同步中')
  assert.match(description(v.container, 'files'), /已索引 12 个文件/)
  assert.equal(statusOf(v.container, 'mail'), '同步中')
  assert.equal(statusOf(v.container, 'calendar'), '需处理')
  assert.match(description(v.container, 'calendar'), /日历权限被撤销/)
})

test('飞书未登录与验证失败给出原因和下一步', async () => {
  const b = bridge({ feishu: feishuState({ state: 'unauthorized', auth_issue: 'login_required' }) })
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(statusOf(v.container, 'feishu'), '需要授权'))
  assert.equal(description(v.container, 'feishu'), '尚未登录，点此授权')
  cleanup()
  const unverified = bridge({ feishu: feishuState({ unverified: true, error: '飞书暂时无法验证登录，网络恢复后会自动继续' }) })
  const w = render(<ConnectorsPage api={unverified.api}/>)
  await waitFor(() => assert.equal(statusOf(w.container, 'feishu'), '需处理'))
  assert.match(description(w.container, 'feishu'), /网络恢复后会自动继续/)
})

test('Space 与手机面板不再包裹卡片，保留原有配对操作', async () => {
  const calls: any[] = []
  const api = {
    personalCommand: async (method: string, params: any) => {
      calls.push([method, params])
      if (method === 'space.status')
        return { mode: 'host', space: 'safe-space', clients: ['phone'] }
      if (method === 'space.pairings')
        return []
      return {}
    },
  }
  const v = render(<SpaceHostPanel api={api}/>)
  await waitFor(() => assert.ok(v.getByRole('button', { name: '撤销 phone' })))
  assert.ok(v.container.querySelector('.space-host-panel'))
  assert.equal(v.container.querySelector('.im-card'), null, 'Space 页面不应再嵌套 card')
  assert.ok(v.getByRole('button', { name: '生成一次性配对码' }))
  assert.ok(v.getByRole('button', { name: '撤销 phone' }))
  assert.ok(calls.some(([method]) => method === 'space.pairings'))
})

test('a relay transport failure reads as a stable, actionable message instead of raw fetch text', async () => {
 for (const failure of ['fetch failed', 'Error invoking remote method \'nova:settings:personal\': Error: fetch failed', 'relay_unreachable']) {
  const api = {personalCommand: async (method: string) => method === 'space.status' ? {mode: 'host', space: 'safe-space', clients: []} : Promise.reject(Error(failure))}
  const v = render(<SpaceHostPanel api={api}/>)
  try {
   await waitFor(() => assert.ok(v.getByText(/无法连接中继服务/u), failure))
   assert.equal(v.container.textContent?.includes('fetch failed'), false)
   assert.ok(v.getByRole('button', {name: '重试'}))
  } finally { v.unmount() }
 }
})

test('retrying a pairing-code failure actually retries its request; unknown backend errors are not called network outages',async()=>{
 let invitations=0
 const api={personalCommand:async(method:string)=>{
  if(method==='space.status')return {mode:'host',space:'test',clients:[]}
  if(method==='space.pairings')return []
  if(method==='space.invitation'){if(++invitations===1)throw Error('relay_unreachable');return {id:'invite'}}
 }}
 const v=render(<SpaceHostPanel api={api}/>)
 try{
  await waitFor(()=>assert.ok(v.getByRole('button',{name:'生成一次性配对码'})))
  fireEvent.click(v.getByRole('button',{name:'生成一次性配对码'}))
  await waitFor(()=>assert.ok(v.getByRole('button',{name:'重试生成配对码'})))
  fireEvent.click(v.getByRole('button',{name:'重试生成配对码'}))
  await waitFor(()=>assert.equal(invitations,2))
 }finally{v.unmount()}
 const bad=render(<SpaceHostPanel api={{personalCommand:async()=>{throw Error('connections request rejected')}}}/>)
 try{await waitFor(()=>assert.ok(bad.getByText(/操作未完成/u)));assert.equal(bad.container.textContent?.includes('无法连接中继'),false)}finally{bad.unmount()}
})

test('GitHub 仓库最多选 20 个，选满后其余不可选', async () => {
  const name = (n: number) => 'o/r' + n, items = Array.from({ length: 21 }, (_, n) => ({ id: name(n), name: name(n) }))
  const row = { id: 'github-fixture', toolkit: 'github', identity: 'octo-fixture', state: 'connected', scope: { kind: 'github', repos: items.slice(0, 19).map(item => item.id), pastDays: 14, captureAfter: null } }
  const b = bridge({ personal: personalState({ connectors: { available: false, memory_available: true, github_available: true, connections: [row] } }) }), command = b.api.personalCommand
  b.api.personalCommand = async (method: string, params: any) => method === 'connector.scopes' ? { items, next: null } : command(method, params)
  const v = render(<ConnectorsPage api={b.api}/>)
  await waitFor(() => assert.equal(statusOf(v.container, 'github'), '已连接'))
  fireEvent.click(cardById(v.container, 'github'))
  fireEvent.click(await v.findByText('调整同步范围'))
  const box = (n: number) => v.getByLabelText(name(n)) as HTMLInputElement
  await v.findByLabelText(name(20))
  assert.equal(box(20).disabled, false)
  fireEvent.click(box(19))
  assert.equal(box(20).disabled, true)
  assert.equal(box(0).disabled, false)
  fireEvent.click(box(0))
  assert.equal(box(20).disabled, false)
  v.unmount()
})

test('GitHub 卡片区分缺少凭据、可连接与出错，并可配置仓库范围', async () => {
  const row = { id: 'github-fixture', toolkit: 'github', identity: 'octo-fixture', state: 'connected', scope: { kind: 'github', repos: ['o/r'], pastDays: 14, captureAfter: '2026-11-18T00:00:00Z' }, processing_allowed: true, scan_limited: true }
  const withGitHub = (extra: any, connections: any[] = []) => personalState({ connectors: { available: false, memory_available: true, connections, ...extra } })
  for (const [personal, label] of [[withGitHub({ github_available: false }), '待配置'], [withGitHub({ github_available: true }), '未连接'], [withGitHub({ github_available: true }, [row]), '已连接'], [withGitHub({ github_available: true }, [{ ...row, state: 'paused', error: 'identity_mismatch' }]), '需处理']] as const) {
    const v = render(<ConnectorsPage api={bridge({ personal }).api}/>)
    await waitFor(() => assert.equal(statusOf(v.container, 'github'), label))
    v.unmount()
  }
  const b = bridge({ personal: withGitHub({ github_available: true }, [row]) }), staged: any[] = []
  const command = b.api.personalCommand
  b.api.personalCommand = async (method: string, params: any) => method === 'connector.scopes' ? { items: [{ id: 'o/r', name: 'o/r' }, { id: 'o/s', name: 'o/s' }], next: null } : command(method, params)
  const v = render(<ConnectorsPage api={b.api} view={{ githubAuth: 'gh' }} stage={(patch: any) => staged.push(patch)}/>)
  await waitFor(() => assert.equal(statusOf(v.container, 'github'), '已连接'))
  fireEvent.click(cardById(v.container, 'github'))
  await waitFor(() => assert.match(v.container.textContent ?? '', /octo-fixture/))
  assert.match(v.container.textContent ?? '', /通常带写权限/)
  assert.match(v.container.textContent ?? '', /本轮只确认了一部分/)
  fireEvent.change(v.getByLabelText('登录方式'), { target: { value: 'token' } })
  assert.deepEqual(staged, [{ githubAuth: 'token' }])
  fireEvent.click(v.getByText('调整同步范围'))
  fireEvent.click(await v.findByLabelText('o/s'))
  fireEvent.click(v.getByText('保存范围并开始同步'))
  await waitFor(() => assert.ok(b.calls.some(([, method]) => method === 'connector.configure')))
  assert.deepEqual(b.calls.find(([, method]) => method === 'connector.configure')[2], { id: 'github-fixture', scope: { kind: 'github', repos: ['o/r', 'o/s'], pastDays: 14 }, processingConsent: true })
})
