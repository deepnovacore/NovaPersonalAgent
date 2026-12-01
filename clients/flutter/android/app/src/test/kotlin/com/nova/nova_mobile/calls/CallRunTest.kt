package com.nova.nova_mobile.calls

import android.telecom.DisconnectCause
import java.io.File
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import javax.xml.parsers.DocumentBuilderFactory

class CallRunTest {
    private fun number(input: String) = (CallNumbers.dialable(input) as CallNumbers.Result.Number).number
    private fun refusal(input: String) = (CallNumbers.dialable(input) as CallNumbers.Result.Refused).code

    @Test fun plainNumbersAreNormalised() {
        assertEquals("10086", number("10086"))
        assertEquals("+15555550100", number("+1 (555) 555-0100"))
        assertEquals("5555550100", number("555.555.0100"))
        assertEquals("95588", number(" 955 88 "))
        assertEquals("123", number("123"))
        assertEquals("+123456789012345", number("+123456789012345"))
    }

    @Test fun controlCodesAreNeverDialled() {
        for (input in listOf("*#06#", "*21*10086#", "10086,1", "10086;2", "1008p6", "1008w6", "10086#", "tel:10086", "abc", "１００八六"))
            assertEquals(input, "special_code", refusal(input))
    }

    @Test fun malformedNumbersAreInvalid() {
        for (input in listOf("", "  ", "12", "+12", "1234567890123456", "1+0086", "++10086", "10086+", "1008６", "100_86", "10086/1"))
            assertEquals(input, "invalid_number", refusal(input))
    }

    @Test fun emergencyNumbersAreRefusedWithAndWithoutChinaPrefix() {
        for (n in listOf("110", "119", "120", "122", "112", "911", "999", "000", "108", "118")) {
            assertEquals(n, "emergency_number", refusal(n))
            assertEquals(n, "emergency_number", refusal("+86$n"))
            assertEquals(n, "emergency_number", refusal("0086 $n"))
            assertEquals(n, "emergency_number", refusal("+$n"))
        }
        assertEquals("emergency_number", refusal("1-1-0"))
        assertEquals("11086", number("11086"))
        assertEquals("+861100", number("+861100"))
        assertEquals("86110", number("86110"))
    }

    @Test fun dtmfDigits() {
        assertTrue(CallNumbers.dtmfValid("0123456789*#"))
        assertTrue(CallNumbers.dtmfValid("1".repeat(32)))
        assertFalse(CallNumbers.dtmfValid("1".repeat(33)))
        assertFalse(CallNumbers.dtmfValid(""))
        for (bad in listOf("1a", "1,2", "1;", "p", "+1", " 1", "A", "1-2")) assertFalse(bad, CallNumbers.dtmfValid(bad))
    }

    private fun bytes(range: IntRange) = ByteArray(range.count()) { (range.first + it).toByte() }

    @Test fun uplinkDropsOldestAudioWhenFull() {
        val up = Uplink(cap = 10, frame = 4)
        up.offer(bytes(1..8))
        up.offer(bytes(9..12))
        assertEquals(2L, up.dropped)
        assertEquals(10, up.queued())
        assertArrayEquals(bytes(3..6), up.next()!!.pcm)
        assertArrayEquals(bytes(7..10), up.next()!!.pcm)
    }

    @Test fun uplinkOverflowKeepsWholeSamples() {
        val up = Uplink(cap = 10, frame = 4)
        up.offer(bytes(1..9))
        up.offer(bytes(10..11))
        assertEquals(2L, up.dropped)
        assertEquals(9, up.queued())
        assertArrayEquals(bytes(3..6), up.next()!!.pcm)
    }

    @Test fun uplinkChunkLargerThanCapKeepsItsNewestAudio() {
        val up = Uplink(cap = 8, frame = 4)
        up.offer(bytes(1..2))
        up.offer(bytes(1..12))
        assertEquals(6L, up.dropped)
        assertArrayEquals(bytes(5..8), up.next()!!.pcm)
        assertArrayEquals(bytes(9..12), up.next()!!.pcm)
    }

