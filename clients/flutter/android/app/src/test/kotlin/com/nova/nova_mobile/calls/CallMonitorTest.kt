package com.nova.nova_mobile.calls

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CallMonitorTest {
    private fun pcm(samples: Int, value: Int) = ByteArray(samples * 2).also {
        for (i in 0 until samples) { it[2 * i] = value.toByte(); it[2 * i + 1] = (value shr 8).toByte() }
    }
    private fun first(pcm: ByteArray) = ((pcm[1].toInt() shl 8) or (pcm[0].toInt() and 0xff)).toShort().toInt()
    private val theirs = pcm(320, 1000)   // 16 kHz, 20 ms
    private val ours = pcm(480, 300)      // 24 kHz, 20 ms

    private fun mix(mode: MonitorMode) = MonitorMix().also { it.mode = mode }

    @Test fun bothAddsTheTwoHalvesAt24k() {
        val m = mix(MonitorMode.BOTH)
        m.offerFarEnd(theirs); m.offerAgent(ours)
        val out = m.next()!!
        assertEquals(960, out.size)
        assertEquals(1300, first(out))
    }

    @Test fun bothSaturatesInsteadOfWrapping() {
        val m = mix(MonitorMode.BOTH)
        m.offerFarEnd(pcm(320, 30000)); m.offerAgent(pcm(480, 30000))
        assertEquals(32767, first(m.next()!!))
        m.offerFarEnd(pcm(320, -30000)); m.offerAgent(pcm(480, -30000))
        assertEquals(-32768, first(m.next()!!))
    }

    @Test fun bothPlaysWhicheverHalfIsPresent() {
        val m = mix(MonitorMode.BOTH)
        m.offerAgent(ours)
        assertArrayEquals(ours, m.next())
        m.offerFarEnd(theirs)
        assertEquals(1000, first(m.next()!!))
        assertNull(m.next())
    }

    @Test fun singleModesCarryOnlyTheirHalf() {
        val far = mix(MonitorMode.FAR_END)
        far.offerFarEnd(theirs); far.offerAgent(ours)
        assertEquals(1000, first(far.next()!!))
        val agent = mix(MonitorMode.AGENT)
        agent.offerFarEnd(theirs); agent.offerAgent(ours)
        assertEquals(300, first(agent.next()!!))
    }

    @Test fun offPlaysNothingAndKeepsNoBacklogForLater() {
        val m = mix(MonitorMode.OFF)
        repeat(5) { m.offerFarEnd(theirs); m.offerAgent(ours); assertNull(m.next()) }
        m.mode = MonitorMode.BOTH
        assertNull(m.next())
    }

    @Test fun aSwitchAppliesToTheNextFrame() {
        val m = mix(MonitorMode.FAR_END)
        m.offerFarEnd(theirs); m.offerAgent(ours)
        m.mode = MonitorMode.AGENT
        assertEquals(300, first(m.next()!!))
    }

    @Test fun interruptDropsTheAgentButNotTheOtherParty() {
        val m = mix(MonitorMode.BOTH)
        m.offerFarEnd(theirs); m.offerAgent(ours); m.offerAgent(ours)
        m.interrupt()
        assertEquals(1000, first(m.next()!!))
        assertNull(m.next())
    }

    @Test fun aStalledPlayerLosesTheOldestAudio() {
        val m = MonitorMix(cap = 2).also { it.mode = MonitorMode.AGENT }
        m.offerAgent(pcm(480, 1)); m.offerAgent(pcm(480, 2)); m.offerAgent(pcm(480, 3))
        assertEquals(2, first(m.next()!!))
        assertEquals(3, first(m.next()!!))
        assertNull(m.next())
    }

    @Test fun wireNamesRoundTripAndUnknownMeansBoth() {
        for (mode in MonitorMode.entries) assertEquals(mode, MonitorMode.parse(mode.wire))
        assertEquals(MonitorMode.BOTH, MonitorMode.parse(null))
        assertEquals(MonitorMode.BOTH, MonitorMode.parse("loud"))
    }
}
