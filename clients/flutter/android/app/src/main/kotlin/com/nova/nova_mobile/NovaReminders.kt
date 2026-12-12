package com.nova.nova_mobile

import android.app.Activity
import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings

/**
 * 15 §3.5 and issue #44: booked reminders as exact alarms that post a notification even with the app closed.
 * Two kinds share one list: a scheduled task's next run (keyed by the tag its result notices carry, so a result
 * arriving first withdraws it) and a personal reminder (a to-do's `remind_at`, carrying `todo`). Each entry is
 * kept in prefs in full, so [restore] books them again after a reboot or reinstall.
 */
object NovaReminders {
    private const val PREFS = "nova-reminders"
    private const val QUEUE = "nova-reminders-queue"
    const val NOTIFICATION = 48273
    const val CHANNEL = "nova-reminders"
    const val DONE = "com.nova.nova_mobile.reminder.DONE"
    const val SNOOZE = "com.nova.nova_mobile.reminder.SNOOZE"
    const val UNDO_DONE = "com.nova.nova_mobile.reminder.UNDO_DONE"
    const val UNDO_SNOOZE = "com.nova.nova_mobile.reminder.UNDO_SNOOZE"
    private val valid = Regex("^[A-Za-z0-9_-]{1,64}$")
    fun valid(tag: String) = valid.matches(tag)
    fun notificationTag(tag: String) = "nova.remind.$tag"

