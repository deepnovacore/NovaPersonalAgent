import React,{useEffect,useMemo,useRef,useState} from 'react'
import {Button} from '@radix-ui/themes'
import {FolderOpen,Check,Search} from 'lucide-react'
import {t} from '../../locale.mjs'
import {useOrch} from './context'
import {ChatPicker} from './chat-picker'
import type {AcpBackend,FeishuChatChoice,GithubRepoChoice,OrchWorkspace} from './types'
import {unwrapList} from './types'
import {ErrorBox,errorText} from './ui'
import {BackendInfo} from './backend-info'

const REPO_URL=/^https:\/\/github\.com\/([\w.-]+)\/([\w.-]+?)(?:\.git)?\/?$/u,REPO_SLUG=/^([\w.-]+)\/([\w.-]+)$/u
/** Accepts `owner/name` or an https GitHub URL; anything else is not a repository. */
export const parseRepo=(value:string)=>{const text=value.trim(),match=REPO_URL.exec(text)??REPO_SLUG.exec(text);return match?`${match[1]}/${match[2]}`:null}
const ERRORS:Record<string,string>={workspace_remote_mismatch:'所选目录的 origin 与仓库不一致',workspace_not_git_repo:'所选目录不是 git 仓库',workspace_not_git_root:'请选择 git 仓库的根目录',workspace_remote_missing:'该目录没有 origin 远端',workspace_remote_unsupported:'目录的 origin 不是 GitHub 仓库',workspace_directory_already_bound:'该目录已绑定到另一个工作区',github_repo_already_bound:'该仓库已绑定到另一个工作区',project_busy:'智能体正在运行，暂时不能修改',workspace_invalid:'目录无效',workspace_chat_already_bound:'该飞书会话已绑定到其他工作区，请先解绑'}
const readable=(error:any)=>{const raw=String(error?.refusal_code??error?.message??''),code=Object.keys(ERRORS).find(key=>raw.includes(key));return code?t(ERRORS[code]):errorText(error)}
type Check={state:'idle'|'checking'|'ok'|'error';message:string;label?:string}

