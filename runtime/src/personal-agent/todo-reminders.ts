import {z} from 'zod'
import {BoundedJsonStore} from '../storage/bounded-json.js'

/**
 * A todo with `remind_at` rings once, on the minute tick that reaches that moment, on every device that can ring.
 * This desktop rings it through the client: a reminder that fired is listed in the state snapshot while its todo is
 * still open with the same `remind_at`, so completing, cancelling, deleting or rescheduling it anywhere withdraws it.
 */
/** A tick that arrives later than this (sleep, a slow start) does not catch the reminder up: the moment has passed. */
export const REMINDER_GRACE_MS=2*60_000
const ACTIVE=new Set(['open','doing','waiting'])
const MAX_FIRED=2000
const FIRED_RETENTION_MS=7*24*60*60_000

export interface ReminderTodo{id:string;title:string;status:string;remind_at?:string|null|undefined}
export interface TodoReminder{id:string;todo_id:string;title:string;remind_at:string;fired_at:string;/** a client should ring it if it has not yet: fired by this process, or still within the grace after a restart */fresh:boolean}

export const reminderKey=(todoId:string,remindAt:string)=>todoId+'@'+remindAt
const remindTime=(todo:ReminderTodo)=>todo.remind_at&&ACTIVE.has(todo.status)?Date.parse(todo.remind_at):NaN

/** The reminders this tick rings: the moment has come (never early), it is at most the grace late, and it never rang. */
export function dueReminders(todos:readonly ReminderTodo[],fired:ReadonlySet<string>|{has(key:string):boolean},now:number):ReminderTodo[]{
 return todos.filter(todo=>{const at=remindTime(todo);return Number.isFinite(at)&&at<=now&&now-at<=REMINDER_GRACE_MS&&!fired.has(reminderKey(todo.id,todo.remind_at!))})
}

const storeSchema=z.object({fired:z.record(z.string().max(512),z.string().max(64))}).strict()
type Store=z.infer<typeof storeSchema>

export class TodoReminders{
 #store:BoundedJsonStore<Store>;#fired=new Map<string,string>();#session=new Set<string>();#tail:Promise<unknown>=Promise.resolve();#opened=false
 constructor(path:string,readonly todos:()=>readonly ReminderTodo[],readonly now:()=>Date=()=>new Date(),readonly changed:()=>void=()=>{/* optional observer */}){this.#store=new BoundedJsonStore(path,storeSchema,1024*1024)}
 async open():Promise<void>{
  let loaded:Store={fired:{}}
  // An unreadable record must not stop the host: at worst a reminder still inside its grace rings again.
  try{loaded=await this.#store.read(loaded)}catch{/* start empty */}
  this.#fired=new Map(Object.entries(loaded.fired));this.#opened=true
 }
 /** Records each due reminder durably before it is shown, so a restart never rings it again past the grace. */
 tick():Promise<TodoReminder[]>{
  const run=this.#tail.then(async()=>{
   if(!this.#opened)return []
   const now=this.now(),due=dueReminders(this.todos(),this.#fired,now.getTime())
   if(!due.length)return []
   const firedAt=now.toISOString(),next=new Map(this.#fired)
   for(const todo of due)next.set(reminderKey(todo.id,todo.remind_at!),firedAt)
   this.#prune(next,now.getTime())
   // Only a durable record counts as rung: a failed write leaves the reminder due for the next tick (within the grace).
   await this.#store.write({fired:Object.fromEntries(next)})
   this.#fired=next
   for(const todo of due)this.#session.add(reminderKey(todo.id,todo.remind_at!))
   this.changed()
   return due.map(todo=>this.#view(todo)!)
  })
  this.#tail=run.catch(()=>{/* the next tick retries */});return run
 }
 /** Reminders that rang and whose todo is still open at that same moment; the rest are withdrawn. */
 active():TodoReminder[]{
  return this.todos().flatMap(todo=>{const view=Number.isFinite(remindTime(todo))?this.#view(todo):null;return view?[view]:[]})
 }
 async close():Promise<void>{await this.#tail;this.#opened=false}
 #view(todo:ReminderTodo):TodoReminder|null{
  const key=reminderKey(todo.id,todo.remind_at!),firedAt=this.#fired.get(key)
  if(!firedAt)return null
  // A process that died between recording and the client showing it may have lost the banner, so a restart offers it
  // again while its moment is within the grace; the desktop shows each todo@remind_at once per app run.
  const fresh=this.#session.has(key)||this.now().getTime()-Date.parse(todo.remind_at!)<=REMINDER_GRACE_MS
  return {id:key,todo_id:todo.id,title:todo.title,remind_at:todo.remind_at!,fired_at:firedAt,fresh}
 }
 #prune(fired:Map<string,string>,now:number){
  for(const [key,at] of fired)if(!(now-Date.parse(at)<FIRED_RETENTION_MS))fired.delete(key)
  while(fired.size>MAX_FIRED)fired.delete(fired.keys().next().value!)
 }
}
