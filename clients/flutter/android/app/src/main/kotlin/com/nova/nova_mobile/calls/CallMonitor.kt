package com.nova.nova_mobile.calls

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import androidx.annotation.RequiresApi
import com.nova.nova_mobile.phone.shell.CallAudioService

/** Which halves of the call the owner hears on this phone. */
enum class MonitorMode(val wire: String) {
    BOTH("both"), FAR_END("far_end"), AGENT("agent"), OFF("off");

    companion object {
        fun parse(wire: String?) = entries.firstOrNull { it.wire == wire } ?: BOTH
    }
}

/**
 * Mixes the two halves into one 24 kHz stream of 20 ms frames. Both inputs are always consumed,
 * whatever the mode, so a switch takes effect on the next frame and never replays old audio.
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
internal class MonitorMix(private val cap: Int = 10) {
    @Volatile var mode = MonitorMode.BOTH
    private val farEnd = ArrayDeque<ByteArray>()
    private val agent = ArrayDeque<ByteArray>()

    /** One 16 kHz far-end frame. */
    @Synchronized fun offerFarEnd(pcm: ByteArray) = push(farEnd, CallSelfCheck.upsample(pcm))

    /** One 24 kHz agent frame. */
    @Synchronized fun offerAgent(pcm: ByteArray) = push(agent, pcm)

    /** Barge-in: the agent stops; the other party keeps being heard. */
    @Synchronized fun interrupt() = agent.clear()

    /** The next frame to play, or null when this mode has nothing to say. */
    @Synchronized fun next(): ByteArray? {
        val theirs = farEnd.removeFirstOrNull()
        val ours = agent.removeFirstOrNull()
        return when (mode) {
            MonitorMode.OFF -> null
            MonitorMode.FAR_END -> theirs
            MonitorMode.AGENT -> ours
            MonitorMode.BOTH -> if (theirs == null) ours else if (ours == null) theirs else sum(theirs, ours)
        }
    }

    private fun push(queue: ArrayDeque<ByteArray>, frame: ByteArray) {
        // A stalled player loses the oldest audio instead of drifting behind the call.
        if (queue.size >= cap) queue.removeFirst()
        queue.addLast(frame)
    }

    private fun sum(a: ByteArray, b: ByteArray): ByteArray {
        val out = if (a.size >= b.size) a.copyOf() else b.copyOf()
        var i = 0
        while (i + 1 < minOf(a.size, b.size)) {
            val mixed = (sample(a, i) + sample(b, i)).coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            out[i] = mixed.toByte(); out[i + 1] = (mixed shr 8).toByte()
            i += 2
        }
        return out
    }

    private fun sample(pcm: ByteArray, i: Int) = ((pcm[i + 1].toInt() shl 8) or (pcm[i].toInt() and 0xff)).toShort().toInt()
}

/**
 * Plays the mix on the phone, wherever the system routes media during a call. The call
 * microphone is muted meanwhile, so none of it leaks back to the other party. Best effort:
 * a failure turns listening off for this call and never touches the call itself.
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
internal class CallMonitor private constructor(private val track: AudioTrack, private val off: () -> Unit) {
    private val mix = MonitorMix()
    @Volatile private var failed = false
    var mode: MonitorMode
        get() = mix.mode
        set(value) { mix.mode = value }

    /** Far-end frames arrive every 20 ms and clock the playback. */
    fun farEnd(pcm: ByteArray) {
        if (failed) return
        mix.offerFarEnd(pcm)
        val out = mix.next() ?: return
        if (runCatching { track.write(out, 0, out.size, AudioTrack.WRITE_NON_BLOCKING) }.getOrDefault(-1) < 0) {
            failed = true
            Thread { off() }.start()
        }
    }

    fun agent(pcm: ByteArray) { if (!failed) mix.offerAgent(pcm) }
    fun interrupt() = mix.interrupt()

    fun release() {
        failed = true
        runCatching { track.stop() }
        runCatching { track.release() }
    }

    companion object {
        fun open(mode: MonitorMode, off: () -> Unit): CallMonitor? = runCatching {
            val rate = CallAudioService.UP_RATE
            val min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val track = AudioTrack.Builder()
                // Media, not voice communication: that strategy belongs to the helper's uplink track.
                .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setBufferSizeInBytes(maxOf(min, CallAudioService.UP_FRAME * 15)).build()
            if (track.state != AudioTrack.STATE_INITIALIZED) { track.release(); return@runCatching null }
            track.play()
            CallMonitor(track, off).also { it.mode = mode }
        }.getOrNull()
    }
}
