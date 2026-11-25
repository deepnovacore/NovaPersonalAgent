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
import com.nova.nova_mobile.MainActivity
import com.nova.nova_mobile.R

/**
 * Keeps the process (and so the Dart side that can take a call) alive while the owner wants
 * incoming calls offered. Idle: no microphone, no call audio. Started only from the app, never at boot.
 */
class CallStandbyService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() { super.onCreate(); instance = this }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Enter the foreground first: a startForegroundService that never does so crashes the app.
        val shown = runCatching {
            if (Build.VERSION.SDK_INT >= 34) startForeground(ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            else startForeground(ID, notification())
        }.isSuccess
        running = shown && wanted(AnsweringConfig.load(this))
        if (!running) finish()
        return START_NOT_STICKY
    }

    private fun finish() {
        running = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun notification(): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, getString(R.string.answer_standby_channel), NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, CHANNEL).setSmallIcon(android.R.drawable.sym_action_call)
            .setContentTitle(getString(R.string.answer_standby_text)).setOngoing(true).setContentIntent(open).build()
    }

    override fun onDestroy() {
        running = false
        if (instance === this) instance = null
        super.onDestroy()
    }

    companion object {
        private const val ID = 4419
        private const val CHANNEL = "nova_call_standby"
        private val main = Handler(Looper.getMainLooper())
        private var instance: CallStandbyService? = null
        @Volatile var running = false
            private set

        private fun wanted(config: AnsweringConfig) = config.enabled && config.keepAlive

        /** Runs the service iff the config wants it. Call while the app is in the foreground. */
        fun sync(context: Context, config: AnsweringConfig) {
            if (!wanted(config)) { main.post { instance?.finish() }; return }
            running = try {
                context.startForegroundService(Intent(context, CallStandbyService::class.java)); true
            } catch (e: RuntimeException) {
                false // Background start restrictions; reported through answeringStatus.
            }
        }
    }
}
