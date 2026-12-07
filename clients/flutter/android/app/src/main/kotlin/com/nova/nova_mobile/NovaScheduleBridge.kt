package com.nova.nova_mobile

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.app.KeyguardManager
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Notification
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.content.ComponentName
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.FlutterInjector
import io.flutter.plugin.common.MethodChannel
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/** One process-wide engine owns the scheduler store, including cold job starts. */
object NovaScheduleBridge {
    private const val EXTRA_TASK = "nova_task"
    private const val EXTRA_MESSAGE = "nova_message"
    private const val EXTRA_CONVERSATION = "nova_conversation"
    /** What the notification that opened the app last pointed at (`task`, `conversation`, `message`), until Dart takes it. */
    @Volatile private var opened: Map<String, String>? = null
    fun opened(intent: Intent?): Boolean {
        intent ?: return false
        val found = HashMap<String, String>()
        intent.getStringExtra(EXTRA_TASK)?.let { found["task"] = it }
        intent.getStringExtra(EXTRA_MESSAGE)?.let { found["message"] = it }
        intent.getStringExtra(EXTRA_CONVERSATION)?.let { found["conversation"] = it }
        if (found.isEmpty()) return false
        intent.removeExtra(EXTRA_TASK); intent.removeExtra(EXTRA_MESSAGE); intent.removeExtra(EXTRA_CONVERSATION)
        opened = found
        return true
    }

    /** A Space push the user opened ([NovaSpacePush.opened] took it off the intent first) shows its message. */
    fun openedMessage(message: String, conversation: String?) {
        opened = if (conversation != null) mapOf("message" to message, "conversation" to conversation) else mapOf("message" to message)
        // Already on screen: the chat opens it now. On a cold start Dart takes it once its chat is up.
        handler.post { appMessenger?.let { MethodChannel(it, OPENED_CHANNEL).invokeMethod("opened", null) } }
    }
    /** The app was already on screen: tells its chat to open the task now, not on the next resume. */
    const val OPENED_CHANNEL = "nova/schedule/opened"
    /** The activity's engine, where [OPENED_CHANNEL] is heard. */
    private var appMessenger: io.flutter.plugin.common.BinaryMessenger? = null
    private const val JOB = 48271
    private const val TASK_NOTIFICATION = 48272
    private val handler = Handler(Looper.getMainLooper())
    private var owner: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private var headless: FlutterEngine? = null
    private var headlessWorkspace: LinuxWorkspaceHost? = null
    private var ready = false
    private var completion: ((Boolean) -> Unit)? = null
    private var pendingOwner: (() -> Unit)? = null
    private var context: Context? = null
    private var wakeGeneration = 0L

