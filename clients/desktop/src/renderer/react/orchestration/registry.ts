import {Bot,MessageSquare,FolderGit2,type LucideIcon} from 'lucide-react'
import type {OrchSnapshot,PluginManifest} from './types'
import {pendingCardCount,pendingRepoCount,waitingWorkerCount} from './types'

export type TabSpec={id:string;label:string;Icon:LucideIcon;plugin?:PluginManifest;short?:string}
/** Only built-in plugin pages render; the manifest picks which, never the code that runs. A plugin without a `tab` has no page. */
export const PLUGIN_ICONS:Record<string,LucideIcon>={'message-square':MessageSquare,bot:Bot}
export const PLUGIN_PAGES=['feishu-work','agents'] as const
export type PluginPage=typeof PLUGIN_PAGES[number]|'workspaces'
export const isPluginPage=(id:string):id is PluginPage=>id==='workspaces'||(PLUGIN_PAGES as readonly string[]).includes(id)
const SHORT:Record<typeof PLUGIN_PAGES[number],string>={'feishu-work':'飞书',agents:'智能体'}
const WORKSPACES_TAB:TabSpec={id:'workspaces',label:'工作区',short:'工作区',Icon:FolderGit2}

/** Pages under 工作: enabled built-in plugin pages in fixed order, then workspaces. No snapshot means no pages. */
export function workTabs(orch:OrchSnapshot|null|undefined):TabSpec[]{
 if(!orch)return []
 const plugins=Array.isArray(orch.plugins)?orch.plugins:[],tabs:TabSpec[]=[]
 for(const id of PLUGIN_PAGES){
  const plugin=plugins.find(candidate=>candidate?.tab?.id===id)
  if(plugin?.tab)tabs.push({id,label:plugin.tab.label,short:SHORT[id],Icon:PLUGIN_ICONS[plugin.icon]??Bot,plugin})
 }
 return [...tabs,WORKSPACES_TAB]
}
export function tabBadge(id:string,orch:OrchSnapshot|null|undefined):number{
 if(!orch)return 0
 if(id==='workspaces')return pendingRepoCount(orch)
 if(id==='feishu-work')return pendingCardCount(orch,'feishu')
 if(id==='agents')return waitingWorkerCount(orch)
 return 0
}
