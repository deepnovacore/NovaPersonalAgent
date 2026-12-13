import {readFile,writeFile} from 'node:fs/promises'
import type {ScheduleRun} from '../../src/personal-agent/scheduled-tasks.js'

interface Schedules {path:string;open():Promise<void>;runNow(requestId:string,scheduleId:string,expectedRevision:number):Promise<ScheduleRun>}

/**
 * Starts a run that behaves as if the clock had reached its slot. "Run now" results stay on the task's
 * page, so a test about delivery to the main conversation needs a run with the scheduled trigger.
 */
export async function scheduledRun(host:{schedules:Schedules},requestId:string,scheduleId:string,expectedRevision:number):Promise<ScheduleRun>{
 const run=await host.schedules.runNow(requestId,scheduleId,expectedRevision),path=host.schedules.path
 const state=JSON.parse(await readFile(path,'utf8')) as {runs:ScheduleRun[]}
 state.runs.find(item=>item.run_id===run.run_id)!.trigger='scheduled'
 await writeFile(path,JSON.stringify(state))
 await host.schedules.open()
 return {...run,trigger:'scheduled'}
}