    @Test fun uplinkWrapsAroundTheRing() {
        val up = Uplink(cap = 8, frame = 4)
        up.offer(bytes(1..6)); up.next()
        up.offer(bytes(7..12))
        assertArrayEquals(bytes(5..8), up.next()!!.pcm)
        assertArrayEquals(bytes(9..12), up.next()!!.pcm)
        assertNull(up.next())
    }

    @Test fun partialTailWaitsOneTickThenGoesOutPadded() {
        val up = Uplink(cap = 100, frame = 4)
        up.offer(bytes(1..6))
        assertArrayEquals(bytes(1..4), up.next()!!.pcm)
        assertNull(up.next())
        val tail = up.next()!!
        assertArrayEquals(byteArrayOf(5, 6, 0, 0), tail.pcm)
        assertEquals(2, tail.audio)
        assertNull(up.next())
    }

    @Test fun partialTailJoinsAudioThatArrivesInTime() {
        val up = Uplink(cap = 100, frame = 4)
        up.offer(bytes(1..2))
        assertNull(up.next())
        up.offer(bytes(3..4))
        assertArrayEquals(bytes(1..4), up.next()!!.pcm)
    }

    @Test fun interruptClearsQueueAndReportsWhatWasSent() {
        val up = Uplink()
        up.offer(ByteArray(960 * 10))
        repeat(3) { up.sent(up.next()!!.audio) }
        assertEquals(60, up.interrupt())
        assertEquals(0, up.queued())
        assertNull(up.next())
        assertNull(up.idle())
        up.offer(ByteArray(960)); up.sent(up.next()!!.audio)
        assertEquals(Played(20, true), up.idle())
    }

    @Test fun playedIsReportedEvery200MsAndOnceWhenDrained() {
        val up = Uplink()
        up.offer(ByteArray(48 * 1000 + 480))
        val reports = ArrayList<Played>()
        while (true) {
            val frame = up.next() ?: (up.next() ?: break)
            up.sent(frame.audio)?.let(reports::add)
        }
        assertEquals(listOf(200, 400, 600, 800, 1000).map { Played(it, false) }, reports)
        assertEquals(Played(1010, true), up.idle())
        assertNull(up.idle())
    }

    @Test fun drainedWaitsForThePartialTail() {
        val up = Uplink(cap = 100, frame = 4)
        up.offer(bytes(1..6))
        up.sent(up.next()!!.audio)
        assertNull(up.next())
        assertNull(up.idle())
    }

    @Test fun paceKeepsTheLeadBoundedAndBanksNoIdleTime() {
        val ms = 1_000_000L
        val pace = PaceClock(frameNs = 20 * ms, leadNs = 60 * ms)
        assertEquals(listOf(0L, 0L, 0L, 20 * ms, 40 * ms), (1..5).map { pace.sent(0) })
        assertEquals(20 * ms, pace.sent(40 * ms))
        assertEquals(0L, pace.sent(10_000 * ms))
        assertEquals(0L, pace.sent(10_000 * ms))
    }

    @Test fun deadlinesBeforeConnecting() {
        val clock = CallDeadlines(placedAt = 1_000, maxSeconds = 300)
        assertNull(clock.due(10_999, seen = false))
        assertEquals("call_not_seen", clock.due(11_000, seen = false))
        assertNull(clock.due(11_000, seen = true))
        assertNull(clock.due(60_999, seen = true))
        assertEquals("unanswered", clock.due(61_000, seen = true))
        assertEquals(0L, clock.connectedMs(61_000))
    }

    @Test fun timeLimitStartsWhenConnectedAndIsClamped() {
        val clock = CallDeadlines(placedAt = 0, maxSeconds = 300)
        clock.active(50_000); clock.active(55_000)
        assertNull(clock.due(200_000, seen = true))
        assertNull(clock.due(50_000 + 319_999, seen = true))
        assertEquals("time_limit", clock.due(50_000 + 320_000, seen = true))
        assertEquals(7_000L, clock.connectedMs(57_000))
        assertEquals("time_limit", CallDeadlines(0, 5).apply { active(0) }.due(80_000, true))
        assertNull(CallDeadlines(0, 5).apply { active(0) }.due(79_999, true))
        assertEquals("time_limit", CallDeadlines(0, 99_999).apply { active(0) }.due(1_820_000, true))
        assertNull(CallDeadlines(0, 99_999).apply { active(0) }.due(1_819_999, true))
    }

