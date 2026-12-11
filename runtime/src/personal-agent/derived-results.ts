import {createHash} from 'node:crypto'
import {z} from 'zod'
import {profileContract,timelineCardContract,timelineOpeningSchema} from './display-contract.js'
import {assignProfileIds,visibleProfile,type ProfileEntries} from './profile-entries.js'

// docs/specs/space-source-sync.md Phase 3 (D13): what this desktop publishes of its Timeline and profile to the Space's
// `derived` log. A phone renders it read only: display text and the ids of what it cites, never a quote or raw text; a
// phone that holds the cited evidence itself fills in the rest.

/** Ids a card or profile entry cites, by where they live on another device. */
export const derivedRefsSchema=z.array(z.string().min(1).max(512)).max(64)
/** A card as the contract has it, with no quote anywhere: facts and people are closed objects. */
export const derivedCardSchema=timelineCardContract.extend({
 facts:z.array(timelineCardContract.shape.facts.element.omit({quote:true}).strict()).min(1).max(3),
 people:z.array(z.object({name:z.string().trim().min(1).max(60)}).strict()).max(8).optional(),
})
export type DerivedCard=z.infer<typeof derivedCardSchema>
const profileShape=profileContract.shape
/** The profile contract with each entry's phone evidence ids and Feishu message ids, as a card cites them. */
/** `feishu_refs` optional: a profile an older desktop published without it still reads. */
const citing={refs:derivedRefsSchema,feishu_refs:derivedRefsSchema.optional()}
export const derivedProfileSchema=profileContract.extend({
 work:z.array(profileShape.work.element.extend(citing)).max(6),
 interests:z.array(profileShape.interests.element.extend(citing)).max(8),
 keywords:z.array(profileShape.keywords.element.extend(citing)).max(6),
})
export type DerivedProfile=z.infer<typeof derivedProfileSchema>
export const derivedCardEntrySchema=z.object({card_id:z.string().min(1).max(128),card:derivedCardSchema,refs:derivedRefsSchema,feishu_refs:derivedRefsSchema,foreign_refs:z.number().int().nonnegative()})
export type DerivedCardEntry=z.infer<typeof derivedCardEntrySchema>

export interface DerivedResults {
 cards:DerivedCardEntry[]
 timeline:{local_date:string;opening?:string;card_ids:string[]}
 /**
  * 'cleared' when the profile is known to be empty (the user cleared it): a published one is withdrawn. Null while it is
  * unknown (store not read, a read failed, evidence momentarily absent): nothing is sent, so a slow start never withdraws it.
  */
 profile:DerivedProfile|'cleared'|null
}

interface TimelineView {opening?:string;cards:readonly Record<string,unknown>[]}
interface ProfileDraftView extends ProfileEntries {about:{text:string;refs:{entry_id:string}[]}|null}
export interface DerivedSource {
 /** The current Timeline with `{user}` kept; null while it says nothing reliable (not read yet, a recheck pending). */
 timeline():TimelineView|null
 /** The profile draft in effect (source processing or the warmup); 'empty' when known to hold nothing, null when unknown. */
 profile():ProfileDraftView|'empty'|null
 localDate():string
 /** space_source_refs: phone evidence id and Feishu message id by local evidence id. */
 refs(ids:readonly string[]):Promise<{phone:Record<string,string>;feishu:Record<string,string>}>
}

const MAX_REFS=64
/** Splits local ids into the phone's, Feishu's and a count of the rest. */
function cite(ids:readonly string[],map:{phone:Record<string,string>;feishu:Record<string,string>}){
 const refs:string[]=[],feishu:string[]=[];let foreign=0
 for(const id of new Set(ids)){
  const phone=map.phone[id],message=map.feishu[id]
  if(phone!==undefined)refs.push(phone)
  else if(message!==undefined)feishu.push(message)
  else foreign++
 }
 return {refs:[...new Set(refs)].slice(0,MAX_REFS),feishu_refs:[...new Set(feishu)].slice(0,MAX_REFS),foreign_refs:foreign}
}
const stringIds=(value:unknown):string[]=>Array.isArray(value)?value.filter((id):id is string=>typeof id==='string'):[]

/** The card as a phone may see it: contract fields only, and no quotes. Null when the stored card does not meet the contract. */
export function derivedCard(raw:Record<string,unknown>):DerivedCard|null{
 const parsed=timelineCardContract.safeParse(raw)
 if(!parsed.success)return null
 const card=parsed.data
 const result=derivedCardSchema.safeParse({...card,facts:card.facts.map(fact=>{const {quote:_,...rest}=fact;return rest}),...(card.people?{people:card.people.map(person=>({name:person.name}))}:{})})
 return result.success?result.data:null
}

/** What this desktop publishes now; null when it cannot say (no Timeline read yet, memory not open, anything failed). */
export async function derivedResults(source:DerivedSource):Promise<DerivedResults|null>{
 try{
  const timeline=source.timeline()
  if(timeline===null)return null
  const rawCards=timeline.cards.filter(card=>typeof card.id==='string'&&card.id.length>0&&card.id.length<=128)
  const draft=source.profile()
  const profile=draft&&draft!=='empty'?visibleProfile(assignProfileIds(draft)):null
  const entryRefs=(entry:{refs:{entry_id:string}[]})=>entry.refs.map(ref=>ref.entry_id)
  const ids=[...rawCards.flatMap(card=>stringIds(card.refs)),...(profile?[...profile.work,...profile.interests,...(profile.keywords??[])].flatMap(entryRefs):[])]
  const map=await source.refs(ids)
  const cards:DerivedCardEntry[]=[]
  for(const raw of rawCards){
   const card=derivedCard(raw)
   if(card)cards.push({card_id:raw.id as string,card,...cite(stringIds(raw.refs),map)})
  }
  const opening=timelineOpeningSchema.safeParse(timeline.opening)
  // A loaded draft that shows nothing is as empty as no draft.
  let derivedProfile:DerivedProfile|'cleared'|null=draft==='empty'||profile?'cleared':null
  if(profile&&(profile.about||profile.work.length||profile.interests.length||profile.keywords?.length)){
   const refs=(entry:{refs:{entry_id:string}[]})=>{const {refs,feishu_refs}=cite(entryRefs(entry),map);return {refs,feishu_refs}}
   const added=(at:string|undefined)=>at===undefined?{}:{added_at:at}
   derivedProfile=derivedProfileSchema.parse({about:profile.about?.text??'',
    work:profile.work.map(entry=>({id:entry.id,title:entry.title,text:entry.text,...added(entry.added_at),...refs(entry)})),
    interests:profile.interests.map(entry=>({id:entry.id,label:entry.label,detail:entry.detail,...added(entry.added_at),...refs(entry)})),
    keywords:(profile.keywords??[]).map(entry=>({id:entry.id,text:entry.text,...added(entry.added_at),...refs(entry)}))})
  }
  return {cards,timeline:{local_date:source.localDate(),...(opening.success?{opening:opening.data}:{}),card_ids:cards.map(card=>card.card_id)},profile:derivedProfile}
 }catch{
  return null
 }
}

/** A short content hash: the version a card or the profile is published under. */
export const derivedVersion=(value:unknown):string=>createHash('sha256').update(JSON.stringify(value)).digest('hex').slice(0,16)
