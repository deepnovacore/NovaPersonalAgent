package com.nova.nova_mobile

import android.content.ContentProviderOperation
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.provider.CalendarContract
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZonedDateTime
import java.util.TimeZone
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class LocalEventException(val code: String) : Exception(code)

/**
 * The platform-free half of [LocalEventTools]: the same input rules, row
 * shapes and version fingerprints as `ios/Runner/LocalEventTools.swift`, so
 * the Dart side reads both alike.
 */
object LocalEventContract {
    private val calendarKeys = setOf("op", "id", "expected_version", "calendar_id", "title", "note", "start", "end", "location", "alarm_minutes")

    /** ISO 8601 with an offset or `Z`, as iOS's ISO8601DateFormatter reads it. */
    fun date(value: Any?): Instant? {
        val text = value as? String ?: return null
        return try { OffsetDateTime.parse(text).toInstant() } catch (_: Exception) {
            try { Instant.parse(text) } catch (_: Exception) { null }
        }
    }

    /** iOS formats without fractional seconds, in UTC. */
    fun iso(millis: Long): String = Instant.ofEpochSecond(Math.floorDiv(millis, 1000L)).toString()

    /** Sorted-key JSON, then SHA-256: any change of a field changes it. */
    fun fingerprint(row: JSONObject): String {
        val text = canonical(row)
        return MessageDigest.getInstance("SHA-256").digest(text.toByteArray()).joinToString("") { "%02x".format(it) }
    }

    private fun canonical(value: Any?): String = when (value) {
        is JSONObject -> value.keys().asSequence().sorted().joinToString(",", "{", "}") { JSONObject.quote(it) + ":" + canonical(value.get(it)) }
        is JSONArray -> (0 until value.length()).joinToString(",", "[", "]") { canonical(value.get(it)) }
        is String -> JSONObject.quote(value)
        null, JSONObject.NULL -> "null"
        else -> value.toString()
    }

    fun withVersion(row: JSONObject): JSONObject = row.put("version", fingerprint(row))

    /** Parses and checks a write the way iOS validates it before approval. */
    fun checkAction(action: JSONObject, scope: String): JSONObject {
        if (scope != "calendar") throw LocalEventException("invalid_native_action")
        if (!action.keys().asSequence().all { it == "tool" || it == "input" } || action.optString("tool") != scope) throw LocalEventException("invalid_native_action")
        val input = action.optJSONObject("input") ?: throw LocalEventException("invalid_native_action")
        val op = input.optString("op")
        if (op !in setOf("create", "update") || !input.keys().asSequence().all { it in calendarKeys }) throw LocalEventException("invalid_native_action")
        if (input.has("alarm_minutes")) {
            val alarm = input.get("alarm_minutes")
            if (alarm !is Int || alarm !in 0..10080) throw LocalEventException("invalid_alarm")
        }
        for ((key, limit) in listOf("title" to 200, "note" to 4000, "location" to 200)) {
            if (!input.has(key)) continue
            val value = input.get(key) as? String ?: throw LocalEventException("invalid_$key")
            if (value.length > limit || key == "title" && value.isBlank()) throw LocalEventException("invalid_$key")
        }
        if (op == "create") {
            if (input.has("id") || input.has("expected_version") || input.opt("title") !is String) throw LocalEventException("calendar_required")
            if (input.has("calendar_id") && input.opt("calendar_id") !is String) throw LocalEventException("calendar_required")
            val start = date(input.opt("start")); val end = date(input.opt("end"))
            if (start == null || end == null || !end.isAfter(start)) throw LocalEventException("invalid_event_dates")
        } else {
            if (input.has("calendar_id") || input.opt("id") !is String || input.opt("expected_version") !is String) throw LocalEventException("version_required")
            if (input.has("start") && date(input.opt("start")) == null || input.has("end") && date(input.opt("end")) == null) throw LocalEventException("invalid_event_dates")
        }
        return input
    }

    /** The query window: [start, end) as given, else today through 30 days. */
    fun window(input: JSONObject, now: ZonedDateTime = ZonedDateTime.now()): Pair<Instant, Instant> {
        val from = if (input.has("start")) date(input.opt("start")) else now.toLocalDate().atStartOfDay(now.zone).toInstant()
        val to = if (input.has("end")) date(input.opt("end")) else from?.plusSeconds(30L * 86400)
        if (from == null || to == null || !to.isAfter(from) || to.epochSecond - from.epochSecond > 366L * 86400) throw LocalEventException("invalid_query_dates")
        return from to to
    }

