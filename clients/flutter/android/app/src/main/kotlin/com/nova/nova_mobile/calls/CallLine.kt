package com.nova.nova_mobile.calls

import android.os.Build
import android.telecom.Call
import androidx.annotation.RequiresApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

enum class CallPhase { NONE, DIALING, RINGING, ACTIVE, HOLDING, ENDING, SEVERAL }

/** What Nova currently knows about the phone's carrier calls, fed by [NovaInCallService]. */
@RequiresApi(Build.VERSION_CODES.S)
object CallLine {
    @Volatile private var service: NovaInCallService? = null
    private val _phase = MutableStateFlow(CallPhase.NONE)
    val phase: StateFlow<CallPhase> = _phase

    /** True once Telecom has bound the companion service during this call. */
    val watching: Boolean get() = service != null

    internal fun attach(bound: NovaInCallService) { service = bound; changed() }
    internal fun detach(bound: NovaInCallService) { if (service === bound) service = null; changed() }
    internal fun changed() {
        val bound = service
        _phase.value = when {
            bound == null -> CallPhase.NONE
            else -> phaseOf(bound.onlyCall()?.details?.state, bound.calls.count { it.details.state != Call.STATE_DISCONNECTED })
        }
    }

    fun activeCall(): Call? = service?.onlyCall()?.takeIf { it.details.state == Call.STATE_ACTIVE }

    /** Silences the handset microphone on the call until released; null when there is no call to mute. */
    fun holdMute(): MuteLease? {
        val bound = service ?: return null
        if (activeCall() == null) return null
        return MuteLease(bound.micMuted()) { muted -> service?.takeIf { it === bound }?.setMuted(muted) }
    }

    internal fun phaseOf(state: Int?, liveCalls: Int): CallPhase = when {
        liveCalls == 0 -> CallPhase.NONE
        liveCalls > 1 || state == null -> CallPhase.SEVERAL
        state == Call.STATE_ACTIVE -> CallPhase.ACTIVE
        state == Call.STATE_RINGING -> CallPhase.RINGING
        state == Call.STATE_HOLDING -> CallPhase.HOLDING
        state == Call.STATE_DISCONNECTING -> CallPhase.ENDING
        else -> CallPhase.DIALING
    }
}

/**
 * One holder's claim on the call microphone being muted. Releasing restores what the owner had:
 * a call the owner muted by hand stays muted.
 */
class MuteLease(private val wasMuted: Boolean, private val apply: (Boolean) -> Unit) {
    private var held = true
    init { if (!wasMuted) apply(true) }

    @Synchronized
    fun release() {
        if (!held) return
        held = false
        if (!wasMuted) apply(false)
    }
}
