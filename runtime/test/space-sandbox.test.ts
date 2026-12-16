import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,mkdir,readFile,realpath,rm,writeFile,access} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {executeLocalShell} from '../src/personal-agent/local-shell.js'
import {seatbeltProfile,shellSandboxAvailable,spaceShellSandbox} from '../src/personal-agent/space-sandbox.js'
import type {JsonValue} from '../src/core/events.js'

const record=(value:JsonValue)=>value as Record<string,JsonValue>
const signal=()=>new AbortController().signal
const exists=(path:string)=>access(path).then(()=>true,()=>false)

// Seatbelt profiles exist only on macOS, and the expected paths are POSIX.
test('the profile denies writes outside its paths, hides secrets and gives the project back',{skip:process.platform==='win32'&&'seatbelt profiles are macOS-only'},()=>{
 const write=spaceShellSandbox({project:'/w/p "q"',readOnly:false,home:'/h',temporary:'/t'})
 const profile=seatbeltProfile(write)
 assert.match(profile,/\(deny file-write\*\)/u)
 assert.match(profile,/\(subpath "\/w\/p \\"q\\""\)/u)
 assert.ok(write.writable.includes('/h/.npm'))
 assert.ok(write.deniedReads.includes('/h/.ssh')&&write.deniedReads.includes('/h/.nova-personal-agent'))
 // Later rules win: the project is readable and writable again after the secret denial.
 assert.ok(profile.lastIndexOf('(allow file-write* (subpath "/w/p')>profile.indexOf('(deny file-read* file-write*'))
 const read=spaceShellSandbox({project:'/w/p',readOnly:true,home:'/h',temporary:'/t'})
 assert.ok(!read.writable.includes('/w/p')&&!read.writable.includes('/h/.npm'))
 assert.match(seatbeltProfile(read),/\(deny file-write\* \(subpath "\/w\/p"\)\)\n$/u)
 // The desktop app's profiles and a moved data root are hidden too; only named tool caches are writable.
 for(const dir of ['Nova Personal Agent','@nova-personal-agent/desktop','Nova Audio Agent Ambient Orb','@nova-audio-agent/ambient-orb'])assert.ok(write.deniedReads.includes(`/h/Library/Application Support/${dir}`),dir)
 assert.ok(!write.writable.includes('/h/Library/Caches')&&write.writable.includes('/h/Library/Caches/pip'))
 assert.ok(spaceShellSandbox({project:'/d/schedules/a',readOnly:false,dataRoot:'/d',home:'/h',temporary:'/t'}).deniedReads.includes('/d'))
 // A data root at or above home would hide everything: the named secret folders cover it then.
 for(const root of ['/h','/'])assert.ok(!spaceShellSandbox({project:'/w/p',readOnly:false,dataRoot:root,home:'/h',temporary:'/t'}).deniedReads.includes(root),root)
 // An unattended run hides every user's files, then gives back scratch, toolchains and tool caches; never their sources.
 assert.equal(write.confinedReads,undefined);assert.doesNotMatch(profile,/file-read-data/u)
 const confined=spaceShellSandbox({project:'/h/d/schedules/a',readOnly:false,home:'/h',temporary:'/t',confineReads:true,path:'/usr/bin'})
 const confinedProfile=seatbeltProfile(confined)
 assert.deepEqual(confined.confinedReads,['/Users','/Volumes','/h'])
 assert.deepEqual(confined.readable,['/h/d/schedules/a'])
 for(const path of ['/t','/h/.npm','/h/.nvm','/h/.cargo/bin','/h/go/bin'])assert.ok(confined.toolReadable?.includes(path),path)
 for(const path of ['/h/.cargo','/h/go','/h/.cache'])assert.ok(!confined.toolReadable?.includes(path),path)
 assert.ok(confined.toolReadable?.includes('/h/.cache/pip'))
 assert.ok(confined.writable.includes('/h/.cache/pip')&&!confined.writable.includes('/h/.cache'))
 // Secrets are denied after the tool paths, by name too, and the project comes back last.
 const at=(rule:string)=>confinedProfile.indexOf(rule)
 assert.ok(at('(allow file-read-data (subpath "/t")')<at('(deny file-read-data (subpath "/h/.ssh")'))
 assert.ok(at('(deny file-read-data (subpath "/h/.ssh")')<at('(allow file-read-data (subpath "/h/d/schedules/a"))'))
 // PATH entries in home bring themselves and their prefix's libraries; personal and secret folders, home and `.` never.
 const viaPath=spaceShellSandbox({project:'/w/p',readOnly:false,home:'/h',temporary:'/t',confineReads:true,path:'/h/miniconda3/envs/a/bin:/h/projects/tool/bin:/h/Documents/bin:/h/.ssh/bin:/h:/h/.:/h/./x/..:relative/bin:/h/Library/pnpm:/usr/bin'}).toolReadable??[]
 for(const path of ['/h/miniconda3/envs/a/bin','/h/miniconda3/envs/a/lib','/h/projects/tool/bin','/h/Library/pnpm'])assert.ok(viaPath.includes(path),path)
 for(const path of ['/h/miniconda3','/h/projects','/h/Documents/bin','/h/.ssh/bin','/h','/h/Library','relative/bin'])assert.ok(!viaPath.includes(path),path)
 assert.equal(shellSandboxAvailable('win32'),false)
 assert.equal(shellSandboxAvailable('darwin',()=>false),false)
})

