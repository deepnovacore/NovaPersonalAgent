import type {CompiledTools} from '../core/tool-schema.js'
import type {ScheduleContext} from './scheduled-tasks.js'
import {isLocalTool} from './local-tools.js'

/**
 * What a conversation runtime is running, decided once when the runtime is built. Everything that differs between an
 * attended conversation and an unattended run (tools compiled, tools shown, instructions, usage accounting, how a task
 * is judged) is read from this value, so a run kind is added or removed in one place.
 */
export type RunKind='chat'|'workbench_voice'|'conversation'|'scheduled'
export interface RunPolicy{
 readonly kind:RunKind
 /** A scheduler-owned run with no user in the conversation. */
 readonly unattended:boolean
 readonly usageFeature:'scheduled'|'voice'|'conversation'
 /** Assembly: which host tools are compiled at all. */
 readonly assembly:{readonly taskHost:boolean;readonly includeSchedules:boolean;readonly scheduledContext:boolean}
 /** Provider: which instruction set the model receives. */
 readonly instructions:{readonly schedules:boolean;readonly schedulesInChat:boolean;readonly scheduledTask:boolean;readonly chatToolPolicy:boolean}
}
export function runPolicy(input:{mode:'text'|'voice';chatMode:boolean;scheduleMode:boolean;workbenchVoice:boolean;execution:boolean}):RunPolicy{
 const {mode,chatMode,scheduleMode,workbenchVoice,execution}=input
 const kind:RunKind=execution?'scheduled':workbenchVoice?'workbench_voice':chatMode?'chat':'conversation'
 return {
  kind,unattended:execution,
  usageFeature:execution?'scheduled':mode==='voice'?'voice':'conversation',
  assembly:{taskHost:!execution,includeSchedules:scheduleMode,scheduledContext:execution},
  instructions:{schedules:scheduleMode,schedulesInChat:!execution&&!scheduleMode,scheduledTask:execution,chatToolPolicy:chatMode},
 }
}
/** Connected chats and mail, read under `messages`; any other evidence (files, conversations) is read under `knowledge`. */
const MESSAGE_SOURCES:ReadonlySet<string>=new Set(['im','mail','feishu','github'])
/** The scope that admits evidence of this source kind into a scheduled run. */
export const evidenceScope=(sourceKind:string):'messages'|'knowledge'=>MESSAGE_SOURCES.has(sourceKind)?'messages':'knowledge'
/**
 * Whether a run's scopes admit every reference of an earlier report: App sections by their own scope, raw text by its
 * source (chats and mail need messages, files need knowledge), other evidence (conversations) by memory or knowledge.
 * `sourceKind` reads a reference's source; null (unreadable, gone) admits nothing.
 */
export async function scheduledRefsAdmitted(refs:readonly string[],context:ScheduleContext,sourceKind:(ref:string)=>Promise<string|null>):Promise<boolean>{
 for(const ref of refs){
  const section=/^app:(todos|goals|tasks|profile|projects|messages):/.exec(ref)?.[1]
  if(section){if(!context[section==='profile'||section==='projects'?'memory':section as 'todos'|'goals'|'tasks'|'messages'])return false;continue}
  if(!context.memory&&!context.knowledge&&!context.messages)return false
  const kind=await sourceKind(ref)
  if(kind===null)return false
  const scope=evidenceScope(kind)
  if(scope==='messages'||kind==='file'?!context[scope]:!context.memory&&!context.knowledge)return false
 }
 return true
}
const toolName=(schema:CompiledTools['schemas'][number])=>{const fn=schema.function;return fn&&typeof fn==='object'&&!Array.isArray(fn)&&typeof fn.name==='string'?fn.name:undefined}
/** Whether a scheduled run may call this delegate binding: read-only search when its rule allows search, and read-only tools of MCP servers the user opened to scheduled tasks. */
export function scheduledDelegateAdmitted(binding:{kind?:string;executor?:string|null;op?:string|null}|undefined,context:ScheduleContext,readonlyOperation:(executor:string,op:string)=>boolean,scheduledMcp:ReadonlySet<string>):boolean{
 if(binding?.kind!=='delegate'||!binding.executor||!binding.op)return false
 return (binding.executor==='search'?context.search:scheduledMcp.has(binding.executor))&&readonlyOperation(binding.executor,binding.op)
}
/**
 * The tools a scheduled run or a workbench voice session may be shown. A scheduled run sees App context, memory and
 * read-only search only as its rule allows, file tools and a sandboxed shell in its own folder, and the read-only tools
 * of MCP servers opened to scheduled tasks; workbench voice sees none.
 */
export function restrictedToolView(kind:'scheduled'|'workbench_voice',tools:CompiledTools,context:ScheduleContext|undefined,readonlyOperation:(executor:string,op:string)=>boolean,scheduledMcp:ReadonlySet<string>=new Set()):CompiledTools{
 if(kind==='workbench_voice')return {...tools,schemas:[]}
 return {...tools,schemas:tools.schemas.filter(schema=>{
  const name=toolName(schema);if(!name||!context)return false
  const binding=tools.bindings.get(name)
  // Its own folder's file tools and sandboxed shell (space-task-sandbox.md), compiled only for a scheduled run.
  if(isLocalTool(name))return binding?.logical_name===`schedule.local.${name}`
  return name==='app__context'||(context.memory||context.knowledge)&&['memory__recall','memory__evidence'].includes(name)||scheduledDelegateAdmitted(binding,context,readonlyOperation,scheduledMcp)
 })}
}
