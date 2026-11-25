import {z} from 'zod'
/** A real calendar date: 2026-02-30 is rejected, not only the shape. */
const date=z.iso.date()
const temporal=(day:z.ZodType<string>)=>z.object({kind:z.enum(['event','ongoing','deadline','scheduled','synthesis','background','unknown']),dates:z.array(z.object({role:z.enum(['occurred','started','deadline','scheduled']),date:day,ref:z.string().min(1).max(600),quote:z.string().min(1).max(600)}).strict()).max(3)}).strict()
/** Stored and displayed time: every date is a real calendar date. */
export const temporalSchema=temporal(date)
/**
 * What a model may write: a date only needs the YYYY-MM-DD shape. A claim naming a day that does not exist (2026-02-30) is then
 * dropped alone by the host check, instead of failing the whole card at parse time.
 */
export const modelTemporalSchema=temporal(z.string().regex(/^\d{4}-\d{2}-\d{2}$/u))
export const resolvedTimeSchema=z.object({kind:temporalSchema.shape.kind,anchor_date:date.nullable(),anchor_basis:z.enum(['occurred','deadline','scheduled','reported','unknown']),occurred_on:date.nullable(),started_on:date.nullable(),due_on:date.nullable(),scheduled_on:date.nullable(),last_reported_on:date.nullable(),evidence_from:date.nullable(),evidence_to:date.nullable(),as_of:date})
type TimelineAnchorTime=Pick<z.infer<typeof resolvedTimeSchema>,'anchor_date'|'anchor_basis'|'due_on'|'scheduled_on'|'last_reported_on'|'as_of'>

/** Use the saved as-of day so persisted cards keep stable placement. */
export function effectiveTimelineAnchor(time:TimelineAnchorTime):Pick<TimelineAnchorTime,'anchor_date'|'anchor_basis'>{
 const planned=time.anchor_basis==='deadline'?time.due_on:time.anchor_basis==='scheduled'?time.scheduled_on:null
 if(planned&&planned>time.as_of)return {anchor_date:time.last_reported_on??time.as_of,anchor_basis:'reported'}
 return {anchor_date:time.anchor_date,anchor_basis:time.anchor_basis}
}

interface TimeInput {id:string;kind:string;text:string;observed_at:string}
const validDate=(value:string)=>/^\d{4}-\d{2}-\d{2}$/u.test(value)&&Number.isFinite(Date.parse(value))&&new Date(value+'T00:00:00Z').toISOString().slice(0,10)===value
/** The local day a message was recorded on. Only messages have one: file and memory times are collection times, never event times. */
export function messageDate(input:Pick<TimeInput,'kind'|'observed_at'>,timezone:string):string|null{return ['im','mail'].includes(input.kind)&&Number.isFinite(Date.parse(input.observed_at))?new Date(input.observed_at).toLocaleDateString('en-CA',{timeZone:timezone}):null}
const shift=(day:string,offset:number)=>new Date(Date.parse(day+'T00:00:00Z')+offset*86400000).toISOString().slice(0,10)
/** Monday of the week containing `day`: weeks start on Monday. */
const monday=(day:string)=>shift(day,-((new Date(day+'T00:00:00Z').getUTCDay()+6)%7))
const pad=(value:number|string)=>String(value).padStart(2,'0')
const ABSOLUTE=/(?<![\d.vV])(?:(\d{4})[-/年])?(\d{1,2})[-/月](\d{1,2})日?(?!\d|\.\d)/gu
const CN_RELATIVE=/大前天|大后天|前天|昨天|昨日|今天|今日|明天|明日|后天/gu
const CN_OFFSET:Record<string,number>={'大前天':-3,'前天':-2,'昨天':-1,'昨日':-1,'今天':0,'今日':0,'明天':1,'明日':1,'后天':2,'大后天':3}
const CN_WEEK=/(本|这个?|下下个?|下个?|上上个?|上个?)?(?:周|星期|礼拜)([一二三四五六日天])/gu
/**
 * A weekday range (周一至周五, 下周一到周三, 周一至五, Mon-Fri, Mon–Fri) names a span, not a day: neither end is a single-day anchor.
 * An end without 周/星期/礼拜 must still read as a weekday: 一–六 not followed by a counter or place (三楼, 五点), 日 not starting a word (日本).
 */
