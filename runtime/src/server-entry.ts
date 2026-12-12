import {ClientPairing} from './server/client-pairing.js'
import {SpaceAdmin} from './server/space-admin.js'
/** Headless production service. No Electron, parent-port, or stdin lifecycle dependency. */
import {fileURLToPath, pathToFileURL} from 'node:url'
import {readFileSync, renameSync, rmSync, writeFileSync} from 'node:fs'
import {parseEnv} from 'node:util'
import type {ChildProcess} from 'node:child_process'
import type {OwnerLock} from './config/data-root.js'
import type {buildProductionComposition} from './composition/production-composition.js'
import {renamedEnvironmentWarnings} from './config/config.js'
import {initializeServerToken, loadServerConfig, type ServerConfig} from './server/server-config.js'
import type {DesktopEntryOptions, DesktopStopEventSource} from './desktop/desktop-session.js'

type ProductionComposition = Awaited<ReturnType<typeof buildProductionComposition>>

export async function runServerEntry(options: {
  readonly environment?: NodeJS.ProcessEnv
  readonly stop?: AbortController
  readonly processEvents?: DesktopStopEventSource
  readonly construct?: DesktopEntryOptions['construct']
  readonly onDiagnostic?: (line: string) => void
  /** Live acceptance only: sees the default composition once it is built (scripts/live/inbox-proactive-live.mjs). */
  readonly onComposition?: (composition: ProductionComposition) => void
  /** Shared-root supervisor only: starts one runtime turn process (default: this entry with NEARSIDE_SHARED_TURN=1). */
  readonly spawnTurn?: () => ChildProcess
  /** Shared-root supervisor only: test seams for the desktop presence probe and its period. */
  readonly presenceHeld?: () => boolean
  readonly pollMs?: number
} = {}): Promise<0 | 2> {
  const onDiagnostic = options.onDiagnostic ?? (line => { process.stderr.write(`${line}\n`) })
  // Before the configuration check, so a stale name is reported even when it is the reason startup fails.
  for (const warning of renamedEnvironmentWarnings(options.environment ?? process.env)) onDiagnostic(warning)
  if (!overlayHandoff(options.environment ?? process.env)) {
    onDiagnostic('[runtime-diagnostic] handoff_unreadable')
    return 2
  }
  let config: ServerConfig
  try { config = loadServerConfig(options.environment) } catch {
    onDiagnostic('[runtime-diagnostic] configuration_required')
    return 2
  }
  const stop = options.stop ?? new AbortController()
  const events = options.processEvents ?? process
  const requestStop = (): void => stop.abort()
  events.once('SIGINT', requestStop)
  events.once('SIGTERM', requestStop)
  try {
    const sharedEnvironment = options.environment ?? process.env
    if (sharedEnvironment[SHARED_TURN_KEY] === '1') {
      return await runSharedTurn({environment: sharedEnvironment, token: config.token, stop, events, onDiagnostic,
        ...(options.construct === undefined ? {} : {construct: options.construct})})
    }
    if (sharedEnvironment.NEARSIDE_SHARED_HOST === '1') {
      return await runSharedSupervisor({environment: sharedEnvironment, stop, onDiagnostic,
        ...(options.spawnTurn === undefined ? {} : {spawnTurn: options.spawnTurn}),
        ...(options.presenceHeld === undefined ? {} : {presenceHeld: options.presenceHeld}),
        ...(options.pollMs === undefined ? {} : {pollMs: options.pollMs})})
    }
    let pairing: ClientPairing
    try { pairing = new ClientPairing(config.token, `${sharedEnvironment.SERVER_TOKEN_FILE}.devices.json`) } catch {
      onDiagnostic('[runtime-diagnostic] configuration_required')
      return 2
    }
    if (config.mediaMode === 'aoq_chat') {
      const {AoqChatServer, issueAoqCredential, aoqCredentialURL} = await import('./server/aoq-chat-server.js')
      const environment = options.environment ?? process.env
      const apiHost = environment.AOQ_API_HOST ?? ''
      try { aoqCredentialURL(apiHost) } catch {
        onDiagnostic('[runtime-diagnostic] aoq_api_host_required')
        return 2
      }
      const server = new AoqChatServer({token: config.token, pairing, port: config.port,
        ...(config.language === undefined ? {} : {language: config.language}),
        issueCredential: signal => issueAoqCredential(environment.DASHSCOPE_API_KEY ?? '', signal, apiHost)})
      try {
        if (stop.signal.aborted) return 0
        const readiness = await server.start()
        onDiagnostic(`[server-ready] ws://${readiness.host}:${readiness.port}/client/v1`)
        if (!stop.signal.aborted) await new Promise<void>(resolve => stop.signal.addEventListener('abort', () => resolve(), {once: true}))
        return 0
      } catch {
        onDiagnostic('[runtime-diagnostic] aoq_server_unavailable')
        return 2
      } finally { await server.close() }
    }
    // `nearside-server space` makes the Space and admits phones through this loopback endpoint.
    const spaceAdmin = new SpaceAdmin(config.token)
    pairing.routes.push(spaceAdmin)
    const {runDesktopEntry} = await import('./desktop/desktop-session.js')
    const {describeStartupError} = await import('./desktop/startup-error.js')
    const aoq = config.mediaMode === 'aoq_runtime'
    const environment = options.environment ?? process.env
    const aoqModule = aoq ? await import('./server/aoq-chat-server.js') : undefined
    const aoqProvider = aoq ? await import('./realtime/aoq.js') : undefined
    const link = aoqProvider === undefined ? undefined : new aoqProvider.AoqRuntimeLink()
    const apiHost = environment.AOQ_API_HOST ?? ''
    if (aoq) {
      try { aoqModule!.aoqCredentialURL(apiHost) } catch {
        onDiagnostic('[runtime-diagnostic] aoq_api_host_required'); return 2
      }
    }
    return await runDesktopEntry({
      token: config.token, stop, onDiagnostic, listenBeforeRealtime: aoq,
      // The failure code alone does not say which file or setting to fix; desktop prints the same redacted line.
      onStartupFailure: error => { onDiagnostic(`[runtime-startup-error] ${describeStartupError(error)}`) },
      announce: (_endpoint, readiness) => {
        onDiagnostic(`[server-ready] ws://${readiness.host}:${readiness.port}/client/v1`)
        return Promise.resolve()
      },
      construct: options.construct ?? (async ownership => {
        const {buildProductionComposition} = await import('./composition/production-composition.js')
        const {ClientServer} = await import('./server/client-server.js')
        const {thisDesktop} = await import('./personal-agent/space-logs.js')
        const {handleSpace} = await import('./desktop/space-control.js')
        const composition = await buildProductionComposition({
          token: config.token, stop, ownership, onDiagnostic, remote: true,
          environment: aoq ? {...environment, PIPELINE_MODE: 'integrated',
            INTEGRATED_PROVIDER: 'qwen',
            QWEN_REALTIME_MODEL: 'qwen-audio-3.0-realtime-plus',
            QWEN_REALTIME_VOICE: 'longanqian'} : environment,
          ...(link === undefined ? {} : {integratedProviders: {qwen: input => new aoqProvider!.AoqRealtimeAdapter({
            ...input.config, ...(input.language === undefined ? {} : {language: input.language}), link, onDiagnostic, idFactory: input.idFactory, now: input.now,
            executorApproval: input.executorApproval,
            ...(input.modules === undefined ? {} : {modules: input.modules}),
          })}}),
          createServer: (serverOptions, media) => link === undefined
            ? new ClientServer({...serverOptions, pairing, ...(media === undefined ? {} : {media}), port: config.port})
            : new aoqModule!.AoqChatServer({token: config.token, pairing, port: config.port, onDiagnostic,
                issueCredential: signal => aoqModule!.issueAoqCredential(environment.DASHSCOPE_API_KEY ?? '', signal, apiHost),
                runtime: {...serverOptions,
                  onProviderConnect: attachment => link.attach(attachment),
                  onProviderEvent: (id, event) => link.receive(id, event),
                  onProviderDisconnect: id => link.detach(id),
                },
              }),
        })
        const control = {space: (input: Readonly<Record<string, unknown>>) => composition.realtime.space(input),
          deviceNames: () => composition.realtime.spaceDeviceNames(), self: thisDesktop()}
        spaceAdmin.answer = params => handleSpace(control, params)
        options.onComposition?.(composition)
        return composition
      }),
    })
  } finally {
    for (const event of ['SIGINT', 'SIGTERM']) {
      if (events.off !== undefined) events.off(event, requestStop)
      else events.removeListener?.(event, requestStop)
    }
  }
}