    fun limit(input: JSONObject): Int {
        val value = if (input.has("limit")) input.get("limit") else 50
        if (value !is Int || value !in 1..200) throw LocalEventException("invalid_query_limit")
        return value
    }

    fun event(id: Long, title: String?, note: String?, start: Long, end: Long, calendarId: Long, allDay: Boolean, editable: Boolean,
              location: String?, alarmMinutes: Int?): JSONObject {
        val row = JSONObject().put("id", id.toString()).put("title", title ?: "").put("note", note ?: "")
            .put("start", iso(start)).put("end", iso(end)).put("calendar_id", calendarId.toString()).put("all_day", allDay)
            .put("modified_at", "").put("editable", editable).put("location", location ?: "")
        if (alarmMinutes != null && alarmMinutes >= 0) row.put("alarm_minutes", alarmMinutes)
        return withVersion(row)
    }

    /** A NearSide reminder kept as a calendar event with an alert, in the iOS reminder shape. */
    fun reminder(id: Long, title: String?, note: String?, start: Long, end: Long, calendarId: Long, editable: Boolean, now: Long): JSONObject =
        withVersion(JSONObject().put("id", id.toString()).put("title", title ?: "").put("note", note ?: "")
            .put("completed", end < now).put("calendar_id", calendarId.toString()).put("editable", editable)
            .put("modified_at", "").put("due", iso(start)))
}

/**
 * System Calendar through CalendarContract, the Android half of the iOS
 * EventKit tools. Android has no Reminders app: reminders are the events
 * NearSide wrote with an alert, marked with NearSide's package.
 */
class LocalEventTools(context: Context) {
    private companion object { val writes = Any() }
    private val app = context.applicationContext
    private val resolver get() = app.contentResolver

    /** Like iOS: settled answers say where to go; only an explicit ask on screen prompts. */
    fun permission(scope: String, requestIfNeeded: Boolean) {
        when (NovaPermissions.status(app, "calendar")) {
            "granted" -> return
            "denied" -> throw LocalEventException("permission_required_in_settings")
        }
        if (!requestIfNeeded) throw LocalEventException("foreground_required")
        val answered = CountDownLatch(1)
        var shown = false
        NovaPermissions.request(app, "calendar") { shown = it; answered.countDown() }
        if (!answered.await(120, TimeUnit.SECONDS)) throw LocalEventException("permission_request_failed")
        if (NovaPermissions.status(app, "calendar") == "granted") return
        // No dialog came up (NearSide left the screen): not the user's answer.
        if (!shown) throw LocalEventException("foreground_required")
        // Asked and still not granted: the user said no, even where Android would ask again.
        throw LocalEventException("permission_denied")
    }

    /** The write itself never prompts: a dialog could outlive the chat's tool deadline. */
    fun requireGranted() {
        if (NovaPermissions.status(app, "calendar") != "granted") throw LocalEventException("calendar_permission_required")
    }

    private fun calendars(): JSONArray {
        val rows = JSONArray()
        resolver.query(CalendarContract.Calendars.CONTENT_URI,
            arrayOf(CalendarContract.Calendars._ID, CalendarContract.Calendars.CALENDAR_DISPLAY_NAME, CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL),
            "${CalendarContract.Calendars.VISIBLE}=1", null, null)?.use { c ->
            while (c.moveToNext()) rows.put(JSONObject().put("id", c.getLong(0).toString()).put("title", c.getString(1) ?: "")
                .put("editable", c.getInt(2) >= CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR))
        }
        return rows
    }

    /**
     * Public-holiday and solar-term calendars, left out of the timeline
     * (skip_holidays): they say nothing about the user. Same pattern as iOS's
     * LocalEventTools.holidayCalendar.
     */
    private fun holidayCalendars(): Set<Long> {
        val ids = mutableSetOf<Long>()
        val pattern = Regex("节假日|节气|假期|農曆|农历|holiday|solar term", RegexOption.IGNORE_CASE)
        resolver.query(CalendarContract.Calendars.CONTENT_URI,
            arrayOf(CalendarContract.Calendars._ID, CalendarContract.Calendars.CALENDAR_DISPLAY_NAME, CalendarContract.Calendars.OWNER_ACCOUNT),
            null, null, null)?.use { c ->
            while (c.moveToNext()) {
                if (pattern.containsMatchIn(c.getString(1) ?: "") || pattern.containsMatchIn(c.getString(2) ?: "")) ids.add(c.getLong(0))
            }
        }
        return ids
    }

    private fun editableCalendars(): Set<Long> {
        val ids = mutableSetOf<Long>()
        val all = calendars()
        for (i in 0 until all.length()) all.getJSONObject(i).takeIf { it.getBoolean("editable") }?.let { ids.add(it.getString("id").toLong()) }
        return ids
    }

