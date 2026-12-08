package com.nova.nova_mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class NovaReminderPlanTest {
    private val todo = "todo-" + "a".repeat(40)

    @Test fun entryRoundTripsAndOlderValuesAreIgnored() {
        val personal = ReminderEntry(todo, "交房租", "15:00 · 到点了", 1_700_000_000_000, "t1")
        val task = ReminderEntry("task_1", "日报", "", 1_700_000_000_001)
        assertEquals(personal, ReminderEntry.parse(todo, personal.json()))
        assertEquals(task, ReminderEntry.parse("task_1", task.json()))
        assertNull(ReminderEntry.parse("task_1", "{broken"))
        val snoozed = personal.copy(snoozed = true)
        assertEquals(snoozed, ReminderEntry.parse(todo, snoozed.json()))
    }

    @Test fun olderBareDueTimesMigrateWithGenericText() {
        assertNull(ReminderEntry.parse("task_1", 1_700_000_000_000L))
        val migrated = ReminderEntry.parse("task_1", 1_700_000_000_000L, "到点了" to "打开 NearSide 查看")
        assertEquals(ReminderEntry("task_1", "到点了", "打开 NearSide 查看", 1_700_000_000_000L), migrated)
        // Written back in full, it reads the same without the fallback.
        assertEquals(migrated, ReminderEntry.parse("task_1", migrated!!.json()))
    }

    @Test fun channelListParsesTodoAndRejectsBadItems() {
        val valid = { t: String -> NovaReminders.valid(t) }
        val list = listOf(
            mapOf("tag" to todo, "title" to "x".repeat(200), "body" to "b", "at" to 5, "todo" to "t1"),
            mapOf("tag" to "task_1", "title" to "t", "body" to "b", "at" to 6L))
        val parsed = NovaReminderPlan.entries(list, valid)
        assertEquals(120, parsed[0].title.length)
        assertEquals("t1", parsed[0].todo)
        assertNull(parsed[1].todo)
        assertEquals(60, NovaReminderPlan.entries(List(70) { list[1] }, valid).size)
        assertThrows(Exception::class.java) { NovaReminderPlan.entries(listOf(mapOf("tag" to "bad tag", "title" to "", "body" to "", "at" to 1)), valid) }
        assertThrows(Exception::class.java) { NovaReminderPlan.entries(listOf(list[1] + ("todo" to "")), valid) }
    }

    @Test fun bootSplitsFutureFromMissedPersonal() {
        val now = 1_000L
        val stored = listOf(
            ReminderEntry("a", "past personal", "", 900, "t1"),
            ReminderEntry("b", "past task", "", 800),
            ReminderEntry("c", "future task", "", 2_000),
            ReminderEntry("d", "future personal", "", 1_500, "t2"),
            ReminderEntry("e", "earlier personal", "", 100, "t3"))
        val (future, missed) = NovaReminderPlan.afterBoot(stored, now)
        assertEquals(listOf("d", "c"), future.map { it.tag })
        assertEquals(listOf("e", "a"), missed.map { it.tag })
    }

    @Test fun nativeSnoozeSurvivesRebooks() {
        val min = 60_000L
        val pressed = 100 * min
        val snoozed = ReminderEntry(todo, "交房租", "", pressed + 10 * min, "t1", snoozed = true)
        val task = ReminderEntry("task_1", "日报", "", pressed + 60 * min)
        val queued = listOf(ReminderAction("t1", "snooze", pressed, pressed - min, snoozed.at))
        // Queued: replaces even a listed entry for the tag.
        val listedAgain = ReminderEntry(todo, "交房租", "", pressed + 30 * min, "t1")
        assertEquals(listOf(snoozed, task), NovaReminderPlan.rebook(listOf(listedAgain, task), listOf(snoozed), queued, pressed + min))
        // Taken, Dart's list not yet showing it: kept while within the hold.
        assertEquals(listOf(snoozed, task), NovaReminderPlan.rebook(listOf(task), listOf(snoozed), emptyList(), pressed + 2 * min))
        // Taken, and Dart lists the tag with its own time: Dart wins.
        assertEquals(listOf(listedAgain, task), NovaReminderPlan.rebook(listOf(listedAgain, task), listOf(snoozed), emptyList(), pressed + 2 * min))
        // A Dart booking (not snoozed) is never kept against the list.
        assertEquals(listOf(task), NovaReminderPlan.rebook(listOf(task), listOf(snoozed.copy(snoozed = false)), emptyList(), pressed + 2 * min))
    }

    @Test fun overdueBookingIsNotCancelledByARebook() {
        val now = 10_000_000L
        val late = ReminderEntry(todo, "交房租", "", now - 60_000, "t1")
        val ancient = ReminderEntry("task_old", "旧", "", now - NovaReminderPlan.OVERDUE_MS - 1)
        val future = ReminderEntry("task_1", "日报", "", now + 60_000)
        assertEquals(listOf(future, late), NovaReminderPlan.rebook(listOf(future), listOf(late, ancient), emptyList(), now))
        // A scheduled task's late booking is not kept (the task may be off); a late native snooze is.
        val lateTask = ReminderEntry("task_2", "周报", "", now - 60_000)
        val lateSnooze = ReminderEntry("todo-" + "b".repeat(40), "取快递", "", now - 60_000, "t2", snoozed = true)
        assertEquals(listOf(future, lateSnooze), NovaReminderPlan.rebook(listOf(future), listOf(lateTask, lateSnooze), emptyList(), now))
        // A plain empty list keeps them by the same rules; only `clear` drops everything.
        val pendingSnooze = lateSnooze.copy(at = now + 60_000)
        val queued = listOf(ReminderAction("t2", "snooze", now, now - 1, pendingSnooze.at))
        assertEquals(listOf(pendingSnooze, late), NovaReminderPlan.rebook(emptyList(), listOf(late, pendingSnooze, lateTask), queued, now))
        assertEquals(emptyList<ReminderEntry>(), NovaReminderPlan.rebook(emptyList(), listOf(late, pendingSnooze), queued, now, cleared = true))
        // Dart booked the tag again: the new time replaces the late one.
        val moved = late.copy(at = now + 120_000)
        assertEquals(listOf(moved), NovaReminderPlan.rebook(listOf(moved), listOf(late), emptyList(), now))
    }

    @Test fun pressOnABannerFromBeforeARescheduleIsStale() {
        assertEquals(false, NovaReminderPlan.stale(1_000, null)) // already fired: nothing booked
        assertEquals(false, NovaReminderPlan.stale(1_000, 1_000)) // the same booking
        assertEquals(true, NovaReminderPlan.stale(1_000, 5_000)) // moved later elsewhere
        assertEquals(false, NovaReminderPlan.stale(5_000, 1_000)) // an older booking is not newer
    }

    @Test fun undoDropsAnUntakenPressOrQueuesTheUndo() {
        val done = ReminderAction("t1", "done", 10, 5)
        val snooze = ReminderAction("t2", "snooze", 11, 6, 611)
        assertEquals(listOf(snooze), NovaReminderPlan.undo(listOf(done, snooze), "t1", "done", 20, 5, null))
        assertEquals(listOf(done), NovaReminderPlan.undo(listOf(done, snooze), "t2", "snooze", 20, 6, 611))
        assertEquals(listOf(ReminderAction("t1", "undo_done", 20, 5)), NovaReminderPlan.undo(emptyList(), "t1", "done", 20, 5, null))
        assertEquals(listOf(snooze, ReminderAction("t2", "undo_snooze", 20, 6)), NovaReminderPlan.undo(listOf(snooze), "t2", "snooze", 20, 6, 999))
    }

    @Test fun queuesRoundTripThroughJson() {
        val actions = listOf(ReminderAction("t1", "done", 10, 5), ReminderAction("t2", "snooze", 11, 6, 611))
        assertEquals(actions, NovaReminderPlan.decode(NovaReminderPlan.encode(actions, ReminderAction::json), ReminderAction::parse))
        val misses = listOf(ReminderMiss("t1", todo, "交房租", 5, "missed_while_off"), ReminderMiss(null, "task_1", "日报", 6, "notifications_off"))
        assertEquals(misses, NovaReminderPlan.decode(NovaReminderPlan.encode(misses, ReminderMiss::json), ReminderMiss::parse))
        assertEquals(mapOf("todo" to "t2", "action" to "snooze", "at" to 11L, "due" to 6L, "until" to 611L), actions[1].map())
        assertEquals(emptyList<ReminderAction>(), NovaReminderPlan.decode(null, ReminderAction::parse))
        assertEquals(emptyList<ReminderAction>(), NovaReminderPlan.decode("not json", ReminderAction::parse))
    }

    @Test fun notificationReadiness() {
        assertEquals("granted", NovaReminderPlan.notificationState(32, enabled = true, permission = true, asked = false))
        assertEquals("denied", NovaReminderPlan.notificationState(32, enabled = false, permission = true, asked = false))
        assertEquals("undecided", NovaReminderPlan.notificationState(34, enabled = false, permission = false, asked = false))
        assertEquals("denied", NovaReminderPlan.notificationState(34, enabled = false, permission = false, asked = true))
        assertEquals("granted", NovaReminderPlan.notificationState(34, enabled = true, permission = true, asked = true))
        assertEquals("denied", NovaReminderPlan.notificationState(34, enabled = false, permission = true, asked = true))
    }
}
