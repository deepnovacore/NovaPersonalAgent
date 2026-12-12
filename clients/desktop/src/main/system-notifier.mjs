const MAX_ITEMS=50,MAX_SEEN=1024,MAX_TITLE=120,MAX_BODY=240,MAX_LISTED=3
const PANES=Object.freeze({darwin:'x-apple.systempreferences:com.apple.Notifications-Settings.extension',win32:'ms-settings:notifications'})
export function systemNotificationSettingsUrl(platform){return PANES[platform]??null}
function parse(payload){
 const items=payload?.items
 if(!Array.isArray(items)||items.length>MAX_ITEMS)throw Error('invalid notification payload')
 return items.map(item=>{
  if(typeof item?.id!=='string'||!item.id||item.id.length>128||typeof item.title!=='string'||(item.body!==undefined&&typeof item.body!=='string'))throw Error('invalid notification payload')
  return {id:item.id,title:item.title.trim().slice(0,MAX_TITLE),body:(item.body??'').trim().slice(0,MAX_BODY)}
 })
}
/**
 * Shows an OS notification for proactive messages that land while the workbench is not in front of the user.
 * Electron has no API to read the notification permission, so the only signal is the platform's own `show` and
 * `failed` events: the status reports what actually happened, and the settings pane is one click away.
 */
