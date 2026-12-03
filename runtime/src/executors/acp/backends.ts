import {isAbsolute, join} from 'node:path'
import {resolveWindowsAcpLaunch, verifyWindowsCodebuddyRecovery} from './windows-launch.js'

import type {AcpBackendId} from '../../config/coding-backends.js'
export type {AcpBackendId} from '../../config/coding-backends.js'

/** Launch facts for one ACP backend. Codex is not listed: it keeps the native app-server transport. */
export interface AcpBackendDefinition {
  readonly id: AcpBackendId | 'codex'
  readonly displayName: string
  readonly packageName: string
  /** Published launch-contract baseline, not a claim of live acceptance. */
  readonly packageVersion: string
  readonly command: string
  readonly perToolApproval: boolean
  /** ACP MCP injection is unverified or absent; any granted server refuses the run. */
  readonly mcpInjection: boolean
  readonly limitations: readonly string[]
}

const definitions: AcpBackendDefinition[] = [
  {id: 'opencode', displayName: 'OpenCode', packageName: 'opencode-ai', packageVersion: '1.19.0', command: 'opencode',
    perToolApproval: true, mcpInjection: true,
    limitations: ['Native configuration and negotiated session capabilities require live verification.']},
  {id: 'codebuddy', displayName: 'CodeBuddy', packageName: '@tencent-ai/codebuddy-code', packageVersion: '2.164.0', command: 'codebuddy',
    perToolApproval: true, mcpInjection: true,
    limitations: ['Full mode can still request confirmation for dangerous commands. Multitask is not enabled.']},
  {id: 'pi', displayName: 'Pi', packageName: 'pi-acp', packageVersion: '0.0.34', command: 'pi-acp',
    perToolApproval: false, mcpInjection: false,
    limitations: ['No per-tool approval; ask mode is unsupported.',
      'ACP MCP injection is unsupported; granted MCP servers are refused before session creation.',
      'Requires a separately installed Pi executable.',
      'pi-acp 0.0.34 needs the bundled patch-pi-acp.mjs compatibility patch to report native model errors.']},
  {id: 'deepseek', displayName: 'DeepSeek Harness', packageName: '@deepseek-ai/dsh', packageVersion: '0.2.0-rc.2', command: 'dsh',
    perToolApproval: true, mcpInjection: true,
    limitations: ['Resume and MCP exist in the matching published ACP package; transcript replay does not.',
      'Ask starts the stock profile read-only; permission replies control native escalation, not arbitrary custom profiles.']},
]

export const ACP_BACKENDS: readonly AcpBackendDefinition[] = Object.freeze(definitions.map(backend => Object.freeze({
  ...backend,
  limitations: Object.freeze(backend.limitations),
})))

export function acpBackend(id: AcpBackendId | 'codex'): AcpBackendDefinition {
  if(id==='codex')return {id:'codex',displayName:'Codex ACP',packageName:'@agentclientprotocol/codex-acp',packageVersion:'2.5.0',command:'codex-acp',perToolApproval:true,mcpInjection:true,limitations:['Orchestration adapter only; ordinary coding retains native app-server routing.']}
  const backend = ACP_BACKENDS.find(candidate => candidate.id === id)
  if (backend === undefined) throw new Error('Unknown ACP backend')
  return backend
}

const PLATFORM_ENV = [
  'HOME', 'PATH', 'USER', 'LOGNAME', 'SHELL', 'TMPDIR', 'TMP', 'TEMP', 'LANG', 'LC_ALL', 'LC_CTYPE',
  'TERM', 'COLORTERM', 'APPDATA', 'LOCALAPPDATA', 'USERPROFILE', 'HOMEDRIVE', 'HOMEPATH',
  'SYSTEMROOT', 'SystemRoot', 'WINDIR', 'COMSPEC', 'PATHEXT', 'Path',
  'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CACHE_HOME', 'XDG_RUNTIME_DIR',
  'HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'no_proxy',
  'SSL_CERT_FILE', 'SSL_CERT_DIR', 'NODE_EXTRA_CA_CERTS',
]

// No wildcard prefixes: provider keys belong only to the explicitly selected backend.
export const ACP_BACKEND_ENV: Readonly<Record<AcpBackendId | 'codex', readonly string[]>> = Object.freeze({
  codex: ['CODEX_PATH'],
  opencode: ['OPENCODE_CONFIG', 'OPENCODE_CONFIG_DIR'],
  codebuddy: ['CODEBUDDY_API_KEY', 'CODEBUDDY_BASE_URL'],
  pi: ['PI_CODING_AGENT_DIR', 'PI_ACP_ENABLE_EMBEDDED_CONTEXT'],
  deepseek: ['DSH_HOME', 'DEEPSEEK_API_KEY', 'DEEPSEEK_BASE_URL'],
})

