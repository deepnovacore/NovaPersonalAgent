package com.nova.nova_local_ai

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
import android.util.Log
import java.util.Locale

/**
 * A `dataSync` foreground service that only keeps the process alive while [ModelDownloads] has a transfer running, so
 * a download goes on with the app in the background. The transfers themselves live in [ModelDownloads]; this service
 * shows their combined progress and stops itself once none is left. Without it (a start refused because the app was
 * already in the background) downloads still run for as long as the process does.
 */
class ModelDownloadService : Service() {
    companion object {
        private const val TAG = "NovaModelDownloads"
        private const val CHANNEL = "nova_model_downloads"
        private const val NOTIFICATION_ID = 0x4e4d44 // "NMD"
        @Volatile private var started = false
        /**
         * Android 15 ended this app's `dataSync` time, or the system refused startForeground: another start would be
         * refused too. Cleared when an activity of the app resumes, which renews the allowance.
         */
        @Volatile private var timedOut = false

        fun appResumed(context: Context) {
            timedOut = false
            update(context)
        }

        /** Starts the service while a transfer runs. It stops on its own: a stop before `startForeground` would crash. */
        fun update(context: Context) {
            if (started || timedOut || !ModelDownloads.active()) return
            started = true
            val intent = Intent(context, ModelDownloadService::class.java)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) context.startForegroundService(intent) else context.startService(intent)
            } catch (error: Exception) {
                // Android 12+ refuses a start from the background; the download keeps running while the process lives.
                started = false
                Log.w(TAG, "Foreground service not started: ${error.message}")
            }
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    private val tick = object : Runnable {
        override fun run() {
            if (!ModelDownloads.active()) {
                stop()
                return
            }
            (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).notify(NOTIFICATION_ID, notification())
            handler.postDelayed(this, 1000)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Every startForegroundService must be answered with startForeground, even when there is nothing left to do.
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIFICATION_ID, notification())
            }
        } catch (error: Exception) {
            // Refused by the system (time limit, background start): downloads go on while the process lives.
            Log.w(TAG, "startForeground refused: ${error.message}")
            timedOut = true
            started = false
            stopSelf()
            return START_NOT_STICKY
        }
        handler.removeCallbacks(tick)
        handler.post(tick)
        return START_NOT_STICKY
    }

    /** Android 15 limits `dataSync` services to six hours a day; the transfer goes on as long as the process does. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        timedOut = true
        stop()
    }

    override fun onDestroy() {
        handler.removeCallbacks(tick)
        started = false
        super.onDestroy()
    }

    private fun stop() {
        handler.removeCallbacks(tick)
        started = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE) else @Suppress("DEPRECATION") stopForeground(true)
        stopSelf()
        // A transfer that began between the check and the stop gets a service of its own.
        handler.post { if (ModelDownloads.active()) update(applicationContext) }
    }

    private fun notification(): Notification {
        val zh = Locale.getDefault().language == "zh"
        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && manager.getNotificationChannel(CHANNEL) == null) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, if (zh) "模型下载" else "Model downloads", NotificationManager.IMPORTANCE_LOW),
            )
        }
        val (received, expected) = ModelDownloads.totals()
        val percent = if (expected > 0) (received * 100 / expected).toInt().coerceIn(0, 100) else 0
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(this, CHANNEL) else @Suppress("DEPRECATION") Notification.Builder(this)
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }
        return builder
            .setSmallIcon(applicationInfo.icon)
            .setContentTitle(if (zh) "正在下载本地模型" else "Downloading on-device models")
            .setContentText("$percent%")
            .setProgress(100, percent, expected <= 0)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(open)
            .build()
    }
}