    private fun prefs(app: Context) = app.getSharedPreferences(PREFS, 0)
    private fun alarm(app: Context, tag: String, at: Long = 0): PendingIntent =
        PendingIntent.getBroadcast(app, tag.hashCode(), Intent(app, NovaReminderReceiver::class.java)
            .setData(Uri.parse("nova-remind://$tag")).putExtra("tag", tag).putExtra("at", at),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    fun exact(app: Context): Boolean = Build.VERSION.SDK_INT < 31 || app.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()

    private fun schedule(app: Context, entry: ReminderEntry) {
        val manager = app.getSystemService(AlarmManager::class.java)
        val intent = alarm(app, entry.tag, entry.at)
        if (exact(app)) try {
            manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, entry.at, intent); return
        } catch (_: SecurityException) { /* revoked between the check and the call: inexact below */ }
        manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, entry.at, intent)
    }

    /** An older build's entry kept only its due time: it shows the generic reminder text. */
    private fun legacy() = NovaSpacePush.generic("reminder", java.util.Locale.getDefault().language == "zh")
    private fun read(app: Context, tag: String) = ReminderEntry.parse(tag, prefs(app).all[tag], legacy())
    private fun stored(app: Context): List<ReminderEntry> { val text = legacy(); return prefs(app).all.mapNotNull { (k, v) -> ReminderEntry.parse(k, v, text) } }

    /** Replaces every booked reminder with [list]: {tag, title, body, at (epoch ms), todo?}. */
    @Synchronized fun book(app: Context, list: List<*>, clear: Boolean = false) {
        val now = System.currentTimeMillis()
        val skip = withdrawn(app)
        val listed = NovaReminderPlan.entries(list, ::valid).filter { it.at > now && skip[it.tag] != it.at }
        val wanted = NovaReminderPlan.rebook(listed, stored(app), queued(app, "actions", ReminderAction::parse), now, cleared = clear)
        val prefs = prefs(app)
        val manager = app.getSystemService(AlarmManager::class.java)
        val keep = wanted.map { it.tag }.toSet()
        for (old in prefs.all.keys) if (old !in keep) manager.cancel(alarm(app, old))
        val edit = prefs.edit().clear()
        // A kept overdue entry's alarm is still pending: booking it again would only move it.
        for (entry in wanted) { if (entry.at > now) schedule(app, entry); edit.putString(entry.tag, entry.json()) }
        edit.apply()
    }

    /** The alarm for ([tag], [at]) went off: its entry when that occurrence is still booked (not withdrawn or replaced). */
    @Synchronized fun fire(app: Context, tag: String, at: Long): ReminderEntry? {
        val entry = read(app, tag)
        if (at == 0L || entry == null || entry.at != at) return null
        prefs(app).edit().remove(tag).apply()
        return entry
    }

    /** Boot or reinstall: books future entries again; personal ones that came due unseen become one notice. */
    @Synchronized fun restore(app: Context) {
        val now = System.currentTimeMillis()
        val prefs = prefs(app)
        val entries = stored(app)
        val (future, missed) = NovaReminderPlan.afterBoot(entries, now)
        // Past entries go (a scheduled task's is not reported late); an older build's bare due times are
        // rewritten in full, so they keep their time with the generic text.
        val edit = prefs.edit().clear()
        for (entry in future) edit.putString(entry.tag, entry.json())
        edit.apply()
        for (entry in future) schedule(app, entry)
        if (missed.isEmpty()) return
        record(app, missed.map { ReminderMiss(it.todo, it.tag, it.title, it.at, "missed_while_off") })
        if (notificationsAllowed(app)) NovaScheduleBridge.remindMissed(app, missed)
    }

    /** Occurrences a result already withdrew (tag → due): a rebook from a log that has not seen it yet skips them. */
    private fun withdrawn(app: Context): Map<String, Long> {
        val now = System.currentTimeMillis()
        return app.getSharedPreferences("$PREFS-withdrawn", 0).all.mapNotNull { (k, v) -> (v as? Long)?.takeIf { it > now }?.let { k to it } }.toMap()
    }

    /** A result for [tag] arrived: withdraws its reminder if due within 30 minutes (this run's, not the next). */
    @Synchronized fun withdraw(app: Context, tag: String) {
        if (!valid(tag)) return
        val prefs = prefs(app)
        val at = read(app, tag)?.at ?: return
        if (at - System.currentTimeMillis() > 30 * 60_000L) return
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

    /** Marks a Done/Snoozed receipt (with Undo) in its extras, so [dismissAll] leaves it to time out. */
    const val RECEIPT = "nova_reminder_receipt"

    /**
     * Another device finished, moved or removed these to-dos: their reminder banners and their bookings here
     * go, overdue ones included. A receipt of a press on this phone stays: it goes by itself in 6 seconds.
     */
    @Synchronized fun dismissAll(app: Context, tags: List<*>) {
        val manager = app.getSystemService(NotificationManager::class.java)
        val alarms = app.getSystemService(AlarmManager::class.java)
        val edit = prefs(app).edit()
        val receipts = runCatching { manager.activeNotifications.filter { it.id == NOTIFICATION && it.notification.extras.getBoolean(RECEIPT) }.map { it.tag }.toSet() }
            .getOrDefault(emptySet())
        for (tag in tags.filterIsInstance<String>().filter(::valid)) {
            if (notificationTag(tag) !in receipts) manager.cancel(notificationTag(tag), NOTIFICATION)
            alarms.cancel(alarm(app, tag))
            edit.remove(tag)
        }
        edit.apply()
    }

    /** "Snooze 10 min": books [entry]'s tag again at now + 10 min without waiting for Dart; returns that time. */
    @Synchronized fun snooze(app: Context, entry: ReminderEntry, now: Long): Long {
        // Whole seconds: Dart writes the todo's remind_at back to the second, and rebooks from it.
        val again = entry.copy(at = (now + NovaReminderPlan.SNOOZE_MS) / 1000 * 1000, snoozed = true)
        prefs(app).edit().putString(again.tag, again.json()).apply()
        schedule(app, again)
        return again.at
    }

    /** The time [tag] is booked for now, if any. */
    @Synchronized fun booked(app: Context, tag: String): Long? = read(app, tag)?.at

    /** Undo of a snooze: cancels the +10 min alarm if it is still the one booked for [tag]. */
    @Synchronized fun unsnooze(app: Context, tag: String, until: Long) {
        val prefs = prefs(app)
        // Compared to the second: Dart may have rebooked it from the remind_at it wrote.
        if (read(app, tag)?.at?.div(1000) != until / 1000) return
        app.getSystemService(AlarmManager::class.java).cancel(alarm(app, tag))
        prefs.edit().remove(tag).apply()
    }

    // Button presses and undelivered reminders wait here for Dart.
    private fun <T> queued(app: Context, key: String, parse: (org.json.JSONObject) -> T?): List<T> =
        NovaReminderPlan.decode(app.getSharedPreferences(QUEUE, 0).getString(key, null), parse)
    private fun <T> save(app: Context, key: String, items: List<T>, json: (T) -> org.json.JSONObject) {
        app.getSharedPreferences(QUEUE, 0).edit().putString(key, NovaReminderPlan.encode(items.takeLast(200), json)).commit()
    }

    @Synchronized fun press(app: Context, action: ReminderAction) =
        save(app, "actions", queued(app, "actions", ReminderAction::parse) + action, ReminderAction::json)

    @Synchronized fun undo(app: Context, todo: String, kind: String, at: Long, due: Long, until: Long?) =
        save(app, "actions", NovaReminderPlan.undo(queued(app, "actions", ReminderAction::parse), todo, kind, at, due, until), ReminderAction::json)

    @Synchronized fun takeActions(app: Context): List<Map<String, Any?>> {
        val items = queued(app, "actions", ReminderAction::parse)
        save(app, "actions", emptyList<ReminderAction>(), ReminderAction::json)
        return items.map { it.map() }
    }

    @Synchronized fun record(app: Context, misses: List<ReminderMiss>) =
        save(app, "undelivered", (queued(app, "undelivered", ReminderMiss::parse) + misses).takeLast(NovaReminderPlan.LIMIT), ReminderMiss::json)

    @Synchronized fun takeUndelivered(app: Context): List<Map<String, Any?>> {
        val items = queued(app, "undelivered", ReminderMiss::parse)
        save(app, "undelivered", emptyList<ReminderMiss>(), ReminderMiss::json)
        return items.map { it.map() }
    }

    /** The owner switched the reminders channel off in system settings (the app switch may still be on). */
    private fun channelOff(app: Context): Boolean = Build.VERSION.SDK_INT >= 26 &&
        app.getSystemService(NotificationManager::class.java).getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE
    private fun permission(app: Context) = Build.VERSION.SDK_INT < 33 || app.checkSelfPermission("android.permission.POST_NOTIFICATIONS") == PackageManager.PERMISSION_GRANTED
    private fun enabled(app: Context) = app.getSystemService(NotificationManager::class.java).areNotificationsEnabled() && !channelOff(app)

    /** Whether a reminder posted now would show; `reminderReadiness` answers from the same test. */
    fun notificationsAllowed(app: Context): Boolean = enabled(app) && permission(app)

    fun readiness(app: Context): Map<String, Any> {
        // NovaPermissions.markAsked's record (same prefs and key).
        val asked = app.getSharedPreferences("nova_permissions_v1", Context.MODE_PRIVATE).getBoolean("notifications", false)
        return mapOf("notifications" to NovaReminderPlan.notificationState(Build.VERSION.SDK_INT, enabled(app), permission(app), asked),
            "exact" to exact(app))
    }

    /** The reminders channel's page when that channel is off, else NearSide's notification page; app details as a fallback. */
    fun openSettings(host: Context) {
        val flags = if (host is Activity) 0 else Intent.FLAG_ACTIVITY_NEW_TASK
        val pkg = host.packageName
        try {
            check(Build.VERSION.SDK_INT >= 26)
            val app = host.applicationContext
            val intent = if (app.getSystemService(NotificationManager::class.java).areNotificationsEnabled() && channelOff(app))
                Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_CHANNEL_ID, CHANNEL)
                else Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            host.startActivity(intent.putExtra(Settings.EXTRA_APP_PACKAGE, pkg).addFlags(flags))
        } catch (_: Exception) {
            host.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg")).addFlags(flags))
        }
    }

    /** A personal reminder notification's button: [entry] travels in the intent, so it works with the app gone. */
    fun button(app: Context, action: String, entry: ReminderEntry, until: Long? = null): PendingIntent {
        val intent = Intent(app, NovaReminderActions::class.java).setAction(action)
            .setData(Uri.parse("nova-remind-action://$action/${entry.tag}"))
            .putExtra("tag", entry.tag).putExtra("title", entry.title).putExtra("body", entry.body)
            .putExtra("at", entry.at).putExtra("todo", entry.todo)
        if (until != null) intent.putExtra("until", until)
        return PendingIntent.getBroadcast(app, (entry.tag + action).hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun entry(intent: Intent): ReminderEntry? {
        val tag = intent.getStringExtra("tag")?.takeIf(::valid) ?: return null
        val todo = intent.getStringExtra("todo") ?: return null
        return ReminderEntry(tag, intent.getStringExtra("title") ?: return null, intent.getStringExtra("body") ?: "", intent.getLongExtra("at", 0), todo)
    }
}

class NovaReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val tag = intent.getStringExtra("tag") ?: return
        if (!NovaReminders.valid(tag)) return
        val app = context.applicationContext
        val entry = NovaReminders.fire(app, tag, intent.getLongExtra("at", 0)) ?: return
        if (entry.personal) {
            // The owner set this one by hand: it rings through NearSide's quiet hours.
            if (NovaReminders.notificationsAllowed(app)) NovaScheduleBridge.remindPersonal(app, entry)
            else NovaReminders.record(app, listOf(ReminderMiss(entry.todo, tag, entry.title, entry.at, "notifications_off")))
            return
        }
        var title = entry.title
        var body = entry.body
        // T3 and quiet hours, as for the Space's notices (board B ⑤).
        val prefs = app.getSharedPreferences("nova_push", Context.MODE_PRIVATE)
        if (!prefs.getBoolean("notice_content", true)) NovaSpacePush.generic("reminder", java.util.Locale.getDefault().language == "zh").let { title = it.first; body = it.second }
        val now = java.util.Calendar.getInstance()
        val quiet = NovaSpacePush.quiet(prefs.getString("quiet_start", null), prefs.getString("quiet_end", null), now.get(java.util.Calendar.HOUR_OF_DAY) * 60 + now.get(java.util.Calendar.MINUTE))
        NovaScheduleBridge.remind(app, NovaReminders.notificationTag(tag), title, body, quiet)
    }
}

