import {z} from 'zod'
import type {OrchestrationStore,WorkspaceBinding} from './store.js'
import {digest,eventCard,externalText} from './sources.js'
import type {OrchCard,OrchSnapshot,FeishuChatChoice} from './contracts.js'

export interface FeishuEvent {chat_id:string;chat_type:'group'|'p2p';message_id:string;sender_id:string;sender_type?:string|undefined;content:string;create_time:string;thread_id?:string|undefined;root_id?:string|undefined;mentions?:{id:string}[]|undefined}
const identifier=z.string().min(1).max(256)
const eventSchema=z.object({chat_id:identifier,chat_type:z.enum(['group','p2p']),message_id:identifier,sender_id:identifier,sender_type:z.string().max(20).optional(),content:z.string().max(128*1024),create_time:z.string().regex(/^\d{1,16}$/u),thread_id:identifier.optional(),root_id:identifier.optional(),mentions:z.array(z.object({id:identifier})).max(100).optional()})
const isBot=(event:FeishuEvent)=>event.sender_type==='bot'||event.sender_type==='app'
/** `app` is this account's own sending app: in a private chat every other bot or app is admitted, never our own. */
export function feishuGate(event:FeishuEvent,selected:ReadonlySet<string>,self:string|null,participated:boolean,app?:string|null):boolean {
  if(!selected.has(event.chat_id))return false
  const mentioned=!!self&&event.mentions?.some(mention=>mention.id===self)===true
  // A bot or app reaches the inbox when it mentions you, or in a private chat unless it is our own sending app; never
  // through a thread you joined. Without a known own app a private-chat bot stays out.
  if(isBot(event))return mentioned||event.chat_type==='p2p'&&!!app&&event.sender_id!==app
  return event.chat_type==='p2p'||mentioned||participated
}
export interface FeishuUserIdentity { account:string; self:string; displayName?:string; app?:string }
interface FeishuMessageDetail {id:string;chatId:string;senderId:string;senderName:string;content:string}
export interface FeishuUserReader {
  identity(signal:AbortSignal):Promise<FeishuUserIdentity>
  page(identity:FeishuUserIdentity,chat:FeishuChatChoice,start:number,end:number,page:string|null,signal:AbortSignal):Promise<{messages:FeishuEvent[];next:string|null}>
  details?(identity:FeishuUserIdentity,ids:string[],signal:AbortSignal):Promise<FeishuMessageDetail[]>
}

const POLL_MS=30_000, OVERLAP_MS=60_000, MIGRATION_WINDOW_MS=4*3600_000
const ACCOUNT_KEY='feishu:user_reader_account', ACTIVATED_KEY='feishu:user_reader_activated_at'
const chatCursor=(account:string,chat:string)=>'feishu:user_cursor:'+digest(account+':'+chat)
interface Scan {start:number;end?:number;page?:string}

