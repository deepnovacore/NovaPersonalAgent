import {z} from 'zod'

export const preferredNameTextSchema=z.string().trim().min(1).max(64).refine(value=>!/[\p{Cc}\p{Cf}]/u.test(value),'invalid_name')
export const memorySlotSchema=z.enum(['preferred_name','reply_style'])
/** Slot entries keep a recognizable id, so an edit made by id can still be told apart from an ordinary memory. */
export const memorySlotRoot=(prefix:string,slot:string)=>prefix+'explicit:slot:'+slot
export const isPreferredNameEntry=(id:string)=>/:explicit:slot:preferred_name(?::|$)/u.test(id)
export const explicitMemoryArguments=z.object({
  action:z.enum(['set','forget']),
  kind:z.enum(['fact','preference']).optional(),
  scope:z.enum(['user','general']).optional(),
  text:z.string().trim().min(1).max(500).optional().describe('Required for every set, including slots. The value to save, e.g. preferred_name text=kant. Omit for forget.'),
  quote:z.string().trim().min(1).max(2000),
  slot:memorySlotSchema.optional().describe('Use preferred_name for saving, correcting or forgetting the preferred form of address; reply_style for response style. Do not also pass id.'),
  id:z.string().min(1).max(512).optional().describe('Exact entry_id from memory__lookup or memory__recall, including its personal: prefix and excluding any revision suffix. Use slot instead for preferred_name or reply_style.'),
}).strict().superRefine((v,ctx)=>{
  if(v.slot&&v.scope==='general'||v.action==='forget'&&v.scope||v.slot&&v.id||v.action==='set'&&(!v.kind||!v.text)||v.action==='forget'&&(!v.slot&&!v.id||v.text||v.kind)||v.slot&&v.action==='set'&&v.kind!=='preference')ctx.addIssue({code:'custom',message:'invalid memory operation'})
  if(v.slot==='preferred_name'&&v.text&&!preferredNameTextSchema.safeParse(v.text).success)ctx.addIssue({code:'custom',message:'invalid_name'})
})
export const explicitMemoryLookup=z.object({id:z.string().min(1).max(512).optional(),slot:memorySlotSchema.optional().describe('Use preferred_name for saving, correcting or forgetting the preferred form of address; reply_style for response style. Do not also pass id.'),cursor:z.string().min(1).max(512).optional()}).strict()
export const explicitMemoryTurn=z.object({sourceId:z.string().min(1).max(300),text:z.string().min(1).max(40000),occurredAt:z.iso.datetime({offset:true})}).strict()
export type ExplicitMemoryTurn=z.infer<typeof explicitMemoryTurn>
export type ExplicitMemoryArguments=z.infer<typeof explicitMemoryArguments>
export type ExplicitMemoryLookup=z.infer<typeof explicitMemoryLookup>
export interface ExplicitMemoryEntry {id:string;version:number;kind:string;text:string;slot:string|null;status:'active'}
export interface ExplicitMemoryReceipt {state:'committed';id:string;version:number;replayed:boolean;current:ExplicitMemoryEntry|null}
/** A forgotten slot is reported only when its explicit tombstone is authorized for this consumer. */
export interface ExplicitMemoryPage {entries:ExplicitMemoryEntry[];next_cursor:string|null;forgotten?:boolean}
