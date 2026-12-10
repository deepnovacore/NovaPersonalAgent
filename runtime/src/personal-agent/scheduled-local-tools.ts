import {createHash} from 'node:crypto'
import {mkdir,realpath} from 'node:fs/promises'
import {homedir} from 'node:os'
import {dirname,join} from 'node:path'
import type {JsonValue} from '../core/events.js'
import {executeLocalTool,isLocalTool,LOCAL_TOOLS,localPathEscapesProject,localToolArguments,type LocalToolName} from './local-tools.js'
import {shellSandboxAvailable,spaceShellSandbox} from './space-sandbox.js'

/**
 * A scheduled run's own folder (docs/specs/space-task-sandbox.md). Nobody is there to approve anything, so the run
 * works inside this folder only: file paths may not leave it, the shell runs in a sandbox that can write only it and read none of the user's other files, and
 * whatever would need a card (a dangerous command, escalation) is refused with a code the result reports.
 */
export function scheduleWorkspacePath(hostPath:string,scheduleId:string):string{
 const name=/^[A-Za-z0-9_-]{1,64}$/u.test(scheduleId)?scheduleId:createHash('sha256').update(scheduleId).digest('hex').slice(0,32)
 return join(dirname(hostPath),'schedules',name)
}
export async function ensureScheduleWorkspace(hostPath:string,scheduleId:string):Promise<string>{
 const path=scheduleWorkspacePath(hostPath,scheduleId)
 await mkdir(path,{recursive:true,mode:0o700})
 return realpath(path)
}

const PREFIX='This scheduled run has its own folder; relative paths start there and nothing outside it can be read or written. '
/** Local tools a scheduled run is shown. Without an OS sandbox there is no unattended shell. */
export function scheduledLocalToolSchemas(platform:NodeJS.Platform=process.platform):Readonly<Record<string,JsonValue>>[]{
 if(platform!=='darwin'&&platform!=='win32')return []
 return LOCAL_TOOLS.filter(tool=>tool.name!=='shell_execute'||shellSandboxAvailable(platform)).map(tool=>({type:'function',function:{name:tool.name,description:PREFIX+tool.description,parameters:tool.parameters}}))
}
export const isScheduledLocalTool=(name:string):name is LocalToolName=>isLocalTool(name)

export class ScheduledLocalToolRefused extends Error{}
export async function runScheduledLocalTool(name:LocalToolName,args:unknown,workspace:string,signal:AbortSignal,dataRoot?:string):Promise<JsonValue>{
 const parsed=localToolArguments[name].parse(args) as {path?:string;cwd?:string;command?:string;escalate?:string}
 const path=name==='shell_execute'?parsed.cwd:parsed.path
 if(path!==undefined&&await localPathEscapesProject(workspace,path).catch(()=>true))throw new ScheduledLocalToolRefused('outside_schedule_folder')
 if(name==='shell_execute'){
  if(!shellSandboxAvailable())throw new ScheduledLocalToolRefused('sandbox_unavailable')
  if(parsed.escalate!==undefined)throw new ScheduledLocalToolRefused('escalation_unattended')
  // Loaded on use: the tool schemas are compiled at assembly time, which must not pull the Build runtime in.
  const {spaceCritical}=await import('./workbench-runtime.js')
  if(spaceCritical(name,parsed.command,parsed))throw new ScheduledLocalToolRefused('dangerous_command_unattended')
 }
 // Home is the run's folder: git, python, npm and cargo keep their user files there instead of in the unreadable
 // real one. rustup still finds the toolchains installed under the real home.
 const environment={...process.env,HOME:workspace,RUSTUP_HOME:process.env.RUSTUP_HOME??join(homedir(),'.rustup'),CARGO_HOME:join(workspace,'.cargo')}
 return executeLocalTool(name,parsed,workspace,signal,name==='shell_execute'?{sandbox:spaceShellSandbox({project:workspace,readOnly:false,confineReads:true,...(dataRoot?{dataRoot}:{})}),environment}:{})
}