    @Test fun disconnectCausesMapToReasons() {
        assertEquals("busy", endReason(DisconnectCause.BUSY, connected = false))
        assertEquals("rejected", endReason(DisconnectCause.REJECTED, connected = false))
        assertEquals("unanswered", endReason(DisconnectCause.MISSED, connected = false))
        assertEquals("canceled", endReason(DisconnectCause.CANCELED, connected = false))
        assertEquals("local_hangup", endReason(DisconnectCause.LOCAL, connected = true))
        assertEquals("network_error", endReason(DisconnectCause.ERROR, connected = true))
        assertEquals("restricted", endReason(DisconnectCause.RESTRICTED, connected = false))
        assertEquals("remote_hangup", endReason(DisconnectCause.REMOTE, connected = true))
        assertEquals("rejected", endReason(DisconnectCause.REMOTE, connected = false))
        assertEquals("remote_hangup", endReason(null, connected = true))
        assertEquals("call_failed", endReason(DisconnectCause.UNKNOWN, connected = false))
        assertEquals("call_failed", endReason(null, connected = false))
    }

    @Test fun teardownRunsOnceNewestFirst() {
        val order = ArrayList<String>()
        val teardown = CallTeardown()
        teardown.add { order += "service" }
        teardown.add { order += "mute" }
        teardown.add { error("a failing step does not stop the others") }
        teardown.add { order += "link" }
        assertTrue(teardown.finish { order += "disconnect" })
        assertFalse(teardown.finish { order += "again" })
        assertEquals(listOf("disconnect", "link", "mute", "service"), order)
        assertFalse(teardown.add { order += "late" })
        assertTrue(teardown.finished)
    }

    @Test fun concurrentHangupAndRemoteEndEmitOneEnded() {
        repeat(200) {
            val teardown = CallTeardown()
            val released = AtomicInteger()
            val ended = Collections.synchronizedList(ArrayList<String>())
            teardown.add { released.incrementAndGet() }
            val go = CountDownLatch(1)
            val enders = listOf("local_hangup", "remote_hangup", "time_limit", "takeover").map { reason ->
                Thread { go.await(); if (teardown.finish()) ended += reason }.apply { start() }
            }
            go.countDown()
            enders.forEach { it.join() }
            assertEquals(1, ended.size)
            assertEquals(1, released.get())
        }
    }

    @Test fun manifestDeclaresDialingAndAPrivateSpecialUseService() {
        val doc = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
            .newDocumentBuilder().parse(File("src/main/AndroidManifest.xml"))
        val ns = "http://schemas.android.com/apk/res/android"
        fun all(tag: String) = doc.getElementsByTagName(tag).let { nodes -> (0 until nodes.length).map { nodes.item(it) as Element } }
        val permissions = all("uses-permission").map { it.getAttributeNS(ns, "name") }
        assertTrue("android.permission.CALL_PHONE" in permissions)
        assertTrue("android.permission.READ_PHONE_STATE" in permissions)
        val service = all("service").single { it.getAttributeNS(ns, "name") == ".calls.CallForegroundService" }
        assertEquals("false", service.getAttributeNS(ns, "exported"))
        assertEquals("specialUse", service.getAttributeNS(ns, "foregroundServiceType"))
        val property = service.getElementsByTagName("property").item(0) as Element
        assertEquals("android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE", property.getAttributeNS(ns, "name"))
        assertTrue(property.getAttributeNS(ns, "value").isNotBlank())
    }

    @Test fun notificationCopyExistsInBothLanguages() {
        fun names(dir: String) = Regex("name=\"(call_[a-z_]+)\"").findAll(File("src/main/res/$dir/calls.xml").readText()).map { it.groupValues[1] }.toSet()
        assertEquals(names("values"), names("values-en"))
        assertTrue(names("values").size == 5)
    }
}
