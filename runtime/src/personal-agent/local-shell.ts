import {mkdtemp,writeFile,rm,stat} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {dirname,join} from 'node:path'
import type {CodexProcessOwnerFactory,OwnedCodexProcess} from '../executors/native-process.js'
import type {JsonValue} from '../core/events.js'
import type {Readable} from 'node:stream'
import {SANDBOX_EXEC,seatbeltProfile,shellSandboxAvailable,type ShellSandbox} from './space-sandbox.js'

export interface LocalShellProcess {platform:'darwin'|'win32';pid:number}
export interface LocalShellOptions {/** Confines a delegated task's command (space-sandbox.ts). macOS only; elsewhere the result says unavailable. */readonly sandbox?:ShellSandbox;readonly factory?:CodexProcessOwnerFactory;readonly resourcesPath?:string;readonly environment?:NodeJS.ProcessEnv;readonly platform?:NodeJS.Platform;readonly temporaryRoot?:string;readonly processState?:(owner:LocalShellProcess)=>'gone'|'alive'|'unknown';readonly onStarted?:(process:LocalShellProcess)=>Promise<void>}
/** Inspection only. A reused PID stays conservatively occupied; recovery never signals an unrelated process. */
/** Tree evidence only: 'gone' needs proof the whole tree ended. Windows has no tree probe, so a vanished leader is 'unknown'. */
export function localShellTreeState(owner:LocalShellProcess,platform:NodeJS.Platform=process.platform):'gone'|'alive'|'unknown'{
 if(owner.platform!==platform)return 'unknown'
 try{process.kill(owner.platform==='darwin'?-owner.pid:owner.pid,0);return 'alive'}catch(error){
  if((error as NodeJS.ErrnoException).code!=='ESRCH')return 'alive'
  return owner.platform==='darwin'?'gone':'unknown'
 }
}
export function localShellProcessGone(owner:LocalShellProcess):boolean{
 if(owner.platform!==process.platform)return false
 try{process.kill(owner.platform==='darwin'?-owner.pid:owner.pid,0);return false}catch(error){return (error as NodeJS.ErrnoException).code==='ESRCH'}
}
/** Ambient credentials and shell startup controls never enter model-driven commands. */
const SHELL_ENVIRONMENT = new Set([
 'PATH','HOME','USER','LOGNAME','SHELL','TMPDIR','TMP','TEMP','LANG','LC_ALL','LC_CTYPE','TERM','COLORTERM',
 'SYSTEMROOT','WINDIR','COMSPEC','PATHEXT','USERPROFILE','HOMEDRIVE','HOMEPATH','APPDATA','LOCALAPPDATA',
 'DEVELOPER_DIR','SDKROOT','VIRTUAL_ENV','RUSTUP_HOME','CARGO_HOME',
])
export function localShellEnvironment(source:NodeJS.ProcessEnv=process.env):Record<string,string>{
 const result:Record<string,string>={}
 for(const [name,value] of Object.entries(source))if(value!==undefined&&SHELL_ENVIRONMENT.has(name.toUpperCase()))result[name]=value
 return result
}

