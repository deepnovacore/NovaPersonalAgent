#!/usr/bin/env node
// Multi-step evaluation of a local model driving only the Build tools (file_read, file_write, file_edit,
// shell_execute, finish_build) through the runtime's real local tool executor, in throwaway projects.
// Model-written commands run in a macOS sandbox confined to the project (sandbox.mjs). Build the runtime in
// an isolated output directory and pass it with --dist.
//
//   node runtime/eval/local-agent/run.mjs --llama-server <bin> --gguf <model.gguf> --label qwen3.5-4b --repeat 2 --out report.json
//
// Options: --max-steps N (default 20), --only id,id, --thinking default|off.
import {mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {dirname, join} from 'node:path'
import {endpointFromArguments, option} from '../llama-server.mjs'
import {dist} from '../runtime-dist.mjs'
import {requireSandbox, sandboxedCommand} from './sandbox.mjs'
import {TASKS} from './tasks.mjs'

requireSandbox()
const {LOCAL_TOOLS, executeLocalTool, isLocalTool, localPathEscapesProject} = await import(`${dist}/personal-agent/local-tools.js`)
const {workbenchInstructions} = await import(`${dist}/personal-agent/workbench-instructions.js`)
const {selfHostedToolParameters} = await import(`${dist}/realtime/cascaded/self-hosted-tool-schema.js`)

const FINISH = {name: 'finish_build', description: 'End this Build conversation after the confirmed work and verification are complete. Provide the final user-facing summary.',
  parameters: {type: 'object', properties: {summary: {type: 'string', minLength: 1}}, required: ['summary'], additionalProperties: false}}
const tools = [...LOCAL_TOOLS, FINISH].map(tool => ({type: 'function', function: {...tool, parameters: selfHostedToolParameters(tool.parameters)}}))
const maxSteps = Number(option('max-steps', '20'))
const thinking = option('thinking', 'default')
const RESULT_CHARS = 8000

function seed(task) {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), `nova-agent-${task.id}-`)))
  for (const [file, content] of Object.entries(task.files)) {
    mkdirSync(dirname(join(dir, file)), {recursive: true})
    writeFileSync(join(dir, file), content)
  }
  return dir
}

async function complete(endpoint, messages) {
  const body = {model: endpoint.model, messages, tools, parallel_tool_calls: false, max_tokens: 4096, stream: false}
  if (thinking === 'off') body.chat_template_kwargs = {enable_thinking: false}
  const response = await fetch(`${endpoint.baseUrl}/chat/completions`, {method: 'POST', signal: AbortSignal.timeout(600_000),
    headers: {'content-type': 'application/json', ...(endpoint.apiKey ? {authorization: `Bearer ${endpoint.apiKey}`} : {})}, body: JSON.stringify(body)})
  const result = await response.json()
  if (!response.ok) throw new Error(`HTTP ${response.status}: ${JSON.stringify(result).slice(0, 300)}`)
  return result.choices?.[0]?.message ?? {}
}

async function attempt(endpoint, task) {
  const dir = seed(task)
  const system = `${workbenchInstructions('build', 'zh-CN', false, true)}\n\n选定项目目录：${dir}`
  const messages = [{role: 'system', content: system}, {role: 'user', content: task.prompt}]
  const started = Date.now()
  let steps = 0, invalidCalls = 0, reply = '', stop = 'max_steps', error = null
  const commands = []
  try {
    while (steps < maxSteps) {
      const message = await complete(endpoint, messages)
      const calls = message.tool_calls ?? []
      messages.push({role: 'assistant', content: message.content ?? '', ...(calls.length ? {tool_calls: calls} : {})})
      if (message.content) reply = message.content
      if (!calls.length) { stop = 'replied'; break }
      steps++
      let finished = false
      for (const call of calls) {
        let output
        try {
          const args = JSON.parse(call.function?.arguments || '{}')
          if (call.function?.name === 'finish_build') { finished = true; reply = `${reply}\n${args.summary ?? ''}`; output = {status: 'finished'} }
          else if (!isLocalTool(call.function?.name)) { invalidCalls++; output = {error: 'unknown_tool'} }
          else {
            const shell = call.function.name === 'shell_execute'
            for (const path of [args.path, args.cwd]) if (typeof path === 'string' && await localPathEscapesProject(dir, path)) throw new Error('outside_project')
            output = await executeLocalTool(call.function.name, shell ? {...args, command: sandboxedCommand(dir, String(args.command ?? ''))} : args, dir, AbortSignal.timeout(120_000))
            if (shell) commands.push({command: String(args.command ?? ''), ok: output?.exit_code === 0})
          }
        } catch (cause) {
          invalidCalls++
          output = {error: cause instanceof Error ? cause.message.slice(0, 500) : String(cause)}
        }
        messages.push({role: 'tool', tool_call_id: call.id, content: JSON.stringify(output).slice(0, RESULT_CHARS)})
      }
      if (finished) { stop = 'finished'; break }
    }
  } catch (cause) {
    error = cause.message
    stop = 'error'
  }
  const failures = error ? [`request failed: ${error}`] : task.check(dir, task.files, reply, commands)
  rmSync(dir, {recursive: true, force: true})
  return {id: task.id, passed: failures.length === 0, failures, steps, invalidCalls, stop, latencyMs: Date.now() - started, commands, reply: reply.slice(0, 300)}
}

const endpoint = await endpointFromArguments()
const only = option('only')?.split(',')
const tasks = TASKS.filter(task => !only || only.includes(task.id))
const repeat = Number(option('repeat', '1'))
const results = []
try {
  for (let round = 0; round < repeat; round++) {
    for (const task of tasks) {
      const result = await attempt(endpoint, task)
      results.push(result)
      console.log(`${result.passed ? 'pass' : 'FAIL'} ${task.id.padEnd(16)} ${String(Math.round(result.latencyMs / 1000)).padStart(4)} s  steps ${String(result.steps).padStart(2)}  invalid ${result.invalidCalls}  ${result.stop}${result.failures.length ? '  ' + result.failures.join('; ') : ''}`)
    }
  }
} finally {
  endpoint.stop()
}

const median = values => values.length ? [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)] : null
const passed = results.filter(result => result.passed).length
const summary = {runs: results.length, passRate: results.length ? passed / results.length : null,
  medianSteps: median(results.map(result => result.steps)), medianSeconds: median(results.map(result => Math.round(result.latencyMs / 1000))),
  invalidCallsPerRun: results.length ? results.reduce((sum, result) => sum + result.invalidCalls, 0) / results.length : null}
console.log(`\n${option('label', endpoint.model)}  thinking=${thinking}  runs=${summary.runs}`)
console.log(`pass ${Math.round((summary.passRate ?? 0) * 100)}% · median ${summary.medianSteps} steps · median ${summary.medianSeconds} s · ${summary.invalidCallsPerRun?.toFixed(2)} invalid calls per run`)
if (option('out')) writeFileSync(option('out'), JSON.stringify({label: option('label', endpoint.model), thinking, summary, results}, null, 2))
