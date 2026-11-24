import assert from 'node:assert/strict'
import {test} from 'node:test'
import {chmod,mkdir,mkdtemp,realpath,rm,symlink,utimes,writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {ArtifactIndex,artifactType,type Artifact,type ArtifactCandidate} from '../src/personal-agent/artifacts.js'
import {workspaceFileRefs} from '../src/executors/workspace-refs.js'
import {WorkbenchStore,emptyWorkbenchCheckpoint} from '../src/personal-agent/workbench-store.js'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'

const source={kind:'build' as const,conversation_id:'build:1',title:'周报'}
async function workspace(){const root=await mkdtemp(join(await realpath(tmpdir()),'nova-artifacts-'));return {root,close:()=>rm(root,{recursive:true,force:true})}}
const index=(candidates:ArtifactCandidate[],launched:[string,readonly string[]][]=[],platform='darwin')=>new ArtifactIndex(()=>Promise.resolve(candidates),(file,args)=>{launched.push([file,args]);return Promise.resolve()},platform)

test('only finished documents count as artifacts',()=>{
 const root='/work/site'
 for(const [name,type] of [['index.html','web'],['a/report.PDF','document'],['notes.md','document'],['data.csv','sheet'],['deck.pptx','slides'],['chart.svg','image'],['a.m4a','audio'],['b.mov','video']] as const)assert.equal(artifactType(join(root,name),root),type,name)
 for(const name of ['src/app.ts','run.command','tool.exe','App.app','script.sh','README.md','readme.zh-CN.md','CHANGELOG.md','LICENSE.txt','AGENTS.md','CLAUDE.md','requirements-dev.txt','a.constructor','b.__proto__','c.toString','.git/x.html','docs/.cache/y.png','node_modules/p/index.html','package.json'])assert.equal(artifactType(join(root,name),root),null,name)
 // Only segments below the project count: the managed workspace itself may live in a hidden directory.
 assert.equal(artifactType('/home/u/.nova/projects/site/index.html','/home/u/.nova/projects/site'),'web')
})

test('artifacts are deduplicated by real path, newest first, and never expose a path',async()=>{
 const f=await workspace()
 try{
  await mkdir(join(f.root,'landing'));const page=join(f.root,'landing','index.html'),sheet=join(f.root,'数据.csv')
  await writeFile(page,'<h1>hi</h1>');await writeFile(sheet,'a,b');await utimes(sheet,1000,1000)
  await symlink(page,join(f.root,'alias.html'))
  const rows=await index([{path:page,root:f.root,source},{path:sheet,root:f.root,source},{path:join(f.root,'alias.html'),root:f.root,source},{path:page,root:f.root,source:{...source,title:'later'}},{path:join(f.root,'gone.pdf'),root:f.root,source},{path:join(f.root,'landing'),root:f.root,source}]).list()
  assert.deepEqual(rows.map(row=>[row.title,row.name,row.type,row.source.title]),[['landing','index.html','web','周报'],['数据','数据.csv','sheet','周报']])
  assert.equal(JSON.stringify(rows).includes(f.root),false)
 }finally{await f.close()}
})

test('a link out of the workspace, a replaced file and a sensitive path are not artifacts',async()=>{
 const f=await workspace(),outside=await workspace()
 try{
  const secret=join(outside.root,'summary.txt');await writeFile(secret,'x');await symlink(secret,join(f.root,'report.txt'))
  await mkdir(join(f.root,'.ssh'));await writeFile(join(f.root,'.ssh','id.txt'),'x')
  const link=join(f.root,'report.txt')
  assert.deepEqual(await index([{path:link,root:f.root,source},{path:link,root:null,source},{path:join(f.root,'.ssh','id.txt'),root:f.root,source},{path:'relative.html',root:null,source}]).list(),[])
  // Written outside the Build project with the user's approval: still theirs to open.
  assert.equal((await index([{path:secret,root:null,source}]).list()).length,1)
 }finally{await f.close();await outside.close()}
})

test('open and reveal take only listed ids and re-check the file first',async()=>{
 const f=await workspace(),launched:[string,readonly string[]][]=[]
 try{
  const page=join(f.root,'a.html');await writeFile(page,'x')
  const artifacts=index([{path:page,root:f.root,source}],launched),[row]=await artifacts.list() as [Artifact]
  await artifacts.open(row.id);await artifacts.open(row.id,true)
  assert.deepEqual(launched,[['/usr/bin/open',[page]],['/usr/bin/open',['-R',page]]])
  const windows:[string,readonly string[]][]=[],other=index([{path:page,root:f.root,source}],windows,'win32')
  await other.open(row.id);await other.open(row.id,true)
  assert.deepEqual(windows,[['explorer.exe',[page]],['explorer.exe',[f.root]]])
  await assert.rejects(artifacts.open('0'.repeat(64)),/artifact_unavailable/)
  const target=join(f.root,'evil.command');await writeFile(target,'x');await rm(page);await symlink(target,page)
  await assert.rejects(artifacts.open(row.id),/artifact_unavailable/);await assert.rejects(artifacts.preview(row.id),/artifact_unavailable/)
  assert.equal(launched.length,2)
  // A replaced file is fine under the same name, but not once its record is gone.
  await rm(page);await writeFile(page,'y');const granted=[{path:page,root:f.root,source}],revoked=index(granted,launched),[again]=await revoked.list() as [Artifact]
  granted.length=0;await assert.rejects(revoked.open(again.id),/artifact_unavailable/);await assert.rejects(revoked.preview(again.id),/artifact_unavailable/)
  assert.equal(launched.length,2)
 }finally{await f.close()}
})

test('previews are bounded and limited to pages and images',async()=>{
 const f=await workspace()
 try{
  const entries:[string,string|Buffer][]=[['a.html','<p>你好</p>'],['b.png',Buffer.from([1,2,3])],['c.pdf','%PDF'],['d.html','x'.repeat(1024*1024+1)]]
  for(const [name,body] of entries)await writeFile(join(f.root,name),body)
  const artifacts=index(entries.map(([name])=>({path:join(f.root,name),root:f.root,source}))),rows=await artifacts.list(),id=(name:string)=>rows.find(row=>row.name===name)!.id
  const page=await artifacts.preview(id('a.html'));assert.equal(page.kind,'html');assert.equal(Buffer.from(page.data_base64,'base64').toString(),'<p>你好</p>')
  assert.deepEqual(await artifacts.preview(id('b.png')),{kind:'image',media_type:'image/png',data_base64:'AQID'})
  await chmod(join(f.root,'b.png'),0);if(process.platform!=='win32'&&process.getuid?.()!==0)await assert.rejects(artifacts.preview(id('b.png')),(error:Error)=>error.message==='artifact_unavailable')
  await assert.rejects(artifacts.preview(id('c.pdf')),/artifact_preview_unsupported/);await assert.rejects(artifacts.preview(id('d.html')),/artifact_preview_too_large/)
 }finally{await f.close()}
})

test('workspace refs stay relative, inside the workspace and free of secrets',()=>{
 assert.deepEqual(workspaceFileRefs('/work',['a.html','/work/b/c.csv','../x.md','/etc/passwd','/work','/work/a.html',null,'bad\nname.md','/work/.env']),['workspace-file:a.html','workspace-file:b/c.csv'])
 assert.deepEqual(workspaceFileRefs('/work',['a.html','opaque7.html'],text=>text.replaceAll('opaque7','[redacted]')),['workspace-file:a.html'])
})

test('a Build checkpoint reports only completed writes',async()=>{
 const f=await workspace()
 try{
  const store=new WorkbenchStore(join(f.root,'store'))
  assert.deepEqual(await store.writtenPaths('build:1',0),[])
  const call=(id:string,name:string,state:'running'|'completed',result:Record<string,string>)=>({id,name,arguments:{},state,result})
  await store.saveCheckpoint({...emptyWorkbenchCheckpoint('build:1',0),calls:[call('1','file_write','completed',{status:'completed',path:'/w/a.html'}),call('2','file_edit','completed',{status:'completed',path:'/w/a.html'}),call('3','file_write','completed',{status:'error',path:'/w/b.html'}),call('4','file_write','running',{status:'completed',path:'/w/c.html'}),call('5','shell_execute','completed',{status:'completed',path:'/w/d.html'})]})
  assert.deepEqual(await store.writtenPaths('build:1',0),['/w/a.html'])
 }finally{await f.close()}
})

test('host lists delegated results by their recorded session and only for the local desktop',async()=>{
 const f=await workspace(),first=join(f.root,'one'),second=join(f.root,'two')
 await mkdir(first);await mkdir(second)
 for(const path of [join(first,'report.html'),join(first,'README.md'),join(second,'report.html'),join(second,'data.csv')])await writeFile(path,path)
 const host=new PersonalAgentHost({path:join(f.root,'personal.json'),userScope:'local-test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 const call=(method:string,params:Record<string,unknown>={},client='desktop:local')=>host.command({type:'personal.command',request_id:method+Math.random(),method,params},{client_id:client}) as Promise<{ok:boolean;error?:string;data:unknown}>
 const titles=async()=>((await call('artifacts.list')).data as {items:Artifact[]}).items.map(row=>[row.name,row.source.title]).sort()
 try{
  await host.open();await call('presentation.set',{mode:'workbench'})
  const directories:Record<string,string|null>={'session:1':first,'session:2':second}
  host.setCodingTargets({list:()=>Promise.resolve([]),validate:()=>Promise.reject(Error('unused')),resolve:()=>Promise.reject(Error('unused')),sessionDirectory:id=>Promise.resolve(directories[id]??null)})
  const input=(goal:string)=>({conversation_id:'chat:main',goal,acceptance:['done'],origin_ref:'memory:user-origin'})
  const task=await host.tasks.delegate('request:1',input('做周报。然后发我')),fence={task_id:task.id,control_revision:0,goal_revision:0}
  await host.tasks.bindWork(fence,'work:1','session:1')
  const event=(id:string,work:string,session:string,refs:string[])=>host.tasks.appendEvent({task_id:id,work_id:work,session_id:session,kind:'artifact',text:'',refs},refs.join())
  await event(task.id,'work:1','session:1',['workspace-file:report.html','workspace-file:README.md'])
  assert.deepEqual(await titles(),[['report.html','做周报']])
  // Two sessions in two workspaces: each file belongs to the workspace its event ran in.
  await host.tasks.bindWork(fence,'work:2','session:2',false)
  await event(task.id,'work:2','session:2',['workspace-file:data.csv'])
  assert.deepEqual(await titles(),[['data.csv','做周报'],['report.html','做周报']])
  const listed=(await call('artifacts.list')).data as {items:Artifact[]},report=listed.items.find(row=>row.name==='report.html')!
  assert.equal(report.source.task_id,task.id);assert.equal(report.source.ref,'workspace-file:report.html');assert.equal(JSON.stringify(listed).includes(f.root),false)
  const preview=(await call('artifacts.preview',{id:report.id})).data as {data_base64:string};assert.equal(Buffer.from(preview.data_base64,'base64').toString(),join(first,'report.html'))
  // A lost workspace never lends its file names to another one.
  await writeFile(join(first,'data.csv'),'unrelated');directories['session:2']=null
  assert.deepEqual(await titles(),[['report.html','做周报']])
  for(const method of ['artifacts.list','artifacts.preview','artifacts.open']){const denied=await call(method,method==='artifacts.list'?{}:{id:report.id},'remote:test');assert.equal(denied.ok,false);assert.equal(denied.error,'local_workbench_required')}
  for(const id of ['../x','',report.id+'0']){const bad=await call('artifacts.open',{id});assert.equal(bad.ok,false);assert.equal(bad.error,'invalid_params')}
 }finally{await host.close();await f.close()}
})
