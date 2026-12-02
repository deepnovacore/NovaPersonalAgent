import type {AcpBackend,FeishuChatChoice,GithubRepoChoice,OrchCard,OrchSnapshot,WorkerThreadItem,WorkerView} from './types'

/** Synthetic development data only. Never copy real chats, repos or people here. */
export type Scenario='active'|'empty'|'setup'|'error'|'many'
export const SCENARIOS:readonly Scenario[]=['active','empty','setup','error','many']
export const ago=(minutes:number)=>new Date(Date.now()-minutes*60_000).toISOString()

const PLUGINS=[
 {id:'feishu-work',title:'飞书工作',icon:'message-square',tab:{id:'feishu-work',label:'飞书工作'},event_sources:['feishu'],needs_setup:true},
 {id:'github',title:'GitHub',icon:'git-pull-request',tab:null,event_sources:['github'],needs_setup:true},
 {id:'agents',title:'智能体',icon:'bot',tab:{id:'agents',label:'智能体'},event_sources:[],needs_setup:false},
] as OrchSnapshot['plugins']

export const BACKENDS:AcpBackend[]=[
 {id:'opencode',label:'OpenCode',installed:true,version:'1.4.2'},
 {id:'codex',label:'Codex',installed:true,version:'0.58.0'},
 {id:'gemini',label:'Gemini CLI',installed:false,version:null},
]
const CHAT_NAMES:[string,'group'|'p2p',number][]=[
 ['产品评审群','group',6],['桌面端研发','group',14],['发布协调','group',35],['周五复盘','group',180],['设计走查','group',300],
 ['林夏','p2p',22],['陈默','p2p',95],['客户成功小组','group',600],['基础设施值班','group',1300],['新人答疑','group',2900],
 ['王朔','p2p',4000],['季度 OKR 讨论','group',5200],
]
export const chatChoices=(selected:string[]=[]):FeishuChatChoice[]=>CHAT_NAMES.map(([name,kind,minutes],index)=>({chat_id:`oc_demo_${index}`,name,kind,last_active:ago(minutes),selected:selected.includes(`oc_demo_${index}`)}))
export const REPOS:GithubRepoChoice[]=[
 {full_name:'example-org/nova-desktop',description:'桌面客户端与本地运行时',private:true,updated_at:ago(40),default_branch:'main',bound_workspace_id:'ws-desktop'},
 {full_name:'example-org/docs-site',description:'产品文档站点',private:false,updated_at:ago(600),default_branch:'main',bound_workspace_id:'ws-docs'},
 {full_name:'example-org/release-tools',description:'打包、签名与发布脚本',private:true,updated_at:ago(2600),default_branch:'trunk',bound_workspace_id:'ws-tools'},
 {full_name:'example-org/design-tokens',description:'设计变量与图标源文件',private:false,updated_at:ago(9000),default_branch:'main',bound_workspace_id:null},
 {full_name:'octo-demo/dotfiles',description:'',private:true,updated_at:ago(20000),default_branch:'main',bound_workspace_id:null},
]
const report=(id:string,state:'progress'|'waiting'|'ready'|'blocked'|'failed'|'dropped',summary:string,minutes:number,attention:{kind:'approval'|'question';prompt:string}|null=null)=>({report_id:id,state,summary,attention,evidence_refs:[],at:ago(minutes)})
const worker=(partial:Partial<WorkerView>&Pick<WorkerView,'worker_id'|'workspace_id'|'workspace_name'|'backend'|'title'|'state'>):WorkerView=>({task_id:null,controller:'router',origin:{source:'user',card_id:null},started_at:ago(30),updated_at:ago(1),last_report:null,...partial})

