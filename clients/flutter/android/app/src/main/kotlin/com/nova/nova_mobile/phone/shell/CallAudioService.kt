package com.nova.nova_mobile.phone.shell

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Binder
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.SystemClock
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import android.util.Log
import java.util.concurrent.TimeUnit
import kotlin.math.abs

/**
 * Shell-only. Bridges the audio of the cellular call that is already active to NearSide over two
 * pipes. It owns no call state: when the call or the owner goes away, the session ends.
 */
@SuppressLint("PrivateApi", "DiscouragedPrivateApi", "MissingPermission")
class CallAudioService(
    private val allowedUid: Int,
    private val appPackage: String,
    private val context: Context,
) : INovaCallAudio.Stub() {
    private val audio: AudioManager by lazy {
        AudioManager::class.java.getDeclaredConstructor(Context::class.java).apply { isAccessible = true }.newInstance(context)
    }
    private var session: Session? = null
    private var last: Bundle = Bundle().apply { putBoolean("active", false) }

    override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
        if (!NovaShellService.allowsTransaction(code, Binder.getCallingUid(), allowedUid)) {
            throw SecurityException("caller_not_allowed")
        }
        return super.onTransact(code, data, reply, flags)
    }

    override fun probe(): Bundle = Bundle().apply {
        val direct = directProblem()
        val redirect = redirectProblem()
        putInt("sdk", Build.VERSION.SDK_INT)
        putBoolean("direct", direct == null)
        putBoolean("redirect", redirect == null)
        putString("reason", listOfNotNull(direct?.let { "direct: $it" }, redirect?.let { "redirect: $it" }).joinToString("; "))
    }

    @Synchronized
    override fun open(backend: Int, owner: IBinder): Bundle {
        if (session != null) return refused("busy")
        if (!owner.isBinderAlive) return refused("owner_gone")
        val order = backendOrder(backend, directProblem() == null, redirectProblem() == null)
        if (order.isEmpty()) return refused("unsupported")
        // Telecom can report the call active before the audio stack has switched to it.
        if (!inCall()) return refused("call_audio_not_ready", retryable = true)
        val errors = ArrayList<String>()
        for (candidate in order) {
            try {
                val created = Session(candidate, owner)
                session = created
                created.start()
                return Bundle().apply { putBoolean("ok", true); putInt("backend", candidate) }
            } catch (e: Exception) {
                session?.release("open_failed")
                session = null
                errors += "${backendName(candidate)}: ${e.message ?: e.javaClass.simpleName}"
                Log.w(TAG, "open ${backendName(candidate)} failed", e)
            }
            if (!inCall() || !owner.isBinderAlive) break
        }
        return refused(errors.joinToString("; "))
    }

    @Synchronized override fun downlink(): ParcelFileDescriptor? = session?.takeDownlink()
    @Synchronized override fun uplink(): ParcelFileDescriptor? = session?.takeUplink()
    @Synchronized override fun interrupt() { session?.interrupt() }
    @Synchronized override fun stats(): Bundle = session?.snapshot(true) ?: Bundle(last)
    @Synchronized override fun close() = end(session, "closed")

    override fun setCallCompanion(enabled: Boolean): Boolean {
        val commands = companionCommands(appPackage, allowedUid / 100_000, enabled) ?: return false
        // Undo runs every step even when one fails; setup stops at the first failure.
        return if (enabled) commands.all { run(it) == 0 } else commands.map { run(it) == 0 }.all { it }
    }

    @Synchronized
    private fun end(target: Session?, reason: String) {
        if (target == null || session !== target) return
        target.release(reason)
        last = target.snapshot(false)
        session = null
    }

    private fun refused(error: String, retryable: Boolean = false) = Bundle().apply {
        putBoolean("ok", false); putString("error", error); putBoolean("retryable", retryable)
    }

    private fun inCall() = audio.mode == AudioManager.MODE_IN_CALL

    private fun granted(name: String) =
        context.checkPermission("android.permission.$name", Process.myPid(), Process.myUid()) == 0

    private fun telephony(direction: Int): AudioDeviceInfo? =
        audio.getDevices(direction).firstOrNull { it.type == AudioDeviceInfo.TYPE_TELEPHONY }

    private fun directProblem(): String? = when {
        Build.VERSION.SDK_INT < MIN_SDK -> "needs Android 13"
        !granted("RECORD_AUDIO") || !granted("CAPTURE_AUDIO_OUTPUT") -> "shell may not capture call audio"
        !granted("MODIFY_AUDIO_ROUTING") -> "shell may not route audio"
        telephony(AudioManager.GET_DEVICES_INPUTS) == null || telephony(AudioManager.GET_DEVICES_OUTPUTS) == null ->
            "no telephony audio devices"
        else -> null
    }

    private fun redirectProblem(): String? = runCatching {
        when {
            Build.VERSION.SDK_INT < MIN_SDK -> "needs Android 13"
            !granted("CALL_AUDIO_INTERCEPTION") -> "shell may not intercept call audio"
            AudioManager::class.java.getMethod("isPstnCallAudioInterceptable").invoke(audio) != true ->
                "call audio is not interceptable"
            else -> { Redirect(); null }
        }
    }.getOrElse { "platform interface missing" }

    private fun format(rate: Int, mask: Int) =
        AudioFormat.Builder().setSampleRate(rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(mask).build()

    private fun recordBuilder(): AudioRecord.Builder {
        val min = AudioRecord.getMinBufferSize(DOWN_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        check(min > 0) { "capture format unsupported" }
        return AudioRecord.Builder().setContext(context).setAudioFormat(format(DOWN_RATE, AudioFormat.CHANNEL_IN_MONO))
            .setBufferSizeInBytes(maxOf(min, DOWN_FRAME * 10))
    }

    private fun trackBuilder(attributes: AudioAttributes): AudioTrack.Builder {
        val min = AudioTrack.getMinBufferSize(UP_RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        check(min > 0) { "playback format unsupported" }
        val builder = AudioTrack.Builder().setAudioAttributes(attributes).setAudioFormat(format(UP_RATE, AudioFormat.CHANNEL_OUT_MONO))
            .setTransferMode(AudioTrack.MODE_STREAM).setBufferSizeInBytes(maxOf(min, UP_FRAME * 6))
        return if (Build.VERSION.SDK_INT >= 34) builder.setContext(context) else builder
    }

    /** Hidden call-redirection knobs, resolved once so a missing one fails before any stream opens. */
    private class Redirect {
        private val int = Int::class.javaPrimitiveType!!
        private val pstn = AudioManager::class.java.getField("CALL_REDIRECT_PSTN").getInt(null)
        private val assistant = AudioAttributes::class.java.getField("USAGE_CALL_ASSISTANT").getInt(null)
        private val systemUsage = AudioAttributes.Builder::class.java.getMethod("setSystemUsage", int)
        private val preset = AudioAttributes.Builder::class.java.getMethod("setInternalCapturePreset", int)
        private val recordAttributes = AudioRecord.Builder::class.java.getMethod("setAudioAttributes", AudioAttributes::class.java)
        private val recordMode = AudioRecord.Builder::class.java.getMethod("setCallRedirectionMode", int)
        private val trackMode = AudioTrack.Builder::class.java.getMethod("setCallRedirectionMode", int)

        fun record(builder: AudioRecord.Builder): AudioRecord {
            val attributes = AudioAttributes.Builder().also { preset.invoke(it, MediaRecorder.AudioSource.VOICE_DOWNLINK) }.build()
            recordAttributes.invoke(builder, attributes)
            recordMode.invoke(builder, pstn)
            return builder.build()
        }

        fun track(builder: (AudioAttributes) -> AudioTrack.Builder): AudioTrack {
            val attributes = AudioAttributes.Builder().setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .also { systemUsage.invoke(it, assistant) }.build()
            return builder(attributes).also { trackMode.invoke(it, pstn) }.build()
        }
    }

    private inner class Session(val backend: Int, val owner: IBinder) {
        private val down = ParcelFileDescriptor.createPipe()
        private val up = ParcelFileDescriptor.createPipe()
        private var downForApp: ParcelFileDescriptor? = down[0]
        private var upForApp: ParcelFileDescriptor? = up[1]
        private val trackLock = Any()
        private var record: AudioRecord? = null
        private var track: AudioTrack? = null
        @Volatile private var alive = true
        private var ended = ""
        private val death = IBinder.DeathRecipient { end(this, "owner_died") }
        private var downBytes = 0L; private var downDropped = 0L; private var downPeak = 0
        @Volatile private var upBytes = 0L
        private var underruns = 0
        private var rebuilds = 0; private var lastHead = 0; private var headMovedAt = 0L
        @Volatile private var wroteAt = 0L

        fun start() {
            record = if (backend == BACKEND_DIRECT) recordBuilder().setAudioSource(MediaRecorder.AudioSource.VOICE_DOWNLINK).build()
            else Redirect().record(recordBuilder())
            check(record!!.state == AudioRecord.STATE_INITIALIZED) { "capture not initialized" }
            track = newTrack()
            Os.fcntlInt(down[1].fileDescriptor, OsConstants.F_SETFL, OsConstants.O_NONBLOCK)
            owner.linkToDeath(death, 0)
            record!!.startRecording()
            check(record!!.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "capture did not start" }
            headMovedAt = SystemClock.elapsedRealtime()
            Thread({ pumpDown() }, "nova-call-down").start()
            Thread({ pumpUp() }, "nova-call-up").start()
        }

        private fun newTrack(): AudioTrack {
            val built = if (backend == BACKEND_DIRECT) {
                trackBuilder(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()).build().also {
                    val tx = checkNotNull(telephony(AudioManager.GET_DEVICES_OUTPUTS)) { "telephony output gone" }
                    check(it.setPreferredDevice(tx)) { "telephony output refused" }
                }
            } else Redirect().track(::trackBuilder)
            try {
                check(built.state == AudioTrack.STATE_INITIALIZED) { "playback not initialized" }
                built.play()
                check(built.playState == AudioTrack.PLAYSTATE_PLAYING) { "playback did not start" }
            } catch (e: Exception) { built.release(); throw e }
            return built
        }

        fun takeDownlink() = downForApp.also { downForApp = null }
        fun takeUplink() = upForApp.also { upForApp = null }

        fun interrupt() = synchronized(trackLock) {
            track?.takeIf { alive }?.let { it.pause(); it.flush(); it.play() }
            lastHead = 0; headMovedAt = SystemClock.elapsedRealtime()
        }

        private fun pumpDown() {
            Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
            val frame = ByteArray(DOWN_FRAME)
            var checkedAt = 0L
            val input = record ?: return
            while (alive) {
                val n = input.read(frame, 0, frame.size, AudioRecord.READ_BLOCKING)
                if (!alive) return
                if (n <= 0) { end(this, "capture_failed"); return }
                downPeak = maxOf(downPeak, peak(frame, n))
                try {
                    Os.write(down[1].fileDescriptor, frame, 0, n)
                    downBytes += n
                } catch (e: ErrnoException) {
                    // A reader that falls behind loses audio instead of hearing the past.
                    if (e.errno == OsConstants.EAGAIN) downDropped += n else { end(this, "reader_gone"); return }
                }
                val now = SystemClock.elapsedRealtime()
                if (now - checkedAt >= WATCH_MS) {
                    checkedAt = now
                    if (!inCall()) { end(this, "call_ended"); return }
                    if (!watchPlayback(now)) { end(this, "playback_stalled"); return }
                }
            }
        }

        private fun pumpUp() {
            Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
            val fd = up[0].fileDescriptor
            val poll = arrayOf(StructPollfd().apply { this.fd = fd; events = OsConstants.POLLIN.toShort() })
            val buffer = ByteArray(UP_FRAME)
            var held = 0
            while (alive) {
                try {
                    if (Os.poll(poll, WATCH_MS.toInt()) == 0) continue
                    val n = Os.read(fd, buffer, held, buffer.size - held)
                    if (n <= 0) { end(this, "writer_gone"); return }
                    val total = held + n
                    val whole = total and 1.inv()
                    if (whole > 0 && !write(buffer, whole)) { end(this, "playback_failed"); return }
                    held = total - whole
                    if (held == 1) buffer[0] = buffer[whole]
                } catch (e: Exception) {
                    if (alive) end(this, "writer_gone")
                    return
                }
            }
        }

        private fun write(buffer: ByteArray, length: Int): Boolean {
            val target = synchronized(trackLock) { track } ?: return false
            val written = try {
                target.write(buffer, 0, length, AudioTrack.WRITE_BLOCKING)
            } catch (e: IllegalStateException) {
                // [watchPlayback] released this track while the write blocked: drop the chunk, keep the call.
                if (target === synchronized(trackLock) { track }) throw e
                0
            }
            // A track replaced or flushed mid-write only loses this chunk.
            if (written < 0 && target === synchronized(trackLock) { track }) return false
            upBytes += maxOf(written, 0)
            wroteAt = SystemClock.elapsedRealtime()
            return true
        }

        /** Some vendor stacks freeze a track without an error: data goes in, the play head stops. */
        private fun watchPlayback(now: Long): Boolean = synchronized(trackLock) {
            val current = track ?: return false
            val head = current.playbackHeadPosition
            if (head != lastHead || now - wroteAt > HEAD_STALL_MS) { lastHead = head; headMovedAt = now; return true }
            if (now - headMovedAt < HEAD_STALL_MS) return true
            if (++rebuilds > MAX_REBUILDS) return false
            Log.w(TAG, "uplink stalled; rebuilding ($rebuilds)")
            runCatching { current.release() }
            track = runCatching { newTrack() }.getOrNull() ?: return false
            lastHead = 0; headMovedAt = now
            true
        }

        fun snapshot(active: Boolean) = Bundle().apply {
            putBoolean("active", active)
            putInt("backend", backend)
            putString("ended", ended)
            putLong("downBytes", downBytes); putLong("downDropped", downDropped); putInt("downPeak", downPeak)
            putLong("upBytes", upBytes); putInt("upRebuilds", rebuilds)
            putInt("upUnderruns", runCatching { synchronized(trackLock) { track }?.underrunCount }.getOrNull() ?: underruns)
            putInt("downRoute", runCatching { record?.routedDevice?.type }.getOrNull() ?: 0)
            putInt("upRoute", runCatching { synchronized(trackLock) { track }?.routedDevice?.type }.getOrNull() ?: 0)
        }

        fun release(reason: String) {
            if (!alive) return
            alive = false
            ended = reason
            runCatching { owner.unlinkToDeath(death, 0) }
            underruns = runCatching { synchronized(trackLock) { track }?.underrunCount }.getOrNull() ?: 0
            runCatching { record?.stop() }
            runCatching { record?.release() }
            synchronized(trackLock) { runCatching { track?.release() }; track = null }
            (down + up).forEach { runCatching { it.close() } }
            // Counters only: whether the far end can have missed agent audio.
            Log.i(TAG, "session ended: $reason backend=${backendName(backend)} down=$downBytes dropped=$downDropped " +
                "peak=$downPeak up=$upBytes underruns=$underruns rebuilds=$rebuilds")
        }
    }

    private fun run(command: List<String>): Int = try {
        val process = ProcessBuilder(command).redirectErrorStream(true).redirectOutput(java.io.File("/dev/null")).start()
        if (process.waitFor(10, TimeUnit.SECONDS)) process.exitValue() else { process.destroyForcibly(); -1 }
    } catch (_: Exception) { -1 }

    companion object {
        private const val TAG = "NovaCallAudio"
        const val MIN_SDK = 33
        const val DOWN_RATE = 16_000
        const val UP_RATE = 24_000
        const val DOWN_FRAME = DOWN_RATE / 50 * 2
        const val UP_FRAME = UP_RATE / 50 * 2
        private const val WATCH_MS = 250L
        private const val HEAD_STALL_MS = 1_500L
        private const val MAX_REBUILDS = 3
        private val PACKAGE = Regex("[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z0-9_]+)+")

        internal fun backendName(backend: Int) = if (backend == BACKEND_DIRECT) "direct" else "redirect"

        /** Direct first: it leaves the handset's own call audio untouched, so the owner keeps hearing the call. */
        internal fun backendOrder(requested: Int, direct: Boolean, redirect: Boolean): List<Int> = when (requested) {
            BACKEND_AUTO -> listOfNotNull(BACKEND_DIRECT.takeIf { direct }, BACKEND_REDIRECT.takeIf { redirect })
            BACKEND_DIRECT -> listOfNotNull(BACKEND_DIRECT.takeIf { direct })
            BACKEND_REDIRECT -> listOfNotNull(BACKEND_REDIRECT.takeIf { redirect })
            else -> emptyList()
        }

        /** Shell commands granting or removing NearSide's companion view of carrier calls; null for an unsafe package name. */
        internal fun companionCommands(packageName: String, user: Int, enabled: Boolean): List<List<String>>? {
            if (!PACKAGE.matches(packageName) || user < 0) return null
            val op = listOf("cmd", "appops", "set", "--user", user.toString(), packageName, "MANAGE_ONGOING_CALLS",
                if (enabled) "allow" else "default")
            val companion = listOf("cmd", "telecom", "add-or-remove-call-companion-app", packageName, if (enabled) "1" else "0")
            return if (enabled) listOf(op, companion) else listOf(companion, op)
        }

        internal fun peak(pcm: ByteArray, length: Int): Int {
            var max = 0
            var i = 0
            while (i + 1 < length) {
                max = maxOf(max, abs(((pcm[i + 1].toInt() shl 8) or (pcm[i].toInt() and 0xff)).toShort().toInt()))
                i += 2
            }
            return max
        }
    }
}
