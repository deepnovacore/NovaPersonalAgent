import type {CompiledTools} from '../core/tool-schema.js'
import type {ScheduleContext} from './scheduled-tasks.js'

/**
 * What a conversation runtime is running, decided once when the runtime is built. Everything that differs between an
 * attended conversation and an unattended run (tools compiled, tools shown, instructions, usage accounting, how a task
 * is judged) is read from this value, so a run kind is added or removed in one place.
 */
export type RunKind='chat'|'workbench_voice'|'conversation'|'scheduled'|'source_processing'
export interface RunPolicy{
 readonly kind:RunKind
 /** A scheduler-owned run with no user in the conversation. */
 readonly unattended:boolean
 readonly usageFeature:'source_processing'|'scheduled'|'voice'|'conversation'
 /** Assembly: which host tools are compiled at all. */
 readonly assembly:{readonly taskHost:boolean;readonly includeSchedules:boolean;readonly scheduledContext:boolean;readonly sourceProcessingContext:boolean}
 /** Provider: which instruction set the model receives. */
 readonly instructions:{readonly schedules:boolean;readonly schedulesInChat:boolean;readonly scheduledTask:boolean;readonly sourceProcessingTask:boolean;readonly chatToolPolicy:boolean}
}
export function runPolicy(input:{mode:'text'|'voice';chatMode:boolean;scheduleMode:boolean;workbenchVoice:boolean;execution:boolean;processing:boolean}):RunPolicy{
 const {mode,chatMode,scheduleMode,workbenchVoice,execution,processing}=input
 const kind:RunKind=processing?'source_processing':execution?'scheduled':workbenchVoice?'workbench_voice':chatMode?'chat':'conversation'
 return {
  kind,unattended:execution,
  usageFeature:processing?'source_processing':execution?'scheduled':mode==='voice'?'voice':'conversation',
  assembly:{taskHost:!execution,includeSchedules:scheduleMode,scheduledContext:execution,sourceProcessingContext:processing},
  instructions:{schedules:scheduleMode,schedulesInChat:!execution&&!scheduleMode,scheduledTask:execution,sourceProcessingTask:processing,chatToolPolicy:chatMode},
 }
}
const toolName=(schema:CompiledTools['schemas'][number])=>{const fn=schema.function;return fn&&typeof fn==='object'&&!Array.isArray(fn)&&typeof fn.name==='string'?fn.name:undefined}
/**
 * The tools an unattended run or a workbench voice session may be shown. A scheduled run sees App context, memory and
 * read-only search only as its rule allows; source processing sees its one tool; workbench voice sees none.
 */
export function restrictedToolView(kind:'scheduled'|'source_processing'|'workbench_voice',tools:CompiledTools,context:ScheduleContext|undefined,readonlySearch:(op:string|null)=>boolean):CompiledTools{
 if(kind==='workbench_voice')return {...tools,schemas:[]}
 if(kind==='source_processing')return {...tools,schemas:tools.schemas.filter(schema=>toolName(schema)==='source__process')}
 return {...tools,schemas:tools.schemas.filter(schema=>{
  const name=toolName(schema);if(!name||!context)return false
  const binding=tools.bindings.get(name)
  return name==='app__context'||(context.memory||context.knowledge)&&['memory__recall','memory__evidence'].includes(name)||context.search&&binding?.executor==='search'&&readonlySearch(binding.op)
 })}
}
