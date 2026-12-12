// Derived from Mika (https://github.com/wangzan101/Mika, Apache-2.0, commit a40f6a98),
// Copyright 2026 wangzan101. Modified by NearSide: one in-window tab on Flutter channels, no virtual display,
// DevTools, identity changes or tab pool; popups reuse the tab; dialogs, choosers and permissions refused.
package com.nova.nova_mobile

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.net.http.SslError
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.HttpAuthHandler
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.webkit.ProfileStore
import androidx.webkit.ScriptHandler
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import com.nova.nova_mobile.BrowserWebContract as C

/**
 * The agent browser (docs/browser-tools.md): one WebView on real websites with the
 * user's own sign-ins. No JavascriptInterface; the page script is reached only via
 * evaluateJavascript with a per-open secret. All WebView calls run on the main thread.
 */
@SuppressLint("SetJavaScriptEnabled")
internal class BrowserWebHost private constructor(private val activity: Activity, engine: FlutterEngine) {
    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, C.CHANNEL)
    private val frameChannel = EventChannel(engine.dartExecutor.binaryMessenger, C.FRAMES)
    private val encoder: ExecutorService = Executors.newSingleThreadExecutor()
    private val profiles = WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)
    private val prefs = activity.getSharedPreferences("nova_browser_sites", Context.MODE_PRIVATE)

    private var web: AgentWebView? = null
    private var source: String? = null
    private var name = ""
    private var secret = ""
    private var documentStart = false
    private var scriptHandler: ScriptHandler? = null
    private var gone = false
    private var disposed = false
    private var foreground = false
    private var takeover = false
    private var container: FrameLayout? = null
    private var sink: EventChannel.EventSink? = null
    private var capturing = false
    private var inputBusy = false
    private var inputRun = 0
    @Volatile private var loopback = false

    private class Pending(val token: Int, val reply: MethodChannel.Result) {
        var armed = false
        var progressed = false
    }
    private var pending: Pending? = null
    private var token = 0
    private var mainStatus: Int? = null
    private var mainError: String? = null

    init {
        channel.setMethodCallHandler { call, reply ->
            check(Looper.myLooper() == Looper.getMainLooper())
            if (disposed) reply.error(C.NOT_OPEN, null, null)
            else try { handle(call.method, call.arguments as? Map<*, *>, reply) }
            catch (_: Exception) { reply.error(C.SCRIPT_ERROR, "host_failure", null) }
        }
        frameChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { sink = events; scheduleFrame() }
            override fun onCancel(arguments: Any?) { sink = null }
        })
    }

    private fun MethodChannel.Result.fail(code: String, detail: String? = null) = error(code, detail, null)

    private fun handle(method: String, args: Map<*, *>?, reply: MethodChannel.Result) {
        when (method) {
            "open" -> {
                val script = C.script(args?.get("page_script")) ?: return reply.fail(C.INVALID_ARGUMENT)
                // Injected any later, the script would capture entry points the page may already have replaced.
                if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return reply.fail("unsupported")
                // Without its own profile the browser would share cookies and storage with the app's other WebViews.
                if (!profiles) return reply.fail("unsupported")
                loopback = args?.get("allow_loopback") == true
                open(script)
                reply.success(null)
            }
            "close" -> { close(); reply.success(null) }
            // No profile means the browser never opened here: there is nothing of its own to list or clear.
            "sites" -> if (profiles) sites(reply) else reply.success(emptyList<String>())
            "clear_site" -> {
                val (valid, host) = C.clearHost(args)
                if (!valid) return reply.fail(C.INVALID_ARGUMENT)
                if (profiles) clear(host, reply) else reply.success(null)
            }
            "cancel_input" -> { cancelInput(); reply.success(null) }
            "set_takeover" -> {
                val active = args?.get("active") as? Boolean ?: return reply.fail(C.INVALID_ARGUMENT)
                if (source == null) return reply.fail(C.NOT_OPEN)
                takeover = active
                if (active) cancelInput()
                place()
                scheduleFrame()
                reply.success(null)
            }
            "navigate" -> {
                val url = C.url(args?.get("url"), loopback) ?: return reply.fail(C.INVALID_ARGUMENT)
                if (source == null) return reply.fail(C.NOT_OPEN)
                if (pending != null) return reply.fail(C.BUSY)
                // A dead renderer leaves an unusable WebView: the next navigation gets a fresh one.
                if (gone || web == null) recreate()
                val view = web ?: return reply.fail(C.RENDERER_GONE)
                begin(reply)
                view.loadUrl(url)
            }
            "back", "state", "page", "tap", "insert_text", "key", "scroll" -> {
                if (source == null) return reply.fail(C.NOT_OPEN)
                val view = web
                if (gone || view == null) return reply.fail(C.RENDERER_GONE)
                act(method, args, view, reply)
            }
            else -> reply.notImplemented()
        }
    }

    private fun act(method: String, args: Map<*, *>?, view: AgentWebView, reply: MethodChannel.Result) {
        when (method) {
            "back" -> {
                if (pending != null) return reply.fail(C.BUSY)
                if (!view.canGoBack()) return reply.success(result(false, "no_history", view))
                begin(reply)
                view.goBack()
            }
            "state" -> reply.success(mapOf(
                "url" to (view.url ?: ""), "title" to (view.title ?: ""),
                "loading" to (view.progress < 100), "can_go_back" to view.canGoBack()))
            "page" -> {
                val function = C.function(args?.get("function")) ?: return reply.fail(C.INVALID_ARGUMENT)
                val json = C.argsJson(args?.get("args_json")) ?: return reply.fail(C.INVALID_ARGUMENT)
                page(view, function, json, reply)
            }
            "tap" -> {
                val x = C.number(args?.get("x")) ?: return reply.fail(C.INVALID_ARGUMENT)
                val y = C.number(args?.get("y")) ?: return reply.fail(C.INVALID_ARGUMENT)
                if (inputBusy) return reply.fail(C.BUSY)
                tap(view, x, y, reply)
            }
            "insert_text" -> {
                val text = C.text(args?.get("text")) ?: return reply.fail(C.INVALID_ARGUMENT)
                commit(view, text, reply, retry = true)
            }
            "key" -> {
                val name = C.key(args?.get("name")) ?: return reply.fail(C.INVALID_ARGUMENT)
                val code = when (name) { "enter" -> KeyEvent.KEYCODE_ENTER; "backspace" -> KeyEvent.KEYCODE_DEL; else -> KeyEvent.KEYCODE_TAB }
                focus(view)
                val down = SystemClock.uptimeMillis()
                view.dispatchKeyEvent(keyEvent(down, down, KeyEvent.ACTION_DOWN, code))
                view.dispatchKeyEvent(keyEvent(down, SystemClock.uptimeMillis(), KeyEvent.ACTION_UP, code))
                reply.success(null)
            }
            else -> {
                val x = C.number(args?.get("x")) ?: return reply.fail(C.INVALID_ARGUMENT)
                val y = C.number(args?.get("y")) ?: return reply.fail(C.INVALID_ARGUMENT)
                val dx = C.number(args?.get("dx")) ?: return reply.fail(C.INVALID_ARGUMENT)
                val dy = C.number(args?.get("dy")) ?: return reply.fail(C.INVALID_ARGUMENT)
                if (inputBusy) return reply.fail(C.BUSY)
                swipe(view, x, y, dx, dy, reply)
            }
        }
    }

    // ---- WebView lifecycle

    private fun open(script: String) {
        if (web == null) recreate()
        if (source != script) {
            source = script
            install()
        }
        place()
        scheduleFrame()
    }

    private fun recreate() {
        destroyView()
        gone = false
        web = createView()
        if (source != null) install()
        place()
    }

    private fun install() {
        val view = web ?: return
        val script = source ?: return
        name = C.newBridgeName(UUID.randomUUID().toString())
        secret = UUID.randomUUID().toString()
        val boot = C.bootstrap(script, name, secret)
        scriptHandler?.remove()
        scriptHandler = null
        documentStart = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
        if (documentStart) scriptHandler = WebViewCompat.addDocumentStartJavaScript(view, boot, setOf("*"))
        // The current document predates the script.
        view.evaluateJavascript(boot, null)
    }

    private fun bootstrap() = source?.let { C.bootstrap(it, name, secret) }

    private fun close() {
        finishPending("closed")
        destroyView()
        source = null
        takeover = false
        gone = false
    }

    private fun destroyView() {
        val view = web ?: return
        web = null
        scriptHandler = null
        cancelInput()
        capturing = false
        (view.parent as? ViewGroup)?.removeView(view)
        runCatching { view.stopLoading() }
        view.webChromeClient = null
        view.webViewClient = WebViewClient()
        runCatching { view.destroy() }
    }

    fun resume() {
        if (disposed) return
        foreground = true
        web?.onResume()
        place()
        scheduleFrame()
    }

    fun pause() {
        foreground = false
        cancelInput()
        web?.onPause()
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        close()
        container = null
        if (current === this) {
            current = null
            channel.setMethodCallHandler(null)
            frameChannel.setStreamHandler(null)
        }
        sink = null
        main.removeCallbacksAndMessages(null)
        encoder.shutdown()
    }

    // ---- Surfaces

    /**
     * Hidden surface: the WebView is the first (bottom) child of the activity's content
     * frame, at window size, under the FlutterView. Flutter's SurfaceView/opaque surface
     * covers it and the FlutterView receives every touch, so the user can neither see nor
     * touch it. It is not alpha 0: an alpha-0 view is skipped by the renderer, which can
     * stall WebView compositing and requestAnimationFrame. Being attached and VISIBLE keeps
     * timers and lazy loading running. Frames are a software draw of the view itself
     * (PixelCopy would capture Flutter's surface on top instead).
     */
    private fun place() {
        val view = web ?: return
        val holder = container
        if (takeover && holder != null && holder.isAttachedToWindow) {
            if (view.parent !== holder) {
                (view.parent as? ViewGroup)?.removeView(view)
                holder.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            }
            view.imeBlocked = false
            view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
            return
        }
        val content = activity.findViewById<ViewGroup>(android.R.id.content) ?: return
        if (view.parent !== content) {
            (view.parent as? ViewGroup)?.removeView(view)
            content.addView(view, 0, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        } else if (content.indexOfChild(view) != 0) {
            content.removeView(view)
            content.addView(view, 0, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        }
        view.imeBlocked = true
        view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }

    /** Either order works: a container that attaches while takeover is on adopts the WebView. */
    private fun containerAttached(holder: FrameLayout) { container = holder; place() }

    private fun containerDetached(holder: FrameLayout) {
        if (container !== holder) return
        if (web?.parent === holder) { container = null; place() }
    }

    private fun containerDisposed(holder: FrameLayout) {
        if (container === holder) container = null
        if (web?.parent === holder) place()
    }

    // ---- WebView

    // Only reached with MULTI_PROFILE: open refuses without it.
    private fun profileCookies(): CookieManager = ProfileStore.getInstance().getOrCreateProfile(C.PROFILE).cookieManager

    private fun profileStorage(): WebStorage = ProfileStore.getInstance().getOrCreateProfile(C.PROFILE).webStorage

    @Suppress("DEPRECATION")
    private fun createView(): AgentWebView {
        val view = AgentWebView(activity)
        // The profile must be set before the WebView is used for anything else.
        ProfileStore.getInstance().getOrCreateProfile(C.PROFILE)
        WebViewCompat.setProfile(view, C.PROFILE)
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            allowFileAccessFromFileURLs = false
            allowUniversalAccessFromFileURLs = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            if (Build.VERSION.SDK_INT >= 26) safeBrowsingEnabled = true
            saveFormData = false
            setGeolocationEnabled(false)
            mediaPlaybackRequiresUserGesture = true
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = false
        }
        profileCookies().setAcceptThirdPartyCookies(view, false)
        view.isFocusable = true
        view.isFocusableInTouchMode = true
        if (Build.VERSION.SDK_INT >= 26) {
            view.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            view.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_IMPORTANT, false)
        }
        view.setDownloadListener { _, _, _, _, _ -> if (pending != null) { mainError = "download_cancelled"; finishPending("download_cancelled") } }
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(v: WebView, request: WebResourceRequest): Boolean {
                val url = request.url?.toString()
                return if (request.isForMainFrame) !C.topLevelAllowed(url, loopback) else !C.subframeAllowed(url, loopback)
            }

            @Deprecated("Deprecated in Java")
            override fun shouldOverrideUrlLoading(v: WebView, url: String?): Boolean = !C.topLevelAllowed(url, loopback)

            // Every request, including ones no navigation callback sees (loadUrl, subresources):
            // nothing is fetched from this device or the local network. Runs off the main thread.
            override fun shouldInterceptRequest(v: WebView, request: WebResourceRequest): WebResourceResponse? {
                val url = request.url ?: return null
                val scheme = url.scheme?.lowercase()
                if ((scheme != "http" && scheme != "https") || !C.localHost(url.host, loopback)) return null
                return WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), ByteArrayInputStream(ByteArray(0)))
            }

            // Called when the main frame commits: from here on callbacks belong to the new document.
            override fun onPageStarted(v: WebView, url: String?, favicon: Bitmap?) {
                if (v !== web) return
                pending?.let { waiting ->
                    // A committed page is usable while late resources still load; some pages never finish.
                    if (!waiting.armed) main.postDelayed({ if (pending === waiting) finishPending(null) }, C.committedWaitMillis)
                    waiting.armed = true
                }
                mainStatus = null
                mainError = null
                if (!documentStart) bootstrap()?.let { v.evaluateJavascript(it, null) }
            }

            override fun doUpdateVisitedHistory(v: WebView, url: String?, isReload: Boolean) {
                if (v === web) remember(C.host(url))
            }

            override fun onPageFinished(v: WebView, url: String?) {
                if (v !== web) return
                if (!documentStart) bootstrap()?.let { v.evaluateJavascript(it, null) }
                val waiting = pending ?: return
                if (!waiting.armed) return
                if (mainError != null || mainStatus != null) { finishPending(mainError); return }
                // WebView reports only HTTP errors; read a success status from the navigation entry.
                val token = waiting.token
                var answered = false
                val fallback = Runnable { if (!answered && pending?.token == token) { answered = true; finishPending(null) } }
                main.postDelayed(fallback, 500)
                v.evaluateJavascript("(function(){var e=performance.getEntriesByType('navigation')[0];return e&&e.responseStatus||0;})()") { raw ->
                    if (answered || pending?.token != token) return@evaluateJavascript
                    answered = true
                    main.removeCallbacks(fallback)
                    raw?.toIntOrNull()?.takeIf { it in 100..599 }?.let { mainStatus = it }
                    finishPending(null)
                }
            }

            override fun onReceivedError(v: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (v === web && request.isForMainFrame) mainError = C.loadError(error.errorCode)
            }

            override fun onReceivedHttpError(v: WebView, request: WebResourceRequest, response: WebResourceResponse) {
                if (v === web && request.isForMainFrame) mainStatus = response.statusCode
            }

            override fun onReceivedSslError(v: WebView, handler: SslErrorHandler, error: SslError) {
                handler.cancel()
                if (v === web && error.url == v.url) mainError = "tls_error"
            }

            override fun onReceivedHttpAuthRequest(v: WebView, handler: HttpAuthHandler, host: String?, realm: String?) { handler.cancel() }

            override fun onRenderProcessGone(v: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (v === web) {
                    gone = true
                    destroyView()
                    pending?.let { pending = null; it.reply.fail(C.RENDERER_GONE) }
                } else {
                    (v.parent as? ViewGroup)?.removeView(v)
                    runCatching { v.destroy() }
                }
                return true
            }
        }
        view.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(v: WebView, newProgress: Int) {
                if (v === web && newProgress < 100) pending?.progressed = true
            }

            // Popups load in this view on a user gesture; otherwise they are refused.
            override fun onCreateWindow(v: WebView, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message?): Boolean {
                if (!isUserGesture || resultMsg == null) return false
                val transport = resultMsg.obj as? WebView.WebViewTransport ?: return false
                val probe = WebView(activity)
                WebViewCompat.setProfile(probe, C.PROFILE)
                probe.settings.javaScriptEnabled = false
                var adopted = false
                fun adopt(url: String?) {
                    if (adopted) return
                    adopted = true
                    if (C.topLevelAllowed(url, loopback)) web?.loadUrl(url!!)
                    main.post { runCatching { probe.stopLoading(); probe.destroy() } }
                }
                probe.webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(p: WebView, request: WebResourceRequest): Boolean { adopt(request.url?.toString()); return true }
                    override fun onPageStarted(p: WebView, url: String?, favicon: Bitmap?) { if (url != null && url != "about:blank") adopt(url) }
                }
                main.postDelayed({ if (!adopted) { adopted = true; runCatching { probe.destroy() } } }, 5000)
                transport.webView = probe
                resultMsg.sendToTarget()
                return true
            }

            override fun onJsAlert(v: WebView, url: String?, message: String?, result: JsResult): Boolean { result.cancel(); return true }
            override fun onJsConfirm(v: WebView, url: String?, message: String?, result: JsResult): Boolean { result.cancel(); return true }
            override fun onJsPrompt(v: WebView, url: String?, message: String?, defaultValue: String?, result: JsPromptResult): Boolean { result.cancel(); return true }
            override fun onJsBeforeUnload(v: WebView, url: String?, message: String?, result: JsResult): Boolean { result.cancel(); return true }
            override fun onPermissionRequest(request: PermissionRequest) { request.deny() }
            override fun onGeolocationPermissionsShowPrompt(origin: String?, callback: GeolocationPermissions.Callback?) { callback?.invoke(origin, false, false) }
            override fun onShowFileChooser(v: WebView, callback: ValueCallback<Array<Uri>>, params: FileChooserParams): Boolean {
                callback.onReceiveValue(null); return true
            }
        }
        return view
    }

    // ---- Navigation

    private fun begin(reply: MethodChannel.Result) {
        val current = Pending(++token, reply)
        pending = current
        mainStatus = null
        mainError = null
        // A load left running would report its late callbacks against the next navigation.
        main.postDelayed({ if (pending === current) { finishPending("timeout"); runCatching { web?.stopLoading() } } }, C.navigationTimeoutMillis)
        // Same-document navigations (fragments, pushState entries) never start a page load.
        main.postDelayed({
            if (pending === current && !current.armed && !current.progressed && (web?.progress ?: 100) >= 100) finishPending(null)
        }, 1000)
    }

    private fun result(loaded: Boolean, error: String?, view: WebView? = web): Map<String, Any?> {
        val value = mutableMapOf<String, Any?>("url" to (view?.url ?: ""), "title" to (view?.title ?: ""), "loaded" to loaded)
        mainStatus?.let { value["http_status"] = it }
        error?.let { value["error"] = it }
        if (loaded && (view?.progress ?: 100) < 100) value["loading"] = true
        return value
    }

    private fun finishPending(error: String?) {
        val done = pending ?: return
        pending = null
        done.reply.success(result(error == null, error))
    }

    // ---- Page script

    private fun page(view: WebView, function: String, json: String, reply: MethodChannel.Result, retried: Boolean = false) {
        var answered = false
        val timeout = Runnable { if (!answered) { answered = true; reply.fail(C.SCRIPT_TIMEOUT) } }
        main.postDelayed(timeout, C.pageTimeoutMillis)
        view.evaluateJavascript(C.call(name, secret, function, json)) { raw ->
            if (answered) return@evaluateJavascript
            answered = true
            main.removeCallbacks(timeout)
            if (gone || web !== view) return@evaluateJavascript reply.fail(C.RENDERER_GONE)
            val outcome = C.decode(raw)
            // Without document-start injection a fresh document may not hold the bridge yet.
            if (outcome.code == C.SCRIPT_UNAVAILABLE && !documentStart && !retried) {
                bootstrap()?.let { view.evaluateJavascript(it, null) }
                return@evaluateJavascript page(view, function, json, reply, retried = true)
            }
            if (outcome.code != null) reply.fail(outcome.code) else reply.success(outcome.json)
        }
    }

    // ---- Native input (adapted from Mika WebInput)

    @Suppress("DEPRECATION")
    private fun cssScale(view: WebView): Float = view.scale.takeIf { it > 0f } ?: view.resources.displayMetrics.density

    private fun touch(view: View, down: Long, action: Int, x: Float, y: Float) {
        // Tool type finger: pages see pointerType "touch" as from a real finger.
        val props = MotionEvent.PointerProperties().apply { id = 0; toolType = MotionEvent.TOOL_TYPE_FINGER }
        val coords = MotionEvent.PointerCoords().apply { this.x = x; this.y = y; pressure = 1f; size = 1f }
        val event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, 1, arrayOf(props), arrayOf(coords), 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0)
        try { view.dispatchTouchEvent(event) } finally { event.recycle() }
    }

    private fun clampX(view: View, x: Float) = x.coerceIn(0f, maxOf(0f, view.width - 1f))
    private fun clampY(view: View, y: Float) = y.coerceIn(0f, maxOf(0f, view.height - 1f))

    private fun tap(view: AgentWebView, x: Double, y: Double, reply: MethodChannel.Result) {
        val scale = cssScale(view)
        val px = clampX(view, (x * scale).toFloat())
        val py = clampY(view, (y * scale).toFloat())
        focus(view)
        inputBusy = true
        val run = ++inputRun
        val down = SystemClock.uptimeMillis()
        touch(view, down, MotionEvent.ACTION_DOWN, px, py)
        gesture = Gesture(view, down, px, py, reply)
        main.postDelayed({
            if (run != inputRun) return@postDelayed
            gesture = null
            inputBusy = false
            if (web !== view) return@postDelayed reply.fail(C.RENDERER_GONE)
            touch(view, down, MotionEvent.ACTION_UP, px, py)
            hideKeyboard(view)
            reply.success(null)
        }, 75)
    }

    private fun swipe(view: AgentWebView, x: Double, y: Double, dx: Double, dy: Double, reply: MethodChannel.Result) {
        val scale = cssScale(view)
        val x1 = clampX(view, (x * scale).toFloat()).coerceAtLeast(1f)
        val y1 = clampY(view, (y * scale).toFloat()).coerceAtLeast(1f)
        val (x2, y2) = C.swipeEnd(x1, y1, (dx * scale).toFloat(), (dy * scale).toFloat(), view.width, view.height)
        inputBusy = true
        val run = ++inputRun
        val down = SystemClock.uptimeMillis()
        touch(view, down, MotionEvent.ACTION_DOWN, x1, y1)
        gesture = Gesture(view, down, x1, y1, reply)
        val steps = 10
        for (i in 1..steps) {
            val f = i.toFloat() / steps
            main.postDelayed({ if (run == inputRun && web === view) touch(view, down, MotionEvent.ACTION_MOVE, x1 + (x2 - x1) * f, y1 + (y2 - y1) * f) }, 20L * i)
        }
        // Hold at the end before lifting so the gesture ends without a fling.
        main.postDelayed({ if (run == inputRun && web === view) touch(view, down, MotionEvent.ACTION_MOVE, x2, y2) }, 20L * steps + 60)
        main.postDelayed({
            if (run != inputRun) return@postDelayed
            gesture = null
            inputBusy = false
            if (web !== view) return@postDelayed reply.fail(C.RENDERER_GONE)
            touch(view, down, MotionEvent.ACTION_UP, x2, y2)
            reply.success(null)
        }, 20L * steps + 120)
    }

    private class Gesture(val view: AgentWebView, val down: Long, val x: Float, val y: Float, val reply: MethodChannel.Result)
    private var gesture: Gesture? = null

    /** Ends a gesture in flight without completing it and drops every input step still queued. */
    private fun cancelInput() {
        inputRun++
        inputBusy = false
        val open = gesture ?: return
        gesture = null
        if (web === open.view) touch(open.view, open.down, MotionEvent.ACTION_CANCEL, open.x, open.y)
        open.reply.fail("cancelled")
    }

    private fun focus(view: AgentWebView) { if (!view.hasFocus()) view.requestFocus() }

    // The hidden WebView must never raise the system keyboard over the app.
    private fun hideKeyboard(view: AgentWebView) {
        if (!view.imeBlocked) return
        (activity.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager)?.hideSoftInputFromWindow(view.windowToken, 0)
    }

    private fun commit(view: AgentWebView, text: String, reply: MethodChannel.Result, retry: Boolean) {
        focus(view)
        val connection = view.agentConnection()
        if (connection == null) {
            // Page focus reaches the IME adapter asynchronously after the view gains focus.
            val run = inputRun
            if (retry) main.postDelayed({
                if (run != inputRun) reply.fail("cancelled")
                else if (web === view) commit(view, text, reply, false) else reply.fail(C.RENDERER_GONE)
            }, 150)
            else reply.fail(C.SCRIPT_ERROR, "no_editable_focus")
            return
        }
        val run = {
            val ok = runCatching { connection.commitText(text, 1) }.getOrDefault(false)
            main.post { hideKeyboard(view); if (ok) reply.success(null) else reply.fail(C.SCRIPT_ERROR, "commit_failed") }
        }
        // Chromium's input connection runs on its own thread when it has one.
        val handler = connection.handler
        if (handler == null || handler.looper == Looper.getMainLooper()) run() else handler.post { run() }
    }

    private fun keyEvent(down: Long, at: Long, action: Int, code: Int) =
        KeyEvent(down, at, action, code, 0, 0, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD)

    // ---- Sites

    private fun remember(host: String?) {
        if (host == null) return
        val hosts = prefs.getStringSet("hosts", emptySet()).orEmpty()
        if (host in hosts || hosts.size >= 1000) return
        prefs.edit().putStringSet("hosts", hosts + host).apply()
    }

    private fun sites(reply: MethodChannel.Result) {
        val stored = prefs.getStringSet("hosts", emptySet()).orEmpty()
        profileStorage().getOrigins { origins ->
            val hosts = (origins as? Map<*, *>).orEmpty().keys.mapNotNull { C.host(it as? String) }
            reply.success((stored + hosts).toSortedSet().toList())
        }
    }

    private fun clear(host: String?, reply: MethodChannel.Result) {
        val cookies = profileCookies()
        val storage = profileStorage()
        if (host == null) {
            storage.deleteAllData()
            prefs.edit().remove("hosts").apply()
            cookies.removeAllCookies { cookies.flush(); reply.success(null) }
            return
        }
        storage.getOrigins { origins ->
            (origins as? Map<*, *>).orEmpty().keys.forEach { origin ->
                if (C.hostMatches(C.host(origin as? String), host)) storage.deleteOrigin(origin as String)
            }
            // CookieManager cannot enumerate cookies: expire every name visible to the host
            // and its parent domain at path "/". Cookies on other paths or sibling subdomains stay.
            val domains = C.cookieDomains(host)
            for (domain in domains) for (secure in listOf(true, false)) {
                val url = (if (secure) "https://" else "http://") + domain + "/"
                for (name in C.cookieNames(cookies.getCookie(url))) {
                    for (cookie in C.expiredCookies(name, domains, secure)) cookies.setCookie(url, cookie)
                }
            }
            cookies.flush()
            val stored = prefs.getStringSet("hosts", emptySet()).orEmpty()
            prefs.edit().putStringSet("hosts", stored.filterNot { C.hostMatches(it, host) }.toSet()).apply()
            reply.success(null)
        }
    }

    // ---- Frames

    private val frameTick = Runnable { captureFrame() }

    private fun scheduleFrame() {
        main.removeCallbacks(frameTick)
        if (sink != null && web != null && !disposed) main.postDelayed(frameTick, C.frameIntervalMillis)
    }

    private fun captureFrame() {
        val view = web
        if (sink == null || view == null || disposed) return
        scheduleFrame()
        if (!foreground || takeover || gone || capturing || view.width <= 1 || view.height <= 1) return
        val scale = C.frameScale(view.width, view.height)
        val width = maxOf(1, (view.width * scale).toInt())
        val height = maxOf(1, (view.height * scale).toInt())
        val bitmap = try { Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888) } catch (_: OutOfMemoryError) { return }
        try {
            // A software draw of the view itself; View.draw does not apply the scroll offset.
            val canvas = Canvas(bitmap)
            canvas.scale(scale, scale)
            canvas.translate(-view.scrollX.toFloat(), -view.scrollY.toFloat())
            view.draw(canvas)
        } catch (_: Exception) { bitmap.recycle(); return }
        capturing = true
        encoder.execute {
            val bytes = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.JPEG, C.jpegQuality, it) }.toByteArray()
            bitmap.recycle()
            main.post {
                capturing = false
                if (!takeover && !disposed && foreground) sink?.success(mapOf("jpeg" to bytes, "width" to width, "height" to height))
            }
        }
    }

    // ---- Platform view

    private fun makeContainer(context: Context): FrameLayout = object : FrameLayout(context) {
        override fun onAttachedToWindow() { super.onAttachedToWindow(); if (current === this@BrowserWebHost) containerAttached(this) }
        override fun onDetachedFromWindow() { super.onDetachedFromWindow(); containerDetached(this) }
    }

    private class Factory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
            val host = current
            val holder = host?.makeContainer(context) ?: FrameLayout(context)
            return object : PlatformView {
                override fun getView(): View = holder
                override fun dispose() { host?.containerDisposed(holder) }
            }
        }
    }

    /** Hides the system IME from the agent surface; [agentConnection] is the agent's own path. */
    private class AgentWebView(context: Context) : WebView(context) {
        var imeBlocked = true
        override fun onCheckIsTextEditor(): Boolean = !imeBlocked && super.onCheckIsTextEditor()
        override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? =
            if (imeBlocked) null else super.onCreateInputConnection(outAttrs)
        fun agentConnection(): InputConnection? = super.onCreateInputConnection(EditorInfo())
    }

    companion object {
        // The engine outlives activities; the one platform-view factory serves the current host.
        private var current: BrowserWebHost? = null
        private var factoryEngine: FlutterEngine? = null

        fun install(activity: Activity, engine: FlutterEngine): BrowserWebHost {
            current?.dispose()
            val host = BrowserWebHost(activity, engine)
            current = host
            if (factoryEngine !== engine) {
                engine.platformViewsController.registry.registerViewFactory(C.VIEW, Factory())
                factoryEngine = engine
            }
            return host
        }
    }
}