export const SHARED_TURN_KEY = 'NEARSIDE_SHARED_TURN'

/**
 * A shared-root turn starts from the settings the desktop last handed over (handoff.env), read fresh each turn, under
 * whatever its own environment sets. The desktop-registered service has nothing else; nearside-server has already
 * composed the same file, so this changes nothing there. An empty value is one the desktop cleared on purpose.
 */
function overlayHandoff(environment: NodeJS.ProcessEnv): boolean {
  const file = environment.NEARSIDE_HANDOFF_FILE
  if (environment[SHARED_TURN_KEY] !== '1' || !file) return true
  let values: Record<string, string>
  // Gone since the supervisor looked (the handoff was turned off) or unreadable: never start on fallback settings
  // (another Space, other data paths).
  try { values = {...parseEnv(readFileSync(file, 'utf8'))} as Record<string, string> } catch { return false }
  for (const [key, value] of Object.entries(values)) environment[key] ??= value
  return true
}
let turnFence: OwnerLock | null = null
/** A turn that ignores SIGTERM past this is killed; the plist's ExitTimeOut (45 s) leaves room for it. */
const TURN_KILL_AFTER_MS = 40_000

/**
 * `NEARSIDE_SHARED_HOST=1`: run on the desktop's own data root (runtime defaults, the desktop's exported settings)
 * whenever the desktop app is closed, and hand the root back when it opens. This supervisor never opens the data:
 * each turn is its own process, so nothing it wrote can still be in flight once it has exited. No phone endpoint:
 * phones reach this device through the Space, the same as when the desktop runs it.
 */
