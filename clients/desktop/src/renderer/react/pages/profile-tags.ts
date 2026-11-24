export type ProfileRef={entry_id:string;version?:unknown}
export type ProfileKeyword={id:string;text:string;added_at?:string;refs:ProfileRef[]}
export type ProfileInterest={id:string;label:string;detail:string;added_at?:string;refs:ProfileRef[]}

const clean=(value:unknown)=>typeof value==='string'?value.replace(/\s+/gu,' ').trim():''
const refsOf=(item:any):ProfileRef[]=>Array.isArray(item?.refs)?item.refs.filter((ref:any)=>typeof ref?.entry_id==='string'):[]
const addedAt=(item:any)=>typeof item?.added_at==='string'&&Number.isFinite(Date.parse(item.added_at))?{added_at:item.added_at as string}:{}

/**
 * Interests exactly as the writer produced them: `interest_items` (Space projection) when present, otherwise `interests`.
 * Structured `{label, detail}` is used as is; a legacy one-line `{text}` or plain string becomes its own label, unclipped.
 */
export function profileInterests(portrait:any):ProfileInterest[]{
 const raw=Array.isArray(portrait?.interest_items)?portrait.interest_items:Array.isArray(portrait?.interests)?portrait.interests:[]
 const seen=new Set<string>()
 return raw.flatMap((item:any,index:number)=>{
  const label=clean(typeof item==='string'?item:item?.label)||clean(item?.text),key=label.toLowerCase()
  if(!label||seen.has(key))return []
  seen.add(key)
  return [{id:clean(item?.id)||`interest-${index}`,label,detail:clean(item?.detail),...addedAt(item),refs:refsOf(item)}]
 })
}

/** The writer's keywords; one that also names an interest is shown once, as the interest. Nothing is derived when there are none. */
export function profileKeywords(portrait:any,interests:readonly ProfileInterest[]):ProfileKeyword[]{
 const seen=new Set(interests.map(item=>item.label.toLowerCase()))
 return (Array.isArray(portrait?.keywords)?portrait.keywords:[]).flatMap((item:any,index:number)=>{
  const text=clean(typeof item==='string'?item:item?.text),key=text.toLowerCase()
  if(!text||seen.has(key))return []
  seen.add(key)
  return [{id:clean(item?.id)||`keyword-${index}`,text,...addedAt(item),refs:refsOf(item)}]
 })
}

/** Local to this device: when the profile entries were last looked at. Storage may be missing or throw; both read as "never". */
export const PROFILE_LAST_VIEWED_KEY='nova.profile.lastViewedAt'
export function readLastViewed():number|null{
 try{const value=Number(globalThis.localStorage?.getItem(PROFILE_LAST_VIEWED_KEY));return Number.isFinite(value)&&value>0?value:null}catch{return null}
}
export function writeLastViewed(at:number){
 try{globalThis.localStorage?.setItem(PROFILE_LAST_VIEWED_KEY,String(at))}catch{}
}

/**
 * The time a visit records: the later of this device's clock and the newest `added_at` it showed, so a host clock running ahead
 * never makes an entry already seen read as new on the next visit (the same rule as the Flutter client).
 */
export function visitedAt(now:number,shown:readonly {added_at?:string}[]):number{
 return Math.max(now,...shown.map(item=>item.added_at?Date.parse(item.added_at):Number.NaN).filter(Number.isFinite))
}
/** An entry is new when it was added after the last visit; without a previous visit nothing is new. */
export const isNewEntry=(item:{added_at?:string},lastViewed:number|null)=>lastViewed!==null&&!!item.added_at&&Date.parse(item.added_at)>lastViewed

const WEEK=7*86400000
/** Labels for "this week I noticed you started to care about …": new entries from the past seven days, newest first, at most `max`. */
export function noticedLabels(interests:readonly ProfileInterest[],keywords:readonly ProfileKeyword[],lastViewed:number|null,now=Date.now(),max=2):string[]{
 return [...interests.map(item=>({label:item.label,added_at:item.added_at})),...keywords.map(item=>({label:item.text,added_at:item.added_at}))]
  .filter(item=>isNewEntry(item,lastViewed)&&now-Date.parse(item.added_at!)<=WEEK)
  .sort((a,b)=>Date.parse(b.added_at!)-Date.parse(a.added_at!))
  .slice(0,max).map(item=>item.label)
}
