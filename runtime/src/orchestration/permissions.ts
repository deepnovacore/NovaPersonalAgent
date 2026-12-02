import {randomUUID} from 'node:crypto'
import type {OrchestrationStore} from './store.js'
import type {WorkerView,WorkerReport} from './contracts.js'
import type {WorkerPermissionRequest} from '../executors/orchestration.js'
interface Pending {workerId:string;expires:number;finish:(allow:boolean,reason:string)=>void}

export class WorkerPermissions {
  readonly #pending=new Map<string,Pending>()
  constructor(readonly store:OrchestrationStore,readonly changed:()=>void,readonly timeout=600000){}
  waiting(workerId:string):boolean {return [...this.#pending.values()].some(p=>p.workerId===workerId)}
  request(workerId:string,request:WorkerPermissionRequest,signal:AbortSignal):Promise<boolean> {
    const worker=this.store.get<WorkerView>('worker',workerId)
    if(!worker||!['working','waiting'].includes(worker.state)||signal.aborted)return Promise.resolve(false)
    if(!request.allowOnce){
      const requestId=randomUUID(),at=new Date().toISOString()
      this.store.transaction(()=>{
        this.store.append(workerId,{kind:'permission',request_id:requestId,summary:request.summary.slice(0,400),decision:'denied',at})
        this.store.audit('permission_denied_missing_allow_once',`${workerId}:${requestId}`)
      })
      this.changed();return Promise.resolve(false)
    }
    // Only reads that stay inside the workspace skip the prompt; anything else waits for local approval.
    if(request.allowOnce&&(request.kind==='think'||request.contained===true&&['read','search'].includes(request.kind??''))){
      this.store.transaction(()=>this.store.audit('permission_auto_allowed',workerId))
      return Promise.resolve(true)
    }
    const requestId=randomUUID(),at=new Date().toISOString(),summary=request.summary
    const context={workspace_id:worker.workspace_id,run_id:workerId,session_id:request.sessionId.slice(0,256),tool_id:request.toolCallId.slice(0,512),decision:'pending'}
    this.store.transaction(()=>{
      this.store.put('permission_context',requestId,context)
      this.store.append(workerId,{kind:'permission',request_id:requestId,summary,decision:'pending',at})
      const report:WorkerReport={report_id:randomUUID(),state:'waiting',summary:'工具操作等待本机审批',attention:{kind:'approval',prompt:summary.length>400?summary.slice(0,399)+'…':summary},evidence_refs:[],at}
      this.store.updateWorker({...worker,state:'waiting',updated_at:at,last_report:report})
      this.store.append(workerId,{kind:'report',report})
    })
    const result=new Promise<boolean>(resolve=>{
      const finish=(allow:boolean,reason:string)=>{
        if(!this.#pending.delete(requestId))return
        clearTimeout(timer);signal.removeEventListener('abort',aborted)
        allow=allow&&request.allowOnce&&!signal.aborted
        const decision=allow?'allowed':'denied',now=new Date().toISOString()
        this.store.transaction(()=>{
          this.store.put('permission_context',requestId,{...context,decision})
          this.store.append(workerId,{kind:'permission',request_id:requestId,summary,decision,at:now})
          this.store.audit(`permission_${decision}_${reason}`,`${workerId}:${requestId}`)
          const current=this.store.get<WorkerView>('worker',workerId)!
          if(!this.waiting(workerId)&&current.state==='waiting')this.store.updateWorker({...current,state:'working',last_report:null,updated_at:now})
        })
        resolve(allow);this.changed()
      }
      const aborted=()=>finish(false,'cancel')
      const timer=setTimeout(()=>finish(false,'timeout'),this.timeout)
      timer.unref()
      this.#pending.set(requestId,{workerId,expires:Date.now()+this.timeout,finish})
      signal.addEventListener('abort',aborted,{once:true})
      if(signal.aborted)aborted()
    })
    this.changed();return result
  }
  decide(workerId:string,requestId:string,allow:boolean):{accepted:boolean} {
    const pending=this.#pending.get(requestId)
    if(pending?.workerId!==workerId||Date.now()>=pending.expires){
      if(pending?.workerId===workerId)pending.finish(false,'timeout')
      this.store.transaction(()=>this.store.audit('permission_stale_click',`${workerId}:${requestId}`))
      return {accepted:false}
    }
    pending.finish(allow,'click');return {accepted:true}
  }
  end(workerId:string):void {for(const pending of [...this.#pending.values()])if(pending.workerId===workerId)pending.finish(false,'ended')}
}
