package com.nova.nova_mobile

import android.app.Activity
import android.app.Dialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import java.io.File
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.Gravity
import android.text.TextUtils
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.JsResult
import android.webkit.JsPromptResult
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.util.UUID
import org.json.JSONObject

/** Local HTML/JS only. This WebView never receives a native JavaScript bridge. */
internal class ArtifactWebHost(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "nova/artifacts/v1")
    private var foreground = false
    private var disposed = false
    private var probe: ArtifactPage? = null
    private var shot: ArtifactPage? = null
    private var retiring: ArtifactPage? = null
    private val afterShot = ArrayDeque<() -> Unit>()
    private var preview: Dialog? = null

    init {
        channel.setMethodCallHandler { call, reply ->
            // Flutter's default channel executor and all lifecycle hooks are UI-thread.
            check(Looper.myLooper() == Looper.getMainLooper())
            if (call.method == "shareFile") {
                try {
                    check(!disposed && foreground && !activity.isFinishing && !activity.isDestroyed)
                    val input = call.arguments as? Map<*, *> ?: error("invalid_document")
                    val name = input["name"] as? String ?: error("invalid_document")
                    val bytes = input["bytes"] as? ByteArray ?: error("invalid_document")
                    require(name.isNotEmpty() && name.length <= 200 && name != "." && name != ".." &&
                        name.none { it == '/' || it == '\\' || it.code < 32 || it.code == 127 } && bytes.size <= 25 * 1024 * 1024)
                    val root = File(activity.cacheDir, "nova-documents").apply { mkdirs() }
                    root.listFiles()?.filter { it.lastModified() < System.currentTimeMillis() - 86_400_000 }?.forEach { it.deleteRecursively() }
                    val folder = File(root, UUID.randomUUID().toString()).apply { check(mkdir()) }
                    val file = File(folder, name)
                    file.writeBytes(bytes)
                    val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.documents", file)
                    val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = mime
                        putExtra(Intent.EXTRA_STREAM, uri)
                        clipData = android.content.ClipData.newRawUri(name, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    val view = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, mime)
                        clipData = android.content.ClipData.newRawUri(name, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    try {
                        activity.startActivity(view)
                    } catch (_: ActivityNotFoundException) {
                        activity.startActivity(Intent.createChooser(send, name).apply {
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        })
                    }
                    reply.success(null)
                } catch (_: Exception) { reply.error("document_share_failed", null, null) }
                return@setMethodCallHandler
            }
            if (call.method != "open" && call.method != "inspect" && call.method != "snapshot") {
                reply.error("unsupported_artifact_command", null, null)
                return@setMethodCallHandler
            }
            val input = call.arguments as? Map<*, *>
            val html = input?.get("html") as? String
            if (disposed || !foreground || activity.isFinishing || activity.isDestroyed || !ArtifactWebContract.validHtml(html)) {
                reply.error("artifact_unavailable", null, null)
                return@setMethodCallHandler
            }
            fun usable() = !disposed && foreground && !activity.isFinishing && !activity.isDestroyed
            when (call.method) {
                "snapshot" -> snapshot(html!!, reply)
                "inspect" -> {
                    val script = input?.get("script") as? String
                    if (probe != null || !ArtifactWebContract.validScript(script)) {
                        reply.error("artifact_test_busy_or_invalid", null, null)
                        return@setMethodCallHandler
                    }
                    afterShot {
                        if (!usable()) reply.error("artifact_unavailable", null, null)
                        else if (probe != null) reply.error("artifact_test_busy_or_invalid", null, null)
                        else inspect(html!!, script!!, reply)
                    }
                }
                else -> afterShot {
                    if (!usable()) reply.error("artifact_unavailable", null, null)
                    else open(html!!, (input["title"] as? String ?: "作品").take(200), reply)
                }
            }
        }
    }

    fun resume() { if (!disposed) foreground = true }

    fun pause() {
        foreground = false
        probe?.finish(ArtifactWebContract.failure("preview_process_stopped"))
        shot?.finish(ArtifactWebContract.failure("artifact_snapshot_preempted"))
        preview?.dismiss()
        preview = null
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        pause()
        channel.setMethodCallHandler(null)
    }

    /** Runs [next] once no thumbnail owns the WebView renderer; one in progress is dropped. */
    private fun afterShot(next: () -> Unit) {
        if (shot == null && retiring == null) return next()
        afterShot.addLast(next)
        shot?.finish(ArtifactWebContract.failure("artifact_snapshot_preempted"))
    }

    private fun snapshot(html: String, reply: MethodChannel.Result) {
        if (probe != null || shot != null || retiring != null || preview != null) {
            reply.error("artifact_snapshot_busy", null, null)
            return
        }
        var page: ArtifactPage? = null
        try {
            val created = ArtifactPage(activity, html)
            page = created
            shot = created
            // A software canvas cannot read GPU-backed layers such as <canvas>.
            created.web.setLayerType(View.LAYER_TYPE_SOFTWARE, null)
            val density = activity.resources.displayMetrics.density
            attachHidden(created, (ArtifactWebContract.snapshotWidth * density).toInt(), (ArtifactWebContract.snapshotHeight * density).toInt())
            created.snapshot { value ->
                if (shot === created) shot = null
                val image = value["image"] as? ByteArray
                if (image != null) {
                    created.destroy()
                    reply.success(image)
                } else {
                    reply.error((value["errors"] as? List<*>)?.firstOrNull() as? String ?: "artifact_snapshot_failed", null, null)
                    // All WebViews share one renderer, so a page that is still
                    // busy would also stall the next inspection or preview.
                    retiring = created
                    created.terminate {
                        retiring = null
                        while (shot == null && afterShot.isNotEmpty()) afterShot.removeFirst()()
                    }
                }
            }
        } catch (_: Exception) {
            if (shot === page) shot = null
            page?.destroy()
            reply.error("artifact_snapshot_failed", null, null)
        }
    }

    // Attach behind Flutter to give DOM layout a real viewport without
    // exposing an invisible input/accessibility surface to the user.
    private fun attachHidden(page: ArtifactPage, width: Int, height: Int) {
        page.web.alpha = 0f
        page.web.isEnabled = false
        page.web.isFocusable = false
        page.web.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        activity.findViewById<ViewGroup>(android.R.id.content).addView(page.web, 0, ViewGroup.LayoutParams(width, height))
    }

    private fun inspect(html: String, script: String, reply: MethodChannel.Result) {
        var page: ArtifactPage? = null
        try {
            val created = ArtifactPage(activity, html)
            page = created
            probe = created
            attachHidden(created, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            created.inspect(script) { value ->
                if (probe === created) probe = null
                created.destroy()
                reply.success(value)
            }
        } catch (_: Exception) {
            if (probe === page) probe = null
            page?.destroy()
            reply.error("artifact_preview_failed", null, null)
        }
    }

    @Suppress("DEPRECATION")
    private fun open(html: String, title: String, reply: MethodChannel.Result) {
        var page: ArtifactPage? = null
        var dialog: Dialog? = null
        try {
            preview?.dismiss()
            val created = ArtifactPage(activity, html)
            page = created
            val shown = Dialog(activity, android.R.style.Theme_Material_Light_NoActionBar)
            dialog = shown
            val themed = shown.context
            val density = themed.resources.displayMetrics.density
            fun dp(value: Int) = (value * density + 0.5f).toInt()
            val column = LinearLayout(themed).apply {
                orientation = LinearLayout.VERTICAL
                setBackgroundColor(Color.WHITE)
            }
            column.setOnApplyWindowInsetsListener { view, insets ->
                if (Build.VERSION.SDK_INT >= 30) {
                    val safe = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                    view.setPadding(safe.left, safe.top, safe.right, safe.bottom)
                    WindowInsets.CONSUMED
                } else {
                    val cutout = if (Build.VERSION.SDK_INT >= 28) insets.displayCutout else null
                    view.setPadding(
                        maxOf(insets.systemWindowInsetLeft, cutout?.safeInsetLeft ?: 0),
                        maxOf(insets.systemWindowInsetTop, cutout?.safeInsetTop ?: 0),
                        maxOf(insets.systemWindowInsetRight, cutout?.safeInsetRight ?: 0),
                        maxOf(insets.systemWindowInsetBottom, cutout?.safeInsetBottom ?: 0)
                    )
                    insets.consumeSystemWindowInsets()
                }
            }
            val toolbar = LinearLayout(themed).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(8), 0, dp(8), 0)
                minimumHeight = dp(56)
            }
            fun action(label: String, click: () -> Unit) = Button(themed, null, android.R.attr.borderlessButtonStyle).apply {
                text = label
                isAllCaps = false
                textSize = 14f
                setTextColor(Color.rgb(35, 91, 65))
                minimumHeight = dp(48)
                setOnClickListener { click() }
            }
            toolbar.addView(action("关闭") { shown.dismiss() })
            toolbar.addView(TextView(themed).apply {
                text = title
                setSingleLine(true)
                ellipsize = TextUtils.TruncateAt.END
                textSize = 16f
                setTextColor(Color.BLACK)
                setPadding(dp(8), 0, dp(8), 0)
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            toolbar.addView(action("重新加载") { created.load() })
            column.addView(toolbar)
            column.addView(created.web, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
            shown.setContentView(column)
            shown.setOnDismissListener {
                if (preview === shown) preview = null
                created.destroy()
            }
            shown.show()
            shown.window?.apply {
                setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
                addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
                clearFlags(WindowManager.LayoutParams.FLAG_TRANSLUCENT_STATUS or WindowManager.LayoutParams.FLAG_TRANSLUCENT_NAVIGATION)
                statusBarColor = Color.WHITE
                navigationBarColor = Color.WHITE
                if (Build.VERSION.SDK_INT >= 30) {
                    setDecorFitsSystemWindows(false)
                    val appearance = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
                    insetsController?.setSystemBarsAppearance(appearance, appearance)
                } else {
                    decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                        View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                        View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or
                        (if (Build.VERSION.SDK_INT >= 26) View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR else 0)
                    // API24–25 cannot draw dark navigation icons on white.
                    if (Build.VERSION.SDK_INT < 26) navigationBarColor = Color.BLACK
                }
            }
            column.requestApplyInsets()
            preview = shown
            created.load()
            reply.success(mapOf("opened" to true))
        } catch (_: Exception) {
            dialog?.dismiss()
            page?.destroy()
            reply.error("artifact_preview_failed", null, null)
        }
    }
}

@Suppress("DEPRECATION")
private class ArtifactPage(activity: Activity, private val html: String) {
    val web = WebView(activity)
    private val readyToken = UUID.randomUUID().toString()
    private val documentUrl = "https://${UUID.randomUUID()}.invalid/index.html"
    private val documentBytes = ArtifactWebContract.document(html, readyToken).toByteArray(Charsets.UTF_8)
    private val handler = Handler(Looper.getMainLooper())
    private var destroyed = false
    private var evaluating = false
    private var script: String? = null
    private var capturing = false
    private var gone: (() -> Unit)? = null
    private var completion: ((Map<String, Any?>) -> Unit)? = null
    private val timeout = Runnable { finish(ArtifactWebContract.failure("preview_timeout")) }
    private val evaluate = Runnable {
        val body = script
        if (!destroyed && completion != null && body != null) {
            script = null
            try {
                web.evaluateJavascript("document.readyState==='complete' && window.__novaArtifactToken===${JSONObject.quote(readyToken)}") { ready ->
                    if (!destroyed && completion != null) {
                        if (ready != "true") {
                            finish(ArtifactWebContract.failure("artifact_document_not_ready"))
                        } else {
                            web.evaluateJavascript(ArtifactWebContract.inspectionScript(body)) { raw ->
                                if (!destroyed) finish(ArtifactWebContract.decodeResult(raw))
                            }
                        }
                    }
                }
            } catch (_: Exception) {
                finish(ArtifactWebContract.failure("javascript_evaluation_failed", loaded = true))
            }
        }
    }

    private val capture = Runnable {
        if (!destroyed && completion != null) {
            web.evaluateJavascript("document.readyState==='complete' && window.__novaArtifactToken===${JSONObject.quote(readyToken)}") { ready ->
                if (!destroyed && completion != null) {
                    if (ready != "true") finish(ArtifactWebContract.failure("artifact_document_not_ready"))
                    // The DOM state at this point is guaranteed to be drawable.
                    else web.postVisualStateCallback(0, object : WebView.VisualStateCallback() {
                        override fun onComplete(requestId: Long) {
                            if (!destroyed && completion != null) finish(draw())
                        }
                    })
                }
            }
        }
    }

    private fun draw(): Map<String, Any?> = try {
        val bitmap = Bitmap.createBitmap(ArtifactWebContract.snapshotPixels, ArtifactWebContract.snapshotPixelHeight(), Bitmap.Config.ARGB_8888)
        try {
            val canvas = Canvas(bitmap)
            canvas.drawColor(Color.WHITE)
            canvas.scale(bitmap.width / web.width.toFloat(), bitmap.height / web.height.toFloat())
            web.draw(canvas)
            val output = ByteArrayOutputStream()
            check(bitmap.compress(Bitmap.CompressFormat.JPEG, 82, output))
            mapOf("loaded" to true, "image" to output.toByteArray())
        } finally { bitmap.recycle() }
    } catch (_: Throwable) {
        ArtifactWebContract.failure("artifact_snapshot_failed", loaded = true)
    }

    init {
        web.settings.apply {
            javaScriptEnabled = true
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            allowFileAccess = false
            allowContentAccess = false
            allowFileAccessFromFileURLs = false
            allowUniversalAccessFromFileURLs = false
            blockNetworkLoads = true
            blockNetworkImage = true
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            domStorageEnabled = false
            databaseEnabled = false
            saveFormData = false
            cacheMode = WebSettings.LOAD_NO_CACHE
            setGeolocationEnabled(false)
            mediaPlaybackRequiresUserGesture = true
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(web, false)
        web.setDownloadListener { _, _, _, _, _ -> /* no downloads */ }
        web.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(message: ConsoleMessage?): Boolean = true
            override fun onCreateWindow(view: WebView?, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message?): Boolean = false
            override fun onPermissionRequest(request: PermissionRequest?) { request?.deny() }
            override fun onGeolocationPermissionsShowPrompt(origin: String?, callback: GeolocationPermissions.Callback?) { callback?.invoke(origin, false, false) }
            override fun onShowFileChooser(view: WebView?, callback: ValueCallback<Array<Uri>>?, params: FileChooserParams?): Boolean { callback?.onReceiveValue(null); return true }
            override fun onJsAlert(view: WebView?, url: String?, message: String?, result: JsResult?): Boolean { result?.cancel(); return true }
            override fun onJsConfirm(view: WebView?, url: String?, message: String?, result: JsResult?): Boolean { result?.cancel(); return true }
            override fun onJsPrompt(view: WebView?, url: String?, message: String?, defaultValue: String?, result: JsPromptResult?): Boolean { result?.cancel(); return true }
        }
        web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean = !ArtifactWebContract.permitsNavigation(request?.url?.toString(), documentUrl)
            override fun shouldOverrideUrlLoading(view: WebView?, url: String?): Boolean = !ArtifactWebContract.permitsNavigation(url, documentUrl)
            override fun shouldInterceptRequest(view: WebView?, request: WebResourceRequest?): WebResourceResponse =
                if (request?.isForMainFrame == true && request.url.toString() == documentUrl) document() else blocked()
            override fun shouldInterceptRequest(view: WebView?, url: String?): WebResourceResponse =
                if (url == documentUrl) document() else blocked()
            override fun onPageFinished(view: WebView?, url: String?) {
                if (!destroyed && !evaluating && completion != null && url == documentUrl) {
                    evaluating = true
                    if (capturing) handler.postDelayed(capture, ArtifactWebContract.snapshotSettleMillis)
                    else handler.postDelayed(evaluate, ArtifactWebContract.settleMillis)
                }
            }
            override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: WebResourceError?) {
                if (request?.isForMainFrame == true) finish(ArtifactWebContract.failure("preview_navigation_failed"))
            }
            override fun onRenderProcessGone(view: WebView?, detail: RenderProcessGoneDetail?): Boolean {
                val exited = gone
                if (exited != null) exited()
                else if (completion != null) finish(ArtifactWebContract.failure("preview_process_stopped"))
                else destroy()
                return true
            }
        }
        if (Build.VERSION.SDK_INT >= 26) {
            web.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            web.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_IMPORTANT, false)
        }
    }

    fun load() {
        if (!destroyed) web.loadUrl(documentUrl)
    }

    fun inspect(body: String, callback: (Map<String, Any?>) -> Unit) {
        script = body
        completion = callback
        handler.postDelayed(timeout, ArtifactWebContract.timeoutMillis)
        load()
    }

    fun snapshot(callback: (Map<String, Any?>) -> Unit) {
        capturing = true
        completion = callback
        handler.postDelayed(timeout, ArtifactWebContract.snapshotTimeoutMillis)
        load()
    }

    /** Ends the renderer process along with this page; [then] runs once it is gone. */
    fun terminate(then: () -> Unit) {
        var done = false
        val end = {
            if (!done) {
                done = true
                gone = null
                handler.removeCallbacksAndMessages(null)
                destroy()
                then()
            }
        }
        gone = end
        val stopping = Build.VERSION.SDK_INT >= 29 && !destroyed &&
            runCatching { web.webViewRenderProcess?.terminate() == true }.getOrDefault(false)
        if (stopping) handler.postDelayed(end, ArtifactWebContract.rendererExitMillis) else end()
    }

    fun finish(value: Map<String, Any?>) {
        val callback = completion ?: return
        completion = null
        handler.removeCallbacks(timeout)
        handler.removeCallbacks(evaluate)
        handler.removeCallbacks(capture)
        runCatching { web.stopLoading() }
        callback(value)
    }

    fun destroy() {
        if (destroyed) return
        destroyed = true
        completion = null
        script = null
        handler.removeCallbacks(timeout)
        handler.removeCallbacks(evaluate)
        handler.removeCallbacks(capture)
        (web.parent as? ViewGroup)?.removeView(web)
        runCatching { web.stopLoading() }
        runCatching { web.onPause() }
        web.webChromeClient = null
        web.webViewClient = WebViewClient()
        runCatching { web.destroy() }
    }

    // This exact main document is returned before networking. Every other
    // request remains blocked, and WebSettings also prohibits network loads.
    // A response CSP supports sandbox (unlike a meta CSP), making the page an
    // opaque origin with no cookie/storage access even at this synthetic URL.
    private fun document() = WebResourceResponse("text/html", "utf-8", 200, "OK", mapOf(
        "Content-Security-Policy" to "${ArtifactWebContract.contentPolicy}; sandbox allow-scripts",
        "Cache-Control" to "no-store",
        "X-Content-Type-Options" to "nosniff"
    ), ByteArrayInputStream(documentBytes))

    companion object {
        private fun blocked() = WebResourceResponse("text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)))
    }
}
