import {createHash} from 'node:crypto'
import {z} from 'zod'
import {resolvedTimeSchema} from './timeline-time.js'

/**
 * The single source of truth for what clients (desktop, Space projection, mobile) consume as a
 * timeline card and a profile. Optional fields are produced by the desktop host; the mobile local
 * extractor may leave them out. Exported as JSON Schema under
 * tests/fixtures/personal-agent/v1/contract/ (runtime/scripts/export-display-contract.mjs) so the
 * Dart client is tested against the same fixtures.
 */
export const TIMELINE_CARD_KINDS=['attention','deadline','progress','insight'] as const
export const TIMELINE_FACT_TONES=['neutral','risk','warning','positive'] as const
export const timelineCardKindSchema=z.enum(TIMELINE_CARD_KINDS)
export const timelineFactToneSchema=z.enum(TIMELINE_FACT_TONES)

/** `uncertainty` rephrased as one question the user can answer by picking an option (answers go through the existing discuss action). */
export const timelineQuestionSchema=z.object({text:z.string().trim().min(1).max(80),options:z.array(z.object({label:z.string().trim().min(1).max(16)})).min(2).max(3)})
/** A closing line for a card whose matter has ended or whose deadline has passed. */
export const timelineClosingSchema=z.string().trim().min(1).max(60)
/** One opening line shown above the whole timeline. */
export const timelineOpeningSchema=z.string().trim().min(1).max(80)

// Bounds follow timelineReplySchema in timeline-brief.ts.
export const timelineCardContract=z.object({
 kind:timelineCardKindSchema,
 /** Required key; an empty string is a legacy card read before categories existed. */
 category:z.string().trim().max(40),
 status_label:z.string().trim().max(18),
 title:z.string().trim().min(1).max(96),
 facts:z.array(z.object({
  text:z.string().trim().min(1).max(160),
  label:z.string().trim().max(32).optional(),
  tone:timelineFactToneSchema.optional(),
  quote:z.string().min(1).max(600).optional(),
 })).min(1).max(3),
 why_now:z.string().trim().min(1).max(160),
 next_steps:z.array(z.object({title:z.string().trim().min(1).max(40),detail:z.string().trim().min(1).max(100).optional()})).max(3),
 uncertainty:z.string().max(160),
 people:z.array(z.object({name:z.string().trim().min(1).max(60)})).max(8).optional(),
 actions:z.array(z.object({label:z.string().trim().min(1).max(40),kind:z.enum(['discuss','draft'])})).max(2).optional(),
 question:timelineQuestionSchema.optional(),
 closing:timelineClosingSchema.optional(),
 /**
  * Per-card state from the host, optional so older senders and readers ignore it. `historical`: an archived card, read only
  * (its question text may show, its options never do). `sources_available`: false once the card's sources are withdrawn.
  * A reader without them treats the card as current with its sources available.
  */
 historical:z.boolean().optional(),
 sources_available:z.boolean().optional(),
 time:resolvedTimeSchema,
 observed_at:z.iso.datetime({offset:true}),
})
export type TimelineCardContract=z.infer<typeof timelineCardContract>
/** The timeline as a whole: the optional opening line (Space snapshot field `timeline_opening`) and its cards. */
export const timelineFeedContract=z.object({opening:timelineOpeningSchema.optional(),cards:z.array(timelineCardContract)})
export type TimelineFeedContract=z.infer<typeof timelineFeedContract>

/** Ids are opaque, but never blank: surrounding whitespace is trimmed and a whitespace-only id is rejected. */
const entryId=z.string().trim().min(1).max(128).regex(/\S/)
/**
 * `added_at`: the moment the entry was first appended to the profile (not a source-message time). A compaction that merges
 * entries keeps the earliest `added_at` among them; it is never moved forward afterwards. Omitted on entries stored before it
 * existed. Clients compare it with their last-viewed time to mark entries added since then.
 */
export const profileAddedAt=z.iso.datetime({offset:true})
/** A real calendar date (2026-02-30 is rejected). */
export const calendarDate=z.iso.date()
const addedAt=profileAddedAt.optional()
export const PROFILE_INTEREST_LABEL_MAX=24
export const PROFILE_INTEREST_DETAIL_MAX=120
export const profileContract=z.object({
 about:z.string().max(5000),
 work:z.array(z.object({id:entryId,title:z.string().trim().min(1).max(80),text:z.string().trim().min(1).max(500),added_at:addedAt})).max(6),
 interests:z.array(z.object({id:entryId,label:z.string().trim().min(1).max(PROFILE_INTEREST_LABEL_MAX),detail:z.string().trim().max(PROFILE_INTEREST_DETAIL_MAX),added_at:addedAt})).max(8),
 keywords:z.array(z.object({id:entryId,text:z.string().trim().min(2).max(24),added_at:addedAt})).max(6),
})
export type ProfileContract=z.infer<typeof profileContract>