export function WorkspaceForm({workspace,onClose}:{workspace?:OrchWorkspace;onClose:()=>void}){
 const {command,api,openWorker,orch}=useOrch(),locked=Boolean(workspace?.busy_worker_id)
 const initialRepo=workspace?.repo?`${workspace.repo.owner}/${workspace.repo.name}`:''
 const [name,setName]=useState(workspace?.name??''),[repoText,setRepoText]=useState(initialRepo),[query,setQuery]=useState(''),[dir,setDir]=useState<string|null>(null)
 const [backend,setBackend]=useState(workspace?.backend??''),[backends,setBackends]=useState<AcpBackend[]|null>(null),[repos,setRepos]=useState<GithubRepoChoice[]>([])
 const [chatIds,setChatIds]=useState(workspace?.feishu_chat_ids??[])
 const followed=orch?.feishu.chats.filter(chat=>chat.selected)??[]
 const hasFollowed=followed.length>0
 const [chatKinds,setChatKinds]=useState<Map<string,FeishuChatChoice['kind']>>(()=>new Map())
 useEffect(()=>{
  if(!hasFollowed)return
  let live=true
  command('orch.feishu.chats').then(result=>{
   if(live)setChatKinds(new Map(unwrapList<FeishuChatChoice>(result,'chats').map(chat=>[chat.chat_id,chat.kind])))
  }).catch(()=>{ /* previously selected chats can still be edited */ })
  return()=>{live=false}
 },[command,hasFollowed])
 const chatChoices:FeishuChatChoice[]=[
  ...followed.map(chat=>({...chat,kind:chatKinds.get(chat.chat_id)??'unknown'})),
  ...chatIds.filter(id=>!followed.some(chat=>chat.chat_id===id)).map(id=>({chat_id:id,name:t('已取消关注的会话'),kind:'unknown' as const,last_active:null,selected:false})),
 ]
 const boundElsewhere=new Map<string,string>()
 for(const other of orch?.workspaces??[]){
  if(other.workspace_id===workspace?.workspace_id)continue
  for(const id of other.feishu_chat_ids??[])boundElsewhere.set(id,other.name)
 }
 const chatChanged=chatIds.join(',')!==(workspace?.feishu_chat_ids??[]).join(',')
 const [check,setCheck]=useState<Check>(workspace?{state:'ok',message:'',label:workspace.directory_label}:{state:'idle',message:''}),[error,setError]=useState(''),[busy,setBusy]=useState(false),[discard,setDiscard]=useState(false)
 const repo=parseRepo(repoText),dirty=name!==(workspace?.name??'')||repoText!==initialRepo||dir!==null||backend!==(workspace?.backend??'')||chatChanged
 useEffect(()=>{command('orch.workspace.backends').then(r=>{const list=unwrapList<AcpBackend>(r,'backends').filter(b=>['opencode','codex'].includes(b.id));setBackends(list);if(!workspace)setBackend(list.find(b=>b.installed)?.id??'')}).catch(e=>setError(errorText(e)))
  command('orch.github.repos').then(r=>setRepos(unwrapList<GithubRepoChoice>(r,'repos'))).catch(()=>{ /* pasting a URL still works */ })},[])
 // Each check carries a sequence number so a slow earlier answer can never overwrite a newer one; typing is debounced.
 const sequence=useRef(0),debounce=useRef<ReturnType<typeof setTimeout>|undefined>(undefined)
 useEffect(()=>()=>{sequence.current++;clearTimeout(debounce.current)},[])
 const verify=async(directory:string,slug:string|null,delay=0)=>{
  const mine=++sequence.current;clearTimeout(debounce.current)
  if(!slug){setCheck({state:'idle',message:''});return}
  setCheck({state:'checking',message:''})
  if(delay)await new Promise<void>(resolve=>{debounce.current=setTimeout(resolve,delay)})
  if(mine!==sequence.current)return
  try{const r:any=await command('orch.workspace.validate',{directory,repo_url:`https://github.com/${slug}`});if(mine===sequence.current)setCheck({state:'ok',message:'',label:r.directory_label})}catch(e){if(mine===sequence.current)setCheck({state:'error',message:readable(e)})}
 }
 const pick=async()=>{try{const chosen=await api?.personal?.chooseWorkspaceDirectory?.();if(!chosen)return;setDir(chosen);if(!name)setName(chosen.split('/').filter(Boolean).pop()??'');void verify(chosen,repo)}catch(e){setCheck({state:'error',message:readable(e)})}}
 const recheck=(slug:string|null,delay=0)=>{if(dir)void verify(dir,slug,delay);else if(workspace&&slug!==initialRepo){sequence.current++;setCheck({state:'error',message:t('更换仓库后请重新选择本地目录')})}else if(workspace)setCheck({state:'ok',message:'',label:workspace.directory_label})}
 const choose=(slug:string)=>{setRepoText(slug);setQuery('');recheck(slug)}
 const typed=(value:string)=>{setRepoText(value);recheck(parseRepo(value),400)}
 const matches=useMemo(()=>{const q=query.trim().toLowerCase();return repos.filter(r=>!q||r.full_name.toLowerCase().includes(q)).slice(0,6)},[repos,query])
 const missing=[!repo&&t('Git 仓库'),!(dir||workspace)&&t('本地目录'),!backend&&t('编码智能体')].filter(Boolean) as string[]
 const valid=missing.length===0&&check.state==='ok'&&Boolean(name.trim())&&!locked
 const save=async()=>{
  if(!valid||!repo)return;setBusy(true);setError('')
  try{
   const base={name:name.trim(),repo_url:`https://github.com/${repo}`,backend,...(chatChanged?{feishu_chat_ids:chatIds}:{})}
   await command('orch.workspace.bind',workspace?{workspace_id:workspace.workspace_id,...base,...(dir?{directory:dir}:{})}:{...base,directory:dir});onClose()
  }catch(e){setError(readable(e))}finally{setBusy(false)}
 }
 const cancel=()=>{if(dirty&&!discard){setDiscard(true);return}onClose()}
 const remove=async()=>{if(!workspace||locked)return;setBusy(true);try{await command('orch.workspace.unbind',{workspace_id:workspace.workspace_id});onClose()}catch(e){setError(readable(e))}finally{setBusy(false)}}
 return <form className="orch-bind orch-wsform" aria-label={t(workspace?'编辑工作区':'新建工作区')} onSubmit={event=>{event.preventDefault();void save()}}>
  <header><h3>{t(workspace?'编辑工作区':'新建工作区')}</h3></header>
  {locked&&<ErrorBox message={t('智能体正在这个工作区运行，完成或取消后才能修改。')}/>}
  {locked&&workspace?.busy_worker_id&&<Button type="button" variant="soft" onClick={()=>openWorker(workspace.busy_worker_id!)}>{t('查看智能体')}</Button>}
  <label className="orch-field"><span>{t('名称')}</span><input className="orch-input" value={name} maxLength={80} disabled={locked} onChange={event=>setName(event.target.value)}/></label>
  <div className="orch-field"><label htmlFor="ws-repo">{t('Git 仓库')}</label>
   <input id="ws-repo" className="orch-input" value={repoText} disabled={locked} placeholder="https://github.com/owner/name" aria-invalid={Boolean(repoText)&&!repo} onChange={event=>typed(event.target.value)}/>
   {repoText&&!repo&&<span className="orch-field-error" role="alert">{t('请输入 owner/name 或 https://github.com/owner/name')}</span>}
   {repos.length>0&&!locked&&<><div className="orch-search"><Search size={14} aria-hidden="true"/><input type="search" value={query} onChange={event=>setQuery(event.target.value)} placeholder={t('从已授权仓库中搜索')} aria-label={t('搜索仓库')} maxLength={80}/></div>
    {query&&<ul className="orch-chat-options" role="listbox" aria-label={t('仓库')}>{matches.map(r=><li key={r.full_name} role="option" aria-selected={repo===r.full_name}><button type="button" onClick={()=>choose(r.full_name)}><span>{r.full_name}</span></button></li>)}{!matches.length&&<li className="orch-sub" role="status">{t('没有匹配的仓库。')}</li>}</ul>}</>}
  </div>
  <div className="orch-field"><span>{t('本地目录')}</span>
   <Button type="button" variant="soft" size="2" disabled={locked} onClick={()=>void pick()}><FolderOpen size={14}/>{dir||workspace?t('更换目录'):t('选择目录')}</Button>
   {check.label&&<span className="orch-sub">{check.label}</span>}
   {check.state==='checking'&&<span className="orch-sub" role="status">{t('正在校验…')}</span>}
   {check.state==='ok'&&dir&&<span className="orch-ok"><Check size={13}/>{t('目录与仓库匹配')}</span>}
   {check.state==='error'&&<span className="orch-field-error" role="alert">{check.message}</span>}
  </div>
  <fieldset className="orch-field" disabled={locked}><legend>{t('编码智能体')}</legend>
   {!backends?<p className="orch-sub" role="status">{t('加载中…')}</p>:<div className="orch-backends" role="radiogroup" aria-label={t('编码智能体')}>{backends.map(b=><div key={b.id} className="orch-backend-choice"><button type="button" role="radio" aria-checked={backend===b.id} disabled={locked||!b.installed} data-active={backend===b.id} onClick={()=>setBackend(b.id)}><strong>{b.label}</strong><span>{b.installed?(b.version??t('已安装')):t('未安装，无法选择')}</span></button><BackendInfo backend={b.id}/></div>)}</div>}
  </fieldset>
  {(followed.length>0||chatIds.length>0)&&<fieldset className="orch-field" disabled={locked}><legend>{t('绑定飞书会话')}</legend>
   <ChatPicker boundElsewhere={boundElsewhere} chats={chatChoices} selected={chatIds} onChange={setChatIds}/>
  </fieldset>}
  {missing.length>0&&<p className="orch-sub" role="status">{t('还需要填写：{0}',missing.join('、'))}</p>}
  {error&&<ErrorBox message={error}/>}
  <footer>{workspace&&<Button type="button" variant="ghost" color="red" disabled={locked||busy} onClick={()=>void remove()}>{t('解除绑定')}</Button>}<span className="orch-spacer"/>
   <Button type="button" variant="ghost" onClick={cancel}>{discard?t('放弃修改'):t('取消')}</Button><Button type="submit" disabled={!valid||busy} aria-busy={busy}>{t('保存')}</Button></footer>
 </form>
}