const WEEK_RANGE=/(?:(?:本|这个?|下下个?|下个?|上上个?|上个?)?(?:周|星期|礼拜)[一二三四五六日天]|\b(?:monday|mon|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)\b)\s*(?:至|到|~|～|-|－|–|—|through|to)\s*(?:(?:本|这个?|下下个?|下个?|上上个?|上个?)?(?:周|星期|礼拜)[一二三四五六日天]|[一二三四五六](?![楼层号点个次月年日天位名届期十百千万栋座室间组班批轮周时分区线门口人步处版\d])|日(?![本期子常程记报历元语文志])|\b(?:monday|mon|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)\b)/giu
const EN_RELATIVE=/\b(yesterday|today|tomorrow)\b/giu
const EN_OFFSET:Record<string,number>={yesterday:-1,today:0,tomorrow:1}
const EN_WEEK=/\b(?:(next|this|last)\s+)?(monday|mon|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)\b/giu
const EN_DAY:Record<string,number>={monday:0,mon:0,tuesday:1,tues:1,tue:1,wednesday:2,wed:2,thursday:3,thurs:3,thur:3,thu:3,friday:4,fri:4,saturday:5,sat:5,sunday:6,sun:6}
/** Half a year: how far from the message day a year-less month-day may reach into the previous or next year. */
const YEARLESS_REACH_DAYS=183
/** N号/N日 as a day of month; not an ordinal (第12号), not a code (A3号) and not a name such as a line, building, room or seat (3号线, 5号楼, 2号室). */
const DAY_OF_MONTH=/(?<![\d月/\-.年第A-Za-z])(\d{1,2})\s*[号日](?![\d线楼门房室位床车道口窗台厅馆院座机柜包箱])/gu
/** A day-of-month range (1号至5号, 3日到8日) names a span, not a day: neither end is a single-day anchor. */
const DAY_RANGE=/(?<![\d月/\-.年第A-Za-z])\d{1,2}\s*[号日]\s*(?:至|到|~|～|-|－|–|—)\s*\d{1,2}\s*[号日]/gu
/** Days a weekday can mean: this, next or last week; a bare weekday also means next week once this week's day has passed. */
function weekday(reported:string,index:number,scope:'this'|'next'|'after_next'|'last'|'before_last'|'bare'):string[]{
 const start=monday(reported),current=shift(start,index)
 if(scope==='after_next')return [shift(start,14+index)]
 if(scope==='before_last')return [shift(start,index-14)]
 if(scope==='next')return [shift(start,7+index)]
 if(scope==='last')return [shift(start,index-7)]
 return scope==='bare'&&current<reported?[current,shift(start,7+index)]:[current]
}
/**
 * Every calendar date a quoted span can support, sorted. The rules and cases live in
 * tests/fixtures/personal-agent/v1/contract/dates.json, shared with the Dart client.
 * Dotted month.day is deliberately unsupported so version numbers never read as dates.
 */
/** One date expression found in a text: where it sits and every calendar date it can mean. */
interface DateSpan {start:number;end:number;dates:string[]}
/**
 * Every date expression of a whole text with its position. Expressions are read on the complete text, so a
 * fragment of a longer expression (下周一 inside 下下周一, 周五 inside 下周一至周五, 3号 inside 13号线) is never one of them.
 */
