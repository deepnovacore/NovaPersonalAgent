import {test} from 'node:test'
import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {writeFile,mkdtemp,realpath,rm} from 'node:fs/promises'
import {join} from 'node:path'
import {tmpdir} from 'node:os'

test('parent SIGKILL reaps ACP leader and detached descendant that ignore TERM', {skip:process.platform==='win32',timeout:15000},async t=>{
  const directory=await realpath(await mkdtemp(join(tmpdir(),'orch-guardian-')))
  const script=join(directory,'parent.mjs')
  const agent=`const child=require('node:child_process').spawn(process.execPath,['-e',"process.on('SIGTERM',()=>{});setInterval(()=>{},1000)"],{detached:true,stdio:'ignore'}); console.log(child.pid); process.on('SIGTERM',()=>{}); setInterval(()=>{},1000)`
  await writeFile(script,`import {scopedAcpProcessFactory} from ${JSON.stringify(new URL('../src/executors/acp/process-owner.js',import.meta.url).href)};
import {PosixCodexProcessOwnerFactory} from ${JSON.stringify(new URL('../src/executors/codex/process-owner.js',import.meta.url).href)};
const factory=scopedAcpProcessFactory(new PosixCodexProcessOwnerFactory(),true);
const owner=await factory.spawn({binary:process.execPath,argv:['-e',${JSON.stringify(agent)}],cwd:${JSON.stringify(directory)},environment:{PATH:process.env.PATH,HOME:process.env.HOME},shell:false,detached:true,stdio:['pipe','pipe','pipe'],windowsHide:true},{expiresAtMs:Date.now()+5000,signal:new AbortController().signal});
owner.stdout.once('data',chunk=>process.send({leader:owner.pid,descendant:Number(String(chunk).trim())}));`)
  const parent=spawn(process.execPath,[script],{stdio:['ignore','ignore','pipe','ipc']})
  const child={pids:[] as number[]}
  t.after(async()=>{parent.kill('SIGKILL');for(const pid of child.pids)try{process.kill(pid,'SIGKILL')}catch{ /* already gone */ }await rm(directory,{recursive:true,force:true})})
  child.pids=await new Promise<number[]>((resolve,reject)=>{parent.once('message',(message:{leader:number;descendant:number})=>resolve([message.leader,message.descendant]));parent.once('error',reject);parent.once('exit',()=>reject(Error('parent_exited_before_ready')))})
  parent.kill('SIGKILL')
  let gone=false
  for(let attempt=0;attempt<100;attempt++){
    gone=child.pids.every(pid=>{try{process.kill(pid,0);return false}catch{return true}})
    if(gone)break
    await new Promise(resolve=>setTimeout(resolve,50))
  }
  assert.equal(gone,true)
})