    /** The primary editable calendar, else the first editable one. */
    private fun defaultCalendar(): Long? {
        resolver.query(CalendarContract.Calendars.CONTENT_URI, arrayOf(CalendarContract.Calendars._ID),
            "${CalendarContract.Calendars.VISIBLE}=1 AND ${CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL}>=${CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR}",
            null, "${CalendarContract.Calendars.IS_PRIMARY} DESC, ${CalendarContract.Calendars._ID} ASC")?.use { c ->
            if (c.moveToFirst()) return c.getLong(0)
        }
        return null
    }

    private fun alarmMinutes(eventId: Long): Int? {
        CalendarContract.Reminders.query(resolver, eventId, arrayOf(CalendarContract.Reminders.MINUTES, CalendarContract.Reminders.METHOD))?.use { c ->
            while (c.moveToNext()) if (c.getInt(0) >= 0) return c.getInt(0)
        }
        return null
    }

    private fun hasAttendees(eventId: Long): Boolean {
        // Anyone but the organizer makes it shared; an unreadable list counts as shared.
        CalendarContract.Attendees.query(resolver, eventId, arrayOf(CalendarContract.Attendees.ATTENDEE_RELATIONSHIP))?.use { c ->
            while (c.moveToNext()) if (c.getInt(0) != CalendarContract.Attendees.RELATIONSHIP_ORGANIZER) return true
            return false
        }
        return true
    }

    private val eventColumns = arrayOf(CalendarContract.Events._ID, CalendarContract.Events.TITLE, CalendarContract.Events.DESCRIPTION,
        CalendarContract.Events.DTSTART, CalendarContract.Events.DTEND, CalendarContract.Events.CALENDAR_ID, CalendarContract.Events.ALL_DAY,
        CalendarContract.Events.EVENT_LOCATION, CalendarContract.Events.RRULE, CalendarContract.Events.RDATE, CalendarContract.Events.ORIGINAL_ID)

    private fun eventRow(c: Cursor, editableCalendars: Set<Long>, begin: Long? = null, finish: Long? = null): JSONObject {
        val id = c.getLong(0)
        val start = begin ?: c.getLong(3)
        val end = finish ?: if (c.isNull(4)) start else c.getLong(4)
        // A series (RRULE or RDATE) or one changed occurrence of it is never edited here.
        val recurring = !c.getString(8).isNullOrEmpty() || !c.getString(9).isNullOrEmpty() || !c.isNull(10)
        val editable = c.getLong(5) in editableCalendars && !recurring && !hasAttendees(id)
        return LocalEventContract.event(id, c.getString(1), c.getString(2), start, end, c.getLong(5), c.getInt(6) == 1, editable,
            c.getString(7), alarmMinutes(id))
    }