async function runSharedSupervisor({environment, stop, onDiagnostic, spawnTurn, presenceHeld, pollMs}: {
  readonly environment: NodeJS.ProcessEnv
  readonly stop: AbortController
  readonly onDiagnostic: (line: string) => void
  readonly spawnTurn?: () => ChildProcess
  readonly presenceHeld?: () => boolean
  readonly pollMs?: number
}): Promise<0 | 2> {
  const {homedir} = await import('node:os')
  const {spawn} = await import('node:child_process')
  const {desktopPresencePath, environmentHome, ownerLockHeld, resolveDataRoot} = await import('./config/data-root.js')
  const {HANDOFF_STOP_REASON, runSharedHost} = await import('./server/shared-host.js')
  const home = environmentHome(environment) ?? homedir()
  let held = presenceHeld
  if (held === undefined) {
    try { resolveDataRoot(home) } catch {
      onDiagnostic('[runtime-diagnostic] data_root_migration_pending'); return 2
    }
    // Resolved on every probe: `nearside migrate-data` may move the root while this host is on standby.
    held = () => {
      try { return ownerLockHeld(desktopPresencePath(resolveDataRoot(home).root)) } catch { return true }
    }
  }
  // The desktop deletes its handoff when the user turns the handoff off: no handoff, no takeover.
  const handoffFile = environment.NEARSIDE_HANDOFF_FILE
  if (handoffFile) {
    const {existsSync} = await import('node:fs')
    const presence = held
    held = () => presence() || !existsSync(handoffFile)
  }
  const start = spawnTurn ?? (() => spawn(process.execPath, [fileURLToPath(import.meta.url)],
    {env: {...environment, [SHARED_TURN_KEY]: '1'}, stdio: ['ignore', 'inherit', 'inherit']}))
  // Next to the handoff: what the desktop's settings page shows as the last background run.
  const nodePath = await import('node:path')
  const statePath = handoffFile ? nodePath.join(nodePath.dirname(handoffFile), 'background-state.json') : undefined
  let runningSince: string | undefined
  const onState = (next: 'standby' | 'running'): void => {
    if (statePath === undefined) return
    const now = new Date().toISOString()
    let last: unknown = null
    try { last = (JSON.parse(readFileSync(statePath, 'utf8')) as {last_run?: unknown}).last_run ?? null } catch { /* first run */ }
    // A run counts from a turn process that actually started, never from a retry that only backed off.
    if (next === 'standby' && runningSince !== undefined) { last = {from: runningSince, to: now}; runningSince = undefined }
    // Written aside and renamed, so the desktop reading it never sees half a file.
    const temporary = `${statePath}.${process.pid}.tmp`
    try { writeFileSync(temporary, JSON.stringify({state: next, since: now, last_run: last}), {mode: 0o600}); renameSync(temporary, statePath) }
    catch { rmSync(temporary, {force: true}) /* display only */ }
  }
  return await runSharedHost({stop, onDiagnostic, onState, presenceHeld: held, ...(pollMs === undefined ? {} : {pollMs}),
    runOnce: turn => new Promise<number>(resolve => {
      let child: ChildProcess
      try { child = start() } catch { resolve(2); return }
      child.once('spawn', () => { runningSince ??= new Date().toISOString() })
      let killer: NodeJS.Timeout | undefined
      // SIGUSR2 tells the turn the desktop is taking over (its interrupted Builds are resumed there); SIGTERM is a plain stop.
      const drain = (): void => {
        child.kill(turn.signal.reason === HANDOFF_STOP_REASON ? 'SIGUSR2' : 'SIGTERM')
        killer = setTimeout(() => { onDiagnostic('[shared-host] turn did not drain in time; killing'); child.kill('SIGKILL') }, TURN_KILL_AFTER_MS)
      }
      if (turn.signal.aborted) drain()
      else turn.signal.addEventListener('abort', drain, {once: true})
      let settled = false
      const finish = (code: number): void => {
        if (settled) return
        settled = true
        clearTimeout(killer)
        turn.signal.removeEventListener('abort', drain)
        resolve(code)
      }
      // A process that never started emits error (then close, but no exit).
      child.once('error', () => finish(2))
      child.once('exit', code => finish(code ?? 2))
    }),
  })
}

