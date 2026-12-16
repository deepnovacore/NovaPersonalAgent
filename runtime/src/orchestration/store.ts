import {randomUUID} from 'node:crypto'
import {OrchDatabase} from './database.js'
import {displayPath,sameRepo} from './workspace-git.js'
import {githubWorkItem} from './sources.js'
import {BUILTIN_PLUGINS,orchCardSchema,orchPolicySchema,workerViewSchema,workerThreadItemSchema,mandateSchema,orchWorkspaceSchema,type OrchCard,type OrchPolicy,type OrchSnapshot,type OrchWorkspace,type WorkerView,type WorkerThreadItem,type Mandate,type SourceKind} from './contracts.js'

export interface InboxEvent {provider:SourceKind;account:string;event_id:string;payload:string;occurred_at?:string}
export type WorkspaceBinding=OrchWorkspace & {canonical_path:string;identity:{dev:number;ino:number}}
interface AutoRun {cardId:string;revision:string;expires:number;workspaceId?:string}
const live=new Set(['queued','working','waiting','unknown'])

export class OrchestrationStore extends OrchDatabase {
  #snapshot:OrchSnapshot|undefined
  #snapshotExpires=0
  constructor(path:string) {
    super(path)
    this.transaction(()=>{
      // Pending ACP requests cannot survive the owning process; never replay them.
      const pending=this.db.prepare("SELECT id,json FROM records WHERE kind='permission_context' AND json_extract(json,'$.decision')='pending'").all()
      for(const row of pending){const saved=JSON.parse(String(row.json)) as {run_id:string};this.put('permission_context',String(row.id),{...saved,decision:'denied'});this.append(saved.run_id,{kind:'permission',request_id:String(row.id),summary:'运行时重启，未决操作已拒绝；不会重跑',decision:'denied',at:new Date().toISOString()});this.audit('permission_restart_denied',String(row.id))}
      for(const worker of this.list<WorkerView>('worker',10000))if(live.has(worker.state)&&worker.state!=='unknown'){
        this.put('worker',worker.worker_id,{...worker,state:'unknown',updated_at:new Date().toISOString()})
        this.audit('restart_unknown',worker.worker_id)
      }
    })
    this.prune()
  }
  snapshot():OrchSnapshot {
    const revision=Number(this.cursor('revision'))
    if(!this.inTransaction&&this.#snapshot?.revision===revision&&Date.now()<this.#snapshotExpires)return structuredClone(this.#snapshot)
    const workers=this.list<WorkerView>('worker',10000)
    const recent=[...workers].sort((a,b)=>b.updated_at.localeCompare(a.updated_at))
    const visible=[...recent.filter(worker=>live.has(worker.state)&&worker.state!=='unknown'),...recent.filter(worker=>worker.state==='unknown').slice(0,64),...recent.filter(worker=>!live.has(worker.state)).slice(0,64)]
    const latestFeishuWorker=new Map<string,WorkerView>()
    const workersById=new Map(workers.map(worker=>[worker.worker_id,worker]))
    for(const worker of workers){
      const id=worker.origin.card_id
      if(worker.origin.source!=='feishu'||!id)continue
      const prior=latestFeishuWorker.get(id)
      if(!prior||worker.started_at>=prior.started_at)latestFeishuWorker.set(id,worker)
    }
    const cards=this.list<OrchCard>('card',10000).filter(card=>{
      const source=card.source
      if(['dismissed','expired'].includes(source.disposition))return false
      if(source.source_kind==='feishu')return Date.parse(card.updated_at)>Date.now()-86400_000
      if(source.source_kind!=='github')return true
      const item=githubWorkItem(source.source_ref)
      return !!item&&!source.dedupe_key.includes(':notification:')&&
        !(item.kind==='pull'&&source.dedupe_key.includes(':issue:'))
    }).slice(-200).map(card=>{
      if(card.source.source_kind!=='feishu')return card
      const worker=(card.worker_id?workersById.get(card.worker_id):undefined)??latestFeishuWorker.get(card.id)
      if(!worker)return card
      const {worker_id,state,started_at,updated_at}=worker
      return {...card,source:{...card.source,latest_worker:{worker_id,state,started_at,updated_at}}}
    })
    const snapshot:OrchSnapshot={revision,plugins:[...BUILTIN_PLUGINS],workspaces:this.list<WorkspaceBinding>('workspace',256).map(({canonical_path,identity: _identity,...workspace})=>({...workspace,directory_label:displayPath(canonical_path)})),workers:visible,policies:this.policies(),cards,github:this.get<OrchSnapshot['github']>('config','github')??{state:'disconnected',login:null,bound_repos:[],last_poll_at:null,error:null},feishu:this.get<OrchSnapshot['feishu']>('config','feishu')??{state:'needs_setup',chats:[],last_event_at:null,error:null}}
    if(!this.inTransaction){this.#snapshot=snapshot;this.#snapshotExpires=Math.min(Infinity,...snapshot.cards.filter(card=>card.source.source_kind==='feishu').map(card=>Date.parse(card.updated_at)+86400_000))}
    return structuredClone(snapshot)
  }
  policies():OrchPolicy[] {return (['github','feishu','agent'] as const).map(source=>this.get<OrchPolicy>('policy',source)??{source,mode:'suggest',daily_budget:5,allowed_actions:['analyze']})}
  setPolicy(raw:OrchPolicy):void {const policy=orchPolicySchema.parse(raw);this.transaction(()=>{
    if(policy.mode==='auto'&&this.get<OrchPolicy>('policy',policy.source)?.mode!=='auto')this.setCursor(`auto_since:${policy.source}`,String(Date.now()))
    this.put('policy',policy.source,policy);this.audit('policy_changed',policy.source)
  })}
  hasEvent(provider:InboxEvent['provider'],account:string,id:string):boolean {
    return Boolean(this.db.prepare('SELECT 1 FROM inbox WHERE provider=? AND account=? AND event_id=?').get(provider,account,id))
  }
  admit(event:InboxEvent,raw:OrchCard,cursor?:{key:string;value:string},allowAuto=true):boolean {
    const card=orchCardSchema.parse(raw)
    if(!event.account||event.account.length>256||!event.event_id||event.event_id.length>512||Buffer.byteLength(event.payload)>64*1024||event.provider!==card.source.source_kind)throw Error('orch_event_invalid')
    return this.transaction(()=>{
      if(this.hasEvent(event.provider,event.account,event.event_id))return false
      const drop=(reason:string)=>{
        if(cursor)this.setCursor(cursor.key,cursor.value)
        this.setCursor(`${event.provider}:admission_error`,reason)
        const status=this.snapshot()[event.provider==='github'?'github':'feishu']
        if(event.provider!=='agent')this.put('config',event.provider,{...status,error:reason})
        this.audit('event_dropped_capacity',`${event.provider}:${reason}`)
        return false
      }
      if(Number(this.db.prepare('SELECT count(*) AS n FROM inbox').get()!.n)>=100000)return drop('orch_inbox_capacity; 本条事件已丢弃')
      const at=new Date().toISOString()
      this.db.prepare('INSERT INTO inbox VALUES(?,?,?,?,?)').run(event.provider,event.account,event.event_id,event.payload,at)
      const policy=this.policies().find(policy=>policy.source===event.provider)!
      if(policy.mode!=='off'){
        const existing=this.get<OrchCard>('card',card.id)
        if(!existing&&Number(this.db.prepare("SELECT count(*) AS n FROM records WHERE kind='card'").get()!.n)>=10000)return drop('orch_card_capacity; 本条事件已丢弃')
        if(existing?.worker_id){
          const worker=this.get<WorkerView>('worker',existing.worker_id)
          if(existing.source.revision===card.source.revision||worker&&live.has(worker.state)){card.worker_id=existing.worker_id;card.source.disposition=existing.source.disposition}
          else {card.worker_id=null;card.source.disposition='suggest'}
        }
        if(existing?.source.disposition==='dismissed')card.source.disposition='dismissed'
        // Only events that auto mode could run count against the observe budget.
        else if(allowAuto&&!card.worker_id&&policy.mode==='observe'&&policy.allowed_actions.length>0){
          const key=`budget:${at.slice(0,10)}:${event.provider}`
          const used=Number(this.cursor(key)??0)
          if(used<policy.daily_budget){card.source.disposition='would_auto_run';card.source.observe_note='策略命中；仅观察，未启动执行器';this.setCursor(key,String(used+1))}
        }
        const autoSince=this.cursor(`auto_since:${policy.source}`)
        if(allowAuto&&policy.mode==='auto'&&autoSince&&Date.parse(event.occurred_at??card.created_at)>=Number(autoSince)&&
           policy.allowed_actions.length>0&&!card.worker_id&&card.source.disposition==='suggest'&&
           existing?.source.revision!==card.source.revision&&card.source.workspace_id&&
           (event.provider==='feishu'||event.provider==='github'&&/^https:\/\/github\.com\/[^/]+\/[^/]+\/issues\/\d+$/.test(card.source.source_ref))){
          this.put('auto_run',card.id,{cardId:card.id,revision:card.source.revision,expires:Date.now()+600_000,workspaceId:card.source.workspace_id})
        }
        this.put('card',card.id,card)
      }
      if(cursor)this.setCursor(cursor.key,cursor.value)
      this.audit('event_admitted',card.id)
      return true
    })
  }
  act(id:string,revision:string,action:'steps'|'dismiss'):OrchCard {
    return this.transaction(()=>{
      const card=this.requireCard(id,revision)
      if(action==='dismiss')card.source.disposition='dismissed'
      else card.steps_text=card.next_steps.length?card.next_steps.map((step,index)=>`${index+1}. ${step}`).join('\n'):'1. 核对来源与工作区\n2. 只读分析相关上下文\n3. 整理建议并由你确认后续操作'
      card.updated_at=new Date().toISOString()
      this.put('card',id,card);this.audit(`card_${action}`,id)
      return card
    })
  }
  requireCard(id:string,revision:string):OrchCard {
    const card=this.get<OrchCard>('card',id)
    if(!card)throw Error('card_not_found')
    if(card.source.revision!==revision)throw Error('card_revision_conflict')
    return card
  }
  bind(binding:WorkspaceBinding):void {
    const {canonical_path: _path,identity: _identity,...workspace}=binding
    orchWorkspaceSchema.parse(workspace)
    this.transaction(()=>{this.put('workspace',binding.workspace_id,binding);this.audit('workspace_bound',binding.workspace_id)})
  }
  workspaceForCard(card:OrchCard):WorkspaceBinding|null {
    if(card.source.source_kind!=='feishu'){
      return card.source.workspace_id?this.get<WorkspaceBinding>('workspace',card.source.workspace_id):null
    }
    const chatId=card.source.chat_id
    if(!chatId||!this.get<OrchSnapshot['feishu']>('config','feishu')?.chats.some(chat=>chat.selected&&chat.chat_id===chatId))throw Error('workspace_chat_unbound')
    const matches=this.list<WorkspaceBinding>('workspace',256).filter(workspace=>workspace.feishu_chat_ids?.includes(chatId))
    if(matches.length>1)throw Error('workspace_chat_already_bound')
    return matches[0]??null
  }
  validateSource(card:OrchCard,workspace:WorkspaceBinding|null):void {
    if(card.source.source_kind==='feishu'){
      if((this.workspaceForCard(card)?.workspace_id??null)!==(workspace?.workspace_id??null))throw Error('workspace_chat_unbound')
      return
    }
    if(!workspace)throw Error('workspace_remote_mismatch')
    if(card.source.workspace_id!==workspace.workspace_id)throw Error('workspace_remote_mismatch')
    if(card.source.source_kind!=='github')return
    let repo:{owner:string;name:string}|undefined
    try {
      const url=new URL(card.source.source_ref),parts=url.pathname.split('/').filter(Boolean)
      if(url.protocol==='https:'&&!url.username&&!url.password&&!url.port){
        if(url.hostname==='api.github.com'&&parts.shift()!=='repos')throw Error('invalid_source')
        if(['github.com','api.github.com'].includes(url.hostname)&&parts[0]&&parts[1])repo={owner:parts[0],name:parts[1]}
      }
    }catch{ /* unverifiable sources cannot execute */ }
    if(!repo||!workspace.repo||!sameRepo(repo,workspace.repo))throw Error('workspace_remote_mismatch')
  }
  /** Another account's cards and queued work must not stay visible or runnable after a Feishu account switch. */
  retireFeishuCards():void {
    this.transaction(()=>{
      const at=new Date().toISOString()
      for(const card of this.list<OrchCard>('card',10000)){
        if(card.source.source_kind!=='feishu'||['dismissed','expired'].includes(card.source.disposition))continue
        card.source.disposition='expired';card.updated_at=at;this.put('card',card.id,card)
        this.db.prepare("DELETE FROM records WHERE kind='auto_run' AND id=?").run(card.id)
      }
      this.audit('feishu_account_switched','feishu')
    })
  }
  pendingAutoRuns():AutoRun[] {return this.list<AutoRun>('auto_run',10000)}
  discardAutoRun(id:string,revision:string):void {
    this.transaction(()=>{if(this.get<AutoRun>('auto_run',id)?.revision===revision)this.db.prepare("DELETE FROM records WHERE kind='auto_run' AND id=?").run(id)})
  }
  reserve(id:string,revision:string,automatic=false):{worker:WorkerView;mandate:Mandate;created:boolean} {
    return this.transaction(()=>{
      const card=this.requireCard(id,revision)
      const workspace=this.workspaceForCard(card)
      const workspaceId=workspace?.workspace_id??null
      if(!workspace&&card.source.source_kind!=='feishu')throw Error('workspace_required')
      this.validateSource(card,workspace)
      const at=new Date().toISOString(),policy=this.policies().find(policy=>policy.source===card.source.source_kind)!
      const budgetKey=`budget:${at.slice(0,10)}:${policy.source}`
      const used=Number(this.cursor(budgetKey)??0)
      if(automatic){
        const queued=this.get<AutoRun>('auto_run',id)
        // A paused or disconnected source stops its queued work too, not only new polling.
        const source=this.get<{state?:string;login?:string|null}>('config',policy.source)
        const live=policy.source==='feishu'?source?.state==='ready':policy.source==='github'?source?.state!=='disconnected'&&!!source?.login:true
        if(!live||!workspace||policy.mode!=='auto'||queued?.revision!==revision||queued.expires<=Date.now()||
           (queued.workspaceId??card.source.workspace_id)!==workspaceId||
           queued.expires-600_000<Number(this.cursor(`auto_since:${policy.source}`)??Infinity)||
           card.worker_id||card.source.disposition!=='suggest'||used>=policy.daily_budget)throw Error('orch_auto_not_authorized')
      }
      if(card.worker_id&&card.source.disposition!=='failed'){
        const binding=this.get<{card_revision:string;mandate_id:string}>('run_binding',card.worker_id)
        if(binding?.card_revision!==revision)throw Error('card_revision_conflict')
        const worker=this.get<WorkerView>('worker',card.worker_id)!,mandate=this.get<Mandate>('mandate',binding.mandate_id)!
        if(!worker||!mandate)throw Error('card_revision_conflict')
        return {worker,mandate,created:false}
      }
      if(['done','cancelled','dismissed','expired'].includes(card.source.disposition))throw Error('card_not_actionable')
      if(workspace&&this.list<WorkerView>('worker',10000).some(worker=>worker.workspace_id===workspaceId&&live.has(worker.state)))throw Error('project_busy')
      if(this.list<WorkerView>('worker',10000).filter(worker=>live.has(worker.state)&&worker.state!=='unknown').length>=32)throw Error('orch_worker_capacity')
      if(Number(this.db.prepare("SELECT count(*) AS n FROM records WHERE kind='worker'").get()!.n)>=10000)throw Error('orch_worker_capacity')
      if(!policy.allowed_actions.length)throw Error('orch_scope_empty')
      const mandate=mandateSchema.parse({mandate_id:randomUUID(),strength:automatic?'inferred':'explicit',card_id:id,card_revision:revision,policy_version:Number(this.cursor('revision')),scope:{workspace_id:workspaceId,actions:workspace?policy.allowed_actions:['analyze']},created_at:at})
      const worker=workerViewSchema.parse({worker_id:randomUUID(),task_id:null,workspace_id:workspaceId,workspace_name:workspace?.name??'',backend:workspace?.backend??'nova',title:card.title,state:'queued',controller:'router',origin:{source:card.source.source_kind,card_id:id},started_at:at,updated_at:at,last_report:null})
      card.worker_id=worker.worker_id;card.source.disposition='running';card.source.workspace_id=workspaceId
      if(workspace){workspace.busy_worker_id=worker.worker_id;this.put('workspace',workspace.workspace_id,workspace)}
      if(automatic)this.setCursor(budgetKey,String(used+1))
      this.discardAutoRun(id,revision)
      this.put('card',id,card);this.put('mandate',mandate.mandate_id,mandate);this.put('run_binding',worker.worker_id,{card_revision:revision,mandate_id:mandate.mandate_id});this.put('worker',worker.worker_id,worker);this.audit(automatic?'auto_run':'explicit_run',worker.worker_id)
      return {worker,mandate,created:true}
    })
  }
  updateWorker(raw:WorkerView):void {const worker=workerViewSchema.parse(raw);this.transaction(()=>{
    this.put('worker',worker.worker_id,worker)
    if(!live.has(worker.state)){
      const workspace=worker.workspace_id?this.get<WorkspaceBinding>('workspace',worker.workspace_id):null
      if(workspace?.busy_worker_id===worker.worker_id)this.put('workspace',workspace.workspace_id,{...workspace,busy_worker_id:null})
    }
  })}
  rollbackStart(worker:WorkerView):void {
    this.transaction(()=>{
      this.updateWorker(worker)
      const card=worker.origin.card_id?this.get<OrchCard>('card',worker.origin.card_id):null
      if(card?.worker_id===worker.worker_id){card.worker_id=null;if(card.source.disposition!=='dismissed')card.source.disposition='suggest';this.put('card',card.id,card)}
      this.audit('worker_start_failed',worker.worker_id)
    })
  }
  append(workerId:string,raw:WorkerThreadItem):void {
    const item=workerThreadItemSchema.parse(raw)
    this.transaction(()=>{
      if(!this.get('worker',workerId))throw Error('worker_not_found')
      if(Number(this.db.prepare('SELECT count(*) AS n FROM thread WHERE worker_id=?').get(workerId)!.n)>=10000)throw Error('orch_thread_capacity')
      this.db.prepare('INSERT INTO thread(worker_id,json,at) VALUES(?,?,?)').run(workerId,JSON.stringify(item),new Date().toISOString())
    })
  }
  thread(workerId:string,after=0):{seq:number;item:WorkerThreadItem}[] {
    return this.db.prepare('SELECT seq,json,at FROM thread WHERE worker_id=? AND seq>? ORDER BY seq LIMIT 200').all(workerId,after).map(row=>{
      let value:unknown
      try{value=JSON.parse(String(row.json))}catch{ /* preserve the cursor with a readable placeholder */ }
      const parsed=workerThreadItemSchema.safeParse(value)
      return {seq:Number(row.seq),item:parsed.success?parsed.data:{kind:'notice' as const,code:'corrupt_record' as const,at:String(row.at)}}
    })
  }
}
