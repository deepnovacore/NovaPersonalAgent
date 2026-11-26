package com.nova.nova_mobile.calls

import com.nova.nova_mobile.phone.shell.CallAudioService
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class CallsTest {
    // android.telecom.Call.STATE_* are compile-time constants, so the real names are used here.
    private fun phase(state: Int?, calls: Int) = CallLine.phaseOf(state, calls)

    @Test fun phaseOfMapsEveryState() {
        assertEquals(CallPhase.NONE, phase(android.telecom.Call.STATE_ACTIVE, 0))
        assertEquals(CallPhase.NONE, phase(null, 0))
        assertEquals(CallPhase.ACTIVE, phase(android.telecom.Call.STATE_ACTIVE, 1))
        assertEquals(CallPhase.RINGING, phase(android.telecom.Call.STATE_RINGING, 1))
        assertEquals(CallPhase.HOLDING, phase(android.telecom.Call.STATE_HOLDING, 1))
        assertEquals(CallPhase.ENDING, phase(android.telecom.Call.STATE_DISCONNECTING, 1))
        assertEquals(CallPhase.DIALING, phase(android.telecom.Call.STATE_DIALING, 1))
    }

    @Test fun phaseOfSeveralCalls() {
        assertEquals(CallPhase.SEVERAL, phase(android.telecom.Call.STATE_ACTIVE, 2))
        assertEquals(CallPhase.SEVERAL, phase(null, 1))
    }

    @Test fun muteLeaseAppliesAndRestoresOnce() {
        val calls = ArrayList<Boolean>()
        val lease = MuteLease(false) { calls += it }
        assertEquals(listOf(true), calls)
        lease.release()
        assertEquals(listOf(true, false), calls)
        lease.release()
        assertEquals(listOf(true, false), calls)
    }

    @Test fun muteLeaseLeavesHandMutedCallAlone() {
        val calls = ArrayList<Boolean>()
        val lease = MuteLease(true) { calls += it }
        lease.release(); lease.release()
        assertTrue(calls.isEmpty())
    }

    private fun sample(pcm: ByteArray, i: Int) = ((pcm[2 * i + 1].toInt() shl 8) or (pcm[2 * i].toInt() and 0xff)).toShort().toInt()

    @Test fun beepIsGatedAndFrameSized() {
        val on = CallSelfCheck.beep(0)
        assertEquals(960, on.size)
        assertTrue(on.any { it != 0.toByte() })
        assertTrue(CallSelfCheck.beep(10).all { it == 0.toByte() })
        assertEquals(960, CallSelfCheck.beep(10).size)
    }

    @Test fun upsampleScalesBy3Over2() {
        assertEquals(960, CallSelfCheck.upsample(ByteArray(640)).size)
    }

    @Test fun upsampleKeepsConstantAndMonotonicInput() {
        fun pcm(f: (Int) -> Int) = ByteArray(640).also { b ->
            for (i in 0 until 320) { val v = f(i); b[2 * i] = v.toByte(); b[2 * i + 1] = (v shr 8).toByte() }
        }
        val flat = CallSelfCheck.upsample(pcm { -1234 })
        assertTrue((0 until 480).all { sample(flat, it) == -1234 })
        val ramp = CallSelfCheck.upsample(pcm { it * 50 })
        assertTrue((1 until 480).all { sample(ramp, it) >= sample(ramp, it - 1) })
    }

    @Test fun inCallServiceRequiresBindPermission() {
        val doc = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
            .newDocumentBuilder().parse(File("src/main/AndroidManifest.xml"))
        val ns = "http://schemas.android.com/apk/res/android"
        val nodes = doc.getElementsByTagName("service")
        val service = (0 until nodes.length).map { nodes.item(it) as Element }
            .single { it.getAttributeNS(ns, "name") == ".calls.NovaInCallService" }
        assertEquals("android.permission.BIND_INCALL_SERVICE", service.getAttributeNS(ns, "permission"))
    }
}
