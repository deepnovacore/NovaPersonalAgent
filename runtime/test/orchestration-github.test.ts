import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {join} from 'node:path'
import {tmpdir} from 'node:os'
import {OrchestrationStore} from '../src/orchestration/store.js'
import {GithubSource} from '../src/orchestration/github.js'
import {eventCard,githubRepo,externalText} from '../src/orchestration/sources.js'

test('repo matching rejects credentials, other hosts and extra URL components',()=>{
  assert.equal(githubRepo('https://github.com/a/b.git').url,'https://github.com/a/b')
  for(const url of ['https://evil.test/a/b','https://github.com/a/b/issues','https://token@github.com/a/b','https://github.com/a/b?q=1'])assert.throws(()=>githubRepo(url))
  assert.equal(externalText('<script>\n&'),'<script> &')
  assert.equal(externalText(externalText('A & B < C')),'A & B < C')
})

test('auth/403 and sustained failures enter error; a successful retry restores ready',async t=>{
  const dir=await realpath(await mkdtemp(join(tmpdir(),'orch-github-error-'))),store=new OrchestrationStore(join(dir,'orch.sqlite'))
  let status=200,auth=true
  const source=new GithubSource(store,()=>{ /* test observer */ },url=>Promise.resolve(new Response(JSON.stringify((typeof url==='string'?url:url instanceof URL?url.href:url.url).endsWith('/user')?{login:'test'}:[]),{status})),()=>auth?Promise.resolve('test'):Promise.reject(Error('github_auth_unavailable')))
  store.put('config','github',{...source.status(),bound_repos:['a/b']})
  t.after(async()=>{await source.close();store.close();await rm(dir,{recursive:true,force:true})})
  await source.connect()
  status=500
  for(let i=0;i<3;i++)await source.poll()
  assert.equal(source.status().state,'error')
  status=200;await source.poll();assert.equal(source.status().state,'ready')
  status=403;await source.poll();assert.equal(source.status().state,'error')
  store.setCursor('github:retry_at','0');status=200;await source.poll();assert.equal(source.status().state,'ready')
  auth=false;await source.poll();assert.equal(source.status().state,'error')
})

test('poll persists ETag atomically and repeated events do not duplicate cards',async t=>{
  const dir=await realpath(await mkdtemp(join(tmpdir(),'orch-github-'))),store=new OrchestrationStore(join(dir,'orch.sqlite'))
  t.after(async()=>{store.close();await rm(dir,{recursive:true,force:true})})
  const repo=githubRepo('https://github.com/a/b')
  store.bind({workspace_id:'w',name:'Repo',repo,directory_label:'repo',backend:'codex',default_branch:null,busy_worker_id:null,canonical_path:dir,identity:{dev:1,ino:1}})
  const paths:string[]=[]
  const oldCi=eventCard('github',repo.url+'/actions/runs/7','a/b:ci:7','1','CI run','completed','w')
  const oldNotification=eventCard('github','https://api.github.com/repos/a/b/issues/1','a/b:notification:7','1','Notification','Issue','w')
  store.admit({provider:'github',account:'test',event_id:'old-ci',payload:'{}'},oldCi)
  store.admit({provider:'github',account:'test',event_id:'old-notification',payload:'{}'},oldNotification)
  const issue={id:1,number:1,title:'Review',html_url:repo.url+'/issues/1',updated_at:'2026-11-06T00:00:00Z'}
  const pull={...issue,id:2,number:2,html_url:repo.url+'/pull/2'}
  const oldDuplicate=eventCard('github',pull.html_url,'a/b:issue:2','1','Duplicate PR','','w')
  store.admit({provider:'github',account:'test',event_id:'old-duplicate',payload:'{}'},oldDuplicate)
  const source=new GithubSource(store,()=>{ /* test observer */ },async(url,options)=>{
    await Promise.resolve()
    const path=new URL(url instanceof Request?url.url:url).pathname
    if(path==='/user')return Response.json({login:'test'})
    paths.push(path)
    if(paths.filter(candidate=>candidate===path).length>1){
      assert.equal((options?.headers as Record<string,string>)['If-None-Match'],'test-etag')
      return new Response(null,{status:304})
    }
    return Response.json(path.endsWith('/issues')?[issue,{...pull,pull_request:{}}]:path.endsWith('/pulls')?[pull]:[],{headers:{etag:'test-etag'}})
  },()=>Promise.resolve('never-log-this-token'))
  source.bind('a/b','w')
  await source.connect();await source.poll();await source.poll();await source.close()
  assert.deepEqual([...new Set(paths)].sort(),['/repos/a/b/issues','/repos/a/b/pulls'])
  assert.deepEqual(store.snapshot().cards.map(card=>card.source.source_ref).sort(),[issue.html_url,pull.html_url].sort())
  assert(store.get('card',oldCi.id))
  assert(store.get('card',oldNotification.id))
  assert(store.get('card',oldDuplicate.id))
  assert.equal(store.snapshot().workers.length,0)
  assert.doesNotMatch(JSON.stringify(store.snapshot()),/never-log-this-token/u)
})

for(const stop of ['disconnect','close'] as const)test(`in-flight scheduled poll cannot restart after ${stop}`,async t=>{
  const dir=await realpath(await mkdtemp(join(tmpdir(),'orch-github-stop-'))),store=new OrchestrationStore(join(dir,'orch.sqlite'))
  let release!:()=>void,entered!:()=>void,calls=0
  const gate=new Promise<void>(resolve=>{release=resolve}),pending=new Promise<void>(resolve=>{entered=resolve})
  const source=new GithubSource(store,()=>{ /* test observer */ },async url=>{
    calls++;if((typeof url==='string'?url:url instanceof URL?url.href:url.url).endsWith('/user'))return new Response(JSON.stringify({login:'test'}))
    entered();await gate;throw Error('aborted')
  },()=>Promise.resolve('test'))
  store.put('config','github',{...source.status(),bound_repos:['a/b']})
  t.after(async()=>{release();await source.close();store.close();await rm(dir,{recursive:true,force:true})})
  t.mock.timers.enable({apis:['setTimeout']})
  await source.connect();t.mock.timers.tick(300000);await pending
  const stopped=source[stop]();release();await stopped
  await Promise.resolve();store.close()
  source.start();t.mock.timers.tick(3600000);await Promise.resolve()
  assert.equal(calls,2)
  await assert.rejects(source.poll(),/github_stopped/u)
})
