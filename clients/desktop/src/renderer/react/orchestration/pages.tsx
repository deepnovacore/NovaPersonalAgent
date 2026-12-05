import React from 'react'
import {FeishuPage} from './feishu-page'
import {WorkspacesPage} from './workspaces-page'
import {AgentsPage} from './agents-page'
import type {PluginPage} from './registry'

export function PluginPageView({page,workerId,onWorker,workspaceId,onWorkspace,feishuChatId,clearFeishuChat}:{page:PluginPage;workerId:string|null;onWorker:(id:string|null)=>void;workspaceId?:string|null;onWorkspace?:(id:string|null)=>void;feishuChatId?:string|null;clearFeishuChat?:()=>void}){
 return page==='feishu-work'?<FeishuPage requestedChat={feishuChatId} clearRequestedChat={clearFeishuChat}/>:page==='workspaces'?<WorkspacesPage workspaceId={workspaceId} onWorkspace={onWorkspace}/>:<AgentsPage selected={workerId} onSelect={onWorker}/>
}
