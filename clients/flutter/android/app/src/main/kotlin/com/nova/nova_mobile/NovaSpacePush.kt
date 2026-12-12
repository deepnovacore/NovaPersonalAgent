package com.nova.nova_mobile

import android.Manifest
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class NovaSpacePush(activity: Activity, messenger: BinaryMessenger) : EventChannel.StreamHandler {
    private val app = activity.applicationContext
    private var owner = java.lang.ref.WeakReference(activity)
    fun attach(activity: Activity) { owner.clear(); owner = java.lang.ref.WeakReference(activity); opened(activity.intent) }
    private var permissionReply: MethodChannel.Result? = null
    init {
        initialize(app)
        MethodChannel(messenger, "nova/space_push").setMethodCallHandler { call, reply ->
            val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
            when (call.method) {
                "requestPermission" -> {
                    if (Build.VERSION.SDK_INT >= 33 && app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        if (permissionReply != null) { reply.error("permission_pending", null, null) }
                        else {
                            val current = owner.get()
                            if (current == null) reply.error("activity_unavailable", null, null)
                            else { permissionReply = reply; NovaPermissions.markAsked(current, "notifications"); current.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), permissionCode) }
                        }
                    } else reply.success(app.getSystemService(NotificationManager::class.java).areNotificationsEnabled())
                }
                "getToken" -> {
                    if (BuildConfig.NOVA_PUSH_PROVIDER == "mipush") {
                        val token = app.getSharedPreferences("nova_push", Context.MODE_PRIVATE).getString("mipush_token", null)
                        reply.success(token?.let { mapOf("provider" to "mipush", "token" to it) })
                    } else if (FirebaseApp.getApps(app).isEmpty()) reply.success(null)
                    else FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                        reply.success(if (task.isSuccessful) mapOf("provider" to "fcm", "token" to task.result) else null)
                    }
                }
                "configureSpace" -> {
                    try {
                        val handle = args["handle"] as? String ?: error("invalid_config")
                        (args["notificationKey"] as? String)?.let { NovaPushCrypto.save(app, handle, it) }
                        reply.success(null)
                    } catch (_: Exception) { reply.error("push_key_unavailable", null, null) }
                }
                "wakeDone" -> { (args["id"] as? Number)?.let { finishWake(it.toInt()) }; reply.success(null) }
                "setNoticePrefs" -> {
                    // T3 and quiet hours, read when a notice arrives (12-hub-spec §2.7.1).
                    app.getSharedPreferences("nova_push", Context.MODE_PRIVATE).edit()
                        .putBoolean("notice_content", args["showContent"] as? Boolean ?: true)
                        .putString("quiet_start", args["quietStart"] as? String).putString("quiet_end", args["quietEnd"] as? String).apply()
                    reply.success(null)
                }
                "removeSpace" -> { (args["handle"] as? String)?.let { NovaPushCrypto.remove(app, it) }; reply.success(null) }
                else -> reply.notImplemented()
            }
        }
        EventChannel(messenger, "nova/space_push/events").setStreamHandler(this)
    }
    fun onRequestPermissionsResult(code: Int, grants: IntArray) {
        if (code != permissionCode) return
        permissionReply?.success(grants.firstOrNull() == PackageManager.PERMISSION_GRANTED); permissionReply = null
    }
    override fun onListen(arguments: Any?, eventSink: EventChannel.EventSink) {
        sink = eventSink
        synchronized(pending) { pending.forEach { sink?.success(it) }; pending.clear() }
        val prefs = app.getSharedPreferences("nova_push", Context.MODE_PRIVATE)
        if (prefs.getBoolean("sync_required", false)) { emit(mapOf("type" to "syncRequired")); prefs.edit().remove("sync_required").apply() }
    }
    override fun onCancel(arguments: Any?) { sink = null }
    fun detach(activity: Activity) {
        if (owner.get() !== activity) return
        owner.clear()
        permissionReply?.error("activity_closed", null, null); permissionReply = null
    }
    fun close() { permissionReply?.error("activity_closed", null, null); permissionReply = null; sink = null }
    companion object {
        private const val permissionCode = 7430
        @Volatile private var sink: EventChannel.EventSink? = null
        private val pending = mutableListOf<Map<String, String>>()
        private val main = Handler(Looper.getMainLooper())
        private var initialized = false
        @Synchronized fun initialize(context: Context) {
            if (initialized) return
            initialized = true
            if (BuildConfig.NOVA_PUSH_PROVIDER == "mipush") {
                try { Class.forName("com.nova.nova_mobile.NovaMiPush").getMethod("register", Context::class.java).invoke(null, context.applicationContext) } catch (_: Exception) { /* Unsupported build: app still pulls its mailbox. */ }
                return
            }
            if (FirebaseApp.getApps(context).isEmpty() && BuildConfig.NOVA_FCM_APPLICATION_ID.isNotEmpty()) {
                try { FirebaseApp.initializeApp(context, FirebaseOptions.Builder().setApplicationId(BuildConfig.NOVA_FCM_APPLICATION_ID)
                    .setApiKey(BuildConfig.NOVA_FCM_API_KEY).setProjectId(BuildConfig.NOVA_FCM_PROJECT_ID).setGcmSenderId(BuildConfig.NOVA_FCM_SENDER_ID).build()) } catch (_: Exception) { }
            }
        }
        private var wakeID = 0
        private var wakeLatch: java.util.concurrent.CountDownLatch? = null
        /** Called on FCM's worker thread: blocks, keeping the process awake, until Dart answers
         * `wakeDone` for this wakeup or about 20 seconds pass. */
        fun wake() {
            val latch: java.util.concurrent.CountDownLatch
            val id: Int
            synchronized(this) {
                if (sink == null) return
                wakeLatch?.countDown()
                wakeID += 1; id = wakeID
                latch = java.util.concurrent.CountDownLatch(1); wakeLatch = latch
            }
            main.post { sink?.success(mapOf("type" to "wake", "id" to id)) ?: finishWake(id) }
            latch.await(20, java.util.concurrent.TimeUnit.SECONDS)
        }
        @Synchronized fun finishWake(id: Int) { if (id == wakeID) { wakeLatch?.countDown(); wakeLatch = null } }
        fun emit(event: Map<String, String>) { main.post { val current = sink; if (current != null) current.success(event) else synchronized(pending) { pending.add(event); if (pending.size > 32) pending.removeAt(0) } } }
        fun token(context: Context, provider: String, token: String) {
            context.getSharedPreferences("nova_push", Context.MODE_PRIVATE).edit().putString("${provider}_token", token).apply()
            emit(mapOf("type" to "token", "provider" to provider, "token" to token))
        }
        /** Whether [minute] after local midnight falls in `start..<end` ("HH:mm"), which may wrap midnight. */
        fun quiet(start: String?, end: String?, minute: Int): Boolean {
            fun parse(t: String?): Int? { val p = t?.split(':') ?: return null; if (p.size != 2) return null
                val h = p[0].toIntOrNull() ?: return null; val m = p[1].toIntOrNull() ?: return null
                return if (h in 0..23 && m in 0..59) h * 60 + m else null }
            val s = parse(start) ?: return false; val e = parse(end) ?: return false
            return s != e && (if (s < e) minute in s until e else minute >= s || minute < e)
        }
        /** The generic text for a kind (board B ⑤). */
        fun generic(kind: String?, chinese: Boolean): Pair<String, String> {
            val open = if (chinese) "打开 NearSide 查看" else "Open NearSide to view"
            return when (kind) {
                "approval" -> Pair(if (chinese) "需要你确认" else "Needs your confirmation", open)
                "reminder" -> Pair(if (chinese) "到点了" else "It's time", open)
                "result" -> Pair(if (chinese) "有新结果" else "New result", open)
                "message" -> Pair(if (chinese) "NearSide 有新消息" else "New message from NearSide", open)
                else -> Pair("NearSide", open)
            }
        }
        /** Shows an encrypted notice (12-hub-spec §2.7.1): content by default (T3), generic when switched off or
         * unopenable; quiet hours go to a silent channel. One notification per tag: a newer one replaces it. */
        fun notify(context: Context, data: Map<String, String>) {
            val handle = data["handle"]?.takeIf { it.length in 1..128 } ?: return
            val tag = data["tag"]?.takeIf { Regex("^[A-Za-z0-9_-]{1,64}$").matches(it) } ?: "notice"
            val prefs = context.getSharedPreferences("nova_push", Context.MODE_PRIVATE)
            val decoded = try { NovaPushCrypto.decrypt(context, handle, data["ciphertext"] ?: "") } catch (_: Exception) { null }
            val chinese = java.util.Locale.getDefault().language == "zh"
            val fallback = generic(decoded?.kind, chinese)
            // T2 (15 §3.5): a task's result withdraws the fallback reminder this phone booked for it. Only the tag
            // sealed inside the notice counts: the routing copy is open to the hub and the gateway.
            val sealedTag = decoded?.tag
            if (decoded?.kind == "result" && sealedTag != null) NovaReminders.withdraw(context, sealedTag)
            val (title, body) = if (decoded != null && prefs.getBoolean("notice_content", true)) Pair(decoded.title, decoded.body) else fallback
            val manager = context.getSystemService(NotificationManager::class.java)
            if (!manager.areNotificationsEnabled()) return
            val now = java.util.Calendar.getInstance()
            val silent = quiet(prefs.getString("quiet_start", null), prefs.getString("quiet_end", null), now.get(java.util.Calendar.HOUR_OF_DAY) * 60 + now.get(java.util.Calendar.MINUTE))
            val channel = if (silent) "nova_space_quiet" else "nova_space_updates"
            if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(
                if (silent) NotificationChannel(channel, if (chinese) "免打扰时段的通知" else "Quiet hours", NotificationManager.IMPORTANCE_LOW)
                else NotificationChannel(channel, if (chinese) "结果与确认" else "Results and confirmations", NotificationManager.IMPORTANCE_DEFAULT))
            val intent = Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra("nova_notification_id", tag).putExtra("nova_push_handle", handle)
                // What opening it shows; only the values sealed inside the notice.
                .putExtra("nova_message", decoded?.message).putExtra("nova_conversation", decoded?.conversation)
            // Extras are not part of PendingIntent identity: an opaque URI keeps distinct notifications distinct.
            intent.data = android.net.Uri.parse("nova-push://open/" + android.net.Uri.encode(handle) + "/" + android.net.Uri.encode(tag))
            val pending = PendingIntent.getActivity(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            @Suppress("DEPRECATION")
            val builder = if (Build.VERSION.SDK_INT >= 26) android.app.Notification.Builder(context, channel) else android.app.Notification.Builder(context)
            try { manager.notify("$handle:$tag", 0, builder.setSmallIcon(com.nova.nova_mobile.R.drawable.ic_stat_nova).setContentTitle(title).setContentText(body)
                .setStyle(android.app.Notification.BigTextStyle().bigText(body)).setContentIntent(pending).setAutoCancel(true).build()) } catch (_: SecurityException) { }
        }
        fun opened(intent: Intent?) {
            if (intent == null) return
            val vendor = if (intent.hasExtra("nova_notification_id")) null else try {
                Class.forName("com.nova.nova_mobile.NovaMiPush").getMethod("readOpen", Intent::class.java).invoke(null, intent) as? Map<*, *>
            } catch (_: Exception) { null }
            val id = intent.getStringExtra("nova_notification_id") ?: vendor?.get("notificationId") as? String ?: return
            val event = mutableMapOf("type" to "open", "notificationId" to id)
            (vendor?.get("handle") as? String)?.let { event["handle"] = it }
            intent.getStringExtra("nova_push_handle")?.let { event["handle"] = it }
            // The message it shows opens the way a task notification's does (`takeOpened`).
            val message = intent.getStringExtra("nova_message"); val conversation = intent.getStringExtra("nova_conversation")
            intent.removeExtra("nova_notification_id"); intent.removeExtra("nova_push_handle")
            intent.removeExtra("nova_message"); intent.removeExtra("nova_conversation"); emit(event)
            if (message != null) NovaScheduleBridge.openedMessage(message, conversation)
        }
    }
}
