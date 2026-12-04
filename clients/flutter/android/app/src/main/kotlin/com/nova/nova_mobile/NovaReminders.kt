package com.nova.nova_mobile

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * 15 §3.5: the next run of each scheduled task as an alarm that posts a "time's up" notification, keyed by
 * the tag its result notices carry, so a result arriving first withdraws it. Alarms do not survive a reboot;
 * the app books them again whenever it opens.
 */
object NovaReminders {
    private const val PREFS = "nova-reminders"
    const val NOTIFICATION = 48273
    private val valid = Regex("^[A-Za-z0-9_-]{1,64}$")
    fun valid(tag: String) = valid.matches(tag)
    fun notificationTag(tag: String) = "nova.remind.$tag"

    private fun alarm(app: Context, tag: String, title: String = "", body: String = "", at: Long = 0): PendingIntent =
        PendingIntent.getBroadcast(app, tag.hashCode(), Intent(app, NovaReminderReceiver::class.java)
            .setData(android.net.Uri.parse("nova-remind://$tag")).putExtra("tag", tag).putExtra("title", title).putExtra("body", body).putExtra("at", at),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    /** Replaces every booked reminder with [list]: {tag, title, body, at (epoch ms)}. */
    @Synchronized fun book(app: Context, list: List<*>) {
        val skip = withdrawn(app)
        val wanted = list.take(60).map {
            val item = it as Map<*, *>
            val tag = item["tag"] as String
            require(valid(tag))
            Triple(tag, Pair((item["title"] as String).take(120), (item["body"] as String).take(240)), (item["at"] as Number).toLong())
        }.filter { it.third > System.currentTimeMillis() && skip[it.first] != it.third }
        val prefs = app.getSharedPreferences(PREFS, 0)
        val manager = app.getSystemService(AlarmManager::class.java)
        val keep = wanted.map { it.first }.toSet()
        for (old in prefs.all.keys) if (old !in keep) manager.cancel(alarm(app, old))
        val edit = prefs.edit().clear()
        for ((tag, text, at) in wanted) {
            // Inexact while idle: within minutes, without the exact-alarm permission.
            manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm(app, tag, text.first, text.second, at))
            edit.putLong(tag, at)
        }
        edit.apply()
    }

    /** The alarm for ([tag], [at]) went off: true when that occurrence is still booked (not withdrawn or replaced). */
    @Synchronized fun fire(app: Context, tag: String, at: Long): Boolean {
        val prefs = app.getSharedPreferences(PREFS, 0)
        if (at == 0L || prefs.getLong(tag, 0) != at) return false
        prefs.edit().remove(tag).apply()
        return true
    }

    /** Occurrences a result already withdrew (tag → due): a rebook from a log that has not seen it yet skips them. */
    private fun withdrawn(app: Context): Map<String, Long> {
        val now = System.currentTimeMillis()
        return app.getSharedPreferences("$PREFS-withdrawn", 0).all.mapNotNull { (k, v) -> (v as? Long)?.takeIf { it > now }?.let { k to it } }.toMap()
    }

    /** A result for [tag] arrived: withdraws its reminder if due within 30 minutes (this run's, not the next). */
    @Synchronized fun withdraw(app: Context, tag: String) {
        if (!valid(tag)) return
        val prefs = app.getSharedPreferences(PREFS, 0)
        val at = prefs.getLong(tag, 0)
        if (at == 0L || at - System.currentTimeMillis() > 30 * 60_000L) return
        app.getSystemService(AlarmManager::class.java).cancel(alarm(app, tag))
        prefs.edit().remove(tag).apply()
        val kept = withdrawn(app) + (tag to at)
        app.getSharedPreferences("$PREFS-withdrawn", 0).edit().clear().apply { kept.forEach { (k, v) -> putLong(k, v) } }.apply()
    }

    /** The result notification stands in for this run's reminder, shown or still pending. */
    fun dismiss(app: Context, tag: String) {
        if (!valid(tag)) return
        app.getSystemService(NotificationManager::class.java).cancel(notificationTag(tag), NOTIFICATION)
        withdraw(app, tag)
    }
}

class NovaReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val tag = intent.getStringExtra("tag") ?: return
        if (!NovaReminders.valid(tag)) return
        if (!NovaReminders.fire(context, tag, intent.getLongExtra("at", 0))) return
        var title = intent.getStringExtra("title") ?: return
        var body = intent.getStringExtra("body") ?: return
        // T3 and quiet hours, as for the Space's notices (board B ⑤).
        val prefs = context.getSharedPreferences("nova_push", Context.MODE_PRIVATE)
        if (!prefs.getBoolean("notice_content", true)) NovaSpacePush.generic("reminder", java.util.Locale.getDefault().language == "zh").let { title = it.first; body = it.second }
        val now = java.util.Calendar.getInstance()
        val quiet = NovaSpacePush.quiet(prefs.getString("quiet_start", null), prefs.getString("quiet_end", null), now.get(java.util.Calendar.HOUR_OF_DAY) * 60 + now.get(java.util.Calendar.MINUTE))
        NovaScheduleBridge.remind(context.applicationContext, NovaReminders.notificationTag(tag), title, body, quiet)
    }
}