function drain(stream:Readable):Promise<boolean>{
 if(stream.readableEnded)return Promise.resolve(true)
 return new Promise(resolve=>{
  const done=()=>{clearTimeout(timer);stream.off('end',end);stream.off('close',close);stream.off('error',close)},end=()=>{done();resolve(true)},close=()=>{done();resolve(stream.readableEnded)}
  const timer=setTimeout(()=>{done();resolve(false)},2000)
  stream.once('end',end);stream.once('close',close);stream.once('error',close)
  if(stream.destroyed)close()
 })
}
export async function executeLocalShell(input:{command:string;cwd:string;timeout:number},signal:AbortSignal,options:LocalShellOptions={}):Promise<JsonValue>{
 const platform=options.platform??process.platform
 if(platform!=='win32'&&platform!=='darwin')throw Error('local_tools_platform_unsupported')
 signal.throwIfAborted();if(!(await stat(input.cwd)).isDirectory())throw Error('invalid_cwd')
 const resources=options.resourcesPath??process.env.CODEX_RESOURCES_PATH
 // Loaded on first use so generic host imports never pull in the concrete coding package.
 const native=await import('../executors/native-process.js')
 const factory=options.factory??(platform==='darwin'?new native.PosixCodexProcessOwnerFactory():resources?native.loadWindowsGuardianFactoryFromResources({resourcesPath:resources,platform,arch:process.arch}):null)
 if(!factory)throw Error('windows_process_guardian_required')
 let temporary:string|undefined,child:OwnedCodexProcess|undefined
 let stdout=Buffer.alloc(0),stderr=Buffer.alloc(0),retained=0,truncated=false,status='completed',exitCode:number|null=null,cleanupConfirmed=true,started=false,outputIncomplete=false
 const environment=localShellEnvironment(options.environment),controller=new AbortController()
 const confined=options.sandbox!==undefined&&platform==='darwin'&&shellSandboxAvailable(platform)
 let timer:ReturnType<typeof setTimeout>|undefined,stopPromise:Promise<void>|undefined
 const stopTree=()=>{
  const owner=child;if(!owner)return Promise.resolve()
  return stopPromise??=(async()=>{try{await owner.terminateTree();if(!await owner.waitTreeGone(500)){await owner.killTree();if(!await owner.waitTreeGone(2500))cleanupConfirmed=false}}catch{cleanupConfirmed=false}})()
 }
 let stopped!:(code:null)=>void
 const interrupted=new Promise<null>(resolve=>{stopped=resolve})
 const interrupt=(reason:string)=>{status=reason;controller.abort();void stopTree().finally(()=>stopped(null))}
 const cancel=()=>interrupt('cancelled')
 signal.addEventListener('abort',cancel,{once:true})
 try{
  let binary='/bin/zsh',argv=['-f','-c','IFS= read -r _nova_start || exit 125\n[ "$_nova_start" = "nova-start" ] || exit 125\n'+input.command]
  if(platform==='win32'){
   temporary=await mkdtemp(join(options.temporaryRoot??tmpdir(),'nova-shell-'))
   const script=join(temporary,'command.ps1')
   // -File avoids command-line re-escaping and PowerShell 5's ANSI script default.
   await writeFile(script,'\ufeff'+[
    '$ErrorActionPreference = "Stop"',
    // PowerShell adds machine module paths at startup; constrain discovery again before commands run.
    '$env:PSModulePath = [IO.Path]::Combine($PSHOME, "Modules")',
    '[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)',
    '[Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)',
    '$OutputEncoding = [Console]::OutputEncoding',
    '$global:LASTEXITCODE = 0',
    'if ([Console]::ReadLine() -ne "nova-start") { exit 125 }',
    'try {',input.command,
    'if (-not $?) { if ($global:LASTEXITCODE -ne 0) { exit $global:LASTEXITCODE }; exit 1 }',
    'exit $global:LASTEXITCODE',
    '} catch { [Console]::Error.WriteLine($_.ToString()); exit 1 }',
   ].join('\r\n'),'utf8')
   binary=join(environment.SystemRoot??environment.SYSTEMROOT??'C:\\Windows','System32','WindowsPowerShell','v1.0','powershell.exe')
   // Resolve built-in cmdlets without inherited module paths or profile-directory discovery.
   environment.PSModulePath=join(dirname(binary),'Modules')
   argv=['-NoLogo','-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',script]
  }else if(confined){
   // sandbox-exec applies the profile and execs zsh in place: same pid, same process group, same tree ownership.
   argv=['-p',seatbeltProfile(options.sandbox),binary,...argv];binary=SANDBOX_EXEC
  }
  signal.throwIfAborted()
  child=await factory.spawn({binary,argv,cwd:input.cwd,environment,detached:true,shell:false,stdio:['pipe','pipe','pipe'],windowsHide:true,terminateDescendantsOnExit:true},{signal:controller.signal,expiresAtMs:Date.now()+10000})
  const capture=(stream:'stdout'|'stderr',data:Buffer|string)=>{const bytes=Buffer.isBuffer(data)?data:Buffer.from(data),remaining=Math.max(0,65536-retained),keep=bytes.subarray(0,remaining);retained+=keep.length;truncated ||= keep.length<bytes.length;if(stream==='stdout')stdout=Buffer.concat([stdout,keep]);else stderr=Buffer.concat([stderr,keep])}
  child.stdout.on('data',(data:Buffer)=>capture('stdout',data));child.stderr.on('data',(data:Buffer)=>capture('stderr',data));child.stdin.on('error',()=>{ /* teardown can close stdin first */ })
  // The shell waits at a stdin gate until its identity and execution intent have reached disk.
  await options.onStarted?.({platform,pid:child.pid});started=true;signal.throwIfAborted()
  await new Promise<void>((resolve,reject)=>child!.stdin.write('nova-start\n',error=>error?reject(error):resolve()))
  await child.closeStdin()
  timer=setTimeout(()=>interrupt('timed_out'),input.timeout*1000)
  if(signal.aborted)cancel()
  exitCode=await Promise.race([child.exit,interrupted])
  if(timer){clearTimeout(timer);timer=undefined}
  if(status==='completed'&&exitCode!==0)status=exitCode===null?'outcome_unknown':'failed'
  // A successful leader may leave grandchildren alive. They remain owned and must be stopped.
  await stopTree()
  const drained=await Promise.all([drain(child.stdout),drain(child.stderr)])
  outputIncomplete=drained.some(value=>!value)
 }catch(error){
  const unconfirmed=native.takeUnconfirmedCodexProcessOwner(error)
  if(unconfirmed){child=unconfirmed;cleanupConfirmed=false;if(!started)await options.onStarted?.({platform,pid:child.pid}).catch(()=>{ /* identity is best effort here; the pause copy covers a missing one */ });await stopTree()}
  if(child){status='outcome_unknown';await stopTree()}else if(signal.aborted)status='cancelled';else throw error
 }finally{
  if(timer)clearTimeout(timer);signal.removeEventListener('abort',cancel)
  await stopPromise
  if(child)await child.dispose().catch(()=>{cleanupConfirmed=false})
  if(temporary)await rm(temporary,{recursive:true,force:true}).catch(()=>{ /* retain a script if the OS still owns it */ })
 }
 if(!cleanupConfirmed&&exitCode===null)status='outcome_unknown'
 const sandbox=options.sandbox===undefined?{}:{sandbox:confined?(options.sandbox.readOnly?'read_only':'project_write'):'unavailable'}
 return {stdout:stdout.toString('utf8'),stderr:stderr.toString('utf8'),exit_code:exitCode,status,truncated,output_incomplete:outputIncomplete,cleanup_confirmed:cleanupConfirmed,...sandbox}
}
