/** `nearside-server space …`: make this host's Space on a sync server and let phones join it (13 §6). */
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
  // nearside-server resolves PROMPT_LANGUAGE before it gets here (server-cli/src/home.mjs).
  const t = (zh, en) => (environment.PROMPT_LANGUAGE === 'en' ? en : zh)
  const [command, argument] = args
  const call = async params => {
    let answer
    try { answer = await request(config, params) } catch { answer = {error: 'host_unreachable'} }
    if (typeof answer.error === 'string') {
      say(answer.error === 'host_unreachable'
        ? t('连不上本机服务：请先运行 `nearside-server gateway start`，并使用同一份配置。\n', 'Cannot reach the local service: run `nearside-server gateway start` first, with the same configuration.\n')
        : t(`操作失败：${answer.error}\n`, `Failed: ${answer.error}\n`))
      return undefined
    }
    return answer
  }

  if (command === 'status') {
    const status = await call({action: 'status'})
    if (!status) return 1
    if (status.mode !== 'synced') {
      say(t(`未开启同步。${status.joining ? '' : '运行 `space create` 连接同步服务器。'}\n`,
        `Sync is off.${status.joining ? '' : ' Run `space create` to connect to a sync server.'}\n`))
      return 0
    }
    say(t(`同步服务器：${status.hub}\n本机设备：${status.device}\n上次同步：${status.lastSynced ?? '尚未'}${status.syncError ? `（${status.syncError}）` : ''}\n设备：\n`,
      `Sync server: ${status.hub}\nThis device: ${status.device}\nLast sync: ${status.lastSynced ?? 'never'}${status.syncError ? ` (${status.syncError})` : ''}\nDevices:\n`))
    for (const member of status.members ?? []) {
      const name = status.names?.[member]?.name
      const seen = status.seen?.[member]?.at
      say(`  ${member}${name ? `  ${name}` : ''}${member === status.device ? t('  （本机）', '  (this device)') : ''}${seen ? t(`  最近在线 ${seen}`, `  last seen ${seen}`) : ''}\n`)
    }
    return 0
  }
  if (command === 'remove') {
    return await call({action: 'remove', device: argument}) ? (say(t('已移除，密钥已轮换。\n', 'Removed; the key has been rotated.\n')), 0) : 1
  }
  if (command !== 'create' && command !== 'invite') return 2

  // Both show something once (recovery code, QR) and ask the user, so a terminal must be attached.
  if (!input.isTTY || !output.isTTY) { say(t('请在交互终端运行；SSH 请使用 -t，不要重定向输出。\n', 'Run this in an interactive terminal (ssh -t), without redirecting its output.\n')); return 2 }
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
      if (current.mode !== 'synced' && !hubUrl) {
        say(t('请提供同步服务器地址：space create https://…，或设置 NOVA_HUB_URL。\n', 'Give a sync server address: space create https://…, or set NOVA_HUB_URL.\n'))
        return 2
      }
      // A recovery code not yet confirmed (an earlier run was interrupted) is shown again instead of a new Space.
      const status = current.mode === 'synced' ? current : await call({action: 'create', hubUrl})
      if (!status) return 1
      if (current.mode === 'synced' && typeof status.recoveryCode !== 'string') { say(t(`同步已开启（${status.hub}）。\n`, `Sync is already on (${status.hub}).\n`)); return 0 }
      if (typeof status.recoveryCode === 'string') {
        say(t(`同步已开启。恢复码（只显示这一次，所有设备都丢失时用它找回 Space）：\n\n  ${status.recoveryCode}\n\n`,
          `Sync is on. Recovery code (shown only once; it restores the Space if every device is lost):\n\n  ${status.recoveryCode}\n\n`))
        // Until confirmed the host keeps the code, and `space create` shows it again after an interruption.
        if (await ask(t('存进密码管理器或抄在纸上后按回车：', 'Save it in a password manager or on paper, then press Enter: ')) === undefined) return 130
        await call({action: 'recovery_saved'})
      }
      say(t('接着运行 `nearside-server space invite` 添加手机。\n', 'Next, add a phone with `nearside-server space invite`.\n'))
      return 0
    }

    const status = await call({action: 'status'})
    if (!status) return 1
    if (status.mode !== 'synced') { say(t('尚未开启同步：先运行 `nearside-server space create`。\n', 'Sync is off: run `nearside-server space create` first.\n')); return 2 }
    const invited = await call({action: 'invite'})
    if (!invited || typeof invited.invitation !== 'string') return 1
    const qr = await terminalQr(invited.invitation)
    if (!Number.isInteger(output.columns) || output.columns <= qr.width) {
      say(t(`终端太窄，请扩展到至少 ${qr.width + 1} 列后重试。\n`, `The terminal is too narrow: widen it to at least ${qr.width + 1} columns and try again.\n`)); return 2
    }
    say(t(`在手机上：开始页点「扫码加入」，或 设置 › 设备 › 加入其他设备的 Space。\n${qr.text}没有相机时可用邀请链接：\n${invited.invitation}\n10 分钟内有效。Ctrl+C 取消。\n`,
      `On your phone: tap “Scan to join” on the start page, or go to Settings › Devices and join another device's Space.\n${qr.text}No camera? Use the invitation link:\n${invited.invitation}\nValid for 10 minutes. Ctrl+C cancels.\n`))
    const deadline = now() + INVITATION_MS
    const members = new Set(status.members ?? [])
    while (!stop.signal.aborted && now() < deadline) {
      await delay(pollMs, undefined, {signal: stop.signal}).catch(() => {})
      if (stop.signal.aborted) break
      const pending = await call({action: 'requests'})
      if (!pending) return 1
      for (const request of pending.requests ?? []) {
        if (members.has(request.device) || typeof request.code !== 'string') continue
        const answer = await ask(t(`手机上显示的是 ${request.code} 吗？一致输入 y 让它加入，不一致直接回车：`,
          `Does the phone show ${request.code}? Type y to let it join, or just press Enter if it differs: `))
        if (answer === undefined) break
        if (answer.toLowerCase() !== 'y') { say(t('已忽略这次请求；邀请作废，请重新运行 space invite。\n', 'Request ignored and the invitation dropped; run space invite again.\n')); return 1 }
        if (!await call({action: 'admit', device: request.device})) return 1
        say(t('已加入。手机稍后会同步这个 Space。\n', 'Joined. The phone will sync this Space shortly.\n'))
        return 0
      }
    }
    if (stop.signal.aborted) { say(t('已取消。\n', 'Cancelled.\n')); return 130 }
    say(t('邀请已过期，请重新运行 space invite。\n', 'The invitation expired; run space invite again.\n'))
    return 1
  } finally {
    prompt.close()
    for (const event of SIGNALS) events.off(event, cancel)
  }
}
