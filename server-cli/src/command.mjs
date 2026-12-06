import {fileURLToPath} from 'node:url'
const HELP = `Usage: novapersonal-server [--env-file PATH] [start|token-init|space ...|--help]

  start                    Run the headless service in the foreground
  token-init               Create the configured private host credential file
  space status             Show this host's Space and its devices
  space create [HUB_URL]   Turn on sync on a hub (default NOVA_HUB_URL); shows the recovery code once
  space invite             Show a join QR for a phone and admit it after the six digits match
  space remove DEVICE      Remove a device from the Space

The space commands talk to the running service.

Requires SERVER_PORT and SERVER_TOKEN_FILE.
Configure model credentials and workspace in the environment or --env-file.
`
const modules = {
  entry: '../runtime/dist/src/server-entry.js',
  config: '../runtime/dist/src/server/server-config.js',
  space: '../runtime/scripts/space-device.mjs',
}

export async function main(argv, {
  environment = process.env,
  write = text => process.stdout.write(text),
  loadEnvFile = path => process.loadEnvFile(path),
  load = name => import(new URL(modules[name], import.meta.url)),
} = {}) {
  const args = [...argv]
  let envFile
  if (args[0] === '--env-file') {
    args.shift()
    envFile = args.shift()
    if (!envFile || envFile.startsWith('-')) { write(HELP); return 2 }
  }
  const command = args.shift() ?? 'start'
  if (command === '--help' && args.length === 0) { write(HELP); return 0 }
  const arity = {status: [0], create: [0, 1], invite: [0], remove: [1]}
  const valid = command === 'space'
    ? Object.hasOwn(arity, args[0] ?? '') && arity[args[0]].includes(args.length - 1)
    : ['start', 'token-init'].includes(command) && args.length === 0
  if (!valid) { write(HELP); return 2 }
  if (envFile) loadEnvFile(envFile)
  if (command === 'start') {
    // One package carries each supported target's native resources (scripts/pack-server.mjs).
    const target = {'linux-x64': 'linux-x64-gnu', 'darwin-arm64': 'darwin-arm64'}[`${process.platform}-${process.arch}`]
    if (target === undefined) { write('nova-personal-agent-server supports Linux x64 and macOS arm64.\n'); return 2 }
    environment.CODEX_RESOURCES_PATH ??= fileURLToPath(new URL(`../resources/${target}`, import.meta.url))
    return (await load('entry')).runServerEntry({environment})
  }
  const config = await load('config')
  if (command === 'token-init') {
    config.initializeServerToken(environment.SERVER_TOKEN_FILE ?? '')
    write('[server-token] initialized local credential file\n')
    return 0
  }
  const {terminalSpace} = await load('space')
  return await terminalSpace(config.loadServerConfig(environment), args, {environment})
}