function dateSpans(text:string,input:Pick<TimeInput,'kind'|'observed_at'>,timezone:string):DateSpan[]{
 const reported=messageDate(input,timezone),spans:DateSpan[]=[]
 const push=(match:RegExpMatchArray,values:string[])=>{const start=match.index!;spans.push({start,end:start+match[0].length,dates:values.filter(validDate)})}
 for(const match of text.matchAll(ABSOLUTE)){
  const day=`${pad(match[2]!)}-${pad(match[3]!)}`
  if(match[1]){push(match,[`${match[1]}-${day}`]);continue}
  if(!reported)continue
  const year=Number(reported.slice(0,4)),values=[`${year}-${day}`]
  // A year-less month-day may name the neighbouring year when that day lies within half a year of the message day.
  for(const other of [year-1,year+1]){const value=`${other}-${day}`;if(validDate(value)&&Math.abs(Date.parse(value)-Date.parse(reported))<=YEARLESS_REACH_DAYS*86400000)values.push(value)}
  push(match,values)
 }
 if(reported){
  for(const match of text.matchAll(CN_RELATIVE))push(match,[shift(reported,CN_OFFSET[match[0]]!)])
  for(const match of text.matchAll(EN_RELATIVE))push(match,[shift(reported,EN_OFFSET[match[1]!.toLowerCase()]!)])
  // Days inside a range are not single days, so ranges are blanked out (keeping positions) before weekdays and days are read.
  const days=text.replace(WEEK_RANGE,match=>' '.repeat(match.length)).replace(DAY_RANGE,match=>' '.repeat(match.length))
  for(const match of days.matchAll(CN_WEEK)){const prefix=match[1]??'',scope=prefix.startsWith('下下')?'after_next':prefix.startsWith('上上')?'before_last':prefix.startsWith('下')?'next':prefix.startsWith('上')?'last':prefix?'this':'bare';push(match,weekday(reported,'一二三四五六日'.indexOf(match[2]==='天'?'日':match[2]!),scope))}
  for(const match of days.matchAll(EN_WEEK)){const word=match[1]?.toLowerCase(),scope=word==='next'?'next':word==='last'?'last':word==='this'?'this':'bare';push(match,weekday(reported,EN_DAY[match[2]!.toLowerCase()]!,scope))}
  for(const match of days.matchAll(DAY_OF_MONTH)){
   const day=Number(match[1]);if(day<1||day>31)continue
   const [year,month]=reported.split('-').map(Number) as [number,number]
   push(match,[-1,0,1].map(offset=>{const at=new Date(Date.UTC(year,month-1+offset,1));return `${at.getUTCFullYear()}-${pad(at.getUTCMonth()+1)}-${pad(day)}`}))
  }
 }
 return spans
}
const sortedDates=(spans:DateSpan[])=>[...new Set(spans.flatMap(span=>span.dates))].sort()
/**
 * Every calendar date a quoted span can support, sorted, when the quote is read as a text of its own. The rules and cases live in
 * tests/fixtures/personal-agent/v1/contract/dates.json, shared with the Dart client.
 * Dotted month.day is deliberately unsupported so version numbers never read as dates.
 */
export function quoteDates(quote:string,input:Pick<TimeInput,'kind'|'observed_at'>,timezone:string):string[]{
 return sortedDates(dateSpans(quote,input,timezone))
}
/**
 * Dates a quote supports at its place in the cited text: expressions are read on the whole text, and only an expression lying
 * entirely within one occurrence of the quote counts.
 */
export function quoteDatesInText(text:string,quote:string,input:Pick<TimeInput,'kind'|'observed_at'>,timezone:string):string[]{
 if(!quote)return []
 const spans=dateSpans(text,input,timezone),found:DateSpan[]=[]
 for(let at=text.indexOf(quote);at>=0;at=text.indexOf(quote,at+1))found.push(...spans.filter(span=>span.start>=at&&span.end<=at+quote.length))
 return sortedDates(found)
}
/** Whether a quote names any date; a quote without one cannot ground a date of its own. */
export function hasDateExpression(quote:string):boolean{
 return [ABSOLUTE,CN_RELATIVE,EN_RELATIVE,CN_WEEK,EN_WEEK,DAY_OF_MONTH].some(pattern=>{pattern.lastIndex=0;const found=pattern.test(quote);pattern.lastIndex=0;return found})
}
// Only calendar expressions actually present in the exact cited span count.
// File modification/collection timestamps never resolve relative dates.
function supportsDate(claim:z.infer<typeof temporalSchema>['dates'][number],input:TimeInput,timezone:string){
 return validDate(claim.date)&&quoteDatesInText(input.text,claim.quote,input,timezone).includes(claim.date)
}
export interface ResolvedTimelineTime {
 time:z.infer<typeof resolvedTimeSchema>
 /** The temporal block keeping only the verified claims, with a kind they still support. */
 temporal:z.infer<typeof temporalSchema>
 /** Date claims the host could not verify and dropped. */
 dropped:number
}
/**
 * Host-verified time for one card. A date claim that cannot be verified is dropped on its own and the card falls back to its
 * reported anchor. Only a background card, or a date claim citing an input that is not there (an invented reference), yields null.
 */
