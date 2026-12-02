import {access} from 'node:fs/promises'
import {constants,statSync} from 'node:fs'
import {isAbsolute,join,dirname,delimiter} from 'node:path'
import {randomUUID} from 'node:crypto'
import {z} from 'zod'
import type {TaskService} from '../personal-agent/tasks.js'
import type {CodingTargetPort} from '../personal-agent/coding-targets.js'
import {projectResourceKey,quarantineTaskResources} from '../executors/orchestration.js'
import {OrchestrationStore,type WorkspaceBinding} from './store.js'
import type {ContextReply} from './context-worker.js'
import {WorkerManager,type WorkerNotice} from './workers.js'
import {GithubSource} from './github.js'
import {FeishuSource,type FeishuUserReader} from './feishu.js'
import {feishuChatKind} from '../connectors/feishu/chat-kind.js'
import {WorkspaceBinder} from './workspace-binder.js'
import {orchPolicySchema,type OrchCard,type FeishuChatChoice,type OrchSnapshot,type WorkerReport,type WorkerView} from './contracts.js'

const id=z.string().min(1).max(128),empty=z.object({}).strict()
const record=(value:unknown):Record<string,unknown>=>value&&typeof value==='object'?value as Record<string,unknown>:{}
export interface OrchHostPorts {
  tasks:TaskService
  changed:()=>void
  coding:()=>CodingTargetPort|undefined
  feishu:(method:string,params:unknown)=>Promise<unknown>
  feishuUser?:FeishuUserReader
  notice?:WorkerNotice
  contextReply?:ContextReply
}
export class OrchestrationService {
  readonly store:OrchestrationStore
  readonly workers:WorkerManager
  readonly github:GithubSource
  readonly feishu:FeishuSource
  readonly binder:WorkspaceBinder
  #retention:ReturnType<typeof setInterval>|undefined
  #closed=false
  #changeTimer:ReturnType<typeof setTimeout>|undefined
  #autoTimer:ReturnType<typeof setTimeout>|undefined
  #autoRun:Promise<void>|undefined
  readonly #changed=()=>{
    this.#scheduleAuto()
    if(this.#closed||this.#changeTimer)return
    this.#changeTimer=setTimeout(()=>{this.#changeTimer=undefined;if(!this.#closed)this.ports.changed()},100)
    this.#changeTimer.unref()
  }
  constructor(path:string,readonly ports:OrchHostPorts) {
    this.store=new OrchestrationStore(path)
    this.workers=new WorkerManager(this.store,ports.tasks,this.#changed,undefined,undefined,()=>ports.coding()?.orchestration,join(dirname(path),'orchestration-worktrees'),ports.notice,ports.contextReply)
    this.binder=new WorkspaceBinder(this.store,{coding:ports.coding})
    this.github=new GithubSource(this.store,this.#changed)
    this.feishu=new FeishuSource(this.store,ports.feishuUser??{
      identity:()=>Promise.reject(Error('feishu_user_authorization_required')),
      page:()=>Promise.reject(Error('feishu_user_authorization_required')),
    },this.#changed)
    for(const worker of this.store.list<WorkerView>('worker',10000))if(worker.state==='unknown'){
      const workspace=worker.workspace_id?this.store.get<WorkspaceBinding>('workspace',worker.workspace_id):null
      if(workspace)quarantineTaskResources([projectResourceKey(workspace.canonical_path)])
      let verified=false
      try {const info=workspace?statSync(workspace.canonical_path):null;verified=!!info?.isDirectory()&&info.dev===workspace?.identity.dev&&info.ino===workspace?.identity.ino}catch{ /* retain quarantine */ }
      const report:WorkerReport={report_id:randomUUID(),state:'waiting',summary:verified?'重启后目录身份核验一致；未重跑':'重启后目录身份无法核验；未重跑',attention:{kind:'question',prompt:'请人工核验工作区改动与执行结果后再恢复'},evidence_refs:[],at:new Date().toISOString()}
      this.store.updateWorker({...worker,last_report:report})
      this.store.append(worker.worker_id,{kind:'report',report})
      try {if(worker.workspace_id)ports.coding()?.orchestration?.claim(worker.workspace_id,worker.worker_id)}catch{this.store.audit('recovery_project_busy',worker.worker_id)}
    }
  }
  snapshot():OrchSnapshot {return this.store.snapshot()}
  start():void {
    this.#scheduleAuto()
    this.github.start()
    this.#retention??=setInterval(()=>{try{this.store.prune()}catch{ /* retry next interval */ }},3600000)
    this.#retention.unref()
    const status=this.feishu.status()
    if(status.state==='ready'||status.state==='error')this.feishu.start()
  }
  #scheduleAuto(delay=100):void {
    if(this.#closed||this.#autoTimer||this.#autoRun||!this.store.pendingAutoRuns().length)return
    this.#autoTimer=setTimeout(()=>{
      this.#autoTimer=undefined
      this.#autoRun=this.#drainAuto().catch(()=>this.store.audit('auto_dispatch_failed','queue')).finally(()=>{
        this.#autoRun=undefined
        this.#scheduleAuto(5000)
      })
    },delay)
    this.#autoTimer.unref()
  }
  async #runCard(cardId:string,revision:string,automatic=false):Promise<WorkerView>{
    const card=this.store.get<OrchCard>('card',cardId)
    const identity=card?.source.source_kind==='feishu'
      ? await this.feishu.authorizeDispatch(this.store.requireCard(cardId,revision))
      : undefined
    return this.workers.run(cardId,revision,automatic,identity?.displayName)
  }
  async #drainAuto():Promise<void>{
    for(const {cardId,revision} of this.store.pendingAutoRuns()){
      if(this.#closed)return
      try {await this.#runCard(cardId,revision,true)}
      catch(error){
        if(error instanceof Error&&['project_busy','orch_worker_capacity'].includes(error.message))continue
        this.store.discardAutoRun(cardId,revision)
        this.store.audit('auto_run_declined',cardId)
      }
    }
  }
  async #backends():Promise<{id:string;label:string;installed:boolean}[]> {
    return Promise.all([['opencode','OpenCode','opencode'],['codex','Codex ACP','codex-acp']].map(async([id,name,command])=>{
      let installed=false
      for(const directory of (process.env.PATH??'').split(delimiter).filter(isAbsolute)){
        try {await access(join(directory,command!),constants.X_OK);installed=true;break}catch{ /* next PATH entry */ }
      }
      return {id:id!,label:name!,installed}
    }))
  }
  async #chats():Promise<FeishuChatChoice[]> {
    const data=record(await this.ports.feishu('feishu.chats',{})),selected=new Set(this.feishu.status().chats.filter(chat=>chat.selected).map(chat=>chat.chat_id))
    return (Array.isArray(data.chats)?data.chats:[]).slice(0,500).map(raw=>{
      const chat=record(raw),rawId=chat.id??chat.chat_id,chatId=typeof rawId==='string'?rawId:''
      return {chat_id:chatId,name:typeof chat.name==='string'?chat.name.slice(0,120):'会话',kind:feishuChatKind(chat.kind,chat.chat_mode,chat.chat_type),last_active:null,selected:selected.has(chatId)}
    })
  }
  async command(method:string,params:unknown,local=false):Promise<unknown> {
    if(method==='orch.workspace.list'){empty.parse(params);return {workspaces:this.snapshot().workspaces}}
    if(method==='orch.workspace.backends'){empty.parse(params);return {backends:await this.#backends()}}
    if(method==='orch.workspace.validate'){if(!local)throw Error('local_desktop_required');return this.binder.validate(params)}
    if(method==='orch.workspace.bind'){if(!local)throw Error('local_desktop_required');await this.binder.save(params);this.#changed();return {workspaces:this.snapshot().workspaces}}
    if(method==='orch.workspace.unbind'){if(!local)throw Error('local_desktop_required');this.binder.unbind(params);this.#changed();return {workspaces:this.snapshot().workspaces}}
    if(method==='orch.policy.set'){
      const policy=orchPolicySchema.parse(params)
      if(policy.mode==='auto'&&!local)throw Error('local_desktop_required')
      this.store.setPolicy(policy);this.#changed();return {policies:this.snapshot().policies}
    }
    if(method==='orch.card.act'){
      const q=z.object({card_id:id,revision:id,action:z.enum(['run','steps','dismiss'])}).strict().parse(params)
      const card=q.action==='run'?this.store.get<OrchCard>('card',q.card_id):null
      if(card?.source.source_kind==='feishu'&&!local)throw Error('local_desktop_required')
      const result=q.action==='run'?await this.#runCard(q.card_id,q.revision):this.store.act(q.card_id,q.revision,q.action)
      this.#changed();return result
    }
    if(method==='orch.worker.get'){
      const q=z.object({worker_id:id,after:z.number().int().nonnegative().optional()}).strict().parse(params),thread=this.store.thread(q.worker_id,q.after)
      return {worker:this.workers.get(q.worker_id),thread:thread.map(item=>item.item),next:thread.at(-1)?.seq??q.after??0}
    }
    if(method==='orch.worker.input'){const q=z.object({worker_id:id,text:z.string().trim().min(1).max(8000)}).strict().parse(params);return this.workers.input(q.worker_id,q.text)}
    if(method==='orch.worker.resolve'){if(!local)throw Error('local_desktop_required');const q=z.object({worker_id:id,outcome:z.literal('release')}).strict().parse(params);return this.workers.resolve(q.worker_id)}
    if(method==='orch.worker.permission'){
      if(!local)throw Error('local_desktop_required')
      const q=z.object({worker_id:id,request_id:id,allow:z.boolean()}).strict().parse(params)
      return this.workers.permissions.decide(q.worker_id,q.request_id,q.allow)
    }
    if(method==='orch.worker.cancel'||method==='orch.worker.handback'){const q=z.object({worker_id:id}).strict().parse(params);return method.endsWith('.cancel')?this.workers.cancel(q.worker_id):this.workers.handback(q.worker_id)}
    if(method==='orch.github.bind_repo'){if(!local)throw Error('local_desktop_required');const q=z.object({repo:z.string().min(3).max(300),workspace_id:id}).strict().parse(params);await this.binder.save({workspace_id:q.workspace_id,repo_url:q.repo});this.#changed();return this.github.status()}
    if(method==='orch.feishu.configure'){
      const q=z.object({chat_ids:z.array(id).max(500)}).strict().parse(params)
      const signal=AbortSignal.timeout(30000)
      const identity=await this.feishu.reader.identity(signal)
      const chats=await this.#chats()
      const current=await this.feishu.reader.identity(signal)
      if(current.account!==identity.account)throw Error('feishu_user_account_changed')
      if(q.chat_ids.some(id=>!chats.some(chat=>chat.chat_id===id)))throw Error('feishu_chat_unknown')
      await this.feishu.pause()
      return this.feishu.configure(q.chat_ids,chats,identity.account)
    }
    empty.parse(params)
    switch(method){
      case 'orch.github.status':return this.github.status()
      case 'orch.github.connect':return this.github.connect()
      case 'orch.github.disconnect':return this.github.disconnect()
      case 'orch.github.repos':{
      const bound=this.snapshot().workspaces
      return {repos:(await this.github.repos()).map(raw=>{
        const repo=record(raw),name=typeof repo.full_name==='string'?repo.full_name:''
        return {full_name:name,description:typeof repo.description==='string'?repo.description.slice(0,200):'',private:repo.private===true,updated_at:typeof repo.updated_at==='string'?repo.updated_at:null,default_branch:typeof repo.default_branch==='string'?repo.default_branch:null,bound_workspace_id:bound.find(workspace=>workspace.repo&&`${workspace.repo.owner}/${workspace.repo.name}`.toLowerCase()===name.toLowerCase())?.workspace_id??null}
      }).filter(repo=>repo.full_name)}
    }
      case 'orch.github.poll_now':await this.github.poll();return this.github.status()
      case 'orch.feishu.status':return this.feishu.status()
      case 'orch.feishu.chats':return {chats:await this.#chats()}
      case 'orch.feishu.pause':return this.feishu.pause()
      case 'orch.feishu.resume':return this.feishu.resume()
      default:throw Error('orchestration_method_unknown')
    }
  }
  async close():Promise<void> {this.#closed=true;clearTimeout(this.#changeTimer);clearTimeout(this.#autoTimer);clearInterval(this.#retention);try {await Promise.all([this.github.close(),this.feishu.close(),this.workers.close(),this.#autoRun])}finally {this.store.close()}}
}

export {emptyOrchestration} from './contracts.js'
