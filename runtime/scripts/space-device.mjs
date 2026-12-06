/** `novapersonal-server space …`: make this host's Space on a sync server and let phones join it (13 §6). */
import {createInterface} from 'node:readline/promises'
import {setTimeout as delay} from 'node:timers/promises'
import {WebSocket} from 'ws'
import {terminalQr} from './pair-device.mjs'

const SIGNALS = ['SIGINT', 'SIGTERM', 'SIGHUP']
// The hub keeps an invitation for 10 minutes (13 §6, ttlMs 600000).
const INVITATION_MS = 600_000

/** One request to the running host; the master token stays on the loopback connection. */
export function spaceRequest(config, params) {
  return new Promise((resolve, reject) => {
    const socket = new WebSocket(`ws://127.0.0.1:${config.port}/client/space-admin`, {maxPayload: 65536})
    const timer = setTimeout(() => finish(), 65_000)
    let finished = false
    function finish(value) {
      if (finished) return
      finished = true; clearTimeout(timer); socket.terminate()
      value ? resolve(value) : reject(new Error('host_unreachable'))
    }
    socket.on('error', () => finish())
    socket.on('close', () => finish())
    socket.on('open', () => socket.send(JSON.stringify({type: 'space.action', token: config.token, params})))
    socket.on('message', (bytes, binary) => {
      try {
        const value = JSON.parse(String(bytes))
        if (binary || value === null || typeof value !== 'object') throw new Error()
        finish(value)
      } catch { finish() }
    })
  })
}

export async function terminalSpace(config, args, {
  input = process.stdin, output = process.stdout, events = process, environment = process.env, request = spaceRequest,
  pollMs = 3000, now = Date.now,
} = {}) {
  const say = text => output.write(text)
  const [command, argument] = args
  const call = async params => {
    let answer
    try { answer = await request(config, params) } catch { answer = {error: 'host_unreachable'} }
    if (typeof answer.error === 'string') {
      say(answer.error === 'host_unreachable'
        ? '连不上本机服务：请先运行 `novapersonal-server start`，并使用同一份配置。\n'
        : `操作失败：${answer.error}\n`)
      return undefined
    }
    return answer
  }

  if (command === 'status') {
    const status = await call({action: 'status'})
    if (!status) return 1
    if (status.mode !== 'synced') { say(`未开启同步。${status.joining ? '' : '运行 `space create` 连接同步服务器。'}\n`); return 0 }
    say(`同步服务器：${status.hub}\n本机设备：${status.device}\n上次同步：${status.lastSynced ?? '尚未'}${status.syncError ? `（${status.syncError}）` : ''}\n设备：\n`)
    for (const member of status.members ?? []) {
      const name = status.names?.[member]?.name
      const seen = status.seen?.[member]?.at
      say(`  ${member}${name ? `  ${name}` : ''}${member === status.device ? '  （本机）' : ''}${seen ? `  最近在线 ${seen}` : ''}\n`)
    }
    return 0
  }
  if (command === 'remove') {
    return await call({action: 'remove', device: argument}) ? (say('已移除，密钥已轮换。\n'), 0) : 1
  }
  if (command !== 'create' && command !== 'invite') return 2

  // Both show something once (recovery code, QR) and ask the user, so a terminal must be attached.
  if (!input.isTTY || !output.isTTY) { say('请在交互终端运行；SSH 请使用 -t，不要重定向输出。\n'); return 2 }
  const stop = new AbortController()
  const cancel = () => stop.abort()
  const prompt = createInterface({input, output})
  prompt.on('SIGINT', cancel)
  for (const event of SIGNALS) events.on(event, cancel)
  const ask = async question => {
    try { return (await prompt.question(question, {signal: stop.signal})).trim() } catch { return undefined }
  }
  try {
    if (command === 'create') {
      const hubUrl = (argument ?? environment.NOVA_HUB_URL ?? '').trim()
      const current = await call({action: 'status'})
      if (!current) return 1
      if (current.mode !== 'synced' && !hubUrl) { say('请提供同步服务器地址：space create https://…，或设置 NOVA_HUB_URL。\n'); return 2 }
      // A recovery code not yet confirmed (an earlier run was interrupted) is shown again instead of a new Space.
      const status = current.mode === 'synced' ? current : await call({action: 'create', hubUrl})
      if (!status) return 1
      if (current.mode === 'synced' && typeof status.recoveryCode !== 'string') { say(`同步已开启（${status.hub}）。\n`); return 0 }
      if (typeof status.recoveryCode === 'string') {
        say(`同步已开启。恢复码（只显示这一次，所有设备都丢失时用它找回 Space）：\n\n  ${status.recoveryCode}\n\n`)
        // Until confirmed the host keeps the code, and `space create` shows it again after an interruption.
        if (await ask('存进密码管理器或抄在纸上后按回车：') === undefined) return 130
        await call({action: 'recovery_saved'})
      }
      say('接着运行 `novapersonal-server space invite` 添加手机。\n')
      return 0
    }

    const status = await call({action: 'status'})
    if (!status) return 1
    if (status.mode !== 'synced') { say('尚未开启同步：先运行 `novapersonal-server space create`。\n'); return 2 }
    const invited = await call({action: 'invite'})
    if (!invited || typeof invited.invitation !== 'string') return 1
    const qr = await terminalQr(invited.invitation)
    if (!Number.isInteger(output.columns) || output.columns <= qr.width) {
      say(`终端太窄，请扩展到至少 ${qr.width + 1} 列后重试。\n`); return 2
    }
    say(`在手机上：开始页点「扫码加入」，或 设置 › 设备 › 加入其他设备的 Space。\n${qr.text}没有相机时可用邀请链接：\n${invited.invitation}\n10 分钟内有效。Ctrl+C 取消。\n`)
    const deadline = now() + INVITATION_MS
    const members = new Set(status.members ?? [])
    while (!stop.signal.aborted && now() < deadline) {
      await delay(pollMs, undefined, {signal: stop.signal}).catch(() => {})
      if (stop.signal.aborted) break
      const pending = await call({action: 'requests'})
      if (!pending) return 1
      for (const request of pending.requests ?? []) {
        if (members.has(request.device) || typeof request.code !== 'string') continue
        const answer = await ask(`手机上显示的是 ${request.code} 吗？一致输入 y 让它加入，不一致直接回车：`)
        if (answer === undefined) break
        if (answer.toLowerCase() !== 'y') { say('已忽略这次请求；邀请作废，请重新运行 space invite。\n'); return 1 }
        if (!await call({action: 'admit', device: request.device})) return 1
        say('已加入。手机稍后会同步这个 Space。\n')
        return 0
      }
    }
    if (stop.signal.aborted) { say('已取消。\n'); return 130 }
    say('邀请已过期，请重新运行 space invite。\n')
    return 1
  } finally {
    prompt.close()
    for (const event of SIGNALS) events.off(event, cancel)
  }
}