export function resolveTimelineTimeDetailed(temporal:z.infer<typeof temporalSchema>,inputs:readonly TimeInput[],context:{local_date:string;timezone:string}):ResolvedTimelineTime|null{
 if(temporal.kind==='background')return null
 if(temporal.dates.some(claim=>!inputs.some(input=>input.id===claim.ref)))return null
 const roles=new Map<string,string>(),kept:z.infer<typeof temporalSchema>['dates']=[];let dropped=0
 for(const claim of temporal.dates){
  const input=inputs.find(input=>input.id===claim.ref)!
  // A message's own date can ground a report, but cannot prove when its subject occurred.
  // Keep grounded content when the model redundantly copies that metadata into occurred.
  if(claim.role==='occurred'&&claim.date===messageDate(input,context.timezone)&&input.text.includes(claim.quote)&&!hasDateExpression(claim.quote))continue
  if(roles.has(claim.role)||!supportsDate(claim,input,context.timezone)||['occurred','started'].includes(claim.role)&&claim.date>context.local_date){dropped++;continue}
  roles.set(claim.role,claim.date);kept.push(claim)
 }
 const occurred_on=roles.get('occurred')??null,due_on=roles.get('deadline')??null,scheduled_on=roles.get('scheduled')??null
 const observed=inputs.flatMap(input=>{const day=messageDate(input,context.timezone);return day&&day<=context.local_date?[day]:[]}).sort()
 const evidence_from=observed[0]??null,last_reported_on=observed.at(-1)??null
 let started_on=roles.get('started')??null
 // A start after the occurrence or the last report contradicts the rest: only the start claim goes.
 if(started_on&&(occurred_on&&started_on>occurred_on||last_reported_on&&started_on>last_reported_on)){started_on=null;dropped++;kept.splice(kept.findIndex(claim=>claim.role==='started'),1)}
 // A deadline or appointment whose date could not be verified stays an ongoing matter at its report.
 const kind=temporal.kind==='deadline'&&!due_on||temporal.kind==='scheduled'&&!scheduled_on?'ongoing':temporal.kind
 const anchor_basis=kind==='unknown'?'unknown':kind==='deadline'?'deadline':kind==='scheduled'?'scheduled':kind==='event'&&occurred_on?'occurred':last_reported_on?'reported':occurred_on?'occurred':'unknown'
 const anchor_date=anchor_basis==='deadline'?due_on:anchor_basis==='scheduled'?scheduled_on:anchor_basis==='occurred'?occurred_on:anchor_basis==='reported'?last_reported_on:null
 const time:z.infer<typeof resolvedTimeSchema>={kind,anchor_date,anchor_basis,occurred_on,started_on,due_on,scheduled_on,last_reported_on,evidence_from,evidence_to:last_reported_on,as_of:context.local_date}
 return {time:{...time,...effectiveTimelineAnchor(time)},temporal:{kind,dates:kept},dropped}
}
export function resolveTimelineTime(temporal:z.infer<typeof temporalSchema>,inputs:readonly TimeInput[],context:{local_date:string;timezone:string}):z.infer<typeof resolvedTimeSchema>|null{
 return resolveTimelineTimeDetailed(temporal,inputs,context)?.time??null
}
