import {t} from '../renderer/locale.mjs'
import {DESKTOP_PRODUCT_NAME} from './desktop-identity.mjs'

const WIDTH = 320, HEADER = 30, ROW = 52, FOOTER = 32, PADDING = 8

/** Height of the card for `count` rows, so the window hugs its content. */
export function trayPreviewHeight(rows) {
  return PADDING * 2 + HEADER + rows * ROW + FOOTER
}

/** Where the card goes: centred under the icon, kept inside the display's work area. */
export function trayPreviewPosition(bounds, workArea, rows) {
  const width = WIDTH, height = trayPreviewHeight(rows)
  const x = Math.round(Math.min(Math.max(bounds.x + bounds.width / 2 - width / 2, workArea.x + 8), workArea.x + workArea.width - width - 8))
  const below = bounds.y + bounds.height + 4
  const y = below + height <= workArea.y + workArea.height ? below : Math.max(workArea.y, bounds.y - height - 4)
  return {x, y: Math.round(y), width, height}
}

export function relativeTime(at, now, language) {
  if (!Number.isFinite(at)) return ''
  const minutes = Math.round((now - at) / 60000)
  if (minutes < 60 * 24) {
    const format = new Intl.RelativeTimeFormat(language, {numeric: 'auto'})
    return minutes < 60 ? format.format(-Math.max(0, minutes), 'minute') : format.format(-Math.round(minutes / 60), 'hour')
  }
  return new Intl.DateTimeFormat(language, {month: 'short', day: 'numeric'}).format(at)
}

const escape = text => String(text).replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'})[c])

/** The card itself: a static page with no script, every value escaped. */
export function trayPreviewHtml(previews, count, {now = Date.now(), language = 'zh'} = {}) {
  const rows = previews.map(item => `<li><span class="av" aria-hidden="true">${escape(Array.from(item.title)[0] ?? '·')}</span><div><p class="top"><b>${escape(item.title)}</b><time>${escape(relativeTime(item.at, now, language))}</time></p><p class="text">${escape(item.text)}</p></div></li>`).join('')
  return `<!doctype html><html lang="${language === 'en' ? 'en' : 'zh'}"><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'"><style>
:root{color-scheme:light dark;--ink:#1b2027;--dim:#6b7480;--sub:#5f6976;--wash:#e4edfe;--accent:#2f62de;--line:rgba(0,0,0,.1);--card:rgba(246,246,248,.82)}
@media(prefers-color-scheme:dark){:root{--ink:#e6e9ee;--dim:#9aa3ae;--sub:#a7b0bc;--wash:#1c2a4a;--accent:#8fb3ff;--line:rgba(255,255,255,.1);--card:rgba(40,40,44,.78)}}
*{box-sizing:border-box;margin:0;padding:0}html,body{height:100%;background:transparent;overflow:hidden;cursor:default;user-select:none}
body{font:13px/1.35 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;color:var(--ink);padding:${PADDING}px 6px;background:var(--card);border-radius:12px}
header{display:flex;justify-content:space-between;align-items:center;height:${HEADER}px;padding:0 10px 4px;font-size:12px;color:var(--dim)}
ul{list-style:none}li{display:flex;gap:10px;align-items:center;height:${ROW}px;padding:0 10px}
.av{width:28px;height:28px;flex:none;border-radius:50%;background:var(--wash);color:var(--accent);display:flex;align-items:center;justify-content:center;font-size:12px;font-weight:600}
li>div{flex:1;min-width:0}.top{display:flex;justify-content:space-between;gap:8px}.top b{font-weight:600;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
time{flex:none;font-size:11px;color:var(--dim)}.text{font-size:12px;color:var(--sub);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
footer{height:${FOOTER - 6}px;margin:6px 8px 0;border-top:.5px solid var(--line);display:flex;align-items:flex-end;font-size:12px;color:var(--dim)}
</style></head><body><header><span>${escape(t('{0} 条未读', count))}</span><span>${escape(DESKTOP_PRODUCT_NAME)}</span></header><ul>${rows}</ul><footer>${escape(t('点击图标查看全部'))}</footer></body></html>`
}

/**
 * macOS only: Tray emits mouse-enter / mouse-leave there, so a hover shows a small card of the latest unread
 * conversations under the icon. The card never takes focus or the mouse; the click still goes to the tray.
 */
export function createTrayPreview({BrowserWindow, screen, tray, language, now = () => Date.now()}) {
  let window = null, previews = [], count = 0, shown = ''
  const ensure = () => {
    if (window && !window.isDestroyed()) return window
    window = new BrowserWindow({
      width: WIDTH, height: trayPreviewHeight(1), show: false, frame: false, transparent: true, resizable: false, movable: false,
      minimizable: false, maximizable: false, fullscreenable: false, focusable: false, skipTaskbar: true, alwaysOnTop: true,
      hasShadow: true, roundedCorners: true, vibrancy: 'popover', visualEffectState: 'active',
      webPreferences: {sandbox: true, contextIsolation: true, nodeIntegration: false, javascript: false, spellcheck: false},
    })
    window.setIgnoreMouseEvents(true)
    window.setVisibleOnAllWorkspaces(true, {visibleOnFullScreen: true})
    window.on('closed', () => { window = null; shown = '' })
    return window
  }
  const hide = () => { if (window && !window.isDestroyed() && window.isVisible()) window.hide() }
  const show = () => {
    if (!previews.length || !count) return
    // A tray with no place on screen yet (the menu bar hidden by a full-screen app) has nothing to sit under.
    const bounds = tray.getBounds()
    if (!bounds.width || !bounds.height) return
    const win = ensure()
    const area = screen.getDisplayNearestPoint({x: Math.round(bounds.x + bounds.width / 2), y: Math.round(bounds.y)}).workArea
    win.setBounds(trayPreviewPosition(bounds, area, previews.length))
    const html = trayPreviewHtml(previews, count, {now: now(), language: language()})
    if (html !== shown) { shown = html; void win.loadURL(`data:text/html;charset=utf-8,${encodeURIComponent(html)}`).catch(() => {}) }
    win.showInactive()
  }
  tray.on('mouse-enter', show)
  tray.on('mouse-leave', hide)
  tray.on('click', hide)
  tray.on('right-click', hide)
  return {
    update(nextPreviews, nextCount) {
      previews = nextPreviews; count = nextCount
      if (!previews.length || !count) hide()
      else if (window && !window.isDestroyed() && window.isVisible()) show()
    },
    hide,
    destroy() { if (window && !window.isDestroyed()) window.destroy(); window = null },
  }
}
