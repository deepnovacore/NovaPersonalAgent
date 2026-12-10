import {DESKTOP_PRODUCT_NAME} from './desktop-identity.mjs'

export const TRAY_PREVIEW_LIMIT = 8

/**
 * The tray reflects unread items three ways: on macOS the count beside the icon and the icon itself (a template
 * image, so the menu bar tints it), and everywhere a tooltip. On macOS the hover card (tray-preview.mjs) shows the
 * previews, so the system tooltip stays out of its way while there is something to preview.
 */
export function updateTrayUnread(tray, count, platform = process.platform, previews = []) {
  if (platform === 'darwin') tray?.setTitle(count ? String(count) : '')
  tray?.setToolTip(platform === 'darwin' && count && previews.length ? '' : trayTooltip(count, platform === 'darwin' ? [] : previews))
}
// A badge on the tray means something wants the user, so the click must lead
// there; only an empty tray keeps the show/hide toggle.
export function trayClickAction(unread, visible) {
  return unread > 0 ? 'attention' : visible ? 'hide' : 'workbench'
}
export function resetTrayUnreadForBackend(tray, previous, next, platform = process.platform) {
  if (next.state !== 'connected' || next.connection !== previous.connection) updateTrayUnread(tray, 0, platform)
}

/** Plain text for tooltips: the count, then one "title: text" line per preview where the platform has no hover card. */
export function trayTooltip(count, previews = []) {
  if (!count) return DESKTOP_PRODUCT_NAME
  return [`${DESKTOP_PRODUCT_NAME} · ${count} 条未读提醒`, ...previews.map(item => `${item.title}：${oneLine(item.text, 60)}`)].join('\n')
}

/** macOS renders template images itself, in the menu bar's own colour; elsewhere the approved colour mark stays. */
export function trayIconFile(platform, unread) {
  if (platform === 'darwin') return unread ? 'trayUnreadTemplate.png' : 'trayTemplate.png'
  return platform === 'win32' ? 'tray-32.png' : 'tray-22.png'
}

/** What the renderer may say about unread conversations: at most eight, plain strings and a count, bounded. Anything else is refused. */
export function normalizeTrayPreviews(value) {
  if (!Array.isArray(value) || value.length > TRAY_PREVIEW_LIMIT) throw new Error('tray preview rejected')
  return value.map(item => {
    if (!item || typeof item !== 'object' || typeof item.title !== 'string' || typeof item.text !== 'string') throw new Error('tray preview rejected')
    const count = item.count ?? 1
    if (!Number.isSafeInteger(count) || count < 1 || count > 1000000) throw new Error('tray preview rejected')
    return {title: oneLine(item.title, 80), text: oneLine(item.text, 160), count}
  })
}

function oneLine(text, max) {
  const flat = String(text).replace(/\s+/g, ' ').trim()
  return flat.length > max ? `${flat.slice(0, max - 1)}…` : flat
}
