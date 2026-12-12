import type {CardSource,FeishuChatChoice,Mandate,OrchCard,OrchPolicy,OrchSnapshot,OrchWorkspace,PluginManifest,SourceKind,WorkerReport,WorkerState,WorkerThreadItem,WorkerView} from '../../../../../../runtime/src/orchestration/contracts'
export type {CardSource,FeishuChatChoice,Mandate,OrchCard,OrchPolicy,OrchSnapshot,OrchWorkspace,PluginManifest,SourceKind,WorkerReport,WorkerState,WorkerThreadItem,WorkerView}
export type CardAction='run'|'steps'|'dismiss'
export type PolicyMode=OrchPolicy['mode']
export type AcpBackend={id:string;label:string;installed:boolean;version?:string|null}
export type GithubRepoChoice={full_name:string;description:string;private:boolean;updated_at:string|null;default_branch:string|null;bound_workspace_id:string|null}
export type WorkerDetail={worker:WorkerView;thread:WorkerThreadItem[];next:number}
export type OrchCommand=(method:string,params?:Record<string,unknown>)=>Promise<any>
/** UI-side mirror of `COPY` in runtime/src/orchestration/contracts.ts; a test pins them together. */
export const COPY={run:'交给 NearSide 执行',steps:'给我行动步骤'} as const
/** UI-only wording for the two tiers; the runtime contract keeps suggest / observe. */
export const FEISHU_MODES={ask:'NearSide 让我审批',auto:'NearSide 直接做'} as const
export const TIER={badge:'未自动执行',badgeHint:'这张卡来自试运行，等待你处理。',ask:'NearSide 每次找我审批',askHint:'有需要你处理的消息时生成待办，你点「交给 NearSide 执行」才会执行。',auto:'NearSide 直接帮我干活',autoHint:'符合规则的事项会在绑定工作区的独立 Git worktree 中启动，进度和结果会发到主对话。需要额外权限时会找你审批。',autoWarning:'可能会消耗大量 token',trial:'试运行'} as const

/** Command replies are not frozen beyond their meaning; accept a bare array or an object wrapping it. */
export function unwrapList<T>(data:any,key:string):T[]{
 if(Array.isArray(data))return data as T[]
 const inner=data?.[key]
 return Array.isArray(inner)?inner as T[]:[]
}
export const NEEDS_YOU_STATES:readonly WorkerState[]=['waiting','blocked','failed','unknown']
export const ACTIVE_STATES:readonly WorkerState[]=['queued','working']
export const TERMINAL_STATES:readonly WorkerState[]=['ready','failed','cancelled','blocked']
export type WorkerGroup='attention'|'active'|'done'
export function workerGroup(worker:WorkerView):WorkerGroup{
 if(NEEDS_YOU_STATES.includes(worker.state))return 'attention'
 return ACTIVE_STATES.includes(worker.state)?'active':'done'
}
export function liveCards(snapshot:OrchSnapshot|null|undefined,source?:SourceKind):OrchCard[]{
 return (snapshot?.cards??[]).filter(card=>(!source||card.source.source_kind===source)&&card.source.disposition!=='dismissed'&&card.source.disposition!=='expired')
}
/** Cards that still wait for the user: suggestions and observe-only hits. */
export function pendingCardCount(snapshot:OrchSnapshot|null|undefined,source?:SourceKind){
 return liveCards(snapshot,source).filter(card=>['suggest','would_auto_run'].includes(card.source.disposition)).length
}
const isPending=(card:OrchCard)=>['suggest','would_auto_run'].includes(card.source.disposition)
/** Cards that belong to a workspace page: repository events (GitHub, agents). Feishu cards live only on the Feishu page. */
export const repoCards=(snapshot:OrchSnapshot|null|undefined)=>liveCards(snapshot).filter(card=>card.source.source_kind!=='feishu')
export const workspaceCards=(snapshot:OrchSnapshot|null|undefined,workspaceId:string)=>repoCards(snapshot).filter(card=>card.source.workspace_id===workspaceId)
/** GitHub cards whose repository has no workspace (e.g. account notifications). */
export const unboundCards=(snapshot:OrchSnapshot|null|undefined,known:readonly string[]=(snapshot?.workspaces??[]).map(w=>w.workspace_id))=>repoCards(snapshot).filter(card=>!card.source.workspace_id||!known.includes(card.source.workspace_id))
export const pendingRepoCount=(snapshot:OrchSnapshot|null|undefined,workspaceId?:string)=>(workspaceId?workspaceCards(snapshot,workspaceId):repoCards(snapshot)).filter(isPending).length
export function waitingWorkerCount(snapshot:OrchSnapshot|null|undefined){
 // The badge counts exactly the 需要你处理 group on the agents page.
 return (snapshot?.workers??[]).filter(worker=>workerGroup(worker)==='attention').length
}
