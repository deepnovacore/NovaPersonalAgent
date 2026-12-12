import {Check,Clock,Lightbulb,TriangleAlert} from 'lucide-react'
/**
 * Copied from tests/fixtures/personal-agent/v1/contract/kind-tone-palette.json (shared with the Flutter client); a desktop test
 * keeps this table, the fixture and the NearSide tokens behind `.timeline-attention-card[data-kind]` / `.timeline-fact[data-tone]` equal.
 */
export const TIMELINE_KIND_PALETTE={
 insight:{semantic:'default',light:{accent:'#2251c6',wash:'#e4edfe'},dark:{accent:'#9ebdfd',wash:'#1a2742'}},
 attention:{semantic:'attention',light:{accent:'#b42318',wash:'#fdecea'},dark:{accent:'#ff7b72',wash:'#34181a'}},
 deadline:{semantic:'deadline',light:{accent:'#884d07',wash:'#fff1dc'},dark:{accent:'#f2b54f',wash:'#2e2414'}},
 progress:{semantic:'progress',light:{accent:'#1e7a3a',wash:'#e6f4ea'},dark:{accent:'#4cc27a',wash:'#13281b'}},
} as const
export const TIMELINE_TONE_PALETTE={
 neutral:{semantic:'none',light:null,dark:null},
 risk:{semantic:'risk',light:'#b42318',dark:'#ff7b72'},
 warning:{semantic:'warning',light:'#f29a1f',dark:'#f2a93b'},
 positive:{semantic:'positive',light:'#1e7a3a',dark:'#4cc27a'},
} as const
export type TimelineKind=keyof typeof TIMELINE_KIND_PALETTE
export type TimelineTone=keyof typeof TIMELINE_TONE_PALETTE
/** Unknown or missing kinds (legacy cards) read as `insight`; unknown tones as `neutral`. */
export const timelineKind=(value:unknown):TimelineKind=>typeof value==='string'&&Object.hasOwn(TIMELINE_KIND_PALETTE,value)?value as TimelineKind:'insight'
export const timelineTone=(value:unknown):TimelineTone=>typeof value==='string'&&Object.hasOwn(TIMELINE_TONE_PALETTE,value)?value as TimelineTone:'neutral'
export const TIMELINE_KIND_ICONS={attention:TriangleAlert,deadline:Clock,progress:Check,insight:Lightbulb} satisfies Record<TimelineKind,unknown>
/** The heading over `why_now`, by kind. */
export const TIMELINE_KIND_REASONS={attention:'影响',deadline:'时间窗口',progress:'进展',insight:'判断'} satisfies Record<TimelineKind,string>
/** Accessible names for the fact tone dot (Chinese source strings, translated through `t`); neutral has no dot and no name. */
export const TIMELINE_TONE_NAMES={risk:'风险',warning:'需留意',positive:'正面'} satisfies Record<Exclude<TimelineTone,'neutral'>,string>
/**
 * A card question as it may be shown. The text must be a non-empty string; options are the non-empty string labels, at most three,
 * offered only when at least two remain and the card takes answers (not historical, sources available).
 * Malformed data never throws: it leaves no question, or the question text without options.
 */
export function timelineQuestion(value:unknown,answerable:boolean):{text:string;options:string[]}|null{
 const question=value&&typeof value==='object'?value as {text?:unknown;options?:unknown}:null
 const text=typeof question?.text==='string'?question.text.trim():''
 if(!question||!text)return null
 const labels=(Array.isArray(question.options)?question.options:[]).flatMap((option:unknown)=>{const label=option&&typeof option==='object'?(option as {label?:unknown}).label:undefined;return typeof label==='string'&&label.trim()?[label.trim()]:[]}).slice(0,3)
 return {text,options:answerable&&labels.length>=2?labels:[]}
}