test('a sandboxed shell writes the project only, cannot read secrets, and read-only writes nothing',{skip:!shellSandboxAvailable()},async()=>{
 const root=await realpath(await mkdtemp(join(tmpdir(),'nova-sandbox-')))
 // A fake home under a folder the profile does not open, so "outside" means outside.
 const outside=await realpath(await mkdtemp(join(process.env.HOME??tmpdir(),'.nova-sandbox-test-')))
 try{
  const home=join(outside,'home'),project=join(outside,'project'),secret=join(home,'.ssh')
  await mkdir(secret,{recursive:true});await mkdir(project);await writeFile(join(secret,'id'),'secret')
  const run=async(command:string,readOnly:boolean)=>record(await executeLocalShell({command,cwd:project,timeout:10},signal(),{sandbox:spaceShellSandbox({project,readOnly,home,temporary:root})}))

  const wrote=await run('echo ok > inside.txt && cat inside.txt',false)
  assert.equal(wrote.exit_code,0);assert.equal(wrote.sandbox,'project_write');assert.equal(wrote.stdout,'ok\n')
  const escaped=await run(`echo no > ${JSON.stringify(join(outside,'escaped.txt'))}`,false)
  assert.notEqual(escaped.exit_code,0);assert.equal(await exists(join(outside,'escaped.txt')),false)
  // A moved data root and app caches outside the named tool caches.
  const data=join(outside,'data'),caches=join(home,'Library','Caches')
  await mkdir(join(data,'schedules'),{recursive:true});await writeFile(join(data,'personal.json'),'{"key":"secret"}');await mkdir(join(caches,'nova-builds'),{recursive:true});await mkdir(join(caches,'pip'),{recursive:true})
  const inData=record(await executeLocalShell({command:`cat ${JSON.stringify(join(data,'personal.json'))}`,cwd:project,timeout:10},signal(),{sandbox:spaceShellSandbox({project,readOnly:false,home,temporary:root,dataRoot:data})}))
  assert.notEqual(inData.exit_code,0);assert.doesNotMatch(inData.stdout as string,/secret/u)
  const cached=await run(`echo x > ${JSON.stringify(join(caches,'pip','ok'))} && echo y > ${JSON.stringify(join(caches,'nova-builds','no'))}`,false)
  assert.notEqual(cached.exit_code,0);assert.equal(await exists(join(caches,'pip','ok')),true);assert.equal(await exists(join(caches,'nova-builds','no')),false)
  const peeked=await run(`cat ${JSON.stringify(join(secret,'id'))}`,false)
  assert.notEqual(peeked.exit_code,0);assert.doesNotMatch(peeked.stdout as string,/secret/u)

  const looked=await run('ls && cat inside.txt',true)
  assert.equal(looked.exit_code,0);assert.equal(looked.sandbox,'read_only');assert.match(looked.stdout as string,/inside\.txt/u)
  const changed=await run('echo changed > inside.txt',true)
  assert.notEqual(changed.exit_code,0);assert.equal(await readFile(join(project,'inside.txt'),'utf8'),'ok\n')
  const scratch=await run(`echo tmp > ${JSON.stringify(join(root,'scratch.txt'))}`,true)
  assert.equal(scratch.exit_code,0)

  // The tree is still ours: a timed-out sandboxed command is stopped and confirmed gone.
  const timed=record(await executeLocalShell({command:'sleep 30',cwd:project,timeout:1},signal(),{sandbox:spaceShellSandbox({project,readOnly:false,home,temporary:root})}))
  assert.equal(timed.status,'timed_out');assert.equal(timed.cleanup_confirmed,true)
 }finally{
  await rm(root,{recursive:true,force:true});await rm(outside,{recursive:true,force:true})
 }
})