export interface AcpLaunchInput {
  readonly backendId: AcpBackendId | 'codex'
  readonly cwd: string
  /** Already approved/discovered by the host; never a shell command or package spec. */
  readonly binaryPath?: string
  /** Native Pi executable behind its ACP adapter. */
  readonly parentExecutable?: string
  readonly permissionMode: 'ask' | 'full'
  readonly workerApproval?: boolean
  readonly env: NodeJS.ProcessEnv
}

function assertAbsolutePath(value: string, field: string): void {
  if (typeof value !== 'string' || !isAbsolute(value) || /[\x00-\x1f\x7f]/u.test(value)) {
    throw new Error(`${field} must be an absolute path without control characters`)
  }
}

/** Caller must spawn with shell:false and cwd:input.cwd, and own permission callbacks. */
export function resolveAcpLaunch(input: AcpLaunchInput, platform: NodeJS.Platform = process.platform): {command: string; args: readonly string[]; env: NodeJS.ProcessEnv} {
  const backend = acpBackend(input.backendId)
  if (input.permissionMode !== 'ask' && input.permissionMode !== 'full') throw new Error('Invalid permissionMode')
  assertAbsolutePath(input.cwd, 'cwd')
  if (input.binaryPath !== undefined) assertAbsolutePath(input.binaryPath, 'binaryPath')
  if (input.parentExecutable !== undefined) {
    assertAbsolutePath(input.parentExecutable, 'parentExecutable')
    if (backend.id !== 'pi') throw new Error('parentExecutable is only supported by the Pi adapter')
  }
  if (!backend.perToolApproval && input.permissionMode === 'ask') throw new Error('Pi does not support per-tool approval')
  const result: NodeJS.ProcessEnv = {}
  for (const name of [...PLATFORM_ENV, ...ACP_BACKEND_ENV[backend.id]]) {
    const value = input.env[name]
    if (value === undefined) continue
    if (typeof value !== 'string' || value.includes('\0')) throw new Error(`Invalid environment value for ${name}`)
    result[name] = value
  }
  result.PWD = input.cwd
  let args: readonly string[] = []
  switch (backend.id) {
    case 'codex':
      result.INITIAL_AGENT_MODE = 'read-only'
      result.CODEX_CONFIG = JSON.stringify({approval_policy:'on-request',sandbox_mode:'read-only',mcp_servers:{}})
      break
    case 'opencode':
      args = ['acp']
      result.OPENCODE_PERMISSION = JSON.stringify({'*': input.permissionMode === 'full' ? 'allow' : 'ask'})
      if(input.workerApproval){
        // V2 ACP owns a private server; this inline agent never edits global config.
        delete result.OPENCODE_PERMISSION
        delete result.OPENCODE_CONFIG
        delete result.OPENCODE_CONFIG_DIR
        result.OPENCODE_CONFIG_PROJECT_DISABLE='true'
        result.OPENCODE_CONFIG_CONTENT=JSON.stringify({default_agent:'orch-worker',agents:{'orch-worker':{mode:'primary',description:'Locally approved orchestration worker',permissions:[{action:'*',resource:'*',effect:'ask'},{action:'subagent',resource:'*',effect:'deny'}]}},permissions:[{action:'*',resource:'*',effect:'ask'}]})
      }
      break
    case 'codebuddy':
      args = ['--acp', ...(input.permissionMode === 'full' ? ['--dangerously-skip-permissions'] : ['--permission-mode', 'default'])]
      break
    case 'pi':
      if (input.parentExecutable !== undefined) result.PI_ACP_PI_COMMAND = input.parentExecutable
      break
    case 'deepseek':
      args = ['--profile', 'acp']
      result.DSH_PERMISSION_MODE = input.permissionMode === 'full' ? 'danger-full-access' : 'read-only'
      break
  }
  if (platform === 'win32') {
    if(backend.id==='codex')throw new Error('Codex ACP Windows launch is not verified')
    const launch = resolveWindowsAcpLaunch(backend, input.binaryPath, args, input.env)
    if (backend.id === 'codebuddy') verifyWindowsCodebuddyRecovery(launch.args[0] ?? '')
    // Pi's native RPC child also needs the standard npm prefix when it is absent from PATH.
    result.PATH = [input.env.PATH ?? input.env.Path ?? '', ...(input.env.APPDATA ? [join(input.env.APPDATA, 'npm')] : [])].filter(Boolean).join(';')
    delete result.Path
    return {...launch, env: result}
  }
  return {command: input.binaryPath ?? backend.command, args, env: result}
}
