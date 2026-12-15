import {spawn as spawnProcess} from 'node:child_process'
import {existsSync} from 'node:fs'
import {join} from 'node:path'
import {fileURLToPath} from 'node:url'
import {
  composeEnvironment, ensureDataDefaults, ensureHome, homePaths, languageOf, mask, readEnvFile, representable, resolveHome, sharedHost, updateEnvFile, userHome, validKey,
} from './home.mjs'
import {translator} from './i18n.mjs'

export const HELP = `Usage: nearside-server [--home DIR] <command>

  onboard                    Interactive setup: credentials, voice pipeline, background service, phone
  gateway run                Run the gateway in the foreground
  gateway install|uninstall  Register or remove the background service (launchd / systemd --user)
  gateway start|stop|restart Control the background service
  gateway status             Service state and whether the port answers
  logs [-f]                  Show (or follow) the gateway log
  config path|list           Where the configuration lives / every value (secrets masked)
  config get KEY             One value (secrets masked)
  config set KEY VALUE       Change a value; run \`gateway restart\` afterwards
  config unset KEY           Remove a value
  doctor                     Check the setup and print fixes
  space status               Show this host's Space and its devices
  space create [HUB_URL]     Turn on sync on a hub (default NOVA_HUB_URL); shows the recovery code once
  space invite               Show a join QR for a phone and admit it after the six digits match
  space remove DEVICE        Remove a device from the Space

Home: --home, NEARSIDE_SERVER_HOME, or ~/.nearside-server (server.env, token, data/, logs/).
Shared desktop data: \`config set NEARSIDE_SHARED_HOST 1\` runs on the desktop app's data whenever the app is closed
(settings come from handoff.env, which the app writes), then \`gateway install\`.
Language (zh-CN / en): PROMPT_LANGUAGE if set, else the desktop app's setting, else the system locale.
`
export const HELP_ZH = `用法：nearside-server [--home DIR] <命令>

  onboard                    交互式初始配置：凭据、语音管线、后台服务、手机
  gateway run                在前台运行网关
  gateway install|uninstall  注册或移除后台服务（launchd / systemd --user）
  gateway start|stop|restart 控制后台服务
  gateway status             服务状态，以及端口是否响应
  logs [-f]                  查看（或持续跟踪）网关日志
  config path|list           配置文件位置 / 全部取值（密钥打码）
  config get KEY             读取一项（密钥打码）
  config set KEY VALUE       修改一项；之后运行 \`gateway restart\`
  config unset KEY           删除一项
  doctor                     检查配置并给出修复办法
  space status               查看本机的 Space 和设备
  space create [HUB_URL]     在同步服务器上开启同步（默认 NOVA_HUB_URL）；恢复码只显示一次
  space invite               显示手机扫码加入的二维码，六位数字一致后放行
  space remove DEVICE        从 Space 移除一台设备

家目录：--home、NEARSIDE_SERVER_HOME 或 ~/.nearside-server（server.env、token、data/、logs/）。
共享桌面数据：\`config set NEARSIDE_SHARED_HOST 1\` 后，桌面 App 关闭期间直接使用它的数据
（设置来自 App 写出的 handoff.env），然后运行 \`gateway install\`。
语言（zh-CN / en）：优先 PROMPT_LANGUAGE，其次桌面 App 的设置，最后按系统语言。
`
const modules = {
  entry: '../runtime/dist/src/server-entry.js',
  dataRoot: '../runtime/dist/src/config/data-root.js',
  config: '../runtime/dist/src/server/server-config.js',
  space: '../runtime/scripts/space-device.mjs',
}
const BIN = fileURLToPath(new URL('../bin/nearside-server.mjs', import.meta.url))
const TARGETS = {'linux-x64': 'linux-x64-gnu', 'darwin-arm64': 'darwin-arm64'}

const ARITY = {
  onboard: {'': [0]},
  doctor: {'': [0]},
  logs: {'': [0], '-f': [0], '--follow': [0]},
  gateway: Object.fromEntries(['run', 'install', 'uninstall', 'start', 'stop', 'restart', 'status'].map(name => [name, [0]])),
  config: {path: [0], list: [0], get: [1], set: [2], unset: [1]},
  space: {status: [0], create: [0, 1], invite: [0], remove: [1]},
}

