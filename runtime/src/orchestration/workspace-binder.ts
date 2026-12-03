import {randomUUID} from 'node:crypto'
import {z} from 'zod'
import type {CodingTargetPort} from '../personal-agent/coding-targets.js'
import type {OrchestrationStore,WorkspaceBinding} from './store.js'
import type {OrchCard,OrchSnapshot} from './contracts.js'
import {githubRepo} from './sources.js'
import {displayPath,inspectDirectory,sameRepo} from './workspace-git.js'

const id=z.string().min(1).max(128),backend=z.enum(['opencode','codex']),name=z.string().trim().min(1).max(80)
const directory=z.string().max(4096),repoUrl=z.string().min(3).max(300)
const feishuChatIds=z.array(id).max(50).optional()
const createSchema=z.object({name:name.optional(),directory,repo_url:repoUrl,backend,feishu_chat_ids:feishuChatIds}).strict()
const updateSchema=z.object({workspace_id:id,name:name.optional(),directory:directory.optional(),repo_url:repoUrl.optional(),backend:backend.optional(),feishu_chat_ids:feishuChatIds}).strict()
const validateSchema=z.object({directory,repo_url:repoUrl.optional()}).strict()
const record=(value:unknown):Record<string,unknown>=>value&&typeof value==='object'?value as Record<string,unknown>:{}
const asRepo=(value:string)=>githubRepo(value.startsWith('https://')?value:`https://github.com/${value}`)

export interface BinderPorts {coding:()=>CodingTargetPort|undefined}

/** Owns workspace create/update/unbind. A workspace is only ever saved with repo, directory and backend all valid (fail-closed). */
export class WorkspaceBinder {
  constructor(readonly store:OrchestrationStore,readonly ports:BinderPorts) {}
  async validate(raw:unknown) {
    const q=validateSchema.parse(raw),checked=await inspectDirectory(q.directory)
    if(q.repo_url&&!sameRepo(asRepo(q.repo_url),checked.origin))throw Error('workspace_remote_mismatch')
    return {directory_label:displayPath(checked.directory),origin:checked.origin}
  }
  async save(raw:unknown):Promise<void> {
    const update=record(raw).workspace_id!==undefined
    const q=update?updateSchema.parse(raw):createSchema.parse(raw)
    const uq=q as z.infer<typeof updateSchema>,current=update?this.store.get<WorkspaceBinding>('workspace',uq.workspace_id):undefined
    if(update&&!current)throw Error('workspace_not_found')
    if(current?.busy_worker_id)throw Error('project_busy')
    const chosenBackend=q.backend??current?.backend,chosenDirectory=q.directory??current?.canonical_path,chosenRepo=q.repo_url??current?.repo?.url
    if(!chosenRepo)throw Error('workspace_repo_required')
    if(!chosenDirectory)throw Error('workspace_directory_required')
    if(!chosenBackend)throw Error('workspace_backend_required')
    const parsedBackend=backend.parse(chosenBackend),repo=asRepo(chosenRepo),checked=await inspectDirectory(chosenDirectory)
    if(!sameRepo(repo,checked.origin))throw Error('workspace_remote_mismatch')
    const moved=current?.canonical_path!==checked.directory
    if(current&&!moved&&(checked.identity.dev!==current.identity.dev||checked.identity.ino!==current.identity.ino))throw Error('workspace_boundary_changed')
    const all=this.store.list<WorkspaceBinding>('workspace',256),sameDirectory=all.find(item=>item.canonical_path===checked.directory)
    if(current&&sameDirectory&&sameDirectory.workspace_id!==current.workspace_id)throw Error('workspace_directory_already_bound')
    const base=current??sameDirectory
    if(base?.busy_worker_id)throw Error('project_busy')
    if(all.some(item=>item.workspace_id!==base?.workspace_id&&item.repo&&sameRepo(item.repo,repo)))throw Error('github_repo_already_bound')
    if(!base&&all.length>=256)throw Error('workspace_limit')
    const requestedChats=q.feishu_chat_ids
    const validateChats=()=>{
      if(!requestedChats)return
      const selected=this.store.get<OrchSnapshot['feishu']>('config','feishu')?.chats??[]
      if(requestedChats.some(id=>!selected.some(chat=>chat.selected&&chat.chat_id===id)))throw Error('workspace_chat_not_followed')
      if(this.store.list<WorkspaceBinding>('workspace',256).some(other=>other.workspace_id!==base?.workspace_id&&other.feishu_chat_ids?.some(id=>requestedChats.includes(id))))throw Error('workspace_chat_already_bound')
    }
    validateChats()
    const label=(uq.name??current?.name??(q as z.infer<typeof createSchema>).name??repo.name).slice(0,80)
    const project=moved?await this.ports.coding()?.orchestration?.register(label,checked.directory):undefined
    const latest=base?this.store.get<WorkspaceBinding>('workspace',base.workspace_id):undefined
    if(latest?.busy_worker_id)throw Error('project_busy')
    const workspaceId=moved?(project?.workspace_id??sameDirectory?.workspace_id??randomUUID()):current.workspace_id
    const binding:WorkspaceBinding={workspace_id:workspaceId,name:moved&&project?project.display_name:label,repo,directory_label:displayPath(checked.directory),backend:parsedBackend,default_branch:base?.default_branch??null,busy_worker_id:null,canonical_path:moved?(project?.canonical_path??checked.directory):current.canonical_path,identity:checked.identity}
    this.store.transaction(()=>{
      validateChats()
      if(requestedChats)binding.feishu_chat_ids=[...new Set(requestedChats)]
      else if(latest?.feishu_chat_ids)binding.feishu_chat_ids=latest.feishu_chat_ids
      if(base){
        if(base.workspace_id!==workspaceId)this.store.db.prepare("DELETE FROM records WHERE kind='workspace' AND id=?").run(base.workspace_id)
        for(const card of this.store.list<OrchCard>('card',10000))if(card.source.workspace_id===base.workspace_id){
          const keep=card.source.source_kind==='feishu'?!!card.source.chat_id&&binding.feishu_chat_ids?.includes(card.source.chat_id):base.repo&&sameRepo(base.repo,repo)
          this.store.put('card',card.id,{...card,source:{...card.source,workspace_id:keep?workspaceId:null,actions:keep?card.source.actions:card.source.actions.filter(action=>action!=='run')}})
        }
      }
      this.store.bind(binding);this.#syncRepos()
    })
  }
  unbind(raw:unknown):void {
    const q=z.object({workspace_id:id}).strict().parse(raw),workspace=this.store.get<WorkspaceBinding>('workspace',q.workspace_id)
    if(workspace?.busy_worker_id)throw Error('project_busy')
    this.store.transaction(()=>{this.store.db.prepare("DELETE FROM records WHERE kind='workspace' AND id=?").run(q.workspace_id);this.#syncRepos();this.store.audit('workspace_unbound',q.workspace_id)})
  }
  #syncRepos():void {
    const github:OrchSnapshot['github']=this.store.snapshot().github
    const repos=[...new Set(this.store.list<WorkspaceBinding>('workspace',256).flatMap(item=>item.repo?[`${item.repo.owner}/${item.repo.name}`]:[]))]
    if(repos.length>50)throw Error('github_repo_capacity')
    this.store.put('config','github',{...github,bound_repos:repos})
  }
}
