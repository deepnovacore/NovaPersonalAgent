import {createHash} from 'node:crypto'
import type {FeedItem,TimelineCardRef} from './contracts.js'
import {COVERAGE_WINDOW_MS} from './arbitration.js'

// Timeline cards a model brief may take in: the cards that are new or changed since last said, chosen and re-checked here.
// Pure: the host reads the timeline snapshot, feed and `proactive_said`, calls these and validates the cards' evidence.

/** One brief takes in at most this many cards. */
export const TIMELINE_DIGEST_MAX=4
/** Most message refs the cards one brief takes in carry together (the feed item limit); a card that would pass it is left out, never cut. */
export const TIMELINE_MAX_EVIDENCE=16

/** The card fields read; timeline snapshot cards satisfy it. */
export interface TimelineCardView {readonly id:string;readonly version:string;readonly kind:'attention'|'deadline'|'progress'|'insight';readonly title:string;readonly why_now:string;readonly status_label:string;readonly next_steps:readonly {readonly title:string}[];readonly time:{readonly due_on:string|null;readonly scheduled_on:string|null};readonly refs:readonly string[];readonly sources_available:boolean;readonly historical:boolean;readonly closing?:string|undefined}

/** `proactive_said` key for a card: a new status label or date makes it new again. */
export const timelineSaidKey=(card:TimelineCardView):string=>'timeline:'+createHash('sha256').update(JSON.stringify([card.id,card.kind,card.status_label,card.time.due_on,card.time.scheduled_on])).digest('hex').slice(0,32)

/** Whether the timeline last succeeded on `localDate` in `timezone`; a stale timeline is not briefed. */
export function timelineFresh(lastSuccessAt:string|null,localDate:string,timezone:string):boolean {
 const t=lastSuccessAt===null?NaN:Date.parse(lastSuccessAt)
 return Number.isFinite(t)&&new Date(t).toLocaleDateString('en-CA',{timeZone:timezone})===localDate
}

/** Evidence refs of feed items said, or about to be said, in the last 24 hours: tier `now`, released in a digest slot's group, or `said_at`; withdrawn items do not count. Pass as `spoken_refs`. */
export function timelineSpokenRefs(feed:readonly Pick<FeedItem,'arbitration'|'lifecycle'|'evidence_refs'>[],now:Date):Set<string> {
 const refs=new Set<string>(),at=now.getTime()
 for(const item of feed){
  const a=item.arbitration
  if(!a||item.lifecycle==='invalidated'||!(a.tier==='now'||a.group!==undefined||a.said_at!==undefined))continue
  const t=Date.parse(a.said_at??a.decided_at)
  if(t>at-COVERAGE_WINDOW_MS&&t<=at)for(const ref of item.evidence_refs)refs.add(ref)
 }
 return refs
}

const RANK:Readonly<Record<TimelineCardView['kind'],number>>={attention:0,deadline:1,progress:2,insight:3}
/** A card as it may be said: shown in full and not closed. */
const current=(card:Pick<TimelineCardView,'sources_available'|'historical'|'closing'>)=>card.sources_available&&!card.historical&&!card.closing

/** Whether every ref of the card is a message ref, at least one: a card citing a memory (`memory:`) or a file (`source:`) may take its text from it and is never briefed. */
export const timelineMessageOnly=(card:Pick<TimelineCardView,'refs'>):boolean=>card.refs.length>0&&timelineMessageRefs([card]).length===new Set(card.refs).size

/**
 * Cards a brief takes in: current (sources available, not historical, no closing line), not `insight`, citing messages only (`timelineMessageOnly`),
 * not yet said in this state, and sharing no ref with `spoken_refs`; attention before deadline before progress, within a kind the earliest
 * `due_on` first (undated last), at most `TIMELINE_DIGEST_MAX`, together at most `TIMELINE_MAX_EVIDENCE` message refs (a card that would pass it is skipped).
 * Pass only cards whose every message ref the host checked.
 */
export function timelineHighlights(cards:readonly TimelineCardView[],input:{said:Readonly<Record<string,string>>;spoken_refs:ReadonlySet<string>}):TimelineCardView[] {
 const picked=cards.filter(card=>current(card)&&card.kind!=='insight'&&timelineMessageOnly(card)&&input.said[timelineSaidKey(card)]===undefined&&!card.refs.some(ref=>input.spoken_refs.has(ref)))
 const due=(card:TimelineCardView)=>card.time.due_on??'9999-12-31'
 const out:TimelineCardView[]=[],refs=new Set<string>()
 for(const {card} of picked.map((card,index)=>({card,index})).sort((a,b)=>RANK[a.card.kind]-RANK[b.card.kind]||(due(a.card)<due(b.card)?-1:due(a.card)>due(b.card)?1:0)||a.index-b.index)){
  if(out.length>=TIMELINE_DIGEST_MAX)break
  const own=timelineMessageRefs([card]);if(new Set([...refs,...own]).size>TIMELINE_MAX_EVIDENCE)continue
  for(const ref of own)refs.add(ref);out.push(card)
 }
 return out
}

/** Message refs among the cards' refs, without `memory:` and `source:` refs, deduplicated in order. The host still validates them as evidence. */
export function timelineMessageRefs(cards:readonly Pick<TimelineCardView,'refs'>[]):string[] {
 return [...new Set(cards.flatMap(card=>card.refs).filter(ref=>!ref.startsWith('memory:')&&!ref.startsWith('source:')))]
}

/** Whether a card a brief took in is still in `cards`, current, in the state it was said in and at the version it was written from (a rewrite keeps the id). */
export function timelineCardCurrent(ref:TimelineCardRef,cards:readonly TimelineCardView[]):boolean {
 const card=cards.find(card=>card.id===ref.id)
 return !!card&&current(card)&&timelineSaidKey(card)===ref.said_key&&card.version===ref.version
}