test('a scheduled run works in its own folder: outside paths, dangerous commands and escalation are refused',{skip:!shellSandboxAvailable()},async()=>{
 const {ensureScheduleWorkspace,runScheduledLocalTool,scheduledLocalToolSchemas,scheduleWorkspacePath}=await import('../src/personal-agent/scheduled-local-tools.js')
 const {restrictedToolView}=await import('../src/personal-agent/run-policy.js')
 // Outside the temporary folder, which the sandbox keeps writable.
 const root=await realpath(await mkdtemp(join(process.env.HOME??tmpdir(),'.nova-schedule-test-')))
 try{
  const hostPath=join(root,'personal.json')
  assert.equal(scheduleWorkspacePath(hostPath,'daily_report'),join(root,'schedules','daily_report'))
  assert.match(scheduleWorkspacePath(hostPath,'a/../b'),/schedules\/[0-9a-f]{32}$/u)
  const folder=await ensureScheduleWorkspace(hostPath,'daily_report'),other=await ensureScheduleWorkspace(hostPath,'weekly')
  assert.notEqual(folder,other)
  await runScheduledLocalTool('file_write',{path:'report.md',content:'# 日报\n'},folder,signal())
  assert.equal(await readFile(join(folder,'report.md'),'utf8'),'# 日报\n')
  await assert.rejects(runScheduledLocalTool('file_read',{path:join(other,'x')},folder,signal()),/outside_schedule_folder/u)
  await assert.rejects(runScheduledLocalTool('file_write',{path:'../weekly/x',content:'x'},folder,signal()),/outside_schedule_folder/u)
  await assert.rejects(runScheduledLocalTool('shell_execute',{command:'rm report.md'},folder,signal()),/dangerous_command_unattended/u)
  await assert.rejects(runScheduledLocalTool('shell_execute',{command:'touch ../x',escalate:'need it'},folder,signal()),/escalation_unattended/u)
  const shell=record(await runScheduledLocalTool('shell_execute',{command:`wc -l report.md && echo x > ${JSON.stringify(join(other,'leak'))}`},folder,signal()))
  assert.equal(shell.sandbox,'project_write');assert.notEqual(shell.exit_code,0);assert.match(shell.stdout as string,/1 report\.md/u)
  assert.equal(await exists(join(other,'leak')),false)
  // The user's ordinary files are out of reach too, read or listed; the shell still runs system tools.
  const documents=await realpath(await mkdtemp(join(process.env.HOME??tmpdir(),'.nova-schedule-docs-')))
  try{
   await writeFile(join(documents,'plan.txt'),'private plan')
   const read=record(await runScheduledLocalTool('shell_execute',{command:`cat ${JSON.stringify(join(documents,'plan.txt'))}`},folder,signal()))
   assert.notEqual(read.exit_code,0);assert.doesNotMatch(read.stdout as string,/private plan/u)
   const listed=record(await runScheduledLocalTool('shell_execute',{command:`ls ${JSON.stringify(documents)}`},folder,signal()))
   assert.notEqual(listed.exit_code,0);assert.doesNotMatch(listed.stdout as string,/plan\.txt/u)
   // A NearSide data root in a scratch folder stays hidden although scratch is readable; the run's own folder is not.
   const data=await realpath(await mkdtemp(join(tmpdir(),'nova-schedule-data-'))),run=join(data,'schedules','a')
   try{
    await mkdir(run,{recursive:true});await writeFile(join(data,'personal.json'),'{"key":"secret"}');await writeFile(join(run,'mine.txt'),'mine')
    const inData=record(await runScheduledLocalTool('shell_execute',{command:`cat mine.txt && cat ${JSON.stringify(join(data,'personal.json'))}`},run,signal(),data))
    assert.notEqual(inData.exit_code,0);assert.match(inData.stdout as string,/^mine/u);assert.doesNotMatch(inData.stdout as string,/secret/u)
   }finally{await rm(data,{recursive:true,force:true})}
   const own=record(await runScheduledLocalTool('shell_execute',{command:'pwd && ls && git init -q scratch && echo "$HOME"'},folder,signal()))
   assert.equal(own.exit_code,0,own.stderr as string);assert.match(own.stdout as string,/report\.md/u);assert.ok((own.stdout as string).trimEnd().endsWith(folder))
  }finally{await rm(documents,{recursive:true,force:true})}

  const names=(tools:{schemas:readonly Readonly<Record<string,JsonValue>>[]})=>tools.schemas.map(schema=>(schema.function as {name:string}).name)
  const {compileToolSchema}=await import('../src/core/tool-schema.js')
  const compiled=compileToolSchema([],{includeAppContext:true,scheduledLocalTools:scheduledLocalToolSchemas()})
  const context={todos:false,goals:false,tasks:false,memory:false,knowledge:false,messages:false,search:false}
  assert.deepEqual(names(restrictedToolView('scheduled',compiled,context,()=>false)).sort(),['app__context','file_edit','file_read','file_write','shell_execute'])
  assert.deepEqual(names(restrictedToolView('workbench_voice',compiled,undefined,()=>false)),[])
  // A same-named tool that is not the schedule's own (another binding) is never shown to a scheduled run.
  const plain=compileToolSchema([],{includeAppContext:true})
  assert.deepEqual(names(restrictedToolView('scheduled',plain,context,()=>false)),['app__context'])
  assert.deepEqual(scheduledLocalToolSchemas('linux'),[])
 }finally{await rm(root,{recursive:true,force:true})}
})