/** Clients ignore keys they do not know (the Zod contract strips them), so the schemas allow additional properties. */
const input={io:"input"} as const
/** JSON Schemas checked in for non-TypeScript clients; the drift test regenerates and compares them. */
export function displayContractJsonSchemas():{'timeline-card.schema.json':unknown;'timeline.schema.json':unknown;'profile.schema.json':unknown}{
 return {'timeline-card.schema.json':z.toJSONSchema(timelineCardContract,input),'timeline.schema.json':z.toJSONSchema(timelineFeedContract,input),'profile.schema.json':z.toJSONSchema(profileContract,input)}
}

/**
 * Splits a legacy one-line interest (`{text}`) into a label and a detail. Deterministic and
 * lossless: `主题：说明` → label `主题`, detail `说明`; a short line is its own label; a longer
 * line keeps its first clause as the label and the whole line as the detail.
 */
export function legacyInterestParts(text:string):{label:string;detail:string}{
 const clean=text.replace(/\s+/gu,' ').trim(),colon=clean.search(/[：:]/u)
 if(colon>0){
  const label=clean.slice(0,colon).trim(),detail=clean.slice(colon+1).trim()
  if(label&&label.length<=PROFILE_INTEREST_LABEL_MAX)return {label,detail:detail.slice(0,PROFILE_INTEREST_DETAIL_MAX).trim()}
 }
 if(clean.length<=PROFILE_INTEREST_LABEL_MAX)return {label:clean,detail:''}
 const clause=clean.split(/[，,；;。]/u)[0]!.trim()
 return {label:clause&&clause.length<=PROFILE_INTEREST_LABEL_MAX?clause:clean.slice(0,PROFILE_INTEREST_LABEL_MAX).trim(),detail:clean.slice(0,PROFILE_INTEREST_DETAIL_MAX).trim()}
}

/** One display line for an interest in either shape; used where a single string is needed. */
export function interestDisplayText(item:{label:string;detail:string}):string{return item.detail?`${item.label}：${item.detail}`:item.label}

/**
 * The text an entry id is derived from. Deliberately not NFKC: the Dart client has no Unicode normalizer, so both ends
 * implement exactly this fold — full-width ASCII (U+FF01–U+FF5E) to ASCII and the ideographic space to a space, then
 * whitespace runs to one space, trim, lower-case. Vectors: tests/fixtures/personal-agent/v1/contract/profile-entry-ids.json.
 */
export function profileEntryKey(text:string):string{
 return text.replace(/[！-～　]/gu,char=>char==='　'?' ':String.fromCharCode(char.charCodeAt(0)-0xfee0)).replace(/\s+/gu,' ').trim().toLowerCase()
}
/** `prefix_` plus the first 12 hex digits of sha256 over `profileEntryKey(name)`, without a repeat suffix. */
export const profileEntryBaseId=(prefix:string,name:string)=>prefix+'_'+createHash('sha256').update(profileEntryKey(name)).digest('hex').slice(0,12)
/**
 * A stable entry id derived from the entry's naming field (work title, interest label, keyword),
 * so rewording the body keeps the id. Stored ids, once the profile store keeps them, win.
 */
export function profileEntryIds(prefix:string,keys:readonly string[]):string[]{
 const seen=new Map<string,number>()
 return keys.map(key=>{
  const base=profileEntryBaseId(prefix,key)
  const count=(seen.get(base)??0)+1;seen.set(base,count)
  return count===1?base:`${base}-${count}`
 })
}

/** Timeline and profile text names its owner by this token, so a new form of address needs no regeneration. */
export const USER_TOKEN='{user}'
/** Swaps the token for the form of address the assistant uses for the owner, or 你 when none is set. Strings without it are kept as they are. */
export function addressUser<T>(value:T,name:string|undefined):T{
 // eslint-disable-next-line @typescript-eslint/prefer-nullish-coalescing -- a blank name counts as none
 const address=name?.trim()||'你'
 const walk=(item:unknown):unknown=>typeof item==='string'?(item.includes(USER_TOKEN)?item.replaceAll(USER_TOKEN,address):item)
  :Array.isArray(item)?item.map(walk):item&&typeof item==='object'?Object.fromEntries(Object.entries(item).map(([key,entry])=>[key,walk(entry)])):item
 return walk(value) as T
}