export function activeWorkers():WorkerView[]{return [
 worker({worker_id:'w-approve',workspace_id:'ws-desktop',workspace_name:'nova-desktop',backend:'opencode',title:'修复设置页窗口缩放时的布局溢出',state:'waiting',origin:{source:'github',card_id:'c-gh-1'},started_at:ago(26),updated_at:ago(2),last_report:report('r1','waiting','已定位到 grid 最小宽度问题，需要运行测试套件确认。',2,{kind:'approval',prompt:'允许运行 npm run test:react？'})}),
 worker({worker_id:'w-work',workspace_id:'ws-docs',workspace_name:'docs-site',backend:'codex',title:'整理发布说明草稿',state:'working',origin:{source:'feishu',card_id:'c-fs-3'},started_at:ago(9),updated_at:ago(0),last_report:report('r2','progress','已读取最近 12 条合并记录，正在归类。',1)}),
 worker({worker_id:'w-fail',workspace_id:'ws-desktop',workspace_name:'nova-desktop',backend:'opencode',title:'复现 #214 登录回调异常',state:'failed',origin:{source:'github',card_id:null},started_at:ago(120),updated_at:ago(95),last_report:report('r3','failed','测试环境缺少凭据，未能复现；没有改动任何文件。',95)}),
 worker({worker_id:'w-unknown',workspace_id:'ws-docs',workspace_name:'docs-site',backend:'codex',title:'检查失效的外链',state:'unknown',started_at:ago(400),updated_at:ago(380),last_report:report('r4','progress','正在逐页请求链接。',380)}),
 worker({worker_id:'w-done',workspace_id:'ws-desktop',workspace_name:'nova-desktop',backend:'opencode',title:'为 Policy 面板补充单元测试',state:'ready',controller:'user',origin:{source:'user',card_id:null},started_at:ago(300),updated_at:ago(210),last_report:report('r5','ready','新增 6 个用例，全部通过；改动停留在工作区，未提交。',210)}),
]}

const FS0={chat_id:'oc_demo_0',chat_name:'产品评审群'},FS1={chat_id:'oc_demo_1',chat_name:'桌面端研发'},FS2={chat_id:'oc_demo_2',chat_name:'发布协调'}
const card=(id:string,kind:'github'|'feishu'|'agent',partial:Partial<OrchCard>&{title:string;why_now:string},source:Partial<OrchCard['source']>={}):OrchCard=>({id,facts:[],next_steps:[],links:[],steps_text:null,worker_id:null,created_at:ago(30),updated_at:ago(30),...partial,
 source:{source_kind:kind,source_ref:id,dedupe_key:id,revision:'rev-1',workspace_id:null,disposition:'suggest',observe_note:null,actions:['run','steps','dismiss'],...source}})
export function activeCards():OrchCard[]{return [
 card('c-fs-1','feishu',{title:'有人在群里询问本周发布窗口',why_now:'产品评审群 · 林夏 在 8 分钟前 @ 你，等待你确认周四是否可以发布。',facts:['群：产品评审群','发起人：林夏','提到「周四上午」「回滚预案」'],created_at:ago(8),updated_at:ago(8)},FS0),
 card('c-fs-2','feishu',{title:'发布协调群出现重复的崩溃反馈',why_now:'30 分钟内有 4 位成员报告同一个启动崩溃。',facts:['群：发布协调','4 条相关消息'],created_at:ago(21),updated_at:ago(21)},{...FS2,disposition:'would_auto_run',observe_note:'策略「分析」命中：会先读取崩溃日志并给出归因，不会修改代码。'}),
 card('c-fs-3','feishu',{title:'请整理 v2.4 发布说明',why_now:'桌面端研发群 · 陈默 请求在今天内给出发布说明草稿。',facts:['群：桌面端研发'],created_at:ago(35),updated_at:ago(9),worker_id:'w-work'},{...FS1,disposition:'running',workspace_id:'ws-docs',actions:[]}),
 card('c-fs-4','feishu',{title:'客户询问导出功能',why_now:'客户成功小组 · 一条消息已被他人回复。',facts:['群：客户成功小组'],created_at:ago(260),updated_at:ago(240),steps_text:'1. 在设置中确认导出格式。\n2. 回复客户并附上帮助文档链接。'},{...FS1,disposition:'done',actions:[]}),
 card('c-gh-1','github',{title:'Issue #231：缩小窗口后设置页内容溢出',why_now:'你被指派；标签 bug、ui。作者在 2 小时前补充了截图。',facts:['example-org/nova-desktop','3 条评论，1 个新截图'],links:[{label:'在 GitHub 打开',url:'https://github.com/example-org/nova-desktop/issues/231'}],created_at:ago(120),updated_at:ago(120),worker_id:'w-approve'},{disposition:'running',workspace_id:'ws-desktop',actions:[]}),
 card('c-gh-2','github',{title:'PR #229 请求你 review',why_now:'改动 14 个文件；CI 已通过，等待你的审阅 3 小时。',facts:['example-org/nova-desktop','+312 −87','CI 通过'],next_steps:['先看 runtime 目录下的两处接口变动'],links:[{label:'在 GitHub 打开',url:'https://github.com/example-org/nova-desktop/pull/229'}],created_at:ago(190),updated_at:ago(60)},{workspace_id:'ws-desktop'}),
 card('c-ag-1','agent',{title:'智能体已完成：为 Policy 面板补充单元测试',why_now:'新增 6 个用例，全部通过；改动停留在工作区，未提交。',facts:['nova-desktop'],created_at:ago(210),updated_at:ago(210),worker_id:'w-done'},{workspace_id:'ws-desktop',disposition:'done',actions:[]}),
  card('c-gh-3','github',{title:'Issue #233：文档中的安装步骤已过期',why_now:'新增 2 条评论，其中一条包含最新的命令。',facts:['example-org/docs-site','标签 docs'],links:[{label:'在 GitHub 打开',url:'https://github.com/example-org/docs-site/issues/233'}],created_at:ago(45),updated_at:ago(45)},{workspace_id:'ws-docs',disposition:'would_auto_run',observe_note:'策略「草稿」命中：会起草更新后的安装步骤，不会提交。'}),
]}

