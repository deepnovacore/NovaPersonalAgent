/** `nearside-server doctor`: each check says what is wrong and the command that fixes it. */
import {existsSync, statSync} from 'node:fs'
import {homePaths, missingKeys, pipelineOf, PIPELINES} from './home.mjs'
import {systemLanguage, translator} from './i18n.mjs'

const mode = path => statSync(path).mode & 0o777

export async function doctor({home, environment, service, probe, loadConfig, write, nodeVersion = process.versions.node, target,
  language = systemLanguage(environment)}) {
  const t = translator(language)
  const results = []
  const check = (ok, text, fix) => results.push({ok, text, fix})
  const paths = homePaths(home)
  const [major, minor] = nodeVersion.split('.').map(Number)
  check(major > 22 || (major === 22 && minor >= 14), `Node.js ${nodeVersion}`, t('需要 Node.js 22.14 或更高版本', 'Node.js 22.14 or newer is required'))
  check(target !== undefined, t('平台受支持', 'Supported platform'), t('仅支持 Linux x64 与 macOS Apple silicon', 'Only Linux x64 and macOS on Apple silicon are supported'))
  check(existsSync(home) && mode(home) === 0o700, t(`家目录 ${home}`, `Home directory ${home}`), 'nearside-server onboard')
  check(existsSync(paths.env) && mode(paths.env) === 0o600, t(`配置文件 ${paths.env}`, `Config file ${paths.env}`),
    existsSync(paths.env) ? `chmod 600 ${paths.env}` : 'nearside-server onboard')
  let config
  try { config = loadConfig(environment); check(true, t(`凭据与端口（${config.port}）`, `Credential and port (${config.port})`)) }
  catch (error) { check(false, t(`凭据与端口：${error.message}`, `Credential and port: ${error.message}`), 'nearside-server onboard') }
  const pipeline = pipelineOf(environment)
  const missing = missingKeys(environment)
  if (pipeline === undefined) check(false, t('语音管线不受无界面服务支持', 'This voice pipeline is not supported by the headless server'),
    t('nearside-server onboard 重新选择管线', 'choose another with nearside-server onboard'))
  else {
    const label = t(...PIPELINES[pipeline].label)
    check(missing.length === 0,
      t(`语音管线：${label}${missing.length ? `，缺少 ${missing.join('、')}` : ''}`, `Voice pipeline: ${label}${missing.length ? `, missing ${missing.join(', ')}` : ''}`),
      missing.map(key => `nearside-server config set ${key} …`).join(t('；', '; ')))
  }
  if (service === undefined) check(false, t('后台服务', 'Background service'),
    t('当前平台不支持系统服务；用 nearside-server gateway run 前台运行', 'No system service on this platform; run nearside-server gateway run in the foreground'))
  else {
    const installed = service.installed()
    check(installed, t(`后台服务（${service.kind}）已安装`, `Background service (${service.kind}) installed`), 'nearside-server gateway install')
    if (installed) {
      const state = service.state()
      check(state.running, t(`后台服务运行中${state.pid ? `（pid ${state.pid}）` : ''}`, `Background service running${state.pid ? ` (pid ${state.pid})` : ''}`),
        t('nearside-server gateway start；看日志：nearside-server logs', 'nearside-server gateway start; logs: nearside-server logs'))
    }
  }
  if (config) check(await probe(config.port), t(`端口 127.0.0.1:${config.port} 可连接`, `Port 127.0.0.1:${config.port} reachable`), 'nearside-server gateway status / nearside-server logs')
  // Informational: `space create HUB_URL` can name the hub instead.
  check(true, t(`同步服务器：${environment.NOVA_HUB_URL || '未设置（space create 时需给出地址）'}`,
    `Sync server: ${environment.NOVA_HUB_URL || 'not set (give the address to space create)'}`))
  for (const {ok, text, fix} of results) write(`${ok ? '✓' : '✗'} ${text}${!ok && fix ? `\n    → ${fix}` : ''}\n`)
  return results.every(result => result.ok) ? 0 : 1
}
