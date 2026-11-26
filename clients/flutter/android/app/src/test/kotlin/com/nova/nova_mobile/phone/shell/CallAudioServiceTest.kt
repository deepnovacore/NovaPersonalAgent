package com.nova.nova_mobile.phone.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CallAudioServiceTest {
    private val auto = INovaCallAudio.BACKEND_AUTO
    private val direct = INovaCallAudio.BACKEND_DIRECT
    private val redirect = INovaCallAudio.BACKEND_REDIRECT

    @Test fun autoPrefersDirectThenRedirect() {
        assertEquals(listOf(direct, redirect), CallAudioService.backendOrder(auto, true, true))
        assertEquals(listOf(direct), CallAudioService.backendOrder(auto, true, false))
        assertEquals(listOf(redirect), CallAudioService.backendOrder(auto, false, true))
        assertEquals(emptyList<Int>(), CallAudioService.backendOrder(auto, false, false))
    }

    @Test fun explicitBackendNeverFallsBack() {
        assertEquals(listOf(direct), CallAudioService.backendOrder(direct, true, true))
        assertEquals(emptyList<Int>(), CallAudioService.backendOrder(direct, false, true))
        assertEquals(listOf(redirect), CallAudioService.backendOrder(redirect, true, true))
        assertEquals(emptyList<Int>(), CallAudioService.backendOrder(redirect, true, false))
    }

    @Test fun unknownBackendIsEmpty() {
        assertEquals(emptyList<Int>(), CallAudioService.backendOrder(3, true, true))
        assertEquals(emptyList<Int>(), CallAudioService.backendOrder(-1, true, true))
    }

    @Test fun companionEnableOrdersAppOpsThenTelecom() {
        val commands = CallAudioService.companionCommands("com.nova.app", 10, true)!!
        assertEquals(
            listOf(
                listOf("cmd", "appops", "set", "--user", "10", "com.nova.app", "MANAGE_ONGOING_CALLS", "allow"),
                listOf("cmd", "telecom", "add-or-remove-call-companion-app", "com.nova.app", "1"),
            ),
            commands,
        )
    }

    @Test fun companionDisableReversesAndResetsToDefault() {
        val commands = CallAudioService.companionCommands("com.nova.app", 0, false)!!
        assertEquals(listOf("cmd", "telecom", "add-or-remove-call-companion-app", "com.nova.app", "0"), commands[0])
        assertEquals("default", commands[1].last())
        assertEquals("appops", commands[1][1])
        assertEquals(2, commands.size)
    }

    @Test fun companionRejectsUnsafeInput() {
        assertNull(CallAudioService.companionCommands("a; rm -rf /", 0, true))
        assertNull(CallAudioService.companionCommands("", 0, true))
        assertNull(CallAudioService.companionCommands("nodots", 0, true))
        assertNull(CallAudioService.companionCommands("com.nova.app", -1, true))
        assertNull(CallAudioService.companionCommands("com.nova.app", -1, false))
    }

    private fun pcm(vararg samples: Int) = ByteArray(samples.size * 2).also { out ->
        samples.forEachIndexed { i, s -> out[2 * i] = s.toByte(); out[2 * i + 1] = (s shr 8).toByte() }
    }

    @Test fun peakOfSilenceIsZero() = assertEquals(0, CallAudioService.peak(ByteArray(640), 640))

    @Test fun peakUsesAbsoluteValueIncludingMinimum() {
        assertEquals(32768, CallAudioService.peak(pcm(100, -32768, 5), 6))
        assertEquals(300, CallAudioService.peak(pcm(-300, 200), 4))
    }

    @Test fun peakIgnoresTrailingOddByteAndLength() {
        val data = pcm(10, 20) + byteArrayOf(0x7f)
        assertEquals(20, CallAudioService.peak(data, 5))
        assertEquals(10, CallAudioService.peak(data, 3))
        assertEquals(0, CallAudioService.peak(data, 1))
    }
}
