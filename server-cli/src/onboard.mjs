/** `nearside-server onboard`: an interactive first run that can be repeated to change answers. */
import {existsSync} from 'node:fs'
import {createInterface} from 'node:readline/promises'
import {Writable} from 'node:stream'
import {parseEnv} from 'node:util'
import {
  composeEnvironment, ensureHome, homePaths, mask, pipelineOf, PIPELINES, readEnvText, representable, updateEnvText, writeEnvText, DEFAULT_PORT,
} from './home.mjs'

const OPTIONAL = [['TAVILY_API_KEY', 'Tavily 搜索 API Key（可留空）']]

function prompter(input, output) {
  let muted = false
  const sink = new Writable({write(chunk, _encoding, done) { if (!muted) output.write(chunk); done() }})
  sink.isTTY = output.isTTY
  const rl = createInterface({input, output: sink, terminal: Boolean(input.isTTY && output.isTTY)})
  rl.on('SIGINT', () => rl.close())
  // A pending question does not settle when input ends; treat close as cancel.
  let closed = false
  const gone = new Promise((_resolve, reject) => rl.once('close', () => {
    closed = true
    reject(Object.assign(new Error('cancelled'), {code: 'ERR_USE_AFTER_CLOSE'}))
  }))
  gone.catch(() => {})
  const question = text => { if (closed) return gone; return Promise.race([rl.question(text), gone]) }
  return {
    async ask(prompt, {secret = false} = {}) {
      if (!secret) return (await question(prompt)).trim()
      output.write(prompt)
      muted = true
      try { return (await question('')).trim() } finally { muted = false; if (rl.terminal) output.write('\n') }
    },
    close: () => rl.close(),
  }
}

export async function onboard({
  home, environment = process.env, input = process.stdin, output = process.stdout, legacyEnvPath,
  service, ensureToken, waitForPort, space,
}) {
  const say = text => output.write(text)
  // A terminal on input with output redirected would echo typed API keys: the terminal stays cooked when readline cannot drive it.
  if (input.isTTY && !output.isTTY) { say('请在交互终端运行 nearside-server onboard，不要重定向输出。\n'); return 2 }
  const paths = homePaths(home)
  const io = prompter(input, output)
  const yes = async (question, fallback) => {
    const answer = (await io.ask(`${question} ${fallback ? '[Y/n]' : '[y/N]'} `)).toLowerCase()
    return answer === '' ? fallback : answer.startsWith('y')
  }
  let written = false
  try {
    say(`NearSide 初始配置\n家目录：${home}\n\n`)
    let baseText = readEnvText(paths.env)
    if (baseText === '' && legacyEnvPath && existsSync(legacyEnvPath)
      && await yes(`发现旧版配置 ${legacyEnvPath}，导入它（沿用原有凭据、数据与已配对设备）？`, true)) {
      baseText = readEnvText(legacyEnvPath)
    }
    const current = parseEnv(baseText)

    const names = Object.keys(PIPELINES)
    const existing = pipelineOf(current) ?? 'qwen'
    say('语音管线：\n')
    names.forEach((name, index) => say(`  ${index + 1}) ${PIPELINES[name].label}${name === existing ? '  ← 当前' : ''}\n`))
    let pipeline
    while (pipeline === undefined) {
      const answer = await io.ask(`选择 [${names.indexOf(existing) + 1}]：`)
      pipeline = answer === '' ? existing : names[Number(answer) - 1]
    }
    const changes = {...PIPELINES[pipeline].settings}
    const askKey = async (key, label, required) => {
      for (;;) {
        const have = current[key]
        const answer = await io.ask(`${label}${have ? `（已设置 ${mask(key, have)}，回车保留）` : ''}：`, {secret: true})
        if (answer !== '' && !representable(answer)) { say('  这个值无法写入 server.env（不能同时含 \' " ` 三种引号），请重新输入。\n'); continue }
        if (answer !== '') { changes[key] = answer; return }
        if (have || !required) return
        say('  这一项必填。\n')
      }
    }
    for (const [key, label] of PIPELINES[pipeline].keys) await askKey(key, label, true)
    for (const [key, label] of OPTIONAL) await askKey(key, label, false)
    const port = current.SERVER_PORT || DEFAULT_PORT
    for (;;) {
      const answer = await io.ask(`本机监听端口 [${port}]：`)
      if (answer === '') { if (!current.SERVER_PORT) changes.SERVER_PORT = port; break }
      if (/^[0-9]+$/u.test(answer) && Number(answer) >= 1 && Number(answer) <= 65535) { changes.SERVER_PORT = answer; break }
      say('  端口须为 1–65535 的整数。\n')
    }

    ensureHome(home)
    writeEnvText(paths.env, updateEnvText(baseText, changes))
    written = true
    const composed = composeEnvironment(home, {...environment})
    await ensureToken(composed)
    say(`\n✓ 已写入 ${paths.env}\n`)

    if (service === undefined) {
      say('当前平台不支持系统服务；用 `nearside-server gateway run` 前台运行。\n')
      return 0
    }
    if (!await yes('安装为后台服务并立即启动（开机自启）？', true)) {
      say('之后可运行 `nearside-server gateway install`，或用 `nearside-server gateway run` 前台运行。\n')
      return 0
    }
    // install() (re)starts the service, so a re-run picks up the new configuration.
    if (!service.install()) { say('✗ 后台服务启动失败，运行 `nearside-server doctor` 查看原因。\n'); return 1 }
    say('正在等待服务就绪…\n')
    if (!await waitForPort(composed.SERVER_PORT)) {
      say('✗ 服务未在 30 秒内就绪，运行 `nearside-server logs` 查看日志。\n')
      return 1
    }
    say(`✓ 网关已在 127.0.0.1:${composed.SERVER_PORT} 运行\n`)
    if (await yes('现在开启多设备同步并添加一台手机？', true)) {
      const hub = composed.NOVA_HUB_URL?.trim() || await io.ask('同步服务器地址（https://…，留空跳过）：')
      if (!hub) {
        say('已跳过。之后可运行 `nearside-server space create https://…` 与 `nearside-server space invite` 添加手机。\n')
        return 0
      }
      io.close()
      const created = await space(composed, ['create', hub])
      if (created !== 0) return created
      return await space(composed, ['invite'])
    }
    say('之后可运行 `nearside-server space create` 与 `nearside-server space invite` 添加手机。\n')
    return 0
  } catch (error) {
    if (error?.code === 'ERR_USE_AFTER_CLOSE' || error?.name === 'AbortError') { say(written ? '\n已取消；配置已保存，可重新运行 `nearside-server onboard`。\n' : '\n已取消，未写入配置。\n'); return 130 }
    throw error
  } finally { io.close() }
}
