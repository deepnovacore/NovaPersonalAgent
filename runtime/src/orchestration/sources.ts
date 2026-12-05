import {createHash} from 'node:crypto'
import {SensitiveContentPolicy} from '../memory/sensitivity.js'
import type {OrchCard,SourceKind,OrchWorkspace} from './contracts.js'

const sensitivity=new SensitiveContentPolicy()
export const digest=(value:string):string=>createHash('sha256').update(value).digest('hex')
export function externalText(value:unknown,max=240):string {
  const text=typeof value==='string'?value:''
  const scrubbed=sensitivity.scrub('orchestration_external',text)
  const safe=scrubbed.kind==='clean'?text:scrubbed.kind==='redacted'?scrubbed.value:'[redacted]'
  return safe.replace(/[\x00-\x1f\x7f]/gu,' ').slice(0,max)
}
export function githubRepo(value:string):NonNullable<OrchWorkspace['repo']> {
  const url=new URL(value)
  const match=/^\/([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+?)(?:\.git)?\/?$/u.exec(url.pathname)
  if(url.protocol!=='https:'||url.hostname!=='github.com'||url.port||url.username||url.password||url.search||url.hash||!match||match[1]==='.'||match[1]==='..'||match[2]==='.'||match[2]==='..')throw Error('github_repo_invalid')
  return {owner:match[1]!,name:match[2]!,url:`https://github.com/${match[1]}/${match[2]}`}
}
export function githubWorkItem(ref:string):{repo:string;kind:'issue'|'pull';number:string}|null {
  const match=/^https:\/\/github\.com\/([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)\/(issues|pull)\/([1-9]\d*)$/u.exec(ref)
  return match?{repo:match[1]!,kind:match[2]==='issues'?'issue':'pull',number:match[3]!}:null
}
export function eventCard(source:SourceKind,ref:string,key:string,revision:string,title:unknown,text:unknown,workspaceId:string|null,at=new Date().toISOString(),chat:{id:string;name:string}|null=null):OrchCard {
  const safeTitle=externalText(title,120)||'新的工作事项'
  return {id:digest(`${source}:${key}`),title:safeTitle,why_now:externalText(text),facts:[externalText(text)],next_steps:['只读分析来源内容并给出建议'],links:ref.startsWith('https://')?[{label:'查看来源',url:ref.slice(0,500)}]:[],steps_text:null,worker_id:null,created_at:at,updated_at:at,source:{source_kind:source,source_ref:ref.slice(0,512),dedupe_key:key.slice(0,512),revision:digest(revision),workspace_id:workspaceId,chat_id:chat?chat.id.slice(0,128):null,chat_name:chat?externalText(chat.name,120):null,disposition:'suggest',observe_note:null,actions:workspaceId?['run','steps','dismiss']:['steps','dismiss']}}
}