const identity=(source,...values)=>source.replace(/\{(\d+)\}/g,(match,index)=>values[index]===undefined?match:String(values[index]))
const REMINDER_ACTION_PLATFORMS=new Set(['darwin','win32']),MOMENT=/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2})$/
const two=value=>String(value).padStart(2,'0')
/** The instant on this machine's clock, whatever offset it was written with. */
const localClock=moment=>{const date=new Date(moment);return `${two(date.getHours())}:${two(date.getMinutes())}`}
/** A day that exists: Date.parse rolls 02-30 over to March instead of failing. */
const realDay=moment=>{const [y,m,d]=moment.slice(0,10).split('-').map(Number);const day=new Date(Date.UTC(y,m-1,d));return !Number.isNaN(Date.parse(moment))&&day.getUTCFullYear()===y&&day.getUTCMonth()===m-1&&day.getUTCDate()===d}
function parseReminders(payload){
 const items=payload?.items
 if(!Array.isArray(items)||items.length>1000)throw Error('invalid reminder payload')
 return items.map(item=>{
  if(typeof item?.id!=='string'||!item.id||item.id.length>512||typeof item.todo_id!=='string'||!item.todo_id||item.todo_id.length>256||typeof item.title!=='string'||typeof item.remind_at!=='string'||!MOMENT.test(item.remind_at)||!realDay(item.remind_at))throw Error('invalid reminder payload')
  return {id:item.id,todo_id:item.todo_id,title:item.title.trim().slice(0,MAX_TITLE)||'NearSide',remind_at:item.remind_at,fresh:item.fresh===true}
 })
}
export function createSystemNotifier({Notification,platform=process.platform,isEnabled,windowState,activate,shell,translate=identity,log=()=>{},reminderAction=()=>{},reminderFailed=()=>{}}){
 const seen=new Set(),active=new Set();let state='unverified',error=null
 const status=()=>({supported:Notification.isSupported(),enabled:isEnabled(),state:Notification.isSupported()?state:'unsupported',error})
 function notify(payload){
  const fresh=parse(payload).filter(item=>!seen.has(item.id))
  for(const item of fresh)seen.add(item.id)
  while(seen.size>MAX_SEEN)seen.delete(seen.values().next().value)
  if(!fresh.length)return 'duplicate'
  if(!isEnabled())return 'disabled'
  if(!Notification.isSupported())return 'unsupported'
  const window=windowState()
  if(window.visible&&window.focused)return 'foreground'
  const single=fresh.length===1
  const notification=new Notification({id:'nova-proactive:'+fresh[0].id,silent:false,
   title:single?fresh[0].title:translate('NearSide · {0} 条新提醒',fresh.length),
   body:single?fresh[0].body:fresh.slice(0,MAX_LISTED).map(item=>item.title).join(' · ').slice(0,MAX_BODY)})
  active.add(notification)
  const release=()=>{active.delete(notification);clearTimeout(timeout)}
  const timeout=setTimeout(release,5*60_000);timeout.unref()
  notification.on('show',()=>{state='working';error=null})
  notification.on('failed',(_event,reason)=>{release();state='failed';error=String(reason??'unknown').slice(0,160);log('system_notification_failed')})
  notification.on('click',()=>{release();activate({conversationId:'chat:main'})})
  notification.on('close',release)
  try{notification.show()}catch(error){release();throw error}
  return 'shown'
 }
 /**
  * Todo reminders the user set: the payload is the runtime's whole current list. A `fresh` one this window has not
  * shown rings even with the workbench in front (it is what the user asked for, not a result to glance at); one the
  * list no longer carries was completed, cancelled or rescheduled somewhere, so its banner is withdrawn.
  */
 const reminders=new Map(),rung=new Set(),retried=new Set()
 function remind(payload){
  const items=parseReminders(payload),current=new Set(items.map(item=>item.id))
  for(const [id,notification] of reminders)if(!current.has(id)){reminders.delete(id);try{notification.close()}catch{/* already gone */}}
  const fresh=items.filter(item=>item.fresh&&!rung.has(item.id))
  const remember=item=>{rung.add(item.id);while(rung.size>MAX_SEEN)rung.delete(rung.values().next().value)}
  if(!fresh.length)return 'duplicate'
  // Switched off counts as handled, like proactive notifications: turning it back on does not replay them.
  if(!isEnabled()){fresh.forEach(remember);return 'disabled'}
  if(!Notification.isSupported())return 'unsupported'
  // Electron offers notification buttons on macOS and Windows only; elsewhere a click is the whole interaction.
  const actions=REMINDER_ACTION_PLATFORMS.has(platform)?[{type:'button',text:translate('完成')},{type:'button',text:translate('稍后 10 分钟')}]:null
  let shown=0,failed=0
  for(const item of fresh)try{
   const notification=new Notification({id:'nova-reminder:'+item.id,silent:false,title:item.title,
    body:`${localClock(item.remind_at)} · ${translate('到点了')}`,...(actions?{actions}:{})})
   const release=()=>{if(reminders.get(item.id)===notification)reminders.delete(item.id)}
   const target={todo_id:item.todo_id,remind_at:item.remind_at}
   notification.on('show',()=>{state='working';error=null})
   notification.on('failed',(_event,reason)=>{release();/* Offered once more; failing again (notifications off at the OS) it stays rung, or every snapshot would retry it. */if(!retried.has(item.id)){retried.add(item.id);while(retried.size>MAX_SEEN)retried.delete(retried.values().next().value);rung.delete(item.id);reminderFailed()}state='failed';error=String(reason??'unknown').slice(0,160);log('system_notification_failed')})
   notification.on('click',()=>{release();activate({})})
   notification.on('close',release)
   if(actions)notification.on('action',(event,index)=>{release();const chosen=event?.actionIndex??index;if(chosen===0||chosen===1)reminderAction({...target,action:chosen===0?'done':'snooze'})})
   notification.show()
   // Only a banner the OS took counts as rung; a failed one is offered again with the next list.
   reminders.set(item.id,notification);remember(item);shown++
  }catch{failed++;log('system_notification_failed');/* Offered once more, like an async failure; then it counts as rung. */if(retried.has(item.id))remember(item);else{retried.add(item.id);while(retried.size>MAX_SEEN)retried.delete(retried.values().next().value)}}
  return !failed?'shown':shown?'partial':'failed'
 }
 async function openSystemSettings(){
  const url=systemNotificationSettingsUrl(platform)
  if(!url)return false
  await shell.openExternal(url);return true
 }
 return {notify,remind,status,openSystemSettings}
}
