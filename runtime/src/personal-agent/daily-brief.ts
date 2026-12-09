import {personalSettingsSchema,type PersonalSettings} from './contracts.js'

export interface DailyBriefSlot {
 readonly kind:'outlook'|'review'
 readonly local_date:string
 readonly timezone:string
 readonly scheduled_at:string
 readonly dedupe_key:string
}
/** The timezone this device lives in: the configured one, else the process (system) timezone. */
export function effectiveTimezone(settings:{readonly timezone?:string|undefined}):string {return settings.timezone??Intl.DateTimeFormat().resolvedOptions().timeZone}
export function dailyBriefSettings(input:PersonalSettings) {
 const settings=personalSettingsSchema.parse(input)
 return {
  timezone:effectiveTimezone(settings),
  briefing_outlook_enabled:settings.briefing_outlook_enabled??true,
  briefing_review_enabled:settings.briefing_review_enabled??false,
  briefing_outlook_time:settings.briefing_outlook_time??'08:30',
  briefing_review_time:settings.briefing_review_time??'18:30',
  briefing_weekdays:settings.briefing_weekdays??[1,2,3,4,5],
  quiet_start:settings.quiet_start??'22:00',quiet_end:settings.quiet_end??'08:00',
 }
}
export function formatter(timezone:string):Intl.DateTimeFormat {
 return new Intl.DateTimeFormat('en-CA',{timeZone:timezone,year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hourCycle:'h23'})
}
export function localParts(format:Intl.DateTimeFormat,date:Date):{date:string;time:string;weekday:number} {
 const parts=Object.fromEntries(format.formatToParts(date).map(part=>[part.type,part.value]))
 const day=`${parts.year}-${parts.month}-${parts.day}`
 return {date:day,time:`${parts.hour}:${parts.minute}`,weekday:new Date(`${day}T00:00:00Z`).getUTCDay()||7}
}
export function quiet(time:string,start:string,end:string):boolean {return start===end?false:start<end?time>=start&&time<end:time>=start||time<end}
export function isQuietTime(input:PersonalSettings,now:Date):boolean {
 const settings=dailyBriefSettings(input)
 return quiet(localParts(formatter(settings.timezone),now).time,settings.quiet_start,settings.quiet_end)
}
/** Briefs the user switched on but scheduled inside quiet hours: the scheduler skips those slots, so they would never be sent. One only on by default is just skipped and never blocks a save. */
export function briefQuietConflicts(input:PersonalSettings):('outlook'|'review')[] {
 const settings=dailyBriefSettings(input)
 return (['outlook','review'] as const).filter(kind=>input[`briefing_${kind}_enabled`]===true&&quiet(settings[`briefing_${kind}_time`],settings.quiet_start,settings.quiet_end))
}
/**
 * The model brief that leads a digest slot's group: the outlook at the morning slot, the review at the evening slot, each only while switched on and on a
 * `briefing_weekdays` day (the slot's own local date). The slot comes from `dueDigestSlots`, so a brief follows its slot's window and quiet-hours rule.
 * The key holds the brief's attempts (`brief_runs`) and, once written, its claim.
 */
export function briefForSlot(input:PersonalSettings,slot:{readonly slot:string;readonly local_date:string;readonly timezone:string;readonly scheduled_at:string}):DailyBriefSlot|null {
 const settings=dailyBriefSettings(input),kind=slot.slot==='morning'?'outlook':slot.slot==='evening'?'review':null
 if(!kind||!settings[`briefing_${kind}_enabled`]||!settings.briefing_weekdays.includes(new Date(`${slot.local_date}T00:00:00Z`).getUTCDay()||7))return null
 return {kind,local_date:slot.local_date,timezone:slot.timezone,scheduled_at:slot.scheduled_at,dedupe_key:`brief:${slot.timezone}:${slot.local_date}:${kind}`}
}
/** The brief key of a morning or evening digest slot, whether or not a brief runs there; null for the afternoon slot. */
export function briefKeyOf(slot:{readonly slot:string;readonly local_date:string;readonly timezone:string}):string|null {
 const kind=slot.slot==='morning'?'outlook':slot.slot==='evening'?'review':null
 return kind&&`brief:${slot.timezone}:${slot.local_date}:${kind}`
}
