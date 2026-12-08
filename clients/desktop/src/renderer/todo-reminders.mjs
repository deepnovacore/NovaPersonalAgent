/**
 * Relays the runtime's todo reminders to the OS notifier, and turns a notification's Done / Snooze back into the
 * ordinary life.mutate update. The runtime decides when a reminder rings; this side only forwards changes.
 */
const ACTIVE=new Set(['open','doing','waiting'])
export const SNOOZE_MS=10*60_000

/**
 * Hands the current reminder list to the main process, which alone decides what already rang. To keep frequent
 * snapshots from flooding IPC it sends only when the list changed or the previous hand-off did not fully show;
 * a snapshot without the list (another Space) sends nothing.
 */
export function createReminderRelay(){
 let last=null,retry=false
 function observe(snapshot,{connected}){
  if(!connected||!snapshot){last=null;retry=false;return null}
  const list=snapshot.todo_reminders
  if(!Array.isArray(list))return null
  const items=list.map(({id,todo_id,title,remind_at,fresh})=>({id,todo_id,title,remind_at,fresh:fresh===true}))
  const key=JSON.stringify(items)
  if(key===last&&!retry)return null
  last=key;retry=false;return {items}
 }
 /** The main process's answer to the last hand-off; a failure (or no answer) sends the same list with the next snapshot. */
 function settled(status){retry=status==='failed'||status==='partial'}
 return {observe,settled}
}

const pad=value=>String(Math.trunc(Math.abs(value))).padStart(2,'0')
/** The user's local wall-clock second with its offset, the form remind_at is stored in: 2026-12-08T15:10:00+08:00. */
export function localMoment(date){
 const offset=-date.getTimezoneOffset()
 return `${date.getFullYear()}-${pad(date.getMonth()+1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}${offset<0?'-':'+'}${pad(offset/60)}:${pad(offset%60)}`
}

/**
 * The life.mutate params for a reminder action, or null when the todo was meanwhile completed, removed or
 * rescheduled (the action is about a reminder that no longer exists).
 */
export function reminderMutation(snapshot,{action,todo_id,remind_at},now=new Date()){
 const todo=(snapshot?.life?.todos??[]).find(row=>row.id===todo_id)
 if(!todo||!ACTIVE.has(todo.status)||todo.remind_at!==remind_at)return null
 const base={op:'update',kind:'todo',id:todo.id,expected_version:todo.version}
 if(action==='done')return {...base,status:'done'}
 if(action==='snooze')return {...base,remind_at:localMoment(new Date(now.getTime()+SNOOZE_MS))}
 return null
}