export function activeThread(workerId:string):WorkerThreadItem[]{
  const at=(m:number)=>ago(m)
 if(workerId==='w-fail')return [{kind:'notice',code:'corrupt_record',at:at(120)},{kind:'report',report:report('rx','failed','已结束，详见工作区改动。',60)}]
 if(workerId==='w-approve')return [
  {kind:'message',role:'router',text:'来自 Issue #231：缩小窗口后设置页内容溢出。请定位并修复。',at:at(26)},
  {kind:'tool',title:'读取 clients/desktop/src/renderer/settings.css',status:'done',at:at(24)},
  {kind:'message',role:'agent',text:'设置页的两栏 grid 使用了固定最小宽度，窗口缩到 640px 以下时右栏被挤出视口。我会改成 minmax(0,1fr) 并加上 overflow-wrap。',at:at(20)},
  {kind:'tool',title:'编辑 settings.css（2 处）',status:'done',at:at(14)},
  {kind:'report',report:report('r1','waiting','已定位到 grid 最小宽度问题，需要运行测试套件确认。',2,{kind:'approval',prompt:'允许运行 npm run test:react？'})},
  {kind:'permission',request_id:'perm-1',summary:'运行命令：npm run test:react',decision:'pending',at:at(2)},
 ]
 if(workerId==='w-work')return [
  {kind:'message',role:'router',text:'请基于最近合并的变更，整理 v2.4 发布说明草稿。',at:at(9)},
  {kind:'tool',title:'git log --merges --since=2.weeks',status:'done',at:at(8)},
  {kind:'message',role:'agent',text:'读取到 12 条合并记录，先按「新功能 / 修复 / 内部」归类。',at:at(6)},
  {kind:'tool',title:'写入 docs/release-notes-2.4.md',status:'running',at:at(1)},
 ]
 return [{kind:'message',role:'router',text:'任务已交给智能体。',at:at(120)},{kind:'report',report:report('rx','ready','已结束，详见工作区改动。',60)}]
}
export const STREAM_LINES:WorkerThreadItem[]=[
 {kind:'message',role:'agent',text:'「新功能」一节已写好，共 4 条。',at:''},
 {kind:'tool',title:'读取 CHANGELOG.md',status:'done',at:''},
 {kind:'message',role:'agent',text:'接着整理「修复」：合并重复的崩溃修复条目，保留对用户可见的描述。',at:''},
 {kind:'tool',title:'写入 docs/release-notes-2.4.md',status:'done',at:''},
]
