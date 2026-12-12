package com.nova.nova_mobile

import org.json.JSONArray
import org.json.JSONObject

/**
 * One booked reminder, as kept in prefs so a reboot or reinstall can book it again. With [todo] it is a
 * personal reminder (a to-do's `remind_at`); without, a scheduled task's "time's up". [snoozed]: booked
 * natively by "Snooze 10 min", not by Dart.
 */
data class ReminderEntry(val tag: String, val title: String, val body: String, val at: Long, val todo: String? = null, val snoozed: Boolean = false) {
    val personal get() = todo != null
    fun json(): String = JSONObject().put("title", title).put("body", body).put("at", at)
        .apply { if (todo != null) put("todo", todo); if (snoozed) put("snoozed", true) }.toString()

    companion object {
        /**
         * A stored value back to an entry. An older build kept only the due time (a scheduled task's, as
         * personal reminders did not exist): it comes back with [legacy] (the generic reminder text).
         */
        fun parse(tag: String, raw: Any?, legacy: Pair<String, String>? = null): ReminderEntry? {
            if (raw is Long) return legacy?.let { ReminderEntry(tag, it.first, it.second, raw) }
            val text = raw as? String ?: return null
            return runCatching {
                val o = JSONObject(text)
                ReminderEntry(tag, o.getString("title"), o.getString("body"), o.getLong("at"),
                    if (o.has("todo") && !o.isNull("todo")) o.getString("todo") else null, o.optBoolean("snoozed", false))
            }.getOrNull()
        }
    }
}

/** A notification button press waiting for Dart (`takeReminderActions`). */
/** [due]: the booked time of the reminder whose button it was; [at]: when it was pressed. */
data class ReminderAction(val todo: String, val action: String, val at: Long, val due: Long, val until: Long? = null) {
    fun json(): JSONObject = JSONObject().put("todo", todo).put("action", action).put("at", at).put("due", due)
        .apply { if (until != null) put("until", until) }
    fun map(): Map<String, Any?> = mapOf("todo" to todo, "action" to action, "at" to at, "due" to due, "until" to until)

    companion object {
        fun parse(o: JSONObject): ReminderAction? = runCatching {
            ReminderAction(o.getString("todo"), o.getString("action"), o.getLong("at"), o.getLong("due"),
                if (o.has("until") && !o.isNull("until")) o.getLong("until") else null)
        }.getOrNull()
    }
}

/** A personal reminder that never reached the screen (`takeUndelivered`). */
data class ReminderMiss(val todo: String?, val tag: String, val title: String, val at: Long, val reason: String) {
    fun json(): JSONObject = JSONObject().put("tag", tag).put("title", title).put("at", at).put("reason", reason)
        .apply { if (todo != null) put("todo", todo) }
    fun map(): Map<String, Any?> = mapOf("todo" to todo, "tag" to tag, "title" to title, "at" to at, "reason" to reason)

    companion object {
        fun parse(o: JSONObject): ReminderMiss? = runCatching {
            ReminderMiss(if (o.has("todo") && !o.isNull("todo")) o.getString("todo") else null,
                o.getString("tag"), o.getString("title"), o.getLong("at"), o.getString("reason"))
        }.getOrNull()
    }
}

/** The reminder rules that need no Android: what to book, what a reboot missed, how an undo lands. */
object NovaReminderPlan {
    const val LIMIT = 60
    const val SNOOZE_MS = 10 * 60_000L
    /** A native snooze outlives rebooks this long after the press, unless Dart books the tag itself. */
    const val SNOOZE_HOLD_MS = 15 * 60_000L
    /** A booking past due whose (inexact) alarm has not come yet is kept this long. */
    const val OVERDUE_MS = 6 * 60 * 60_000L

    /** The channel's `remind` list: {tag, title, body, at, todo?}. Throws on a malformed item. */
    fun entries(list: List<*>, valid: (String) -> Boolean): List<ReminderEntry> = list.take(LIMIT).map {
        val item = it as Map<*, *>
        val tag = item["tag"] as String
        require(valid(tag))
        val todo = item["todo"] as String?
        require(todo == null || todo.length in 1..128)
        ReminderEntry(tag, (item["title"] as String).take(120), (item["body"] as String).take(240), (item["at"] as Number).toLong(), todo)
    }