export function parse(argv) {
  const args = [...argv]
  let home
  if (args[0] === '--home') {
    args.shift(); home = args.shift()
    if (!home || home.startsWith('-')) return undefined
  }
  const [command, sub = '', ...rest] = args
  if (command === undefined || command === '--help' || command === '-h' || command === 'help') return {command: 'help', home}
  const table = Object.hasOwn(ARITY, command) ? ARITY[command] : undefined
  if (!table || !Object.hasOwn(table, sub) || !table[sub].includes(rest.length)) return undefined
  return {command, sub, rest, home}
}

export async function main(argv, {
  environment = process.env,
  write = text => process.stdout.write(text),
  load = name => import(new URL(modules[name], import.meta.url)),
  createService = async options => (await import('./service.mjs')).createService(options),
  probe = async port => (await import('./service.mjs')).probePort(port),
  waitForPort = async port => (await import('./service.mjs')).waitForPort(port),
  runOnboard = async options => (await import('./onboard.mjs')).onboard(options),
  runDoctor = async options => (await import('./doctor.mjs')).doctor(options),
  platform = process.platform, arch = process.arch,
} = {}) {
  const parsed = parse(argv)
  // A mistyped command still answers in the named home's language.
  const home = resolveHome(parsed ? parsed.home : argv[0] === '--home' ? argv[1] : undefined, environment)
  const language = languageOf(home, environment, {platform})
  const t = translator(language)
  const help = language === 'zh-CN' ? HELP_ZH : HELP
  if (!parsed) { write(help); return 2 }
  if (parsed.command === 'help') { write(help); return 0 }
  const {command, sub, rest} = parsed
  const paths = homePaths(home)
  const target = TARGETS[`${platform}-${arch}`]
  const service = () => createService({platform, home, bin: BIN, shared: sharedHost(home, environment), t})

  if (command === 'config') {
    if (sub === 'path') { write(`${paths.env}\n`); return 0 }
    const values = readEnvFile(paths.env)
    if (sub === 'list') {
      for (const [key, value] of Object.entries(values)) write(`${key}=${mask(key, value)}\n`)
      return 0
    }
    const [key, value] = rest
    if (!validKey(key)) { write(t(`无效的键名：${key}\n`, `Invalid key name: ${key}\n`)); return 2 }
    if (sub === 'get') {
      if (!Object.hasOwn(values, key)) return 1
      write(`${mask(key, values[key])}\n`); return 0
    }
    if (sub === 'set' && !representable(value)) {
      write(t('值不能含换行或 NUL，也不能同时含 \' " ` 三种引号。\n', 'A value cannot contain a line break or NUL, or all three quotes \' " ` at once.\n'))
      return 2
    }
    ensureHome(home)
    try { updateEnvFile(paths.env, {[key]: sub === 'set' ? value : undefined}) }
    catch (error) { if (error?.name !== 'ServerConfigurationError') throw error; write(t(`${error.zh ?? error.message}。\n`, `${error.message}.\n`)); return 2 }
    // Answer in the language just chosen.
    const say = translator(languageOf(home, environment, {platform}))
    write(say(`已${sub === 'set' ? '设置' : '移除'} ${key}；运行 \`nearside-server gateway restart\` 生效。\n`,
      `${sub === 'set' ? 'Set' : 'Removed'} ${key}; run \`nearside-server gateway restart\` to apply.\n`))
    return 0
  }

  // Before composition mutates `environment`: a shared host's turn processes compose again from this, so a newer
  // handoff.env (or a removed value) takes effect on the next turn without restarting the service.
  const original = {...environment}
  const shared = sharedHost(home, environment)
  const composed = () => composeEnvironment(home, environment, {platform})
  /** Shared host: who holds the desktop's data root now. */
  const sharedState = async () => {
    const roots = await load('dataRoot')
    let root
    try { root = roots.resolveDataRoot(userHome(environment)).root } catch { return 'migration' }
    if (roots.ownerLockHeld(roots.sharedHostTurnPath(root))) return 'running'
    if (roots.ownerLockHeld(roots.desktopPresencePath(root))) return 'desktop'
    return 'idle'
  }
  const SHARED_STATE = {
    running: t('后台服务持有桌面数据（桌面 App 已关闭）', 'the background service holds the desktop data (desktop app closed)'),
    desktop: t('待机：桌面 App 正在使用数据', 'standby: the desktop app is using the data'),
    idle: t('无人持有（服务未运行，或正在接管）', 'held by nobody (service not running, or taking over)'),
    migration: t('数据迁移未完成，两边都不会启动', 'data migration unfinished; neither side will start')}
  const serviceLine = (manager, installed, state) => t(
    `服务：${installed ? `${manager.kind}，${state.running ? `运行中${state.pid ? `（pid ${state.pid}）` : ''}` : '已停止'}` : '未安装'}\n`,
    `Service: ${installed ? `${manager.kind}, ${state.running ? `running${state.pid ? ` (pid ${state.pid})` : ''}` : 'stopped'}` : 'not installed'}\n`)
  const unsupported = () => t('nearside-server gateway 仅支持 Linux x64 与 macOS arm64。\n', 'nearside-server gateway supports only Linux x64 and macOS arm64.\n')
  // Everything a configured home still needs before the gateway can start.
  const ensureToken = async env => {
    ensureHome(home)
    ensureDataDefaults(home, env)
    if (!existsSync(env.SERVER_TOKEN_FILE ?? '')) (await load('config')).initializeServerToken(env.SERVER_TOKEN_FILE ?? '')
  }
  const space = async (env, args) => {
    const config = await load('config')
    const {terminalSpace} = await load('space')
    return await terminalSpace(config.loadServerConfig(env), args, {environment: {...env, PROMPT_LANGUAGE: language}})
  }

  if (command === 'onboard') {
    return await runOnboard({
      home, environment, legacyEnvPath: join(userHome(environment), '.nova-remote', 'server.env'),
      service: target === undefined ? undefined : await service(), ensureToken, waitForPort, space,
    })
  }
  if (shared && (command === 'doctor' || command === 'space')) {
    if (command === 'space') {
      write(t('共享桌面数据模式下 Space 由桌面 App 管理：在桌面 App 的设置里操作。\n',
        'With shared desktop data the desktop app manages the Space: use its settings.\n'))
      return 2
    }
    const held = SHARED_STATE[await sharedState()]
    write(t(`共享桌面数据模式：${held}\n`, `Shared desktop data: ${held}\n`))
    const handoff = existsSync(paths.handoff) ? paths.handoff
      : t('缺少 handoff.env（在桌面 App 打开「退出后由后台服务接管」）', 'handoff.env is missing (in the desktop app, turn on taking over with the background service after quitting)')
    write(t(`交接配置：${handoff}\n`, `Handoff: ${handoff}\n`))
    return existsSync(paths.handoff) ? 0 : 1
  }
  if (command === 'doctor') {
    const config = await load('config')
    return await runDoctor({home, environment: composed(), service: await service(), probe, target, write, language,
      loadConfig: env => config.loadServerConfig(env)})
  }
  if (command === 'space') return await space(composed(), [sub, ...rest])

  if (command === 'gateway' && sub === 'run') {
    if (target === undefined) { write(unsupported()); return 2 }
    if (!existsSync(paths.env)) {
      write(t(`尚未配置：先运行 \`nearside-server onboard\`（将创建 ${paths.env}）。\n`, `Not set up yet: run \`nearside-server onboard\` first (it creates ${paths.env}).\n`))
      return 2
    }
    const env = composed()
    if (env.NEARSIDE_SHARED_HOST === '1' && env.NEARSIDE_SHARED_TURN !== '1' && !existsSync(paths.handoff)) {
      write(t(`共享桌面数据模式：还没有 ${paths.handoff}。在桌面 App 设置里打开「退出后由后台服务接管」后退出一次桌面即可生成。\n`,
        `Shared desktop data: ${paths.handoff} does not exist yet. In the desktop app's settings turn on taking over with the background service, then quit the app once.\n`))
    }
    ensureHome(home)
    await ensureToken(env)
    // One package carries each supported target's native resources (scripts/pack-server.mjs).
    env.CODEX_RESOURCES_PATH ??= fileURLToPath(new URL(`../resources/${target}`, import.meta.url))
    const spawnTurn = env.NEARSIDE_SHARED_HOST === '1' && env.NEARSIDE_SHARED_TURN !== '1'
      ? () => spawnProcess(process.execPath, [BIN, '--home', home, 'gateway', 'run'],
        {env: {...original, NEARSIDE_SHARED_TURN: '1'}, stdio: ['ignore', 'inherit', 'inherit']})
      : undefined
    return (await load('entry')).runServerEntry({environment: env, ...(spawnTurn ? {spawnTurn} : {})})
  }

  const manager = await service()
  if (manager === undefined) {
    write(t('当前平台不支持后台服务；用 `nearside-server gateway run` 前台运行。\n', 'No background service on this platform; run it in the foreground with `nearside-server gateway run`.\n'))
    return 2
  }
  if (command === 'logs') return manager.logs({follow: sub !== ''})
  if (sub === 'status') {
    const env = composed()
    const installed = manager.installed()
    const state = installed ? manager.state() : {running: false}
    if (shared) {
      const held = await sharedState()
      write(serviceLine(manager, installed, state))
      write(t(`数据：${SHARED_STATE[held]}\n`, `Data: ${SHARED_STATE[held]}\n`))
      if (installed) write(t(`单元：${manager.file}\n`, `Unit: ${manager.file}\n`))
      return state.running ? 0 : 1
    }
    const reachable = await probe(env.SERVER_PORT)
    write(serviceLine(manager, installed, state))
    write(t(`端口：127.0.0.1:${env.SERVER_PORT} ${reachable ? '可连接' : '无响应'}\n`, `Port: 127.0.0.1:${env.SERVER_PORT} ${reachable ? 'reachable' : 'not responding'}\n`))
    write(t(`配置：${paths.env}${existsSync(paths.env) ? '' : '（不存在，先运行 nearside-server onboard）'}\n`,
      `Config: ${paths.env}${existsSync(paths.env) ? '' : ' (missing; run nearside-server onboard first)'}\n`))
    if (installed) write(t(`单元：${manager.file}\n`, `Unit: ${manager.file}\n`))
    return reachable ? 0 : 1
  }
  if (sub === 'install') {
    if (target === undefined) { write(unsupported()); return 2 }
    if (!existsSync(paths.env)) { write(t('尚未配置：先运行 `nearside-server onboard`。\n', 'Not set up yet: run `nearside-server onboard` first.\n')); return 2 }
    await ensureToken(composed())
    if (!manager.install()) { write(t('✗ 安装失败。\n', '✗ Install failed.\n')); return 1 }
    write(t(`✓ 已安装并启动后台服务：${manager.file}\n`, `✓ Background service installed and started: ${manager.file}\n`))
    if (platform === 'linux') write(t('提示：若要登出后仍常驻，运行 `loginctl enable-linger`。\n', 'Tip: to keep it running after you log out, run `loginctl enable-linger`.\n'))
    return 0
  }
  if (!manager.installed()) {
    write(t('后台服务未安装：先运行 `nearside-server gateway install`。\n', 'The background service is not installed: run `nearside-server gateway install` first.\n'))
    return sub === 'uninstall' ? 0 : 2
  }
  const ok = manager[sub]()
  const done = {uninstall: t('已卸载', 'Uninstalled'), start: t('已启动', 'Started'), stop: t('已停止', 'Stopped'), restart: t('已重启', 'Restarted')}
  write(ok ? `✓ ${done[sub]}\n` : t(`✗ ${sub} 失败，运行 \`nearside-server logs\` 查看。\n`, `✗ ${sub} failed; see \`nearside-server logs\`.\n`))
  return ok ? 0 : 1
}
