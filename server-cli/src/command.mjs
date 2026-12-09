import {spawn as spawnProcess} from 'node:child_process'
import {existsSync} from 'node:fs'
import {join} from 'node:path'
import {fileURLToPath} from 'node:url'
import {
  composeEnvironment, ensureDataDefaults, ensureHome, homePaths, mask, readEnvFile, representable, resolveHome, sharedHost, updateEnvFile, userHome, validKey,
} from './home.mjs'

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
  if (!parsed) { write(HELP); return 2 }
  if (parsed.command === 'help') { write(HELP); return 0 }
  const {command, sub, rest} = parsed
  const home = resolveHome(parsed.home, environment)
  const paths = homePaths(home)
  const target = TARGETS[`${platform}-${arch}`]
  const service = () => createService({platform, home, bin: BIN, shared: sharedHost(home, environment)})

  if (command === 'config') {
    if (sub === 'path') { write(`${paths.env}\n`); return 0 }
    const values = readEnvFile(paths.env)
    if (sub === 'list') {
      for (const [key, value] of Object.entries(values)) write(`${key}=${mask(key, value)}\n`)
      return 0
    }
    const [key, value] = rest
    if (!validKey(key)) { write(`无效的键名：${key}\n`); return 2 }
    if (sub === 'get') {
      if (!Object.hasOwn(values, key)) return 1
      write(`${mask(key, values[key])}\n`); return 0
    }
    if (sub === 'set' && !representable(value)) { write('值不能含换行或 NUL，也不能同时含 \' " ` 三种引号。\n'); return 2 }
    ensureHome(home)
    try { updateEnvFile(paths.env, {[key]: sub === 'set' ? value : undefined}) }
    catch (error) { if (error?.name !== 'ServerConfigurationError') throw error; write(`${error.message}。\n`); return 2 }
    write(`已${sub === 'set' ? '设置' : '移除'} ${key}；运行 \`nearside-server gateway restart\` 生效。\n`)
    return 0
  }

  // Before composition mutates `environment`: a shared host's turn processes compose again from this, so a newer
  // handoff.env (or a removed value) takes effect on the next turn without restarting the service.
  const original = {...environment}
  const shared = sharedHost(home, environment)
  const composed = () => composeEnvironment(home, environment)
  /** Shared host: who holds the desktop's data root now. */
  const sharedState = async () => {
    const roots = await load('dataRoot')
    let root
    try { root = roots.resolveDataRoot(userHome(environment)).root } catch { return 'migration' }
    if (roots.ownerLockHeld(roots.sharedHostTurnPath(root))) return 'running'
    if (roots.ownerLockHeld(roots.desktopPresencePath(root))) return 'desktop'
    return 'idle'
  }
  const SHARED_STATE = {running: '后台服务持有桌面数据（桌面 App 已关闭）', desktop: '待机：桌面 App 正在使用数据',
    idle: '无人持有（服务未运行，或正在接管）', migration: '数据迁移未完成，两边都不会启动'}
  // Everything a configured home still needs before the gateway can start.
  const ensureToken = async env => {
    ensureHome(home)
    ensureDataDefaults(home, env)
    if (!existsSync(env.SERVER_TOKEN_FILE ?? '')) (await load('config')).initializeServerToken(env.SERVER_TOKEN_FILE ?? '')
  }
  const space = async (env, args) => {
    const config = await load('config')
    const {terminalSpace} = await load('space')
    return await terminalSpace(config.loadServerConfig(env), args, {environment: env})
  }

  if (command === 'onboard') {
    return await runOnboard({
      home, environment, legacyEnvPath: join(userHome(environment), '.nova-remote', 'server.env'),
      service: target === undefined ? undefined : await service(), ensureToken, waitForPort, space,
    })
  }
  if (shared && (command === 'doctor' || command === 'space')) {
    if (command === 'space') { write('共享桌面数据模式下 Space 由桌面 App 管理：在桌面 App 的设置里操作。\n'); return 2 }
    write(`共享桌面数据模式：${SHARED_STATE[await sharedState()]}\n`)
    write(`交接配置：${existsSync(paths.handoff) ? paths.handoff : '缺少 handoff.env（在桌面 App 打开「退出后由后台服务接管」）'}\n`)
    return existsSync(paths.handoff) ? 0 : 1
  }
  if (command === 'doctor') {
    const config = await load('config')
    return await runDoctor({home, environment: composed(), service: await service(), probe, target, write,
      loadConfig: env => config.loadServerConfig(env)})
  }
  if (command === 'space') return await space(composed(), [sub, ...rest])

  if (command === 'gateway' && sub === 'run') {
    if (target === undefined) { write('nearside-server gateway 仅支持 Linux x64 与 macOS arm64。\n'); return 2 }
    if (!existsSync(paths.env)) { write(`尚未配置：先运行 \`nearside-server onboard\`（将创建 ${paths.env}）。\n`); return 2 }
    const env = composed()
    if (env.NEARSIDE_SHARED_HOST === '1' && env.NEARSIDE_SHARED_TURN !== '1' && !existsSync(paths.handoff)) {
      write(`共享桌面数据模式：还没有 ${paths.handoff}。在桌面 App 设置里打开「退出后由后台服务接管」后退出一次桌面即可生成。\n`)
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
  if (manager === undefined) { write('当前平台不支持后台服务；用 `nearside-server gateway run` 前台运行。\n'); return 2 }
  if (command === 'logs') return manager.logs({follow: sub !== ''})
  if (sub === 'status') {
    const env = composed()
    const installed = manager.installed()
    const state = installed ? manager.state() : {running: false}
    if (shared) {
      const held = await sharedState()
      write(`服务：${installed ? `${manager.kind}，${state.running ? `运行中${state.pid ? `（pid ${state.pid}）` : ''}` : '已停止'}` : '未安装'}\n`)
      write(`数据：${SHARED_STATE[held]}\n`)
      if (installed) write(`单元：${manager.file}\n`)
      return state.running ? 0 : 1
    }
    const reachable = await probe(env.SERVER_PORT)
    write(`服务：${installed ? `${manager.kind}，${state.running ? `运行中${state.pid ? `（pid ${state.pid}）` : ''}` : '已停止'}` : '未安装'}\n`)
    write(`端口：127.0.0.1:${env.SERVER_PORT} ${reachable ? '可连接' : '无响应'}\n`)
    write(`配置：${paths.env}${existsSync(paths.env) ? '' : '（不存在，先运行 nearside-server onboard）'}\n`)
    if (installed) write(`单元：${manager.file}\n`)
    return reachable ? 0 : 1
  }
  if (sub === 'install') {
    if (target === undefined) { write('nearside-server gateway 仅支持 Linux x64 与 macOS arm64。\n'); return 2 }
    if (!existsSync(paths.env)) { write('尚未配置：先运行 `nearside-server onboard`。\n'); return 2 }
    await ensureToken(composed())
    if (!manager.install()) { write('✗ 安装失败。\n'); return 1 }
    write(`✓ 已安装并启动后台服务：${manager.file}\n`)
    if (platform === 'linux') write('提示：若要登出后仍常驻，运行 `loginctl enable-linger`。\n')
    return 0
  }
  if (!manager.installed()) { write('后台服务未安装：先运行 `nearside-server gateway install`。\n'); return sub === 'uninstall' ? 0 : 2 }
  const ok = manager[sub]()
  write(ok ? `✓ ${{uninstall: '已卸载', start: '已启动', stop: '已停止', restart: '已重启'}[sub]}\n` : `✗ ${sub} 失败，运行 \`nearside-server logs\` 查看。\n`)
  return ok ? 0 : 1
}
