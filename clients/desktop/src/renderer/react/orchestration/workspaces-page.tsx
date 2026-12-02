import React,{useEffect,useState} from 'react'
import {Button} from '@radix-ui/themes'
import {FolderGit2,Plus,Pencil,ExternalLink,AlertTriangle,ArrowLeft,Inbox,MessageSquare} from 'lucide-react'
import {t} from '../../locale.mjs'
import {useOrch} from './context'
import {httpsURL,CardFeed} from './cards'
import type {AcpBackend,OrchWorkspace} from './types'
import {unwrapList,workspaceCards,unboundCards,pendingRepoCount} from './types'
import {Skeleton,Tag} from './ui'
import {BackendInfo} from './backend-info'
import {WorkspaceForm} from './workspace-form'

const LABEL:Record<string,string>={opencode:'OpenCode',codex:'Codex'}

function WorkspaceCard({workspace,backends,onEdit,onOpen}:{workspace:OrchWorkspace;backends:AcpBackend[];onEdit:()=>void;onOpen:()=>void}){
 const {openWorker,openFeishuChat,orch}=useOrch(),pending=pendingRepoCount(orch,workspace.workspace_id),total=workspaceCards(orch,workspace.workspace_id).length,incomplete=!workspace.repo,busy=workspace.busy_worker_id,backend=backends.find(b=>b.id===workspace.backend)
 const link=workspace.repo?httpsURL(workspace.repo.url):null
 return <li className="orch-ws-card" data-state={incomplete?'incomplete':busy?'busy':'idle'}>
  <button type="button" className="orch-ws-edit" aria-label={t(incomplete?'补全工作区 {0}':'编辑工作区 {0}',workspace.name)} onClick={onEdit}><Pencil size={14} aria-hidden="true"/></button>
  <h3>{workspace.name}</h3>
  <dl>
   <dt>{t('Git 仓库')}</dt><dd>{workspace.repo?(link?<a href={link} target="_blank" rel="noreferrer noopener">{workspace.repo.owner}/{workspace.repo.name}<ExternalLink size={11} aria-hidden="true"/></a>:`${workspace.repo.owner}/${workspace.repo.name}`):<span className="orch-warn-text">{t('未设置')}</span>}</dd>
   <dt>{t('本地目录')}</dt><dd className="orch-mono">{workspace.directory_label}</dd>
   <dt>{t('编码智能体')}</dt><dd>{LABEL[workspace.backend]??workspace.backend}{backend&&!backend.installed&&<Tag tone="warn">{t('未安装')}</Tag>}<BackendInfo backend={workspace.backend}/></dd>
   {!!workspace.feishu_chat_ids?.length&&<><dt>{t('飞书会话')}</dt><dd className="orch-ws-chats">{workspace.feishu_chat_ids.map(id=>{
    const chat=orch?.feishu.chats.find(item=>item.chat_id===id)
    const name=chat?.name??t('已取消关注的会话')
    return chat?.selected&&openFeishuChat?<Button key={id} size="1" variant="soft" color="gray" type="button" className="orch-card-link" onClick={()=>openFeishuChat(id)}><MessageSquare size={12} aria-hidden="true"/>{name}</Button>:<Tag key={id}>{name}</Tag>
   })}</dd></>}
  </dl>
  {incomplete?<button type="button" className="orch-ws-status" data-tone="warn" onClick={onEdit}><AlertTriangle size={13} aria-hidden="true"/>{t('配置不完整，点击补全')}</button>
   :busy?<button type="button" className="orch-ws-status" data-tone="progress" onClick={()=>openWorker(busy)}>{t('智能体运行中 · 查看')}</button>
   :<span className="orch-ws-status" data-tone="ok">{t('空闲')}</span>}
  <button type="button" className="orch-ws-pending" data-empty={pending===0} aria-label={t('查看 {0} 的事件，{1} 项待处理',workspace.name,pending)} onClick={onOpen}>{pending>0?<span className="orch-ws-badge">{pending}</span>:<Inbox size={13} aria-hidden="true"/>}{t(total?'查看事件':'暂无事件')}</button>
 </li>
}

export function WorkspacesPage({workspaceId,onWorkspace}:{workspaceId?:string|null;onWorkspace?:(id:string|null)=>void}={}){
 const {orch,command}=useOrch(),[editing,setEditing]=useState<OrchWorkspace|'new'|null>(null),[localDetailId,setLocalDetailId]=useState<string|null>(null),[allUnbound,setAllUnbound]=useState(false),[backends,setBackends]=useState<AcpBackend[]>([])
 useEffect(()=>{command('orch.workspace.backends').then(r=>setBackends(unwrapList<AcpBackend>(r,'backends'))).catch(()=>{ /* installed state is advisory */ })},[])
 if(!orch)return <section className="orch-page"><Skeleton/></section>
 const detailId=workspaceId===undefined?localDetailId:workspaceId,setDetailId=onWorkspace??setLocalDetailId
 const detail=detailId?orch.workspaces.find(w=>w.workspace_id===detailId)??null:null
 if(detail){
  const cards=workspaceCards(orch,detail.workspace_id)
  return <section className="orch-page orch-ws-detail" aria-label={t('工作区事件')}>
   <header className="orch-ws-detail-head"><button type="button" className="orch-back" onClick={()=>setDetailId(null)}><ArrowLeft size={14} aria-hidden="true"/>{t('返回工作区')}</button><h2>{detail.name}</h2>{detail.repo&&<span className="orch-sub">{detail.repo.owner}/{detail.repo.name}</span>}</header>
   {cards.length?<CardFeed cards={cards}/>:<p className="orch-lead" role="status">{t('这个工作区暂时没有待处理的事件。')}</p>}
  </section>
 }
 const unbound=unboundCards(orch)
 const current=editing&&editing!=='new'?orch.workspaces.find(w=>w.workspace_id===editing.workspace_id)??null:null
 return <section className="orch-page" aria-label={t('工作区')}>
  <header className="orch-page-head"><div><h2>{t('工作区')}</h2><p className="orch-sub">{t('每个工作区把一个 Git 仓库、本地目录和编码智能体绑在一起。')}</p></div></header>
  {editing&&<WorkspaceForm key={current?.workspace_id??'new'} workspace={current??undefined} onClose={()=>setEditing(null)}/>}
  <ul className="orch-ws-grid">
   {orch.workspaces.map(workspace=><WorkspaceCard key={workspace.workspace_id} workspace={workspace} backends={backends} onEdit={()=>setEditing(workspace)} onOpen={()=>setDetailId(workspace.workspace_id)}/>)}
   <li><button type="button" className="orch-ws-new" onClick={()=>setEditing('new')}><Plus size={18} aria-hidden="true"/><span>{t('新建工作区')}</span></button></li>
  </ul>
  {unbound.length>0&&<section className="orch-ws-unbound" aria-label={t('未绑定仓库的事件')}><h3 className="orch-section-title">{t('未绑定工作区的 GitHub 事件')}</h3><CardFeed cards={allUnbound?unbound:unbound.slice(0,5)}/>{unbound.length>5&&<Button variant="ghost" size="2" onClick={()=>setAllUnbound(v=>!v)}>{allUnbound?t('收起'):t('显示全部 {0} 条',unbound.length)}</Button>}</section>}
  {!orch.workspaces.length&&<p className="orch-lead"><FolderGit2 size={14} aria-hidden="true"/> {t('还没有工作区。新建一个即可让智能体在本地处理仓库任务。')}</p>}
 </section>
}