    /** The provider's own values behind an event's version, for the write's assertion. */
    private fun rawState(id: Long): Pair<ContentValues, Int>? {
        val columns = arrayOf(CalendarContract.Events.TITLE, CalendarContract.Events.DESCRIPTION, CalendarContract.Events.DTSTART,
            CalendarContract.Events.DTEND, CalendarContract.Events.EVENT_LOCATION, CalendarContract.Events.CALENDAR_ID, CalendarContract.Events.ALL_DAY,
            CalendarContract.Events.RRULE, CalendarContract.Events.RDATE)
        val values = ContentValues()
        resolver.query(ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, id), columns, "${CalendarContract.Events.DELETED}=0", null, null)?.use { c ->
            if (!c.moveToFirst()) return null
            columns.forEachIndexed { i, name -> values.put(name, c.getString(i)) }
        } ?: return null
        val alarms = CalendarContract.Reminders.query(resolver, id, arrayOf(CalendarContract.Reminders._ID))?.use { it.count } ?: return null
        return values to alarms
    }

    private fun event(id: Long): JSONObject? {
        resolver.query(ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, id), eventColumns,
            "${CalendarContract.Events.DELETED}=0", null, null)?.use { c ->
            if (c.moveToFirst()) return eventRow(c, editableCalendars())
        }
        return null
    }

    fun observe(scope: String, input: JSONObject = JSONObject()): JSONObject {
        val limit = LocalEventContract.limit(input)
        val includeCompleted = input.optBoolean("include_completed", false)
        val editable = editableCalendars()
        val rows = JSONArray()
        // More found than `limit`: what the rows lack was not deleted (the `sources` log must not delete it).
        var truncated = false
        if (scope == "calendar") {
            val (from, to) = LocalEventContract.window(input)
            val builder = CalendarContract.Instances.CONTENT_URI.buildUpon()
            ContentUris.appendId(builder, from.toEpochMilli()); ContentUris.appendId(builder, to.toEpochMilli())
            val columns = arrayOf(CalendarContract.Instances.EVENT_ID, CalendarContract.Instances.TITLE, CalendarContract.Instances.DESCRIPTION,
                CalendarContract.Instances.DTSTART, CalendarContract.Instances.DTEND, CalendarContract.Instances.CALENDAR_ID,
                CalendarContract.Instances.ALL_DAY, CalendarContract.Instances.EVENT_LOCATION, CalendarContract.Instances.RRULE,
                CalendarContract.Instances.RDATE, CalendarContract.Instances.ORIGINAL_ID, CalendarContract.Instances.BEGIN, CalendarContract.Instances.END)
            val cursor = resolver.query(builder.build(), columns, "${CalendarContract.Instances.VISIBLE}=1", null, "${CalendarContract.Instances.BEGIN} ASC")
                ?: throw LocalEventException("native_query_failed")
            val skipped = if (input.optBoolean("skip_holidays", false)) holidayCalendars() else emptySet()
            cursor.use { c ->
                while (c.moveToNext()) {
                    if (c.getLong(5) in skipped) continue
                    if (rows.length() >= limit) { truncated = true; break }
                    rows.put(eventRow(c, editable, c.getLong(11), c.getLong(12)))
                }
            }
        } else {
            val now = System.currentTimeMillis()
            var selection = "${CalendarContract.Events.CUSTOM_APP_PACKAGE}=? AND ${CalendarContract.Events.HAS_ALARM}=1 AND ${CalendarContract.Events.DELETED}=0"
            val args = mutableListOf(app.packageName)
            if (!includeCompleted) { selection += " AND ${CalendarContract.Events.DTEND}>=?"; args.add(now.toString()) }
            val cursor = resolver.query(CalendarContract.Events.CONTENT_URI, eventColumns, selection, args.toTypedArray(), "${CalendarContract.Events._ID} DESC")
                ?: throw LocalEventException("native_query_failed")
            cursor.use { c ->
                while (c.moveToNext()) {
                    if (rows.length() >= limit) { truncated = true; break }
                    val start = c.getLong(3)
                    val series = !c.getString(8).isNullOrEmpty() || !c.getString(9).isNullOrEmpty()
                    rows.put(LocalEventContract.reminder(c.getLong(0), c.getString(1), c.getString(2), start, if (c.isNull(4)) start else c.getLong(4),
                        c.getLong(5), c.getLong(5) in editable && !series, now))
                }
            }
        }
        return JSONObject().put("scope", scope).put("available", true).put("items", rows).put("limit", limit).put("truncated", truncated)
            .put("window", if (scope == "calendar") "requested_range_or_next_30_days" else if (includeCompleted) "all" else "incomplete")
            .put("calendars", calendars())
    }

    /** A checked write: the input, the calendar a create goes to, the event an update changes and its raw state. */
    class Checked(val input: JSONObject, val calendar: Long?, val existing: JSONObject?, val raw: Pair<ContentValues, Int>? = null)

    /** Validation runs before approval and again right before the write. */
    fun validate(action: JSONObject, scope: String): Checked {
        val input = LocalEventContract.checkAction(action, scope)
        if (input.getString("op") == "create") {
            val calendar = if (input.has("calendar_id")) input.getString("calendar_id").toLongOrNull() else defaultCalendar()
            if (calendar == null || calendar !in editableCalendars()) throw LocalEventException("calendar_required")
            return Checked(input, calendar, null)
        }
        val eventId = input.getString("id").toLongOrNull() ?: throw LocalEventException("item_not_found")
        val raw = rawState(eventId) ?: throw LocalEventException("item_not_found")
        val existing = event(eventId) ?: throw LocalEventException("item_not_found")
        val start = LocalEventContract.date(input.opt("start")) ?: LocalEventContract.date(existing.getString("start"))
        val end = LocalEventContract.date(input.opt("end")) ?: LocalEventContract.date(existing.getString("end"))
        if (start == null || end == null || !end.isAfter(start)) throw LocalEventException("invalid_event_dates")
        if (!existing.getBoolean("editable") || existing.getString("version") != input.getString("expected_version")) throw LocalEventException("version_conflict")
        return Checked(input, null, existing, raw)
    }

    /**
     * One provider batch: the event and its alert land together or not at
     * all. An update first asserts the event still starts when it did at the
     * check, so a concurrent move fails the batch instead of being
     * overwritten; NearSide's own writes are serialized.
     */
    fun execute(action: JSONObject, scope: String, beforeWrite: () -> Unit = {}): JSONObject = synchronized(writes) {
        val checked = validate(action, scope)
        val input = checked.input
        val create = checked.existing == null
        val values = ContentValues()
        if (input.has("title")) values.put(CalendarContract.Events.TITLE, input.getString("title"))
        if (input.has("note")) values.put(CalendarContract.Events.DESCRIPTION, input.getString("note"))
        LocalEventContract.date(input.opt("start"))?.let { values.put(CalendarContract.Events.DTSTART, it.toEpochMilli()) }
        LocalEventContract.date(input.opt("end"))?.let { values.put(CalendarContract.Events.DTEND, it.toEpochMilli()) }
        if (input.has("location")) values.put(CalendarContract.Events.EVENT_LOCATION, input.getString("location").ifEmpty { null })
        val alarm = if (input.has("alarm_minutes")) ContentValues().apply {
            put(CalendarContract.Reminders.MINUTES, input.getInt("alarm_minutes"))
            put(CalendarContract.Reminders.METHOD, CalendarContract.Reminders.METHOD_ALERT)
        } else null
        val ops = ArrayList<ContentProviderOperation>()
        var id: Long? = null
        if (create) {
            values.put(CalendarContract.Events.CALENDAR_ID, checked.calendar!!)
            values.put(CalendarContract.Events.EVENT_TIMEZONE, TimeZone.getDefault().id)
            // Marks it as NearSide's: the reminders scope lists these.
            values.put(CalendarContract.Events.CUSTOM_APP_PACKAGE, app.packageName)
            values.put(CalendarContract.Events.CUSTOM_APP_URI, "nova://calendar")
            ops.add(ContentProviderOperation.newInsert(CalendarContract.Events.CONTENT_URI).withValues(values).build())
            if (alarm != null) ops.add(ContentProviderOperation.newInsert(CalendarContract.Reminders.CONTENT_URI).withValues(alarm)
                .withValueBackReference(CalendarContract.Reminders.EVENT_ID, 0).build())
        } else {
            val eventId = input.getString("id").toLong()
            id = eventId
            val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, eventId)
            // Every field behind the checked version, as the provider stored it,
            // and the alert rows: any change since the check fails the batch.
            val (raw, alarms) = checked.raw!!
            ops.add(ContentProviderOperation.newAssertQuery(uri).withValues(raw).withExpectedCount(1).build())
            ops.add(ContentProviderOperation.newAssertQuery(CalendarContract.Reminders.CONTENT_URI)
                .withSelection("${CalendarContract.Reminders.EVENT_ID}=?", arrayOf(eventId.toString())).withExpectedCount(alarms).build())
            if (values.size() > 0) ops.add(ContentProviderOperation.newUpdate(uri).withValues(values).withExpectedCount(1).build())
            if (alarm != null) {
                ops.add(ContentProviderOperation.newDelete(CalendarContract.Reminders.CONTENT_URI)
                    .withSelection("${CalendarContract.Reminders.EVENT_ID}=?", arrayOf(eventId.toString())).build())
                alarm.put(CalendarContract.Reminders.EVENT_ID, eventId)
                ops.add(ContentProviderOperation.newInsert(CalendarContract.Reminders.CONTENT_URI).withValues(alarm).build())
            }
        }
        if (ops.size > (if (create) 0 else 2)) {
            beforeWrite()
            val results = try { resolver.applyBatch(CalendarContract.AUTHORITY, ops) } catch (error: android.content.OperationApplicationException) {
                // The calendar provider applies a batch in one transaction, so a
                // failed assertion changed nothing; a changed event says it was another writer.
                if (!create && rawState(id!!)?.let { it != checked.raw } != false) throw LocalEventException("version_conflict")
                throw LocalEventException("action_outcome_unknown")
            } catch (_: Exception) { throw LocalEventException("action_outcome_unknown") }
            if (create) id = results.firstOrNull()?.uri?.let { ContentUris.parseId(it) }
        }
        event(id ?: throw LocalEventException("action_outcome_unknown")) ?: throw LocalEventException("action_outcome_unknown")
    }

    /** Client Space `reminder.create`: an event at [due] (or now + 1 h) with an alert at its start. */
    fun createReminder(title: String, due: Instant?): JSONObject {
        val start = due ?: Instant.now().plusSeconds(3600)
        val action = JSONObject().put("tool", "calendar").put("input", JSONObject().put("op", "create").put("title", title)
            .put("start", start.toString()).put("end", start.plusSeconds(1800).toString()).put("alarm_minutes", 0))
        return execute(action, "calendar")
    }
}