    fun install(host: Context, engine: FlutterEngine) {
        val app = host.applicationContext
        val activity = java.lang.ref.WeakReference(host as? Activity)
        context = app.applicationContext
        // Only the activity's engine hears [OPENED_CHANNEL]: a background job's engine, installed with the application
        // context, must not take a tap meant for the app on screen. The activity's engine is retained for the process
        // (MainActivity never destroys it), so the reference needs no clearing.
        if (host is Activity) appMessenger = engine.dartExecutor.binaryMessenger
        NovaSpaceScope.install(engine.dartExecutor.binaryMessenger)
        val candidate = MethodChannel(engine.dartExecutor.binaryMessenger, "nova/schedule/v1")
        candidate.setMethodCallHandler { call, result ->
            try {
                val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                when (call.method) {
                    "localTimezone" -> result.success(TimeZone.getDefault().id)
                    "localDay" -> result.success(NovaScheduleCalendar.format(args["timezone"] as String).format(Date((args["instant"] as Number).toLong())).take(10))
                    "resolve" -> result.success(NovaScheduleCalendar.resolve(args["timezone"] as String, args["date"] as String, args["time"] as String))
                    "acquire" -> {
                        val acquire = { owner = engine; channel = candidate; ready = false; result.success(true) }
                        if (owner == null || owner === engine) acquire()
                        else if (owner === headless && pendingOwner == null) pendingOwner = acquire
                        else result.success(false)
                    }
                    "ready" -> { check(owner === engine); ready = true; result.success(null); if (completion != null) dispatch() }
                    "configure" -> {
                        check(owner === engine)
                        val enabled = args["enabled"] == true
                        app.getSharedPreferences("nova-schedule-wake", 0).edit().putBoolean("enabled", enabled).apply()
                        configure(app, enabled); result.success(null)
                    }
                    "release" -> { if (owner === engine) release(); result.success(null) }
                    "requestNotifications" -> {
                        activity.get()?.let { current ->
                            if (Build.VERSION.SDK_INT >= 33 && current.checkSelfPermission("android.permission.POST_NOTIFICATIONS") != PackageManager.PERMISSION_GRANTED) { NovaPermissions.markAsked(current, "notifications"); current.requestPermissions(arrayOf("android.permission.POST_NOTIFICATIONS"), 48271) }
                        }
                        result.success(null)
                    }
                    "notifyWaiting" -> { notifyWaiting(app); result.success(null) }
                    "cancelNotice" -> {
                        val id = args["id"] as String
                        (app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(id, TASK_NOTIFICATION)
                        result.success(null)
                    }
                    "takeOpened" -> { result.success(opened); opened = null }
                    "notify" -> {
                        // Task outcomes: one notification per task id, a newer one replaces it.
                        val id = args["id"] as String
                        require(id.isNotEmpty())
                        post(app, "nova-tasks", "Nova 任务结果", id, TASK_NOTIFICATION, (args["title"] as String).take(120), (args["body"] as String).take(240), message = args["message"] as? String)
                        (args["remind"] as? String)?.let { NovaReminders.dismiss(app, it) }
                        result.success(null)
                    }
                    "remind" -> { NovaReminders.book(app, args["reminders"] as List<*>); result.success(null) }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) { result.error("schedule_unavailable", "Schedule operation unavailable", null) }
        }
    }
    private fun notifyWaiting(app: Context) =
        post(app, "nova-schedules", "Nova 定时任务", null, JOB, "Nova 定时任务需要确认", "回到前台继续：打开应用确认后才会执行，未自动批准操作。")
    /** A booked "time's up" reminder (15 §3.5): opens the app, whose foreground wake runs the task. */
    fun remind(app: Context, tag: String, title: String, body: String, quiet: Boolean) =
        if (quiet) post(app, "nova-schedules-quiet", "Nova 定时任务（免打扰）", tag, NovaReminders.NOTIFICATION, title, body, task = null, importance = NotificationManager.IMPORTANCE_LOW)
        else post(app, "nova-schedules", "Nova 定时任务", tag, NovaReminders.NOTIFICATION, title, body, task = null)
    private fun post(app: Context, channelId: String, channelName: String, tag: String?, id: Int, title: String, body: String, task: String? = tag, importance: Int = NotificationManager.IMPORTANCE_DEFAULT, message: String? = null) {
        if (Build.VERSION.SDK_INT >= 33 && app.checkSelfPermission("android.permission.POST_NOTIFICATIONS") != PackageManager.PERMISSION_GRANTED) return
        val manager = app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(NotificationChannel(channelId, channelName, importance))
        // A task's notification opens that task; Dart reads it with `takeOpened`.
        val open = Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        // A result that names its chat message opens that message; any other notice opens its task.
        if (message != null) open.putExtra(EXTRA_MESSAGE, message) else if (task != null) open.putExtra(EXTRA_TASK, task)
        // Extras are not part of PendingIntent identity: a URI with the full id keeps each notification's own.
        open.data = android.net.Uri.parse("nova-task://open/$id/" + android.net.Uri.encode(tag ?: ""))
        val intent = PendingIntent.getActivity(app, tag?.hashCode() ?: id, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(app, channelId) else Notification.Builder(app)
        // A task result can quote the reply: the lock screen gets only the channel name.
        val locked = (if (Build.VERSION.SDK_INT >= 26) Notification.Builder(app, channelId) else Notification.Builder(app))
            .setSmallIcon(R.drawable.ic_stat_nova).setContentTitle(channelName).setContentText(app.getString(R.string.notice_locked_text)).build()
        manager.notify(tag, id, builder.setSmallIcon(R.drawable.ic_stat_nova).setContentTitle(title).setContentText(body).setStyle(Notification.BigTextStyle().bigText(body)).setContentIntent(intent).setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE).setPublicVersion(locked).build())
    }
    private fun configure(app: Context, enabled: Boolean) {
        val scheduler = app.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
        if (!enabled) { scheduler.cancel(JOB); return }
        if (scheduler.getPendingJob(JOB) != null) return
        val job = JobInfo.Builder(JOB, ComponentName(app, NovaScheduleJob::class.java))
            .setPeriodic(15 * 60 * 1000L).setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            .setPersisted(true).setBackoffCriteria(30_000, JobInfo.BACKOFF_POLICY_EXPONENTIAL)
        check(scheduler.schedule(job.build()) == JobScheduler.RESULT_SUCCESS)
    }
    fun wake(app: Context, done: (Boolean) -> Unit) {
        if (completion != null) { done(false); return }
        if ((app.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager).isDeviceLocked) {
            app.getSharedPreferences("nova-schedule-wake", 0).edit().putString("last_status", "foreground_unlock_required").apply()
            done(false); return
        }
        completion = done
        wakeGeneration++
        if (owner == null) {
            try {
                val loader = FlutterInjector.instance().flutterLoader()
                loader.startInitialization(app); loader.ensureInitializationComplete(app, null)
                val engine = FlutterEngine(app)
                headless = engine
                headlessWorkspace = LinuxWorkspaceHost(app, engine.dartExecutor.binaryMessenger)
                install(app, engine)
                engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "novaScheduleMain"))
            } catch (_: Exception) { finish(false) }
        } else if (ready) dispatch()
        // Bounds engine bootstrap too. Expiry never starts a replacement run.
        handler.postDelayed({ if (completion === done) expire() }, 8 * 60 * 1000L)
    }
    private fun dispatch() {
        val generation = wakeGeneration
        fun complete(success: Boolean) { if (generation == wakeGeneration) finish(success) }
        channel?.invokeMethod("wake", null, object : MethodChannel.Result {
            override fun success(value: Any?) = complete((value as? Map<*, *>)?.get("finished") == true)
            override fun error(code: String, message: String?, details: Any?) = complete(false)
            override fun notImplemented() = complete(false)
        })
    }
    fun expire() {
        val generation = wakeGeneration
        channel?.invokeMethod("expired", null)
        handler.postDelayed({ if (generation == wakeGeneration) finish(false) }, 1500)
    }
    private fun finish(success: Boolean) {
        val done = completion ?: return
        completion = null
        context?.getSharedPreferences("nova-schedule-wake", 0)?.edit()?.putString("last_status", if (success) "wake_returned" else "interrupted")?.apply()
        done(success)
        if (owner === headless || owner == null) {
            headlessWorkspace?.dispose(); headlessWorkspace = null
            val engine = headless; headless = null; engine?.destroy(); release()
        }
    }
    private fun release() {
        owner = null; channel = null; ready = false
        val waiting = pendingOwner; pendingOwner = null; waiting?.invoke()
    }

}

class NovaScheduleJob : JobService() {
    private var active: JobParameters? = null
    override fun onStartJob(params: JobParameters): Boolean {
        active = params
        NovaScheduleBridge.wake(applicationContext) { success ->
            if (active === params) { active = null; jobFinished(params, !success) }
        }
        return true
    }
    override fun onStopJob(params: JobParameters): Boolean {
        if (active === params) { active = null; NovaScheduleBridge.expire() }
        return true
    }
}
