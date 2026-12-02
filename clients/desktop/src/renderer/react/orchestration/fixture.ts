import type {OrchPolicy,OrchSnapshot,OrchWorkspace,WorkerThreadItem} from './types'
import {BACKENDS,REPOS,STREAM_LINES,activeCards,activeThread,activeWorkers,ago,chatChoices,type Scenario,SCENARIOS} from './fixture-data'

/** Dev-only: on when the preload exposes orchFixture (NOVA_ORCH_FIXTURE=1) or the URL has ?orch_fixture=<scenario>. Never on by default. */
export function fixtureScenario(win:any=globalThis):Scenario|null{
 try{
  const param=new URLSearchParams(win.location?.search??'').get('orch_fixture')
  if(param)return (SCENARIOS as readonly string[]).includes(param)?param as Scenario:'active'
  const flag=win.novaPersonalAgentDesktop?.orchFixture
  if(flag)return (SCENARIOS as readonly string[]).includes(flag)?flag as Scenario:'active'
 }catch{}
 return null
}
const POLICIES=():OrchPolicy[]=>[
 {source:'github',mode:'suggest',daily_budget:10,allowed_actions:['analyze']},
 {source:'feishu',mode:'observe',daily_budget:5,allowed_actions:['analyze','draft']},
 {source:'agent',mode:'off',daily_budget:0,allowed_actions:[]},
]
const WORKSPACES=():OrchWorkspace[]=>[
 {workspace_id:'ws-desktop',name:'nova-desktop',repo:{owner:'example-org',name:'nova-desktop',url:'https://github.com/example-org/nova-desktop'},directory_label:'~/code/nova-desktop',backend:'opencode',default_branch:'main',busy_worker_id:'w-approve'},
 {workspace_id:'ws-docs',name:'docs-site',repo:{owner:'example-org',name:'docs-site',url:'https://github.com/example-org/docs-site'},directory_label:'~/code/docs-site',backend:'codex',default_branch:'main',busy_worker_id:'w-work',feishu_chat_ids:['oc_demo_1']},
  {workspace_id:'ws-tools',name:'release-tools',repo:{owner:'example-org',name:'release-tools',url:'https://github.com/example-org/release-tools'},directory_label:'~/code/release-tools',backend:'opencode',default_branch:'trunk',busy_worker_id:null},
  {workspace_id:'ws-legacy',name:'notes',repo:null,directory_label:'~/scratch/notes',backend:'opencode',default_branch:null,busy_worker_id:null},
]
export type Fixture=ReturnType<typeof createFixture>
/** `many` is `active` with every demo chat followed, so the chat filter becomes a dropdown. */
export function createFixture(requested:Scenario){
 const scenario:Scenario=requested==='many'?'active':requested
 const listeners=new Set<()=>void>(),threads=new Map<string,WorkerThreadItem[]>()
 const full=scenario==='active'||scenario==='error'
 let state:OrchSnapshot={
  revision:1,plugins:[],workspaces:full?WORKSPACES():[],workers:full?activeWorkers():[],policies:POLICIES(),cards:full?activeCards():[],
  github:{state:scenario==='active'?'ready':scenario==='error'?'error':'disconnected',login:scenario==='active'?'octo-demo':null,bound_repos:scenario==='active'?['example-org/nova-desktop','example-org/docs-site']:[],last_poll_at:scenario==='active'?ago(3):null,error:scenario==='error'?'gh 登录已过期，请重新连接。':null},
  feishu:{state:scenario==='active'?'ready':scenario==='error'?'error':'needs_setup',chats:chatChoices(requested==='many'?Array.from({length:12},(_,i)=>`oc_demo_${i}`):scenario==='active'?['oc_demo_0','oc_demo_1','oc_demo_2','oc_demo_5']:[]),last_event_at:scenario==='active'?ago(8):null,error:scenario==='error'?'lark-cli 事件连接中断。':null},
 }
 state.plugins=[
  {id:'feishu-work',title:'飞书工作',icon:'message-square',tab:{id:'feishu-work',label:'飞书工作'},event_sources:['feishu'],needs_setup:state.feishu.state==='needs_setup'},
  {id:'github',title:'GitHub',icon:'git-pull-request',tab:null,event_sources:['github'],needs_setup:state.github.state==='disconnected'},
  {id:'agents',title:'智能体',icon:'bot',tab:{id:'agents',label:'智能体'},event_sources:[],needs_setup:false},
 ]
 const set=(patch:Partial<OrchSnapshot>)=>{state={...state,...patch,revision:state.revision+1};for(const l of listeners)l()}
 const thread=(id:string)=>{if(!threads.has(id))threads.set(id,activeThread(id));return threads.get(id)!}
 const find=(id:string)=>state.workers.find(w=>w.worker_id===id)
 const patchWorker=(id:string,patch:object)=>set({workers:state.workers.map(w=>w.worker_id===id?{...w,...patch,updated_at:ago(0)}:w)})
 let streamed=0
 const stream=setInterval(()=>{
  const items=thread('w-work');if(streamed>=STREAM_LINES.length||find('w-work')?.state!=='working')return
  items.push({...STREAM_LINES[streamed++],at:ago(0)} as WorkerThreadItem);for(const l of listeners)l()
 },4000)
  async function command(method:string,p:any={}):Promise<any>{
  await new Promise(r=>setTimeout(r,scenario==='error'&&method==='orch.github.repos'?50:120))
  switch(method){
   case 'orch.workspace.list':return {workspaces:state.workspaces}
   case 'orch.workspace.backends':return {backends:BACKENDS}
    case 'orch.workspace.validate':{
     // The fixture stands in for the real `git remote get-url origin` check: the directory name must be the repository name.
     const repo=String(p.repo_url??'').replace(/^https:\/\/github.com\//,'').split('/'),directory=String(p.directory).split('/').filter(Boolean).pop()
     if(!repo[0]||!repo[1]||repo[1]!==directory)throw Error('workspace_remote_mismatch')
     return {directory_label:'~/'+directory,origin:{owner:repo[0],name:repo[1],url:p.repo_url}}}
    case 'orch.workspace.bind':{
     if(p.workspace_id){
      const repo=p.repo_url?String(p.repo_url).replace(/^https:\/\/github.com\//,'').split('/'):null
      set({workspaces:state.workspaces.map(workspace=>workspace.workspace_id===p.workspace_id?{...workspace,name:p.name??workspace.name,backend:p.backend??workspace.backend,repo:repo?{owner:repo[0],name:repo[1],url:p.repo_url}:workspace.repo,directory_label:p.directory?'~/'+String(p.directory).split('/').pop():workspace.directory_label}:workspace)});return {workspaces:state.workspaces}}
    const id=`ws-${Date.now()}`,repo=p.repo_url?String(p.repo_url).replace(/^https:\/\/github.com\//,'').split('/'):null
     set({workspaces:[...state.workspaces,{workspace_id:id,name:p.name,repo:repo?{owner:repo[0],name:repo[1],url:p.repo_url}:null,directory_label:'~/'+String(p.directory).split('/').pop(),backend:p.backend,default_branch:'main',busy_worker_id:null}]});return {workspaces:state.workspaces}}
    case 'orch.workspace.unbind':set({workspaces:state.workspaces.filter(w=>w.workspace_id!==p.workspace_id)});return {workspaces:state.workspaces}
   case 'orch.github.status':return state.github
   case 'orch.github.connect':if(scenario==='error')throw Error('未检测到本机 gh 登录，请先运行 gh auth login。');set({github:{state:'ready',login:'octo-demo',bound_repos:[],last_poll_at:ago(0),error:null}});return state.github
    case 'orch.github.disconnect':set({github:{state:'disconnected',login:null,bound_repos:[],last_poll_at:null,error:null}});return state.github
   case 'orch.github.repos':if(scenario==='error')throw Error('读取仓库列表失败');return {repos:REPOS.map(r=>({...r,bound_workspace_id:state.workspaces.find(w=>w.repo&&`${w.repo.owner}/${w.repo.name}`===r.full_name)?.workspace_id??null}))}
    case 'orch.github.bind_repo':set({github:{...state.github,bound_repos:[...new Set([...state.github.bound_repos,p.repo])]}});return state.github
    case 'orch.github.poll_now':set({github:{...state.github,last_poll_at:ago(0)}});return state.github
   case 'orch.feishu.status':return state.feishu
   case 'orch.feishu.chats':return {chats:state.feishu.chats}
    case 'orch.feishu.configure':set({feishu:{...state.feishu,state:'ready',chats:state.feishu.chats.map(c=>({...c,selected:p.chat_ids.includes(c.chat_id)}))}});return state.feishu
    case 'orch.feishu.pause':set({feishu:{...state.feishu,state:'paused'}});return state.feishu
    case 'orch.feishu.resume':set({feishu:{...state.feishu,state:'ready'}});return state.feishu
    case 'orch.policy.set':set({policies:state.policies.map(x=>x.source===p.source?{...x,...p}:x)});return {policies:state.policies}
   case 'orch.card.act':{
    const c=state.cards.find(x=>x.id===p.card_id);if(!c)throw Error('card_not_found')
    if(c.source.revision!==p.revision)throw Error('revision_conflict')
     const upd=(patch:object,source:object={})=>set({cards:state.cards.map(x=>x.id===c.id?{...x,...patch,source:{...x.source,...source}}:x)})
    if(p.action==='dismiss')upd({},{disposition:'dismissed'})
    else if(p.action==='steps')upd({steps_text:'1. 先确认问题范围与复现条件。\n2. 在本地工作区创建分支并修改。\n3. 运行相关测试后再决定是否提交。'})
    else{
     const feishu=c.source.source_kind==='feishu'
     const ws=feishu?state.workspaces.find(w=>w.feishu_chat_ids?.includes(c.source.chat_id??'')):state.workspaces.find(w=>w.workspace_id===c.source.workspace_id)??state.workspaces[0]
     const id=`w-${Date.now()}`
     set({workers:[{worker_id:id,task_id:null,workspace_id:ws?.workspace_id??null,workspace_name:ws?.name??'',backend:ws?.backend??'nova',title:c.title,state:'working',controller:'router',origin:{source:c.source.source_kind,card_id:c.id},started_at:ago(0),updated_at:ago(0),last_report:null},...state.workers]})
      threads.set(id,[{kind:'message',role:'router',text:'任务已交给智能体。',at:ago(0)}])
      upd({worker_id:id},{disposition:'running',actions:[]})
      return find(id)
     }
     return state.cards.find(card=>card.id===p.card_id)
   }
   case 'orch.worker.get':{
    const w=find(p.worker_id);if(!w)throw Error('worker_not_found')
    const items=thread(p.worker_id),after=p.after??0
    return {worker:w,thread:items.slice(after),next:items.length}
   }
    case 'orch.worker.input':thread(p.worker_id).push({kind:'message',role:'user',text:String(p.text),at:ago(0)});patchWorker(p.worker_id,{controller:'user'});return {worker:find(p.worker_id),input_status:'accepted'}
    case 'orch.worker.cancel':patchWorker(p.worker_id,{state:'cancelled'});return find(p.worker_id)
    case 'orch.worker.handback':patchWorker(p.worker_id,{controller:'router'});return find(p.worker_id)
    case 'orch.worker.resolve':{
     // Release is only allowed for a worker whose result is unknown; anything else is not resolvable.
     if(find(p.worker_id)?.state!=='unknown')throw Error('worker_not_resolvable')
     patchWorker(p.worker_id,{state:'failed'});return find(p.worker_id)}
   case 'orch.worker.permission':{
    const item=thread(p.worker_id).find(i=>i.kind==='permission'&&i.request_id===p.request_id)
     if(item&&item.kind==='permission')thread(p.worker_id).push({...item,decision:p.allow?'allowed':'denied',at:ago(0)})
     patchWorker(p.worker_id,{state:'working'});return {accepted:!!item}
   }
  }
  throw Error(`unknown_method:${method}`)
 }
  return {command,snapshot:()=>state,subscribe:(l:()=>void)=>{listeners.add(l);return()=>{listeners.delete(l)}},dispose:()=>clearInterval(stream),scenario}
}
