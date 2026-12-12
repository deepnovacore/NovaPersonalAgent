package com.nova.nova_mobile.calls

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.telecom.Call
import android.telecom.TelecomManager
import android.telephony.TelephonyManager
import androidx.annotation.RequiresApi
import com.nova.nova_mobile.phone.shell.CallAudioService
import com.nova.nova_mobile.phone.shell.HelperHub
import com.nova.nova_mobile.phone.shell.INovaCallAudio
import java.io.DataInputStream
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.locks.LockSupport
import kotlin.concurrent.thread

class CallRefused(val code: String) : Exception(code)

/** The one agent-driven call of this process, and where its events go. */
object CallRuns {
    @Volatile var current: CallRun? = null
        private set
    /** Set by the bridge on the main thread; events without a listener are dropped. */
    @Volatile var listener: ((Map<String, Any?>) -> Unit)? = null
    private val main = Handler(Looper.getMainLooper())

    internal fun emit(event: Map<String, Any?>) { main.post { listener?.invoke(event) } }

    fun run(callId: String?): CallRun? = current?.takeIf { it.id == callId }

    fun phonePermission(context: Context) = context.checkSelfPermission(Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED

    /** The pure checks plus the phone's own emergency list. */
    fun dialable(context: Context, input: String): CallNumbers.Result {
        val result = CallNumbers.dialable(input)
        if (result !is CallNumbers.Result.Number || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return result
        val emergency = runCatching { context.getSystemService(TelephonyManager::class.java).isEmergencyNumber(result.number) }.getOrDefault(false)
        return if (emergency) CallNumbers.Result.Refused("emergency_number") else result
    }

    /** Blocking (binder calls); throws [CallRefused]. */
    @Synchronized
    fun start(context: Context, number: String, maxSeconds: Int, monitor: MonitorMode): String {
        val app = context.applicationContext
        if (Build.VERSION.SDK_INT < CallAudioService.MIN_SDK || !CallAccess.supported(app)) throw CallRefused("unsupported")
        val audio = CallAccess.audio(HelperHub.of(app).shell.value) ?: throw CallRefused("helper_unavailable")
        if (!CallAccess.granted(app)) throw CallRefused("companion_not_granted")
        if (!phonePermission(app)) throw CallRefused("phone_permission_denied")
        if (current != null || CallLine.phase.value != CallPhase.NONE) throw CallRefused("busy")
        val dialled = when (val checked = dialable(app, number)) {
            is CallNumbers.Result.Number -> checked.number
            is CallNumbers.Result.Refused -> throw CallRefused(checked.code)
        }
        return launch(app, CallLine.claimNextOutgoing(), audio, CallDeadlines(SystemClock.elapsedRealtime(), maxSeconds), monitor) { run ->
            try {
                val telecom = app.getSystemService(TelecomManager::class.java)
                val extras = Bundle()
                if (app.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED) {
                    runCatching { telecom.getDefaultOutgoingPhoneAccount("tel") }.getOrNull()
                        ?.let { extras.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, it) }
                }
                telecom.placeCall(Uri.fromParts("tel", dialled, null), extras)
            } catch (e: SecurityException) {
                run.abort(); throw CallRefused("phone_permission_denied")
            } catch (e: RuntimeException) {
                run.abort(); throw CallRefused("call_failed")
            }
        }
    }

    /**
     * Answers the ringing call of an offer the owner accepted from the ask notification.
     * Blocking (binder calls); throws [CallRefused]. Nothing answers a call without this.
     */
    @Synchronized
    fun answer(context: Context, offerId: String, maxSeconds: Int): String {
        val app = context.applicationContext
        if (Build.VERSION.SDK_INT < CallAudioService.MIN_SDK || !CallAccess.supported(app)) throw CallRefused("unsupported")
        if (!CallAnswering.answerable(offerId)) throw CallRefused("offer_gone")
        if (current != null) throw CallRefused("busy")
        val audio = CallAccess.audio(HelperHub.of(app).shell.value) ?: throw CallRefused("helper_unavailable")
        if (!CallAccess.granted(app)) throw CallRefused("companion_not_granted")
        val call = CallAnswering.take(offerId) ?: throw CallRefused("offer_gone")
        val claim = CallLine.claimIncoming(call) ?: throw CallRefused("offer_gone")
        return launch(app, claim, audio, CallDeadlines.answering(SystemClock.elapsedRealtime(), maxSeconds), MonitorMode.OFF, answered = true) {
            claim.answer()
        }
    }

    /** From here on a dialled and an answered call share one lifecycle. */
    private fun launch(
        app: Context, claim: CallClaim, audio: INovaCallAudio, deadlines: CallDeadlines, monitor: MonitorMode,
        answered: Boolean = false, connect: (CallRun) -> Unit,
    ): String {
        val run = CallRun(app, UUID.randomUUID().toString(), claim, audio, deadlines, monitor, answered)
        current = run
        try {
            CallForegroundService.start(app, run.id)
        } catch (e: RuntimeException) {
            run.abort(); throw CallRefused("foreground_unavailable")
        }
        connect(run)
        run.begin()
        return run.id
    }

    /** The latest line of the conversation, shown on the ongoing call notification. */
    fun caption(callId: String?, text: String) { run(callId)?.let { CallForegroundService.caption(it.id, text) } }

    internal fun cleared(run: CallRun) { synchronized(this) { if (current === run) current = null } }
}

/**
 * One call driven by the agent, dialled by NearSide or answered for the owner: far-end PCM out to Dart, agent PCM paced into the call,
 * optionally echoed to the owner. Every ending path converges on [finish].
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
class CallRun internal constructor(
    private val app: Context,
    val id: String,
    private val claim: CallClaim,
    private val audio: INovaCallAudio,
    private val deadlines: CallDeadlines,
    @Volatile private var monitorMode: MonitorMode,
    /** Answered for the owner: the far end is a stranger, so nothing is played on the handset. */
    private val answered: Boolean,
) {
    private val teardown = CallTeardown()
    private val uplink = Uplink()
    private val pace = PaceClock()
    /** Held while a frame goes out, so an interrupt never lets a stale frame through after it. */
    private val writeLock = Any()
    private val keypad = Executors.newSingleThreadExecutor()
    @Volatile private var link: CallAudioLink? = null
    @Volatile private var monitor: CallMonitor? = null
    @Volatile private var audioLostAt = 0L

    val ended: Boolean get() = teardown.finished

    init {
        teardown.add { CallForegroundService.stop() }
        teardown.add { keypad.shutdownNow(); CallLine.unclaim(claim); CallRuns.cleared(this) }
    }

    internal fun begin() { thread(name = "nova-call-watch", isDaemon = true) { watch() } }

    /** Undoes a run that never placed its call; no events. */
    internal fun abort() { teardown.finish() }

    fun write(pcm: ByteArray) { if (!ended) uplink.offer(pcm) }

    /** Returns how many ms of agent audio had been written since the last interrupt. */
    fun interrupt(): Int = synchronized(writeLock) {
        val ms = uplink.interrupt()
        link?.interrupt()
        monitor?.interrupt()
        ms
    }

    /** Takes effect on the next 20 ms frame. */
    fun setMonitor(mode: MonitorMode) {
        if (answered) return
        monitorMode = mode
        monitor?.mode = mode
    }

    fun dtmf(digits: String) {
        require(CallNumbers.dtmfValid(digits)) { "invalid_digits" }
        if (ended) return
        runCatching {
            keypad.execute {
                for (digit in digits) {
                    if (ended || claim.state != Call.STATE_ACTIVE) return@execute
                    claim.playDtmf(digit); Thread.sleep(150)
                    claim.stopDtmf(); Thread.sleep(100)
                }
            }
        }
    }

    fun hangup() = finish("local_hangup", hang = true)
    fun takeover() = finish("takeover", hang = false)

    private fun finish(reason: String, hang: Boolean) {
        if (!teardown.finish { if (hang) claim.disconnect() }) return
        emit("ended", "reason" to reason, "connectedMs" to deadlines.connectedMs(SystemClock.elapsedRealtime()))
    }

    private fun emit(type: String, vararg fields: Pair<String, Any?>) {
        // Lifecycle only; audio frames and progress ticks would flood the log.
        if (type != "pcm" && type != "played") android.util.Log.i("NovaCallRun", "$type ${fields.filter { it.first != "pcm" }.joinToString { "${it.first}=${it.second}" }}")
        CallRuns.emit(mapOf("callId" to id, "type" to type, *fields))
    }
    private fun emitPlayed(played: Played) = emit("played", "ms" to played.ms, "drained" to played.drained)

    private fun watch() {
        var phase: CallPhase? = null
        while (!ended) {
            val now = SystemClock.elapsedRealtime()
            val state = claim.state
            if (state == Call.STATE_DISCONNECTED) return finish(endReason(claim.cause, deadlines.activeAt != null), hang = false)
            if (state != null) {
                val next = CallLine.phaseOf(state, 1)
                if (next != phase) { phase = next; emit("phase", "phase" to next.name.lowercase()) }
                if (state == Call.STATE_ACTIVE && deadlines.activeAt == null) { deadlines.active(now); connect() }
            }
            if (audioLostAt != 0L && now - audioLostAt > AUDIO_LOST_MS) return finish("audio_failed:audio_lost", hang = true)
            // An answer that never connected leaves the call to the owner rather than rejecting the caller.
            deadlines.due(now, claim.call != null)?.let { return finish(it, hang = it != "call_not_seen" && it != "answer_failed") }
            Thread.sleep(WATCH_MS)
        }
    }

    private fun connect() {
        val lease = CallLine.holdMute() ?: return finish("audio_failed:call_not_active", hang = true)
        if (!teardown.add { lease.release() }) { lease.release(); return }
        val opened = try {
            CallAudioLink.open(audio)
        } catch (e: CallAudioUnavailable) {
            return finish("audio_failed:${e.code}", hang = true)
        } catch (e: Exception) {
            return finish("audio_failed:open_failed", hang = true)
        }
        if (!teardown.add { opened.close() }) { opened.close(); return }
        link = opened
        emit("audio_ready", "backend" to CallAudioService.backendName(opened.backend))
        // Opened even when off, so the owner can switch listening on mid-call.
        val local = CallMonitor.open(monitorMode) { monitorOff() }
        if (local == null || !teardown.add { local.release() }) { local?.release(); monitorOff() } else monitor = local
        thread(name = "nova-call-down", isDaemon = true) { readFarEnd(opened) }
        thread(name = "nova-call-up", isDaemon = true) { pace(opened) }
    }

    private fun monitorOff() {
        val was = synchronized(writeLock) { monitor.also { monitor = null } }
        was?.release()
        if (!ended) emit("monitor_off")
    }

    private fun readFarEnd(opened: CallAudioLink) {
        val input = DataInputStream(opened.farEnd)
        try {
            while (!ended) {
                val frame = ByteArray(CallAudioService.DOWN_FRAME)
                input.readFully(frame)
                monitor?.farEnd(frame)
                emit("pcm", "pcm" to frame)
            }
        } catch (_: IOException) {}
        if (!ended) audioLostAt = SystemClock.elapsedRealtime()
    }

    private fun pace(opened: CallAudioLink) {
        try {
            while (!ended) {
                val wait = synchronized(writeLock) {
                    val frame = uplink.next()
                    if (frame == null) { uplink.idle()?.let(::emitPlayed); null } else {
                        opened.agent.write(frame.pcm)
                        monitor?.agent(frame.pcm)
                        uplink.sent(frame.audio)?.let(::emitPlayed)
                        pace.sent(System.nanoTime())
                    }
                }
                if (wait == null) Thread.sleep(IDLE_MS) else if (wait > 0) LockSupport.parkNanos(wait)
            }
        } catch (_: IOException) {
            if (!ended) audioLostAt = SystemClock.elapsedRealtime()
        } catch (_: InterruptedException) {}
    }


    private companion object {
        const val WATCH_MS = 50L
        const val IDLE_MS = 10L
        const val AUDIO_LOST_MS = 1_000L
    }
}
