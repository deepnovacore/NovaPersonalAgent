package com.nova.nova_mobile.phone

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.nova.nova_mobile.MainActivity
import java.util.Locale

/**
 * A heads-up notification while a virtual run waits for the user (takeover REQUESTED by the model): the user is
 * usually in another app and would otherwise only find out when the run times out. Tapping it opens NearSide; its action
 * takes over at once (the app moves to the main screen). It is removed as soon as the takeover leaves REQUESTED or
 * the run ends. Without the notification permission the system drops it; the in-app banner remains.
 */
object HandoverNotice {
    const val CHANNEL = "phone_handover"
    const val EXTRA_TASK = "task_id"
    private const val ID = 0x4e48
    private const val REASON_MAX = 120
    /** A reason code without copy (a future one) is never shown raw. */
    private val CODE = Regex("^[a-z0-9_]+$")
    /** Any digit run, with the separators of amounts, phone numbers and codes ("¥1,234.50", "155 **** 0100"). */
    private val DIGITS = Regex("[0-9０-９](?:[0-9０-９ *\\-.,，．:]*[0-9０-９])?")
    const val DONE_CHANNEL = "phone_handover_active"
    private const val DONE_ID = 0x4e49

    /** Only the model's request waits for the user without their knowing; their own takeover needs no notice. */
    fun shows(event: PhoneTakeoverEvent): Boolean = event.state == TakeoverState.REQUESTED && event.byModel

    /** Title and text. Host reason codes get fixed copy; a model's own reason is shown shortened. */
    fun copy(reason: String?, chinese: Boolean): Pair<String, String> {
        val title = if (chinese) "NearSide 需要你来处理" else "NearSide needs you"
        val given = reason?.trim().orEmpty()
        val why = when (if (given != "outside_target_app" && given != "secure_page" && CODE.matches(given)) "" else given) {
            "" -> if (chinese) "手机操作停在了需要你处理的一步。" else "The phone task is waiting at a step only you can do."
            "outside_target_app" -> if (chinese) "任务跳到了别的 App，需要你看一下。" else "The task ended up in another app."
            "secure_page" -> if (chinese) "这是受保护的页面（登录、支付等），需要你亲自操作。" else "This is a protected page (sign-in, payment); it needs you."
            // A model's reason can quote the screen: digit runs (phone numbers, codes, amounts) never reach the shade.
            else -> reason!!.trim().replace(Regex("\\s+"), " ").replace(DIGITS, "***").take(REASON_MAX)
        }
        return title to why
    }

    /** While the user has the task on the main screen: a quiet, ongoing way back that survives leaving NearSide. */
    fun showsDone(event: PhoneTakeoverEvent): Boolean = event.state == TakeoverState.ACTIVE

    fun update(context: Context, event: PhoneTakeoverEvent) {
        if (showsDone(event)) done(context, event) else cancelDone(context)
        if (!shows(event)) return cancel(context)
        // NearSide is on screen: its own banner already asks; no heads-up over it.
        if (PhoneBridge.foreground) return cancel(context)
        runCatching {
            val nm = context.getSystemService(NotificationManager::class.java)
            val chinese = Locale.getDefault().language == "zh"
            nm.createNotificationChannel(NotificationChannel(CHANNEL, if (chinese) "需要你处理" else "Needs you", NotificationManager.IMPORTANCE_HIGH))
            val (title, text) = copy(event.reason, chinese)
            val open = PendingIntent.getActivity(context, 0,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val take = PendingIntent.getBroadcast(context, 0,
                Intent(context, HandoverAction::class.java).putExtra(EXTRA_TASK, event.taskId),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            nm.notify(ID, Notification.Builder(context, CHANNEL)
                .setSmallIcon(com.nova.nova_mobile.R.drawable.ic_stat_nova)
                .setCategory(Notification.CATEGORY_STATUS)
                // The reason can describe what is on the screen: not on a locked screen.
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setContentTitle(title).setContentText(text).setStyle(Notification.BigTextStyle().bigText(text))
                .setContentIntent(open).setAutoCancel(true)
                .setTimeoutAfter(TAKEOVER_TIMEOUT_MS)
                .addAction(Notification.Action.Builder(null, if (chinese) "我来" else "Take over", take).build())
                .build())
        }
    }

    fun cancel(context: Context) {
        runCatching { context.getSystemService(NotificationManager::class.java).cancel(ID) }
    }

    private fun done(context: Context, event: PhoneTakeoverEvent) {
        runCatching {
            val nm = context.getSystemService(NotificationManager::class.java)
            val chinese = Locale.getDefault().language == "zh"
            nm.createNotificationChannel(NotificationChannel(DONE_CHANNEL, if (chinese) "交还给 NearSide" else "Hand back to NearSide", NotificationManager.IMPORTANCE_LOW))
            val open = PendingIntent.getActivity(context, 1,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val back = PendingIntent.getBroadcast(context, 1,
                Intent(context, HandBackAction::class.java).putExtra(EXTRA_TASK, event.taskId),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            nm.notify(DONE_ID, Notification.Builder(context, DONE_CHANNEL)
                .setSmallIcon(com.nova.nova_mobile.R.drawable.ic_stat_nova)
                .setCategory(Notification.CATEGORY_STATUS)
                .setOngoing(true).setOnlyAlertOnce(true)
                .setContentTitle(if (chinese) "你在处理，NearSide 等着" else "NearSide is waiting for you")
                .setContentText(if (chinese) "处理好后点「处理好了」，NearSide 接着做。" else "Tap Done when finished and NearSide carries on.")
                .setContentIntent(open)
                .setTimeoutAfter(TAKEOVER_TIMEOUT_MS)
                .addAction(Notification.Action.Builder(null, if (chinese) "处理好了" else "Done", back).build())
                .build())
        }
    }

    fun cancelDone(context: Context) {
        runCatching { context.getSystemService(NotificationManager::class.java).cancel(DONE_ID) }
    }
}

/** The ongoing notice's "Done": same command as the in-app button. */
class HandBackAction : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val taskId = intent.getStringExtra(HandoverNotice.EXTRA_TASK) ?: return
        val app = context.applicationContext
        val pending = goAsync()
        Thread {
            try {
                runCatching { PhoneBridge.of(app).takeover?.handBack(taskId) }
                HandoverNotice.cancelDone(app)
            } finally { pending.finish() }
        }.start()
    }
}

/** The notification's "Take over": same command as the in-app button, off the main thread as [RunTakeover.request] requires. */
class HandoverAction : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val taskId = intent.getStringExtra(HandoverNotice.EXTRA_TASK) ?: return
        val app = context.applicationContext
        val pending = goAsync()
        Thread {
            try {
                // A run that ended meanwhile throws task_not_running: nothing to take over.
                runCatching { PhoneBridge.of(app).takeover?.takeover(taskId) }
                HandoverNotice.cancel(app)
            } finally { pending.finish() }
        }.start()
    }
}