export class FeishuSource {
  #timer:ReturnType<typeof setTimeout>|undefined
  #controller:AbortController|undefined
  #pending:Promise<void>|undefined
  #self:string|null=null
  #app:string|null=null
  #displayAccount:string|undefined
  constructor(readonly store:OrchestrationStore,readonly reader:FeishuUserReader,readonly changed:()=>void=()=>{ /* nobody listens */ }){}
  status():OrchSnapshot['feishu'] {return this.store.get<OrchSnapshot['feishu']>('config','feishu')??{state:'needs_setup',chats:[],last_event_at:null,error:null}}
  #save(value:OrchSnapshot['feishu']):void {
    this.store.transaction(()=>this.store.put('config','feishu',value))
    this.changed()
  }
  configure(chatIds:string[],choices:FeishuChatChoice[],account:string):OrchSnapshot['feishu'] {
    if(chatIds.some(id=>!choices.some(choice=>choice.chat_id===id)))throw Error('feishu_chat_unknown')
    const prior=this.status(),sameAccount=this.store.cursor(ACCOUNT_KEY)===account
    const alreadySelected=new Set(sameAccount?prior.chats.filter(chat=>chat.selected).map(chat=>chat.chat_id):[])
    const now=Date.now()
    this.store.transaction(()=>{
      this.store.setCursor(ACCOUNT_KEY,account)
      if(!sameAccount){this.store.setCursor(ACTIVATED_KEY,String(now));this.store.retireFeishuCards()}
      for(const id of chatIds)if(!alreadySelected.has(id))this.store.setCursor(chatCursor(account,id),JSON.stringify({start:now}))
      this.store.put('config','feishu',{...prior,state:chatIds.length?'paused':'needs_setup',chats:choices.map(choice=>({...choice,selected:chatIds.includes(choice.chat_id)})),last_event_at:sameAccount?prior.last_event_at:null,last_sync_at:null,error:null})
    })
    this.changed()
    return this.status()
  }
  async authorizeDispatch(card:OrchCard):Promise<FeishuUserIdentity> {
    const messageId=(/^feishu:\/\/message\/(om_[A-Za-z0-9_-]{1,124})$/u.exec(card.source.source_ref))?.[1]
    const identity=await this.reader.identity(AbortSignal.timeout(15000))
    if(!messageId||this.store.cursor(ACCOUNT_KEY)!==identity.account||
       !this.store.hasEvent('feishu',digest(identity.self),messageId))throw Error('feishu_card_account_mismatch')
    return identity
  }
  ingest(raw:unknown,now=Date.now(),allowAuto=true,detail?:FeishuMessageDetail):boolean {
    const parsed=eventSchema.safeParse(raw)
    if(!parsed.success)return false
    const event=parsed.data
    const self=this.#self,time=Number(event.create_time)
    if(!event.message_id||event.message_id.length>256||!Number.isFinite(time)||time<now-86400_000||time>now+300000||typeof event.content!=='string')return false
    const selected=new Set(this.status().chats.filter(chat=>chat.selected).map(chat=>chat.chat_id))
    // A bot message is its own card: merged into a person's thread, its text would reach a later automatic run of that thread.
    const thread=isBot(event)?`bot:${event.message_id}`:event.thread_id??event.root_id??event.message_id,key=digest(`${event.chat_id}:${thread}`)
    if(selected.has(event.chat_id)&&self&&event.sender_id===self&&(event.thread_id||event.root_id))this.store.transaction(()=>this.store.setCursor(`feishu:participated:${key}`,String(time)))
    const participated=Number(this.store.cursor(`feishu:participated:${key}`)??0)>now-86400_000
    if(event.sender_id===self)return false
    if(!feishuGate(event,selected,self,participated,this.#app))return false
    if(detail?.chatId!==event.chat_id||detail.senderId!==event.sender_id)detail=undefined
    // eslint-disable-next-line @typescript-eslint/prefer-nullish-coalescing -- an empty fetched body falls back to the event's text too
    const content=detail?.content||event.content
    const priorId=this.store.cursor(`feishu:thread:${key}`),prior=priorId?this.store.get<OrchCard>('card',priorId):null
    const merge=prior&&Date.parse(prior.updated_at)>now-3600000
    const workspace=this.store.list<WorkspaceBinding>('workspace',256).find(binding=>binding.feishu_chat_ids?.includes(event.chat_id))
    const card=eventCard('feishu',`feishu://message/${encodeURIComponent(event.message_id)}`,`${key}:${merge?prior.created_at:event.message_id}`,`${event.message_id}:${event.content.slice(0,4096)}`,content,content,workspace?.workspace_id??null,new Date(now).toISOString(),{id:event.chat_id,name:this.status().chats.find(chat=>chat.chat_id===event.chat_id)?.name??''})
    if(detail?.senderName)card.source.sender_name=externalText(detail.senderName,120)
    if(merge){card.id=prior.id;card.created_at=prior.created_at;card.facts=[...prior.facts,externalText(content)].slice(-6)}
    const admitted=this.store.transaction(()=>{
      if(!this.store.admit({provider:'feishu',account:digest(self??'bot'),event_id:event.message_id,payload:JSON.stringify({content:externalText(event.content,4000)}),occurred_at:new Date(time).toISOString()},card,undefined,allowAuto&&!isBot(event)))return false
      this.store.setCursor(`feishu:thread:${key}`,card.id)
      const status=this.status(),occurred=new Date(time).toISOString()
      this.store.put('config','feishu',{...status,last_event_at:status.last_event_at&&status.last_event_at>occurred?status.last_event_at:occurred})
      return true
    })
    if(admitted)this.changed();return admitted
  }
  start():void {
    if(this.#controller||!this.status().chats.some(chat=>chat.selected))return
    const controller=new AbortController()
    this.#controller=controller
    const tick=()=>{
      if(controller.signal.aborted||this.#pending)return
      this.#pending=this.sync(controller.signal).finally(()=>{
        this.#pending=undefined
        if(controller.signal.aborted)return
        this.#timer=setTimeout(tick,POLL_MS)
        this.#timer.unref()
      })
    }
    this.#tick=tick
    tick()
  }
  #tick:(()=>void)|undefined
  async sync(signal:AbortSignal):Promise<void> {
    const chats=this.status().chats.filter(chat=>chat.selected)
    if(!chats.length||signal.aborted)return
    const now=Date.now()
    try{
      const identity=await this.reader.identity(signal)
      signal.throwIfAborted()
      const bound=this.store.cursor(ACCOUNT_KEY)
      if(bound&&bound!==identity.account)throw Error('feishu_user_account_changed')
      if(!bound)this.store.transaction(()=>{
        this.store.setCursor(ACCOUNT_KEY,identity.account)
        this.store.setCursor(ACTIVATED_KEY,String(now))
      })
      this.#self=identity.self
      this.#app=identity.app??null
      await this.#repairDisplay(identity,chats,signal).catch(()=>signal.throwIfAborted())
      const activation=Number(this.store.cursor(ACTIVATED_KEY)??now)
      const failed:string[]=[]
      let complete=true,index=0
      await Promise.all(Array.from({length:Math.min(4,chats.length)},async()=>{
        while(index<chats.length&&!signal.aborted){
          const chat=chats[index++]!
          try{if(!await this.#scan(identity,chat,now,activation,signal))complete=false}
          catch{if(!signal.aborted)failed.push(chat.name)}
        }
      }))
      signal.throwIfAborted()
      const current=this.status()
      const error=failed.length?'飞书会话同步失败：'+failed.join('、'):!complete?'飞书消息较多，正在继续同步。':null
      this.#save({...current,state:failed.length?'error':'ready',last_sync_at:!failed.length&&complete?new Date(now).toISOString():current.last_sync_at??null,error:error?.slice(0,200)??null})
    }catch(error){
      if(signal.aborted)return
      this.#self=null;this.#app=null
      const code=error instanceof Error?error.message:''
      const label=code==='feishu_user_account_changed'?'飞书账号已切换，请重新选择会话。':
        code==='feishu_user_authorization_required'?'请在设置中连接飞书账号并授权读取消息。':'暂时无法验证飞书用户授权，将自动重试。'
      this.#save({...this.status(),state:'error',error:label})
    }
  }
  async #repairDisplay(identity:FeishuUserIdentity,chats:FeishuChatChoice[],signal:AbortSignal):Promise<void>{
    if(!this.reader.details||this.#displayAccount===identity.account)return
    const selected=new Set(chats.map(chat=>chat.chat_id)),cards=new Map<string,OrchCard>()
    for(const card of this.store.snapshot().cards){
      if(card.source.source_kind!=='feishu'||card.source.sender_name||!selected.has(card.source.chat_id??''))continue
      const id=(/^feishu:\/\/message\/(om_[A-Za-z0-9_-]{1,124})$/u.exec(card.source.source_ref))?.[1]
      if(id&&this.store.hasEvent('feishu',digest(identity.self),id))cards.set(id,card)
    }
    const ids=[...cards.keys()]
    for(let offset=0;offset<ids.length;offset+=50){
      const details=await this.reader.details(identity,ids.slice(offset,offset+50),signal)
      signal.throwIfAborted()
      this.store.transaction(()=>{
        for(const detail of details){
          const previous=cards.get(detail.id)
          if(!previous)continue
          const card=this.store.get<OrchCard>('card',previous.id)
          if(card?.source.revision!==previous.source.revision||detail.chatId!==card.source.chat_id)continue
          if(detail.senderName)card.source.sender_name=externalText(detail.senderName,120)
          if(detail.content){
            const old=card.why_now
            card.title=externalText(detail.content,120)||card.title
            card.why_now=externalText(detail.content)
            card.facts=card.facts.map(fact=>fact===old?card.why_now:fact)
          }
          this.store.put('card',card.id,card)
        }
      })
    }
    this.#displayAccount=identity.account
  }
  async #scan(identity:FeishuUserIdentity,chat:FeishuChatChoice,now:number,activation:number,signal:AbortSignal):Promise<boolean>{
    const key=chatCursor(identity.account,chat.chat_id),saved=this.store.cursor(key)
    const cursor:Scan=saved?JSON.parse(saved) as Scan:{start:activation-MIGRATION_WINDOW_MS}
    // Cards expire after a day. Skip stale ranges after long downtime, including any unfinished page.
    const earliest=Math.ceil((now-86400_000)/1000)*1000
    if(cursor.start<earliest){cursor.start=earliest;delete cursor.end;delete cursor.page}
    const end=cursor.end??now
    for(let count=0;count<4;count++){
      const result=await this.reader.page(identity,chat,cursor.start,end,cursor.page??null,signal)
      signal.throwIfAborted()
      const events=result.messages.filter(event=>{
        const time=Number(event.create_time)
        return event.chat_id===chat.chat_id&&time>=cursor.start&&time<=end&&
          (time>=activation||event.mentions?.some(mention=>mention.id===identity.self))
      })
      const ids=[...new Set(events.filter(event=>event.sender_id!==identity.self&&/^om_[A-Za-z0-9_-]{1,124}$/u.test(event.message_id)&&
        !this.store.hasEvent('feishu',digest(identity.self),event.message_id)).map(event=>event.message_id))]
      const details=new Map((ids.length&&this.reader.details?await this.reader.details(identity,ids,signal).catch(()=>[]):[]).map(detail=>[detail.id,detail]))
      signal.throwIfAborted()
      this.store.transaction(()=>{
        for(const event of events)this.ingest(event,now,Number(event.create_time)>=Math.max(activation,now-3*POLL_MS),details.get(event.message_id))
        const next:Scan=result.next?{start:cursor.start,end,page:result.next}:{start:Math.max(cursor.start,end-OVERLAP_MS)}
        this.store.setCursor(key,JSON.stringify(next))
      })
      if(!result.next)return end===now
      cursor.page=result.next
    }
    return false
  }
  async pause():Promise<OrchSnapshot['feishu']> {await this.close();this.#save({...this.status(),state:'paused',error:null});return this.status()}
  resume():OrchSnapshot['feishu'] {
    const status=this.status()
    if(!status.chats.some(chat=>chat.selected))throw Error('feishu_chats_required')
    if(status.state==='paused')this.#save({...status,state:'ready',last_sync_at:null,error:null})
    // A failed sync keeps the poll loop alive; resuming from `error` means "retry now" rather than waiting for the next tick.
    else if(status.state==='error'&&this.#controller){this.#save({...status,state:'ready',error:null});clearTimeout(this.#timer);this.#tick?.()}
    this.start()
    return this.status()
  }
  async close():Promise<void> {
    clearTimeout(this.#timer)
    this.#controller?.abort()
    await this.#pending
    this.#controller=undefined
    this.#tick=undefined
    this.#self=null
    this.#app=null
  }
}