    /**
     * What a `remind` call leaves booked, given [listed] (Dart's future entries) and [current] (what prefs hold):
     * - a native snooze Dart has not taken yet replaces the listed entry for its tag; once taken, it stays
     *   until Dart lists that tag itself or [SNOOZE_HOLD_MS] after the press (Dart may not have written it yet);
     * - a personal or snoozed booking already past due whose alarm has not come (inexact while idle) is not
     *   cancelled: Dart lists only future times, and completion withdraws through `dismissReminders` instead.
     *   A scheduled task's is (the task may have been switched off);
     * - everything else is the list.
     * [cleared] (`remind` with `clear: true`, a Space switch) drops everything, late and snoozed ones included;
     * a plain empty list follows the rules above.
     */
    fun rebook(listed: List<ReminderEntry>, current: List<ReminderEntry>, queued: List<ReminderAction>, now: Long, cleared: Boolean = false): List<ReminderEntry> {
        if (cleared) return emptyList()
        val listedTags = listed.map { it.tag }.toSet()
        val snoozes = queued.filter { it.action == "snooze" && it.until != null }
        val snoozed = current.filter { e ->
            e.snoozed && e.todo != null && e.at > now && (snoozes.any { it.todo == e.todo && it.until == e.at } ||
                (e.tag !in listedTags && now - (e.at - SNOOZE_MS) < SNOOZE_HOLD_MS))
        }
        val taken = snoozed.map { it.tag }.toSet()
        val overdue = current.filter { (it.personal || it.snoozed) && it.at <= now && now - it.at < OVERDUE_MS && it.tag !in listedTags && it.tag !in taken }
        return (snoozed + listed.filter { it.tag !in taken }).take(LIMIT) + overdue
    }

    /** After a reboot or reinstall: entries to book again, and the personal ones that came due unseen. */
    fun afterBoot(stored: List<ReminderEntry>, now: Long): Pair<List<ReminderEntry>, List<ReminderEntry>> =
        Pair(stored.filter { it.at > now }.sortedBy { it.at }, stored.filter { it.at <= now && it.personal }.sortedBy { it.at })

    /**
     * Undo of [kind] (`done` or `snooze`): drops the press if Dart has not taken it yet, otherwise queues
     * `undo_<kind>`. A snooze is matched by its [until] too.
     */
    fun undo(queued: List<ReminderAction>, todo: String, kind: String, at: Long, due: Long, until: Long?): List<ReminderAction> {
        val index = queued.indexOfLast { it.todo == todo && it.action == kind && (kind != "snooze" || it.until == until) }
        return if (index >= 0) queued.filterIndexed { i, _ -> i != index } else queued + ReminderAction(todo, "undo_$kind", at, due)
    }

    /**
     * A Done/Snooze press on a banner for [due] while the tag is now booked at a later [booked] time (moved on
     * another device, booked again by Dart): the banner is stale, and the press only takes it away.
     */
    fun stale(due: Long, booked: Long?): Boolean = booked != null && booked > due

    /** `reminderReadiness.notifications`: undecided only on Android 13+ before NearSide ever asked. */
    fun notificationState(sdk: Int, enabled: Boolean, permission: Boolean, asked: Boolean): String = when {
        enabled && (sdk < 33 || permission) -> "granted"
        sdk >= 33 && !permission && !asked -> "undecided"
        else -> "denied"
    }

    fun <T> encode(items: List<T>, json: (T) -> JSONObject): String = JSONArray().apply { items.forEach { put(json(it)) } }.toString()
    fun <T> decode(text: String?, parse: (JSONObject) -> T?): List<T> {
        if (text.isNullOrEmpty()) return emptyList()
        val array = runCatching { JSONArray(text) }.getOrNull() ?: return emptyList()
        return (0 until array.length()).mapNotNull { i -> array.optJSONObject(i)?.let(parse) }
    }
}
