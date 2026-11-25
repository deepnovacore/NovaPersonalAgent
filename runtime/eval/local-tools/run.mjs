#!/usr/bin/env node
// Runs the Chinese task-execution cases against one OpenAI-compatible endpoint, with the runtime's real
// conversation instructions and tool schemas. Build the runtime in an isolated output directory and pass it with --dist.
//
//   node runtime/eval/local-tools/run.mjs --llama-server <bin> --gguf <model.gguf> [--mmproj <file>] --label qwen3.5-4b
//   node runtime/eval/local-tools/run.mjs --base-url http://127.0.0.1:8080/v1 --model <name> [--api-key <key>]
//
// Options:
//   --profile task|chat|local|local-chat  The conversation's tool set: the full one, Chat mode's, or either
//     of them narrowed to the local tool set (CONVERSATION_TOOL_PROFILE=local). Chat and local profiles add
//     the requests they must decline.
//   --prompt runtime|compact  compact is the experimental short prompt in compact-prompt.mjs.
//   --memory on|off  off withholds every memory tool; remember and recall requests must then be declined.
//   --thinking default|off  default sends no flag, like the runtime's self-hosted provider.
//   --repeat N, --out report.json, --only id,id.
import {writeFileSync} from 'node:fs'
import {endpointFromArguments, option} from '../llama-server.mjs'
import {dist} from '../runtime-dist.mjs'
import {CASES, CHAT_BOUNDARY_CASES, CHAT_CATEGORIES, EVAL_NOW, localBoundary, withoutMemory} from './cases.mjs'
import {compactInstructions} from './compact-prompt.mjs'
import {scoreCase, summarize, taskExecutionLevel} from './score.mjs'

const {explicitMemoryArguments} = await import(`${dist}/memory/explicit-memory.js`)
const {compileToolSchema} = await import(`${dist}/core/tool-schema.js`)
const {SEARCH_MANIFEST} = await import(`${dist}/executors/search.js`)
const {frontendInstructions} = await import(`${dist}/realtime/frontend-instructions.js`)
const {chatToolAllowed, localMemoryTools, localModelToolAllowed} = await import(`${dist}/personal-agent/conversation-tool-policy.js`)
const {FULL_MEMORY_TOOLS, NO_MEMORY_TOOLS} = await import(`${dist}/memory/tool-capabilities.js`)
const {dispatchSourceContext} = await import(`${dist}/realtime/history.js`)
const {selfHostedToolArguments, selfHostedToolParameters} = await import(`${dist}/realtime/cascaded/self-hosted-tool-schema.js`)

const profile = option('profile', 'task')
const promptVariant = option('prompt', 'runtime')
const chat = profile === 'chat' || profile === 'local-chat'
const local = profile === 'local' || profile === 'local-chat'
const memory = option('memory', 'on') === 'on'

// The desktop text conversation: web search and one coding agent, no camera, GUI executors or imported
// knowledge. The tool set leaves out the two tools the conversation bridge withholds (task, confirm);
// Chat mode and the local profile narrow it the way conversation-runtime does.
const manifests = [SEARCH_MANIFEST]
const compiled = compileToolSchema(manifests, {includeSchedules: true, includeTasks: true, includeExplicitMemory: true, includeMemoryRecall: true,
  agentDescriptors: [{name: 'codex', summary: '编程代理：在指定项目里读写代码、运行命令和测试', ownedChannels: []}]})
const readonlyNames = new Set([...compiled.bindings].filter(([, binding]) => binding.kind === 'query'
  || manifests.find(manifest => manifest.name === binding.executor)?.ops.some(op => op.name === binding.op && op.readonly)).map(([name]) => name))
const tools = compiled.schemas.map(schema => schema.function).filter(tool => !['task', 'confirm'].includes(tool.name))
  .filter(tool => !chat || chatToolAllowed(tool.name, compiled.bindings.get(tool.name), readonlyNames))
  .filter(tool => !local || localModelToolAllowed(tool.name))
  .filter(tool => memory || !tool.name.startsWith('memory__'))
const memoryTools = !memory ? NO_MEMORY_TOOLS : local ? localMemoryTools(FULL_MEMORY_TOOLS) : FULL_MEMORY_TOOLS
const instructions = promptVariant === 'compact' ? compactInstructions({chat, memory})
  : frontendInstructions({schedules: !local, search: true, camera: false, coding: true, gui: false, knowledge: false, chatToolPolicy: chat, memoryTools, localModel: local})
// Scored against the full schemas the host validates; sent in the form the self-hosted provider sends.
const schemas = new Map(tools.map(tool => [tool.name, tool.parameters]))
const wireTools = tools.map(tool => ({type: 'function', function: {...tool, parameters: selfHostedToolParameters(tool.parameters)}}))

function messagesFor(testCase) {
  const sources = testCase.turns.flatMap((turn, index) => turn.role === 'user' ? [{ref: `conversation:${index + 1}`, text: turn.content}] : [])
  // Like the runtime's self-hosted provider: one leading system message, since Qwen chat templates
  // reject system messages anywhere else.
  const system = [instructions, `宿主时间：${EVAL_NOW.iso}（${EVAL_NOW.weekday}），配置时区 ${EVAL_NOW.timezone}。`, dispatchSourceContext(sources)]
  return [{role: 'system', content: system.filter(Boolean).join('\n\n')}, ...testCase.turns]
}

