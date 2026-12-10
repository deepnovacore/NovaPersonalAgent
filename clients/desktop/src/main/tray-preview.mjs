
const ROW = 26, PADDING = 5, MIN_WIDTH = 200, MAX_WIDTH = 380

/** One row's text: the conversation, and its last line when there is one. */
const rowText = item => item.text ? `${item.title}：${item.text}` : item.title

/** Rough rendered width of `text` at 13px: wide (CJK) characters count double. */
function textWidth(text) {
  let width = 0
  for (const c of text) width += /[ᄀ-ᅟ⺀-꓏가-힣豈-﫿︰-﹏＀-｠￠-￦]/.test(c) ? 13 : 7.2
  return width
}

/** Size of the card for `previews`: as tall as its rows, as wide as its longest row within bounds. */
export function trayPreviewSize(previews) {
  const longest = Math.max(0, ...previews.map(item => 12 + 14 + 8 + textWidth(String(item.count)) + 8 + textWidth(rowText(item)) + 12))
  return {width: Math.round(Math.min(MAX_WIDTH, Math.max(MIN_WIDTH, longest))), height: PADDING * 2 + previews.length * ROW}
}

/** Where the card goes: under the icon, left edges aligned like a menu, kept inside the display's work area. */
export function trayPreviewPosition(bounds, workArea, size) {
  const {width, height} = size
  const x = Math.round(Math.min(Math.max(bounds.x, workArea.x + 4), workArea.x + workArea.width - width - 4))
  const below = bounds.y + bounds.height + 2
  const y = below + height <= workArea.y + workArea.height ? below : Math.max(workArea.y, bounds.y - height - 2)
  return {x, y: Math.round(y), width, height}
}

const escape = text => String(text).replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'})[c])
const BUBBLE = '<svg width="14" height="14" viewBox="0 0 16 16" aria-hidden="true"><path fill="currentColor" d="M8 1.5c3.87 0 7 2.6 7 5.8s-3.13 5.8-7 5.8c-.7 0-1.37-.08-2-.24L2.6 14.4c-.4.17-.82-.2-.7-.62l.66-2.2C1.6 10.5 1 9.0 1 7.3 1 4.1 4.13 1.5 8 1.5z"/><rect x="5" y="5.6" width="6" height="1.3" rx=".65" fill="var(--card)"/><rect x="5" y="8" width="4" height="1.3" rx=".65" fill="var(--card)"/></svg>'

/** The card itself: a menu-like list of unread conversations, a static page with no script, every value escaped. */
export function trayPreviewHtml(previews, {language = 'zh'} = {}) {
  const rows = previews.map(item => `<li>${BUBBLE}<b>${escape(item.count)}</b><span>${escape(rowText(item))}</span></li>`).join('')
  return `<!doctype html><html lang="${language === 'en' ? 'en' : 'zh'}"><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'"><style>
:root{color-scheme:light dark;--ink:#1b2027;--card:#f6f6f6}
@media(prefers-color-scheme:dark){:root{--ink:#e6e9ee;--card:#2c2c2e}}
*{box-sizing:border-box;margin:0;padding:0}html,body{height:100%;overflow:hidden;cursor:default;user-select:none}html{background:transparent}
body{font:13px/1 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;color:var(--ink);background:var(--card);border-radius:7px;padding:${PADDING}px 0}
ul{list-style:none}li{display:flex;align-items:center;gap:8px;height:${ROW}px;padding:0 12px;white-space:nowrap}
svg{flex:none}b{flex:none;font-weight:500;font-variant-numeric:tabular-nums}span{min-width:0;overflow:hidden;text-overflow:ellipsis}
</style></head><body><ul>${rows}</ul></body></html>`
}

/**
 * macOS only: Tray emits mouse-enter / mouse-leave there, so a hover shows a small card of the latest unread
 * conversations under the icon, one menu-like row each (count, title, last line). The card never takes focus or the mouse; the click still goes to the tray.
 */
export function createTrayPreview({BrowserWindow, screen, tray, language}) {
  let window = null, previews = [], count = 0, shown = ''
  const ensure = () => {
    if (window && !window.isDestroyed()) return window
    window = new BrowserWindow({
      width: MIN_WIDTH, height: ROW, show: false, frame: false, transparent: true, resizable: false, movable: false,
      minimizable: false, maximizable: false, fullscreenable: false, focusable: false, skipTaskbar: true, alwaysOnTop: true,
      hasShadow: true, roundedCorners: true, vibrancy: 'menu', visualEffectState: 'active',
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
    win.setBounds(trayPreviewPosition(bounds, area, trayPreviewSize(previews)))
    const html = trayPreviewHtml(previews, {language: language()})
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
