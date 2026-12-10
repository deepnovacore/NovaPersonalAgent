// The time line between chat messages: the same rule and wording as the phone (clients/flutter/lib/ui/chat_time.dart).

/** Messages this far apart get a time line between them. */
export const CHAT_TIME_GAP_MS = 10 * 60 * 1000

const formatters = new Map()
function parts(date, timeZone) {
  let format = formatters.get(timeZone)
  if (!format) {
    format = new Intl.DateTimeFormat('en-CA', {timeZone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', weekday: 'short', hourCycle: 'h23'})
    formatters.set(timeZone, format)
  }
  const p = Object.fromEntries(format.formatToParts(date).map(part => [part.type, part.value]))
  return {year: +p.year, month: +p.month, day: +p.day, clock: `${p.hour}:${p.minute}`, weekday: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].indexOf(p.weekday)}
}
const dayNumber = p => Date.UTC(p.year, p.month - 1, p.day) / 86400000

/** Whether a time line goes above a message at `current`: the first message, a gap of ten minutes or more, or a new day. */
export function needsChatTime(previous, current, timeZone) {
  if (!previous) return true
  return Math.abs(current - previous) >= CHAT_TIME_GAP_MS || dayNumber(parts(previous, timeZone)) !== dayNumber(parts(current, timeZone))
}

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']
/** "18:52", "昨天 21:03", "周一 09:10", "12月8日 09:10", "2025年12月8日 09:10" in `timeZone`. */
export function chatTimeLabel(date, now, timeZone, language) {
  const at = parts(date, timeZone), today = parts(now, timeZone), days = dayNumber(today) - dayNumber(at), zh = language !== 'en'
  const day = days === 0 ? null
    : days === 1 ? (zh ? '昨天' : 'Yesterday')
    : days > 1 && days < 7 ? (zh ? ['周一', '周二', '周三', '周四', '周五', '周六', '周日'] : ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'])[at.weekday]
    : at.year === today.year ? (zh ? `${at.month}月${at.day}日` : `${MONTHS[at.month - 1]} ${at.day}`)
    : zh ? `${at.year}年${at.month}月${at.day}日` : `${MONTHS[at.month - 1]} ${at.day}, ${at.year}`
  return day === null ? at.clock : `${day} ${at.clock}`
}