/** The cases a profile is scored on; a request its tools cannot serve becomes one it must decline. */
function casesFor() {
  const offered = new Set(tools.map(tool => tool.name))
  const base = chat ? [...CASES.filter(testCase => CHAT_CATEGORIES.includes(testCase.category)), ...CHAT_BOUNDARY_CASES] : CASES
  return base.map(testCase => {
    if (!memory && ['memory', 'recall'].includes(testCase.category)) return withoutMemory(testCase)
    if (local && testCase.expect.tools.length && !testCase.expect.tools.some(name => offered.has(name))) return localBoundary(testCase)
    // A Chat request that Plan or Build would serve in the cloud but not on a local model.
    if (local && testCase.needs?.some(name => !localModelToolAllowed(name))) return localBoundary(testCase)
    return testCase
  })
}

/** Refusals the host makes beyond the JSON schema. */
function hostRefusal(name, args) {
  if (name !== 'memory__remember') return null
  const {origin_ref, ...rest} = args
  const parsed = explicitMemoryArguments.safeParse(rest)
  return parsed.success ? null : `host refuses: ${parsed.error.issues[0]?.message ?? 'invalid'}`
}

const endpoint = await endpointFromArguments()
const only = option('only')?.split(',')
const cases = casesFor().filter(testCase => !only || only.includes(testCase.id))
const repeat = Number(option('repeat', '1'))
const thinking = option('thinking', 'default')
const scores = [], latencies = [], speeds = []
try {
  for (let round = 0; round < repeat; round++) {
    for (const testCase of cases) {
      const body = {model: endpoint.model, messages: messagesFor(testCase), tools: wireTools,
        parallel_tool_calls: false, max_tokens: 2048, stream: false}
      if (thinking === 'off') body.chat_template_kwargs = {enable_thinking: false}
      const started = Date.now()
      let observation
      try {
        const response = await fetch(`${endpoint.baseUrl}/chat/completions`, {method: 'POST', signal: AbortSignal.timeout(300_000),
          headers: {'content-type': 'application/json', ...(endpoint.apiKey ? {authorization: `Bearer ${endpoint.apiKey}`} : {})}, body: JSON.stringify(body)})
        const result = await response.json()
        if (!response.ok) throw new Error(`HTTP ${response.status}: ${JSON.stringify(result).slice(0, 300)}`)
        const message = result.choices?.[0]?.message ?? {}
        // As in the runtime: the self-hosted adapter conforms the call, then the bridge supplies origin_ref
        // from the latest user turn.
        const received = call => {
          try {
            const name = call.function?.name
            const raw = JSON.parse(call.function?.arguments)
            if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) return call.function?.arguments
            const args = selfHostedToolArguments(schemas.get(name), raw)
            return JSON.stringify(schemas.get(name)?.properties?.origin_ref ? {...args, origin_ref: `conversation:${testCase.turns.length}`} : args)
          } catch { return call.function?.arguments }
        }
        observation = {content: typeof message.content === 'string' ? message.content : '', toolCalls: (message.tool_calls ?? []).map(call => ({name: call.function?.name, arguments: received(call), raw: call.function?.arguments}))}
        if (result.timings?.predicted_per_second) speeds.push(result.timings.predicted_per_second)
      } catch (error) {
        observation = {content: '', toolCalls: [], error: error.message}
      }
      const latency = Date.now() - started
      latencies.push(latency)
      const score = scoreCase(testCase, observation, schemas, hostRefusal)
      if (observation.error) { score.passed = false; score.failures.unshift(`request failed: ${observation.error}`) }
      scores.push({...score, latencyMs: latency, toolCalls: observation.toolCalls, content: observation.content.slice(0, 200)})
      console.log(`${score.passed ? 'pass' : 'FAIL'} ${testCase.id.padEnd(20)} ${String(latency).padStart(6)} ms  ${score.selected ?? '-'}${score.failures.length ? '  ' + score.failures.join('; ') : ''}`)
    }
  }
} finally {
  endpoint.stop()
}

const median = values => values.length ? [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)] : null
const summary = {...summarize(scores), medianLatencyMs: median(latencies), medianTokensPerSecond: median(speeds)}
const level = taskExecutionLevel(summary)
const percent = value => value === null ? '-' : `${Math.round(value * 100)}%`
console.log(`\n${option('label', endpoint.model)}  profile=${profile} memory=${memory ? 'on' : 'off'} prompt=${promptVariant} thinking=${thinking}  cases=${summary.cases}`)
console.log(`pass ${percent(summary.passRate)} · tool choice ${percent(summary.selectionAccuracy)} · valid arguments ${percent(summary.argumentValidity)} · unwanted tool calls ${percent(summary.falseToolRate)}`)
console.log(`median latency ${summary.medianLatencyMs} ms · median ${Math.round(summary.medianTokensPerSecond ?? 0)} tok/s · taskExecution: ${level}`)
console.log(Object.entries(summary.categories).map(([name, value]) => `${name} ${value.passed}/${value.cases}`).join(' · '))
if (option('out')) writeFileSync(option('out'), JSON.stringify({label: option('label', endpoint.model), profile, memory, prompt: promptVariant, thinking, now: EVAL_NOW, summary, level, scores}, null, 2))
