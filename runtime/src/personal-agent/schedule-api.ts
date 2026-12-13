import {randomUUID} from 'node:crypto'
import {effectiveTimezone} from './daily-brief.js'
import {z} from 'zod'
import {DeviceCallError} from '../ledger-v2/device-calls.js'
import {scheduleInputSchema,type Schedule,type ScheduleRun,type ScheduleCreateAuthority} from './scheduled-tasks.js'
import {nextOccurrence,scheduleRuleSchema} from './scheduled-time.js'
import {schedulePresets} from './schedule-presets.js'
import type {PersonalAgentHost} from './host.js'
const id=z.string().min(1).max(512),revision=z.number().int().positive()
const page=z.object({cursor:id.nullable().default(null),limit:z.number().int().min(1).max(50).default(20)}).strict()
export function scheduleView(item:Schedule){const {authority,cursor,...view}=item;void authority;void cursor;return view}
export function scheduleRunView(run:ScheduleRun){return {run_id:run.run_id,schedule_id:run.schedule_id,definition_revision:run.definition_revision,slot:run.slot,trigger:run.trigger,claimed_at:run.claimed_at,stage:run.stage,task_id:run.task_id,summary:run.terminal_summary?{outcome:run.terminal_summary.outcome,text:run.terminal_summary.text,published:run.terminal_summary.published}:null}}
/** Both frontends use this API after their own authority has been established. */
export async function executeScheduleCommand(host:PersonalAgentHost,method:string,params:unknown,requestId:string,source:Omit<ScheduleCreateAuthority,'allowed_context'>,allowedContext?:ScheduleCreateAuthority['allowed_context']):Promise<unknown>{
 const service=host.schedules
 if(method==='schedules.presets'){const q=z.object({timezone:z.string().optional()}).strict().parse(params);return {items:schedulePresets(q.timezone??effectiveTimezone(host.snapshot().settings))}}
 if(method==='schedules.preview'){const q=z.object({rule:scheduleRuleSchema}).strict().parse(params);return {next_slot:nextOccurrence(q.rule,host.options.now?.()??new Date())}}
 if(method==='schedules.list'){
  const q=page.parse(params),items=service.list(),offset=q.cursor?items.findIndex(item=>item.id===q.cursor)+1:0
  if(q.cursor&&offset===0)throw Error('schedule_cursor_expired')
  const rows=items.slice(offset,offset+q.limit).map(scheduleView)
  return {items:rows,next_cursor:offset+q.limit<items.length?rows.at(-1)!.id:null}
 }
 if(method==='schedules.get'){const q=z.object({id}).strict().parse(params);return scheduleView(service.get(q.id))}
 if(method==='schedules.history'){const q=page.extend({id}).strict().parse(params);const result=service.history(q.id,q.cursor,q.limit);return {...result,items:result.items.map(scheduleRunView)}}
 if(method==='schedules.open_result'){const q=z.object({run_id:id}).strict().parse(params);return host.openScheduledResult(q.run_id)}
 if(method==='schedules.adopt_result')return host.adoptScheduledResult(requestId,params as Parameters<PersonalAgentHost['adoptScheduledResult']>[1])
 if(method==='schedules.create'||method==='schedules.update'){
  const q=method==='schedules.create'?{...z.object({input:scheduleInputSchema}).strict().parse(params),id:null,expected_revision:null}:z.object({id,expected_revision:revision,input:scheduleInputSchema}).strict().parse(params)
  const authority={...source,allowed_context:allowedContext??q.input.context}
  const result=q.id!==null?await service.update(requestId,q.id,q.expected_revision,q.input,authority):await service.create(requestId,q.input,authority)
  void host.scheduledTaskTick().catch(()=>{/* persisted definitions retry on the next tick */})
  return scheduleView(result)
 }
 const q=z.object({id,expected_revision:revision}).strict().parse(params)
 // Paused or removed in the Space and not adopted here yet: refused now rather than skipped after it was accepted.
 if(method==='schedules.run_now'&&host.spaceSchedules?.stopped(q.id))throw Error('schedule_not_active')
 // A shared task runs the Space's current version: news not taken up yet (another device narrowed what it reads, say)
 // is adopted first, so the revision asked for is checked against it (stale_schedule). An edit made here and not sent
 // out yet goes out, and stays what runs.
 if(method==='schedules.run_now'&&host.spaceSchedules?.known(q.id))await host.spaceSchedules.sync()
 // Pinned to another member of the Space: that device runs it (the phone asks the desktop the same way); not run here.
 if(method==='schedules.run_now'&&host.spaceSchedules?.known(q.id)&&!host.spaceSchedules.runsHere(q.id))throw Error('schedule_not_executor')
 if(method==='schedules.run_now'){const run=await service.runNow(requestId,q.id,q.expected_revision);void host.scheduledTaskTick().catch(()=>{/* pending run remains recoverable */});return scheduleRunView(run)}
 const operation=method.slice('schedules.'.length)
 if(operation!=='pause'&&operation!=='resume'&&operation!=='delete')throw Error('unsupported')
 const result=await service[operation](requestId,q.id,q.expected_revision)
 void host.scheduledTaskTick().catch(()=>{/* persisted definitions retry on the next tick */})
 return scheduleView(result)
}

const runNowCall=z.object({schedule:id,def_hash:id}).strict()
/**
 * A phone's "立即执行" of a schedule pinned to this desktop (`schedule.run_now`, board schedule-run-now-1212 ④): one run
 * now, outside the rule. One already running answers `running`; the result reaches the phone through the work log.
 * It runs only the version the phone saw (`def_hash`): one changed, paused or removed since, or not taken up here
 * yet, answers `schedule_version_changed`.
 */
export async function serveScheduleRunNow(host:PersonalAgentHost,params:unknown):Promise<{status:'started',run_id:string}|{status:'running'}>{
 const q=runNowCall.safeParse(params)
 if(!q.success)throw new DeviceCallError('invalid_params')
 // A shared task first takes up the Space's news, so an edit made on the phone a moment ago is the version compared.
 if(host.spaceSchedules?.known(q.data.schedule))await host.spaceSchedules.sync()
 let revision:number
 // One the Space has but this desktop has not taken up yet: the phone saw a version this desktop cannot run yet.
 try{revision=host.schedules.get(q.data.schedule).revision}catch{throw new DeviceCallError(host.spaceSchedules?.known(q.data.schedule)?'schedule_version_changed':'unknown_schedule')}
 // Pinned to another member since the phone last looked: the Space's choice stands.
 if(host.spaceSchedules&&!host.spaceSchedules.runsHere(q.data.schedule))throw new DeviceCallError('not_executor')
 if(host.spaceSchedules?.currentHash(q.data.schedule)!==q.data.def_hash)throw new DeviceCallError('schedule_version_changed')
 try{
  const run=await host.schedules.runNow(randomUUID(),q.data.schedule,revision)
  void host.scheduledTaskTick().catch(()=>{/* pending run remains recoverable */})
  return {status:'started',run_id:run.run_id}
 }catch(error){
  const code=error instanceof Error?error.message:''
  if(code==='schedule_running')return {status:'running'}
  if(code==='schedule_not_found')throw new DeviceCallError('unknown_schedule')
  throw new DeviceCallError(/^[a-z_]{1,64}$/u.test(code)?code:'failed')
 }
}
