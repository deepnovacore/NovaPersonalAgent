import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import type {OrchestrationStore,WorkspaceBinding} from './store.js'
import type {OrchSnapshot} from './contracts.js'
import {digest,eventCard,githubRepo,githubWorkItem} from './sources.js'

const exec=promisify(execFile)
const record=(value:unknown):Record<string,unknown>=>value&&typeof value==='object'&&!Array.isArray(value)?value as Record<string,unknown>:{}
export class GithubSource {
  #running:Promise<void>|null=null
  #timer:ReturnType<typeof setTimeout>|undefined
  #abort=new AbortController()
  #backoff=300000
  #failures=0
  #stopped=false
  #generation=0
  constructor(readonly store:OrchestrationStore,readonly changed:()=>void=()=>{ /* optional observer */ },readonly request:typeof fetch=fetch,readonly token:()=>Promise<string>=async()=>{
    try {const result=await exec('gh',['auth','token','--hostname','github.com'],{timeout:10000,maxBuffer:8192});return result.stdout.trim()}catch{throw Error('github_auth_unavailable')}
  }){}
  status():OrchSnapshot['github'] {return this.store.get<OrchSnapshot['github']>('config','github')??{state:'disconnected',login:null,bound_repos:[],last_poll_at:null,error:null}}
  #save(value:OrchSnapshot['github']):void {this.store.transaction(()=>this.store.put('config','github',value));this.changed()}
  async connect():Promise<OrchSnapshot['github']> {
    const generation=this.#generation
    try {
    const token=await this.token(),user=record(await this.#get('/user',token))
    if(generation!==this.#generation)throw Error('github_stopped')
    if(typeof user.login!=='string')throw Error('github_auth_invalid')
    this.store.transaction(()=>this.store.put('config','github_auth',{reference:'gh:github.com'}))
    this.#save({...this.status(),state:'ready',login:user.login.slice(0,100),error:null})
    this.#stopped=false;this.#abort=new AbortController();this.start();return this.status()
    }catch{if(generation===this.#generation)this.#save({...this.status(),state:'error',error:'github_auth_unavailable'});throw Error('github_auth_unavailable')}
  }
  async disconnect():Promise<OrchSnapshot['github']> {await this.close();this.#save({...this.status(),state:'disconnected',login:null,error:null});return this.status()}
  async repos():Promise<unknown[]> {return await this.#get('/user/repos?per_page=100&sort=updated',await this.token()) as unknown[]}
  bind(repo:string,workspaceId:string):OrchSnapshot['github'] {
    const parsed=githubRepo(repo.startsWith('https://')?repo:`https://github.com/${repo}`),workspace=this.store.get<WorkspaceBinding>('workspace',workspaceId)
    if(!workspace)throw Error('workspace_not_found')
    if(workspace.busy_worker_id)throw Error('project_busy')
    const others=this.store.list<WorkspaceBinding>('workspace',256)
    if(others.some(other=>other.workspace_id!==workspaceId&&other.repo?.url===parsed.url))throw Error('github_repo_already_bound')
    if(!this.status().bound_repos.includes(`${parsed.owner}/${parsed.name}`)&&this.status().bound_repos.length>=50)throw Error('github_repo_capacity')
    this.store.bind({...workspace,repo:parsed})
    this.#save({...this.status(),bound_repos:[...new Set([...this.status().bound_repos,`${parsed.owner}/${parsed.name}`])]})
    return this.status()
  }
  start():void {
    if(this.#stopped||this.#timer||this.status().state==='disconnected'||!this.status().login)return
    const generation=this.#generation
    this.#timer=setTimeout(()=>{this.#timer=undefined;void this.poll().finally(()=>{if(!this.#stopped&&generation===this.#generation)this.start()}).catch(()=>{ /* polling failures are reported by #poll */ })},this.#backoff)
    this.#timer.unref()
  }
  poll():Promise<void> {
    if(this.#stopped)return Promise.reject(Error('github_stopped'))
    if(this.#running)return this.#running
    this.#running=this.#poll().finally(()=>{this.#running=null})
    return this.#running
  }
  async #poll():Promise<void> {
    if(this.status().state==='disconnected'||!this.status().login)throw Error('github_not_connected')
    if(Number(this.store.cursor('github:retry_at')??0)>Date.now())return
    try {
      const token=await this.token(),account=this.status().login!
      const round=AbortSignal.any([this.#abort.signal,AbortSignal.timeout(60000)])
      const sources=this.status().bound_repos.flatMap(repo=>[
        {repo,kind:'issue',path:`/repos/${repo}/issues?state=all&sort=updated&per_page=30`},
        {repo,kind:'pull',path:`/repos/${repo}/pulls?state=all&sort=updated&direction=desc&per_page=30`},
      ])
      for(const {repo,kind,path} of sources){
        if(this.#abort.signal.aborted)return
        if(Number(this.store.cursor('github:retry_at')??0)>Date.now())break
        const cursorKey=`github:etag:${account}:${path}`,etag=this.store.cursor(cursorKey)
        const response=await this.request(`https://api.github.com${path}`,{headers:{Authorization:`Bearer ${token}`,Accept:'application/vnd.github+json','X-GitHub-Api-Version':'2022-11-28',...(etag?{'If-None-Match':etag}:{})},signal:AbortSignal.any([round,AbortSignal.timeout(20000)]),redirect:'error'})
        this.#rateLimit(response)
        if(response.status===304)continue
        if(!response.ok)throw Error(`github_http_${response.status}`)
        const items=await this.#body(response)
        if(!Array.isArray(items))throw Error('github_response_invalid')
        if(items.length>100)throw Error('github_response_capacity')
        const next=response.headers.get('etag')
        this.store.transaction(()=>{
          const workspace=this.store.list<WorkspaceBinding>('workspace',256).find(workspace=>workspace.repo?.url.toLowerCase()===`https://github.com/${repo.toLowerCase()}`)
          if(!workspace)return
          for(const raw of items){
            const item=record(raw),ref=typeof item.html_url==='string'?item.html_url:'',workItem=githubWorkItem(ref)
            if(!workItem||workItem.kind!==kind||workItem.repo.toLowerCase()!==repo.toLowerCase()||kind==='issue'&&item.pull_request)continue
            const key=`${repo}:${kind}:${String(item.id)}`
            const revision=JSON.stringify([item.updated_at??'',item.status??'',item.conclusion??'',item.title,item.body])
            const card=eventCard('github',ref,key,revision,item.title,item.body,workspace.workspace_id)
            this.#admitInTransaction({provider:'github',account,event_id:digest(`${key}:${revision}`),payload:JSON.stringify({title:card.title,facts:card.facts}),occurred_at:typeof item.updated_at==='string'?item.updated_at:''},card)
          }
          if(next)this.store.setCursor(cursorKey,next)
        })
      }
      this.#backoff=300000
      this.#failures=0
      this.#save({...this.status(),state:'ready',last_poll_at:new Date().toISOString(),error:this.store.cursor('github:admission_error')})
    }catch(error){if(this.#abort.signal.aborted)return;this.#failures++;this.#backoff=Math.min(this.#backoff*2,3600000);const code=error instanceof Error&&/^github_[a-z0-9_]+$/u.test(error.message)?error.message:'github_poll_failed';this.#save({...this.status(),state:this.#failures>=3||/auth|http_401|http_403/u.test(code)?'error':this.status().state,error:code})}
  }
  #admitInTransaction(event:Parameters<OrchestrationStore['admit']>[0],card:Parameters<OrchestrationStore['admit']>[1]):void {
    // admit's SAVEPOINT shares the poll's cursor transaction.
    this.store.admit(event,card)
  }
  #rateLimit(response:Response):void {
    const reset=Number(response.headers.get('x-ratelimit-reset'))*1000,retry=Number(response.headers.get('retry-after'))*1000
    if(response.headers.get('x-ratelimit-remaining')==='0'||response.status===429||response.status===403){
      const next=Math.max(Date.now()+60000,Number.isFinite(reset)?reset:0,Number.isFinite(retry)?Date.now()+retry:0)
      this.store.transaction(()=>this.store.setCursor('github:retry_at',String(next)))
      this.#backoff=Math.max(this.#backoff,next-Date.now())
    }
  }
  async #body(response:Response):Promise<unknown> {
    const reader:ReadableStreamDefaultReader<Uint8Array>|undefined=response.body?.getReader();if(!reader)throw Error('github_response_invalid')
    const chunks:Uint8Array[]=[];let size=0
    try {for(;;){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>4*1024*1024)throw Error('github_response_capacity');chunks.push(value)}return JSON.parse(Buffer.concat(chunks).toString()) as unknown}finally{await reader.cancel()}
  }
  async #get(path:string,token:string):Promise<unknown> {
    const response=await this.request(`https://api.github.com${path}`,{headers:{Authorization:`Bearer ${token}`,Accept:'application/vnd.github+json'},signal:AbortSignal.timeout(20000),redirect:'error'})
    if(!response.ok)throw Error(`github_http_${response.status}`)
    return this.#body(response)
  }
  async close():Promise<void> {this.#stopped=true;this.#generation++;clearTimeout(this.#timer);this.#timer=undefined;this.#abort.abort();await this.#running?.catch(()=>{ /* stopped rounds cannot reschedule */ })}
}
