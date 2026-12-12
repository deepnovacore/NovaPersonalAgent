import { BrowserWindow, nativeImage, session } from 'electron'

// Pages NearSide made are untrusted here: they run sandboxed, offline and unseen, only to be photographed once.
const PAGE = 'nova-thumbnail://page/'
const POLICY = "sandbox allow-scripts; default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:"
const VIEW = { width: 1200, height: 750 }, WIDTH = 480, TIMEOUT_MS = 10_000, SETTLE_MS = 400
const MAX_BASE64 = 6 * 1024 * 1024, CACHED = 120

let pages, html = '', queue = Promise.resolve()
const cache = new Map()

async function thumbnailSession() {
  if (pages) return pages
  const pending = session.fromPartition('nova-artifact-thumbnail', { cache: false })
  pending.protocol.handle('nova-thumbnail', () => new Response(html, { headers: { 'content-type': 'text/html; charset=utf-8', 'content-security-policy': POLICY } }))
  pending.webRequest.onBeforeRequest((details, callback) => callback({ cancel: details.url !== PAGE && !/^(?:data|blob):/.test(details.url) }))
  // Nothing listens there: WebRTC and DNS have no way around a proxy that never answers.
  await pending.setProxy({ proxyRules: 'http://127.0.0.1:9', proxyBypassRules: '<-loopback>' })
  pending.setPermissionCheckHandler(() => false)
  pending.setPermissionRequestHandler((_contents, _permission, callback) => callback(false))
  pending.on('will-download', event => event.preventDefault())
  return pages = pending
}

async function photograph(source) {
  html = source
  const offline = await thumbnailSession()
  const window = new BrowserWindow({
    show: false, ...VIEW, backgroundColor: '#ffffff', skipTaskbar: true, focusable: false,
    webPreferences: { session: offline, offscreen: true, sandbox: true, contextIsolation: true, nodeIntegration: false, webviewTag: false, disableDialogs: true, spellcheck: false, backgroundThrottling: false },
  })
  let timer
  try {
    const contents = window.webContents
    contents.setAudioMuted(true)
    contents.setWebRTCIPHandlingPolicy('disable_non_proxied_udp')
    contents.setWindowOpenHandler(() => ({ action: 'deny' }))
    contents.on('will-navigate', event => event.preventDefault())
    const taken = (async () => {
      // A page that tries to leave aborts its own load report; what it already drew is still worth showing.
      await contents.loadURL(PAGE).catch(error => { if (error.code !== 'ERR_ABORTED') throw error })
      await new Promise(resolve => setTimeout(resolve, SETTLE_MS))
      return contents.capturePage()
    })()
    const image = await Promise.race([taken, new Promise((_resolve, reject) => { timer = setTimeout(() => reject(new Error('thumbnail timed out')), TIMEOUT_MS) })])
    if (image.isEmpty()) throw new Error('thumbnail is empty')
    return 'data:image/jpeg;base64,' + image.resize({ width: WIDTH, quality: 'good' }).toJPEG(80).toString('base64')
  } finally {
    clearTimeout(timer)
    if (!window.isDestroyed()) window.destroy()
  }
}

/** One page at a time. Resolves to a data URL, or null when the caller should keep its icon. */
export function artifactThumbnail(preview) {
  const { key, kind, media_type: type, data_base64: data } = preview ?? {}
  if (typeof key !== 'string' || key.length > 200 || typeof data !== 'string' || data.length > MAX_BASE64) throw new Error('thumbnail request rejected')
  const known = cache.get(key)
  if (known) { cache.delete(key); cache.set(key, known); return known }
  if (kind !== 'html' && type !== 'image/png' && type !== 'image/jpeg') throw new Error('thumbnail request rejected')
  const bytes = Buffer.from(data, 'base64')
  const run = async () => {
    if (kind === 'html') return photograph(bytes.toString('utf8'))
    const image = nativeImage.createFromBuffer(bytes)
    if (image.isEmpty()) return null
    const { width, height } = image.getSize(), longer = Math.max(width, height), bound = WIDTH * 2
    return (longer > bound ? image.resize({ ...(width >= height ? { width: bound } : { height: bound }), quality: 'good' }) : image).toDataURL()
  }
  const result = queue.then(run).catch(() => { cache.delete(key); return null })
  queue = result
  cache.set(key, result)
  if (cache.size > CACHED) cache.delete(cache.keys().next().value)
  return result
}
