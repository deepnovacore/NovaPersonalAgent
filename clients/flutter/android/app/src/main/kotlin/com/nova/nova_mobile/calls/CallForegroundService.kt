package com.nova.nova_mobile.calls

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import com.nova.nova_mobile.MainActivity
import com.nova.nova_mobile.R
import kotlin.concurrent.thread

/** Keeps the process alive while the agent is on a call, with take-over and hang-up actions. */
class CallForegroundService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() { super.onCreate(); instance = this }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val callId = intent?.getStringExtra(EXTRA_CALL)
        when (intent?.action) {
            SHOW -> {
                // Always enter the foreground first: a service started with startForegroundService
                // that stops before doing so crashes the app.
                val notification = notification(callId)
                if (Build.VERSION.SDK_INT >= 34) startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
                else startForeground(ID, notification)
                if (wakeLock == null) wakeLock = getSystemService(PowerManager::class.java)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "nova:phone-call").apply { setReferenceCounted(false); acquire(LOCK_MS) }
                if (CallRuns.run(callId) == null) finish()
            }
            TAKEOVER, HANGUP -> {
                val run = CallRuns.run(callId)
                if (run == null) { if (CallRuns.current == null) finish() }
                else thread(isDaemon = true) { if (intent.action == TAKEOVER) run.takeover() else run.hangup() }
            }
            else -> if (CallRuns.current == null) finish()
        }
        return START_NOT_STICKY
    }

    private fun finish() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun notification(callId: String?): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, getString(R.string.call_notify_channel), NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
        fun command(action: String, code: Int) = PendingIntent.getService(this, code,
            Intent(this, CallForegroundService::class.java).setAction(action).putExtra(EXTRA_CALL, callId),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, CHANNEL).setSmallIcon(android.R.drawable.sym_action_call)
            .setContentTitle(getString(R.string.call_notify_title)).setContentText(getString(R.string.call_notify_text))
            .setCategory(Notification.CATEGORY_CALL).setOngoing(true).setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC).setContentIntent(open)
            .addAction(Notification.Action.Builder(null, getString(R.string.call_notify_takeover), command(TAKEOVER, 1)).build())
            .addAction(Notification.Action.Builder(null, getString(R.string.call_notify_hangup), command(HANGUP, 2)).build())
            .build()
    }

    override fun onDestroy() {
        wakeLock?.let { if (it.isHeld) it.release() }; wakeLock = null
        if (instance === this) instance = null
        super.onDestroy()
    }

    companion object {
        private const val ID = 4417
        private const val CHANNEL = "nova_phone_call"
        private const val SHOW = "nova.calls.SHOW"
        private const val TAKEOVER = "nova.calls.TAKEOVER"
        private const val HANGUP = "nova.calls.HANGUP"
        private const val EXTRA_CALL = "call_id"
        /** Longer than the longest allowed call, in case teardown never runs. */
        private const val LOCK_MS = 35 * 60_000L
        private val main = Handler(Looper.getMainLooper())
        private var instance: CallForegroundService? = null

        fun start(context: Context, callId: String) {
            context.startForegroundService(Intent(context, CallForegroundService::class.java).setAction(SHOW).putExtra(EXTRA_CALL, callId))
        }

        /** Never stopService: the start may still be pending, and SHOW stops itself once the run is gone. */
        fun stop() { main.post { if (CallRuns.current == null) instance?.finish() } }
    }
}
