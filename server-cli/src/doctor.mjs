/** `nearside-server doctor`: each check says what is wrong and the command that fixes it. */
import {existsSync, statSync} from 'node:fs'
import {homePaths, missingKeys, pipelineOf, PIPELINES} from './home.mjs'

const mode = path => statSync(path).mode & 0o777

export async function doctor({home, environment, service, probe, loadConfig, write, nodeVersion = process.versions.node, target}) {
  const results = []
  const check = (ok, text, fix) => results.push({ok, text, fix})
  const paths = homePaths(home)
  const [major, minor] = nodeVersion.split('.').map(Number)
  check(major > 22 || (major === 22 && minor >= 14), `Node.js ${nodeVersion}`, '需要 Node.js 22.14 或更高版本')
  check(target !== undefined, '平台受支持', '仅支持 Linux x64 与 macOS Apple silicon')
  check(existsSync(home) && mode(home) === 0o700, `家目录 ${home}`, 'nearside-server onboard')
  check(existsSync(paths.env) && mode(paths.env) === 0o600, `配置文件 ${paths.env}`,
    existsSync(paths.env) ? `chmod 600 ${paths.env}` : 'nearside-server onboard')
  let config
  try { config = loadConfig(environment); check(true, `凭据与端口（${config.port}）`) }
  catch (error) { check(false, `凭据与端口：${error.message}`, 'nearside-server onboard') }
  const pipeline = pipelineOf(environment)
  const missing = missingKeys(environment)
  if (pipeline === undefined) check(false, '语音管线不受无界面服务支持', 'nearside-server onboard 重新选择管线')
  else check(missing.length === 0, `语音管线：${PIPELINES[pipeline].label}${missing.length ? `，缺少 ${missing.join('、')}` : ''}`,
    missing.map(key => `nearside-server config set ${key} …`).join('；'))
  if (service === undefined) check(false, '后台服务', '当前平台不支持系统服务；用 nearside-server gateway run 前台运行')
  else {
    const installed = service.installed()
    check(installed, `后台服务（${service.kind}）已安装`, 'nearside-server gateway install')
    if (installed) {
      const state = service.state()
      check(state.running, `后台服务运行中${state.pid ? `（pid ${state.pid}）` : ''}`, 'nearside-server gateway start；看日志：nearside-server logs')
    }
  }
  if (config) check(await probe(config.port), `端口 127.0.0.1:${config.port} 可连接`, 'nearside-server gateway status / nearside-server logs')
  // Informational: `space create HUB_URL` can name the hub instead.
  check(true, `同步服务器：${environment.NOVA_HUB_URL || '未设置（space create 时需给出地址）'}`)
  for (const {ok, text, fix} of results) write(`${ok ? '✓' : '✗'} ${text}${!ok && fix ? `\n    → ${fix}` : ''}\n`)
  return results.every(result => result.ok) ? 0 : 1
}
