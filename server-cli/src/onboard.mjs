/** `nearside-server onboard`: an interactive first run that can be repeated to change answers. */
import {existsSync} from 'node:fs'
import {createInterface} from 'node:readline/promises'
import {Writable} from 'node:stream'
import {parseEnv} from 'node:util'
import {
  composeEnvironment, ensureHome, homePaths, languageOf, mask, pipelineOf, PIPELINES, readEnvText, representable, updateEnvText, userHome, writeEnvText, DEFAULT_PORT,
} from './home.mjs'
import {desktopLanguage, translator} from './i18n.mjs'

const OPTIONAL = [['TAVILY_API_KEY', ['Tavily 搜索 API Key（可留空）', 'Tavily search API key (optional)']]]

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
  service, ensureToken, waitForPort, space, platform = process.platform,
}) {
  const say = text => output.write(text)
  const language = languageOf(home, environment, {platform})
  const t = translator(language)
  // A terminal on input with output redirected would echo typed API keys: the terminal stays cooked when readline cannot drive it.
  if (input.isTTY && !output.isTTY) {
    say(t('请在交互终端运行 nearside-server onboard，不要重定向输出。\n', 'Run nearside-server onboard in an interactive terminal, without redirecting its output.\n'))
    return 2
  }
  const paths = homePaths(home)
  const io = prompter(input, output)
  const yes = async (question, fallback) => {
    const answer = (await io.ask(`${question} ${fallback ? '[Y/n]' : '[y/N]'} `)).toLowerCase()
    return answer === '' ? fallback : answer.startsWith('y')
  }
  let written = false
  try {
    say(t(`NearSide 初始配置\n家目录：${home}\n\n`, `NearSide setup\nHome: ${home}\n\n`))
    let baseText = readEnvText(paths.env)
    if (baseText === '' && legacyEnvPath && existsSync(legacyEnvPath)
      && await yes(t(`发现旧版配置 ${legacyEnvPath}，导入它（沿用原有凭据、数据与已配对设备）？`,
        `Found an older configuration at ${legacyEnvPath}. Import it (keeps its credentials, data and paired devices)?`), true)) {
      baseText = readEnvText(legacyEnvPath)
    }
    const current = parseEnv(baseText)

    const names = Object.keys(PIPELINES)
    const existing = pipelineOf(current) ?? 'qwen'
    say(t('语音管线：\n', 'Voice pipeline:\n'))
    names.forEach((name, index) => say(`  ${index + 1}) ${t(...PIPELINES[name].label)}${name === existing ? t('  ← 当前', '  ← current') : ''}\n`))
    let pipeline
    while (pipeline === undefined) {
      const answer = await io.ask(t(`选择 [${names.indexOf(existing) + 1}]：`, `Choose [${names.indexOf(existing) + 1}]: `))
      pipeline = answer === '' ? existing : names[Number(answer) - 1]
    }
    const changes = {...PIPELINES[pipeline].settings}
    const askKey = async (key, label, required) => {
      for (;;) {
        const have = current[key]
        const answer = await io.ask(t(`${t(...label)}${have ? `（已设置 ${mask(key, have)}，回车保留）` : ''}：`,
          `${t(...label)}${have ? ` (set: ${mask(key, have)}, Enter keeps it)` : ''}: `), {secret: true})
        if (answer !== '' && !representable(answer)) {
          say(t('  这个值无法写入 server.env（不能同时含 \' " ` 三种引号），请重新输入。\n', '  server.env cannot hold this value (all three quotes \' " ` at once); enter it again.\n'))
          continue
        }
        if (answer !== '') { changes[key] = answer; return }
        if (have || !required) return
        say(t('  这一项必填。\n', '  This one is required.\n'))
      }
    }
    for (const [key, label] of PIPELINES[pipeline].keys) await askKey(key, label, true)
    for (const [key, label] of OPTIONAL) await askKey(key, label, false)
    const port = current.SERVER_PORT || DEFAULT_PORT
    for (;;) {
      const answer = await io.ask(t(`本机监听端口 [${port}]：`, `Local listening port [${port}]: `))
      if (answer === '') { if (!current.SERVER_PORT) changes.SERVER_PORT = port; break }
      if (/^[0-9]+$/u.test(answer) && Number(answer) >= 1 && Number(answer) <= 65535) { changes.SERVER_PORT = answer; break }
      say(t('  端口须为 1–65535 的整数。\n', '  The port must be a whole number from 1 to 65535.\n'))
    }
    // A background service usually has no locale, so without a desktop app to follow, the language is written down now.
    if (!current.PROMPT_LANGUAGE && (environment.PROMPT_LANGUAGE || desktopLanguage(userHome(environment), environment, platform) === undefined)) {
      changes.PROMPT_LANGUAGE = language
    }

    ensureHome(home)
    writeEnvText(paths.env, updateEnvText(baseText, changes))
    written = true
    const composed = composeEnvironment(home, {...environment}, {platform})
    await ensureToken(composed)
    say(t(`\n✓ 已写入 ${paths.env}\n`, `\n✓ Wrote ${paths.env}\n`))

    if (service === undefined) {
      say(t('当前平台不支持系统服务；用 `nearside-server gateway run` 前台运行。\n', 'No system service on this platform; run it in the foreground with `nearside-server gateway run`.\n'))
      return 0
    }
    if (!await yes(t('安装为后台服务并立即启动（开机自启）？', 'Install as a background service and start it now (starts at login)?'), true)) {
      say(t('之后可运行 `nearside-server gateway install`，或用 `nearside-server gateway run` 前台运行。\n',
        'Later: `nearside-server gateway install`, or `nearside-server gateway run` in the foreground.\n'))
      return 0
    }
    // install() (re)starts the service, so a re-run picks up the new configuration.
    if (!service.install()) { say(t('✗ 后台服务启动失败，运行 `nearside-server doctor` 查看原因。\n', '✗ The background service did not start; `nearside-server doctor` says why.\n')); return 1 }
    say(t('正在等待服务就绪…\n', 'Waiting for the service…\n'))
    if (!await waitForPort(composed.SERVER_PORT)) {
      say(t('✗ 服务未在 30 秒内就绪，运行 `nearside-server logs` 查看日志。\n', '✗ The service was not ready within 30 seconds; see `nearside-server logs`.\n'))
      return 1
    }
    say(t(`✓ 网关已在 127.0.0.1:${composed.SERVER_PORT} 运行\n`, `✓ Gateway running on 127.0.0.1:${composed.SERVER_PORT}\n`))
    if (await yes(t('现在开启多设备同步并添加一台手机？', 'Turn on multi-device sync and add a phone now?'), true)) {
      const hub = composed.NOVA_HUB_URL?.trim() || await io.ask(t('同步服务器地址（https://…，留空跳过）：', 'Sync server address (https://…, empty to skip): '))
      if (!hub) {
        say(t('已跳过。之后可运行 `nearside-server space create https://…` 与 `nearside-server space invite` 添加手机。\n',
          'Skipped. Later, add a phone with `nearside-server space create https://…` and `nearside-server space invite`.\n'))
        return 0
      }
      io.close()
      const created = await space(composed, ['create', hub])
      if (created !== 0) return created
      return await space(composed, ['invite'])
    }
    say(t('之后可运行 `nearside-server space create` 与 `nearside-server space invite` 添加手机。\n',
      'Later, add a phone with `nearside-server space create` and `nearside-server space invite`.\n'))
    return 0
  } catch (error) {
    if (error?.code === 'ERR_USE_AFTER_CLOSE' || error?.name === 'AbortError') {
      say(written
        ? t('\n已取消；配置已保存，可重新运行 `nearside-server onboard`。\n', '\nCancelled; the configuration is saved. You can run `nearside-server onboard` again.\n')
        : t('\n已取消，未写入配置。\n', '\nCancelled; nothing was written.\n'))
      return 130
    }
    throw error
  } finally { io.close() }
}
