package com.nova.nova_mobile.calls

import android.os.Build
import android.telecom.Call
import android.telecom.VideoProfile
import androidx.annotation.RequiresApi
import com.nova.nova_mobile.CallGuard
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

enum class CallPhase { NONE, DIALING, RINGING, ACTIVE, HOLDING, ENDING, SEVERAL }

/** What NearSide currently knows about the phone's carrier calls, fed by [NovaInCallService]. */
@RequiresApi(Build.VERSION_CODES.S)
object CallLine {
    @Volatile private var service: NovaInCallService? = null
    private val _phase = MutableStateFlow(CallPhase.NONE)
    val phase: StateFlow<CallPhase> = _phase

    /** True once Telecom has bound the companion service during this call. */
    val watching: Boolean get() = service != null

    @Volatile private var claim: CallClaim? = null

    internal fun attach(bound: NovaInCallService) { service = bound; changed() }
    internal fun detach(bound: NovaInCallService) {
        if (service === bound) { service = null; claim?.takeIf { it.call != null }?.removed = true }
        changed()
    }

    /** The next outgoing call Telecom reports is NearSide's; other calls are never touched. */
    @Synchronized
    fun claimNextOutgoing(): CallClaim = CallClaim().also { claim = it }

    /** Claims a ringing incoming call, only while it is the single live call and nothing else is claimed. */
    @Synchronized
    fun claimIncoming(call: Call): CallClaim? {
        if (claim != null || !ringingAlone(call)) return null
        return CallClaim().also { it.call = call; claim = it }
    }

    internal fun ringingAlone(call: Call): Boolean = service?.onlyCall() === call && call.details.state == Call.STATE_RINGING

    @Synchronized
    fun unclaim(released: CallClaim) { if (claim === released) claim = null }

    internal fun added(call: Call) {
        val open = claim ?: return
        if (open.call == null && call.details.callDirection == Call.Details.DIRECTION_OUTGOING) open.call = call
    }
    internal fun ended(call: Call, removed: Boolean) {
        val owned = claim?.takeIf { it.call === call } ?: return
        runCatching { call.details.disconnectCause?.code }.getOrNull()?.let { owned.cause = it }
        if (removed) owned.removed = true
    }
    internal fun changed() {
        val bound = service
        _phase.value = when {
            bound == null -> CallPhase.NONE
            else -> phaseOf(bound.onlyCall()?.details?.state, bound.calls.count { it.details.state != Call.STATE_DISCONNECTED })
        }
        CallAnswering.changed()
    }

    /** Live calls now; a lookup's [UnexpectedCallGuard] leaves these alone. */
    internal fun liveCalls(): Set<Call> = service?.calls?.filter { it.details.state != Call.STATE_DISCONNECTED }?.toSet().orEmpty()

    /**
     * Disconnects live outgoing calls that are not in [known] and are not the call of NearSide's running [CallRuns.current];
     * true when any was found. While NearSide's own call is being placed (claimed, not yet reported) nothing is touched.
     */
    @Synchronized
    internal fun disconnectUnexpectedOutgoing(known: Set<Call>): Boolean {
        val bound = service ?: return false
        val owned = claim?.takeIf { CallRuns.current != null }
        if (owned != null && owned.call == null) return false
        val stray = bound.calls.filter { call ->
            val details = call.details
            call !in known && call !== owned?.call && details.state != Call.STATE_DISCONNECTED &&
                (details.callDirection == Call.Details.DIRECTION_OUTGOING || details.state in OUTGOING_STATES)
        }
        stray.forEach { runCatching { it.disconnect() } }
        return stray.isNotEmpty()
    }
    private val OUTGOING_STATES = setOf(Call.STATE_DIALING, Call.STATE_CONNECTING, Call.STATE_SELECT_PHONE_ACCOUNT, Call.STATE_PULLING_CALL)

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

/** The call NearSide placed, as Telecom last reported it. Read from any thread. */
@RequiresApi(Build.VERSION_CODES.S)
class CallClaim internal constructor() {
    @Volatile var call: Call? = null
        internal set
    @Volatile var cause: Int? = null
        internal set
    @Volatile var removed = false
        internal set

    val state: Int? get() = if (removed) Call.STATE_DISCONNECTED else call?.details?.state

    fun disconnect() { runCatching { call?.disconnect() } }
    /** Only reached from [CallRuns.answer], after the owner accepted the offer for this call. */
    fun answer() { runCatching { call?.answer(VideoProfile.STATE_AUDIO_ONLY) } }
    fun playDtmf(digit: Char) { runCatching { call?.playDtmfTone(digit) } }
    fun stopDtmf() { runCatching { call?.stopDtmfTone() } }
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

/**
 * A lookup's net for a call it might have started anyway: outgoing calls that appear after [start] and are not NearSide's own
 * are disconnected. Without the companion binding (not granted, or no call) it finds nothing.
 */
@RequiresApi(Build.VERSION_CODES.S)
class UnexpectedCallGuard private constructor(private val known: Set<Call>) : CallGuard {
    override fun blockUnexpected(): Boolean = CallLine.disconnectUnexpectedOutgoing(known)

    companion object {
        fun start() = UnexpectedCallGuard(CallLine.liveCalls())
    }
}
