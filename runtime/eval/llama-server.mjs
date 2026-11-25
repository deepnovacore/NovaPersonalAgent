// Starts a private llama-server for an evaluation run: loopback, random port, bearer key passed by file.
import {spawn} from 'node:child_process'
import {randomBytes} from 'node:crypto'
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {createServer} from 'node:net'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {setTimeout as delay} from 'node:timers/promises'

export function option(name, fallback) {
  const index = process.argv.indexOf(`--${name}`)
  return index > 0 ? process.argv[index + 1] : fallback
}

async function freePort() {
  const server = createServer()
  await new Promise((done, fail) => { server.once('error', fail); server.listen(0, '127.0.0.1', done) })
  const {port} = server.address()
  await new Promise(done => server.close(done))
  return port
}

export async function startLlamaServer({binary, gguf, mmproj, ctx = '16384', label = 'local'}) {
  const port = await freePort()
  const apiKey = randomBytes(24).toString('hex')
  const keys = mkdtempSync(join(tmpdir(), 'nova-eval-key-'))
  writeFileSync(join(keys, 'key'), `${apiKey}\n`, {mode: 0o600})
  const args = ['--model', gguf, '--host', '127.0.0.1', '--port', String(port), '--api-key-file', join(keys, 'key'),
    '--alias', label, '--jinja', '--ctx-size', String(ctx), '--n-gpu-layers', '999', '--parallel', '1', '--no-webui']
  if (mmproj) args.push('--mmproj', mmproj)
  const child = spawn(binary, args, {stdio: ['ignore', 'ignore', 'pipe']})
  let log = ''
  child.stderr.on('data', chunk => { log = (log + chunk).slice(-4000) })
  let failed = null
  child.on('error', error => { failed = error })
  const stop = () => { child.kill('SIGTERM'); rmSync(keys, {recursive: true, force: true}) }
  const deadline = Date.now() + 300_000
  while (Date.now() < deadline) {
    if (failed) { stop(); throw failed }
    if (child.exitCode !== null || child.signalCode !== null) { stop(); throw new Error(`llama-server exited:\n${log}`) }
    try { if ((await fetch(`http://127.0.0.1:${port}/health`)).ok) return {baseUrl: `http://127.0.0.1:${port}/v1`, apiKey, model: label, stop} } catch { /* loading */ }
    await delay(250)
  }
  stop()
  throw new Error('llama-server did not become ready')
}

/** The endpoint named on the command line: a spawned llama-server or an existing OpenAI-compatible URL. */
export async function endpointFromArguments() {
  const endpoint = option('gguf')
    ? await startLlamaServer({binary: option('llama-server'), gguf: option('gguf'), mmproj: option('mmproj'), ctx: option('ctx', '16384'), label: option('label', 'local')})
    : {baseUrl: option('base-url'), apiKey: option('api-key'), model: option('model'), stop: () => {}}
  if (!endpoint.baseUrl || !endpoint.model) {
    console.error('usage: (--llama-server BIN --gguf FILE [--mmproj FILE] [--ctx N] | --base-url URL --model NAME) [--label NAME]')
    process.exit(2)
  }
  return endpoint
}