/**
 * One runtime turn on the shared root, in its own process. The turn lock is taken before anything opens and is held
 * until the process exits; a desktop already present wins and the turn steps aside with exit 0.
 */
async function runSharedTurn({environment, token, stop, events, onDiagnostic, construct}: {
  readonly environment: NodeJS.ProcessEnv
  readonly token: string
  readonly stop: AbortController
  readonly events: DesktopStopEventSource
  readonly onDiagnostic: (line: string) => void
  readonly construct?: DesktopEntryOptions['construct']
}): Promise<0 | 2> {
  const {homedir} = await import('node:os')
  const {desktopPresencePath, environmentHome, holdOwnerLock, ownerLockHeld, resolveDataRoot, sharedHostTurnPath} = await import('./config/data-root.js')
  let root: string
  try { root = resolveDataRoot(environmentHome(environment) ?? homedir()).root } catch {
    onDiagnostic('[runtime-diagnostic] data_root_migration_pending'); return 2
  }
  // Module scope keeps it from being collected (which would close it) while the turn runs. Released only by process
  // exit, after the last write; the step-aside path releases it before anything opened.
  turnFence ??= holdOwnerLock(sharedHostTurnPath(root))
  if (turnFence === null) { onDiagnostic('[runtime-diagnostic] shared_turn_locked'); return 2 }
  if (ownerLockHeld(desktopPresencePath(root))) { turnFence.release(); turnFence = null; return 0 }
  // Only the supervisor knows why this turn stops: SIGUSR2 for a desktop takeover, SIGTERM for anything else.
  const {setHandoffProbe, setHandoffSide} = await import('./personal-agent/handoff-resume.js')
  setHandoffSide('background')
  let handoff = false
  setHandoffProbe(() => handoff)
  events.once('SIGUSR2', () => { handoff = true; stop.abort() })
  // 17 §5: the credentials key and snapshot the desktop handed over; nothing this turn starts inherits the key.
  const {CREDENTIALS_KEY_ENV, credentialsKeyFromEnvironment, installDesktopCredentials} = await import('./desktop/space-credentials.js')
  const credentialsKey = credentialsKeyFromEnvironment(environment)
  delete environment[CREDENTIALS_KEY_ENV]
  // Next to the handoff.env the desktop wrote it with (the token file may live elsewhere).
  const handoffDirectory = environment.NEARSIDE_HANDOFF_FILE ?? environment.SERVER_TOKEN_FILE
  if (credentialsKey !== undefined && handoffDirectory) {
    const path = await import('node:path')
    const {handoffCredentials} = await import('./server/handoff-credentials.js')
    const credentials = handoffCredentials(path.dirname(handoffDirectory), credentialsKey)
    if (credentials !== null) installDesktopCredentials(credentials)
  }
  const {runDesktopEntry} = await import('./desktop/desktop-session.js')
  const {describeStartupError} = await import('./desktop/startup-error.js')
  return await runDesktopEntry({
    token, stop, onDiagnostic,
    onStartupFailure: error => { onDiagnostic(`[runtime-startup-error] ${describeStartupError(error)}`) },
    announce: () => { onDiagnostic('[server-ready] shared desktop data root'); return Promise.resolve() },
    construct: construct ?? (async ownership => {
      const {buildProductionComposition} = await import('./composition/production-composition.js')
      return await buildProductionComposition({token, stop, ownership, onDiagnostic, headless: true, environment})
    }),
  })
}

if (process.argv[1] !== undefined && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.argv[2] === 'token-init') {
    try {
      initializeServerToken(process.env.SERVER_TOKEN_FILE ?? '')
      process.stderr.write('[server-token] initialized local credential file\n')
    } catch {
      process.stderr.write('[runtime-diagnostic] token_initialization_failed\n')
      process.exitCode = 2
    }
  } else if (process.argv.length > 2) {
    process.stderr.write('Usage: server-entry.js [token-init]\n')
    process.exitCode = 2
  } else {
    process.exitCode = await runServerEntry()
    // A turn process may keep native handles after its owners drained; its exit is what releases the turn lock.
    if (process.env[SHARED_TURN_KEY] === '1') process.exit(process.exitCode)
  }
}
