package com.nova.nova_mobile

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime

class LocalEventContractTest {
    private fun action(vararg pairs: Pair<String, Any>) =
        JSONObject().put("tool", "calendar").put("input", JSONObject().apply { pairs.forEach { put(it.first, it.second) } })

    private fun code(block: () -> Unit): String = try { block(); fail("expected failure"); "" } catch (e: LocalEventException) { e.code }

    @Test fun datesReadLikeIosIso8601() {
        assertEquals(Instant.parse("2026-11-28T07:00:00Z"), LocalEventContract.date("2026-11-28T15:00:00+08:00"))
        assertEquals(Instant.parse("2026-11-28T07:00:00Z"), LocalEventContract.date("2026-11-28T07:00:00Z"))
        assertNull(LocalEventContract.date("2026-11-28 15:00"))
        assertNull(LocalEventContract.date(42))
        assertEquals("2026-11-28T07:00:00Z", LocalEventContract.iso(Instant.parse("2026-11-28T07:00:00.900Z").toEpochMilli()))
    }

    @Test fun eventRowHasTheIosShapeAndAVersion() {
        val row = LocalEventContract.event(7, "吃饭", null, 1_764_313_200_000, 1_764_316_800_000, 3, false, true, "国贸", 30)
        assertEquals(setOf("id", "title", "note", "start", "end", "calendar_id", "all_day", "modified_at", "editable", "location", "alarm_minutes", "version"),
            row.keys().asSequence().toSet())
        assertEquals("7", row.getString("id")); assertEquals("3", row.getString("calendar_id")); assertEquals(30, row.getInt("alarm_minutes"))
        val other = LocalEventContract.event(7, "吃饭", null, 1_764_313_200_000, 1_764_316_800_000, 3, false, true, "国贸", 15)
        assertNotEquals(row.getString("version"), other.getString("version"))
        assertFalse(LocalEventContract.event(7, "x", null, 0, 1000, 3, false, true, null, null).has("alarm_minutes"))
    }

    @Test fun reminderRowIsTheIosReminderShape() {
        val row = LocalEventContract.reminder(9, "交房租", "", 1000, 2000, 1, true, now = 5000)
        assertEquals(setOf("id", "title", "note", "completed", "calendar_id", "editable", "modified_at", "due", "version"), row.keys().asSequence().toSet())
        assertTrue(row.getBoolean("completed"))
    }

    @Test fun createAcceptsPlaceAndAlarm() {
        val input = LocalEventContract.checkAction(action("op" to "create", "title" to "吃饭", "start" to "2026-11-28T15:00:00+08:00",
            "end" to "2026-11-28T16:00:00+08:00", "location" to "国贸", "alarm_minutes" to 30), "calendar")
        assertEquals("国贸", input.getString("location"))
    }

    @Test fun invalidWritesAreRefusedWithIosCodes() {
        val ok = arrayOf("op" to "create", "title" to "x", "start" to "2026-11-28T15:00:00Z", "end" to "2026-11-28T16:00:00Z")
        assertEquals("invalid_alarm", code { LocalEventContract.checkAction(action(*ok, "alarm_minutes" to 10081), "calendar") })
        assertEquals("invalid_alarm", code { LocalEventContract.checkAction(action(*ok, "alarm_minutes" to "30"), "calendar") })
        assertEquals("invalid_title", code { LocalEventContract.checkAction(action("op" to "create", "title" to " ", "start" to "2026-11-28T15:00:00Z", "end" to "2026-11-28T16:00:00Z"), "calendar") })
        assertEquals("invalid_location", code { LocalEventContract.checkAction(action(*ok, "location" to "x".repeat(201)), "calendar") })
        assertEquals("invalid_event_dates", code { LocalEventContract.checkAction(action("op" to "create", "title" to "x", "start" to "2026-11-28T16:00:00Z", "end" to "2026-11-28T15:00:00Z"), "calendar") })
        assertEquals("invalid_native_action", code { LocalEventContract.checkAction(action(*ok, "attendees" to "a"), "calendar") })
        assertEquals("invalid_native_action", code { LocalEventContract.checkAction(action(*ok), "reminders") })
        assertEquals("version_required", code { LocalEventContract.checkAction(action("op" to "update", "id" to "1"), "calendar") })
        assertEquals("calendar_required", code { LocalEventContract.checkAction(action(*ok, "id" to "1"), "calendar") })
    }

    @Test fun queryWindowDefaultsToTodayPlus30Days() {
        val now = ZonedDateTime.of(2026, 11, 27, 18, 30, 0, 0, ZoneId.of("Asia/Shanghai"))
        val (from, to) = LocalEventContract.window(JSONObject(), now)
        assertEquals(Instant.parse("2026-11-26T16:00:00Z"), from)
        assertEquals(30L * 86400, to.epochSecond - from.epochSecond)
        assertEquals("invalid_query_dates", code { LocalEventContract.window(JSONObject().put("start", "2026-01-01T00:00:00Z").put("end", "2027-06-01T00:00:00Z"), now) })
        assertEquals("invalid_query_limit", code { LocalEventContract.limit(JSONObject().put("limit", 201)) })
        assertEquals(50, LocalEventContract.limit(JSONObject()))
    }
}
