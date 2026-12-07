import {fitText} from '../personal-agent/arbitration.js'

// Links a ranked news item to something the user is working on, by literal interest text in a goal or todo title.
// No model and no data leaves the host; only the push `why_now` changes, never the tier, and it never quotes the goal or todo:
// the match only decides whether a fixed prefix is added. Only goals and todos the user wrote themselves are looked at, as a conservative filter.

/** A match counts only at this strength or above (the push threshold). */
export const NEWS_LINK_MIN_SCORE=0.85
const CJK=/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/gu
const ACTIVE_TODO:ReadonlySet<string>=new Set(['open','doing','waiting'])

/** Interest text long enough to match on: at least 2 CJK characters, or at least 4 other letters. */
function linkable(text:string):boolean {
 const cjk=text.match(CJK)?.length??0
 return cjk>=2||(text.match(/\p{L}/gu)?.length??0)-cjk>=4
}

/** The provenance fields a life store goal or todo may carry; a row the user created directly has none of them. */
export interface LifeLinkRow {readonly title:string;readonly status:string;readonly auto_recorded?:boolean|undefined;readonly provenance_refs?:readonly string[]|undefined;readonly sources?:readonly unknown[]|undefined;readonly source_suggestion_id?:string|undefined;readonly suggestion_source?:unknown;readonly workbench_source?:unknown;readonly context_source?:unknown;readonly news_source?:unknown}
/** Whether the user wrote the row themselves: not recorded automatically, and with no source, suggestion, workbench, context or article behind it. */
export function userCreatedLifeRow(row:LifeLinkRow):boolean {
 return !row.auto_recorded&&!row.provenance_refs?.length&&!row.sources?.length&&row.source_suggestion_id===undefined&&row.suggestion_source===undefined&&row.workbench_source===undefined&&row.context_source===undefined&&row.news_source===undefined
}

/**
 * The goal or todo a news item relates to: a match at `NEWS_LINK_MIN_SCORE` or above for an interest the user confirmed (not seeded),
 * whose text appears case-insensitively in the title of an active goal (preferred) or an open, doing or waiting todo the user created (`userCreatedLifeRow`). Null when none does.
 * Only the kind of row matched is returned, never its title.
 */
export function newsLifeLink(matches:readonly {interest_id:string;score:number}[],interests:readonly {id:string;text:string;seeded?:boolean|undefined}[],life:{goals:readonly LifeLinkRow[];todos:readonly LifeLinkRow[]}):'goal'|'todo'|null {
 const texts=[...matches].filter(match=>match.score>=NEWS_LINK_MIN_SCORE).sort((a,b)=>b.score-a.score)
  .map(match=>interests.find(interest=>interest.id===match.interest_id))
  .filter((interest):interest is {id:string;text:string;seeded?:boolean|undefined}=>!!interest&&interest.seeded!==true&&linkable(interest.text))
  .map(interest=>interest.text.trim().toLowerCase())
 const find=(rows:readonly LifeLinkRow[],active:(status:string)=>boolean)=>texts.some(text=>rows.some(row=>active(row.status)&&userCreatedLifeRow(row)&&row.title.toLowerCase().includes(text)))
 if(find(life.goals,status=>status==='active'))return 'goal'
 return find(life.todos,status=>ACTIVE_TODO.has(status))?'todo':null
}

/** The push `why_now` for a linked news item, at most 200 characters: a fixed prefix and the ranking reason, naming nothing from the life store. */
export function linkedNewsReason(reason:string):string {
 return fitText(`和你手上在办的事有关。${reason.trim()}`,200)
}