/** Alarms do not survive a reboot, and an update may drop them: books them again from prefs. */
class NovaReminderBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED && intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        NovaReminders.restore(context.applicationContext)
    }
}

/** A personal reminder's buttons. Not exported: only NearSide's own pending intents reach it. */
class NovaReminderActions : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        val entry = NovaReminders.entry(intent) ?: return
        val todo = entry.todo ?: return
        val now = System.currentTimeMillis()
        if ((intent.action == NovaReminders.DONE || intent.action == NovaReminders.SNOOZE) &&
            NovaReminderPlan.stale(entry.at, NovaReminders.booked(app, entry.tag))) {
            // A banner left from before a reschedule: the newer booking stays untouched.
            app.getSystemService(android.app.NotificationManager::class.java).cancel(NovaReminders.notificationTag(entry.tag), NovaReminders.NOTIFICATION)
            return
        }
        when (intent.action) {
            NovaReminders.DONE -> {
                NovaReminders.press(app, ReminderAction(todo, "done", now, entry.at))
                NovaScheduleBridge.remindAck(app, entry, null)
            }
            NovaReminders.SNOOZE -> {
                val until = NovaReminders.snooze(app, entry, now)
                NovaReminders.press(app, ReminderAction(todo, "snooze", now, entry.at, until))
                NovaScheduleBridge.remindAck(app, entry, until)
            }
            NovaReminders.UNDO_DONE -> {
                NovaReminders.undo(app, todo, "done", now, entry.at, null)
                NovaScheduleBridge.remindPersonal(app, entry)
            }
            NovaReminders.UNDO_SNOOZE -> {
                val until = intent.getLongExtra("until", 0)
                NovaReminders.unsnooze(app, entry.tag, until)
                NovaReminders.undo(app, todo, "snooze", now, entry.at, until)
                NovaScheduleBridge.remindPersonal(app, entry)
            }
            else -> return
        }
        NovaScheduleBridge.reminderAction()
    }
}
