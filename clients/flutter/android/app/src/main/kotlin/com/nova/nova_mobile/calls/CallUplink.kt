package com.nova.nova_mobile.calls

import com.nova.nova_mobile.phone.shell.CallAudioService

/** How much agent audio was written to the call since the last interrupt. */
data class Played(val ms: Int, val drained: Boolean)

/**
 * Agent speech (24 kHz mono PCM16) waiting for the call uplink. Bounded: when Dart runs far
 * ahead the oldest audio is dropped. Sliced into 20 ms frames; a short tail is sent padded with
 * silence once no more audio arrived for one pacer tick.
 */
internal class Uplink(private val cap: Int = CAP, private val frame: Int = CallAudioService.UP_FRAME) {
    class Frame(val pcm: ByteArray, val audio: Int)

    private val ring = ByteArray(cap)
    private var head = 0
    private var size = 0
    private var fresh = false
    private var sentBytes = 0L
    private var reportedMs = 0
    private var pending = false
    var dropped = 0L
        private set

    @Synchronized fun offer(pcm: ByteArray) {
        if (pcm.isEmpty()) return
        var data = pcm
        if (data.size > cap) { dropped += data.size - cap; data = data.copyOfRange(data.size - cap, data.size) }
        var overflow = size + data.size - cap
        if (overflow > 0) {
            overflow += overflow and 1 // keep whole PCM16 samples
            val drop = minOf(overflow, size)
            head = (head + drop) % cap; size -= drop; dropped += drop
        }
        val start = (head + size) % cap
        val first = minOf(data.size, cap - start)
        System.arraycopy(data, 0, ring, start, first)
        System.arraycopy(data, first, ring, 0, data.size - first)
        size += data.size
        fresh = true
    }

    @Synchronized fun next(): Frame? {
        if (size >= frame) return Frame(take(frame), frame)
        if (size == 0) return null
        if (fresh) { fresh = false; return null }
        val audio = size
        return Frame(take(size).copyOf(frame), audio)
    }

    private fun take(n: Int): ByteArray {
        val out = ByteArray(n)
        val first = minOf(n, cap - head)
        System.arraycopy(ring, head, out, 0, first)
        System.arraycopy(ring, 0, out, first, n - first)
        head = (head + n) % cap; size -= n
        return out
    }

    /** After a frame reached the call. Returns a progress report about every [REPORT_MS]. */
    @Synchronized fun sent(audio: Int): Played? {
        sentBytes += audio
        pending = true
        val ms = playedMs()
        if (ms - reportedMs < REPORT_MS) return null
        reportedMs = ms
        return Played(ms, false)
    }

    /** When the pacer found nothing to send: one drained report per stretch of speech. */
    @Synchronized fun idle(): Played? {
        if (size > 0 || !pending) return null
        pending = false
        reportedMs = playedMs()
        return Played(reportedMs, true)
    }

    /** Barge-in: forgets queued audio. Returns how much had been written before it. */
    @Synchronized fun interrupt(): Int {
        val ms = playedMs()
        head = 0; size = 0; fresh = false; sentBytes = 0; reportedMs = 0; pending = false
        return ms
    }

    @Synchronized fun queued(): Int = size

    private fun playedMs() = (sentBytes / BYTES_PER_MS).toInt()

    companion object {
        const val CAP = 960_000
        const val REPORT_MS = 200
        private const val BYTES_PER_MS = CallAudioService.UP_RATE * 2 / 1000
    }
}

/**
 * Absolute-deadline pacing for the uplink pipe: [sent] returns how long to wait so that no more
 * than [leadNs] of audio is ahead of real time in the helper's pipe. Idle time is never banked.
 */
internal class PaceClock(private val frameNs: Long = 20_000_000, private val leadNs: Long = 60_000_000) {
    private var due = Long.MIN_VALUE

    fun sent(now: Long): Long {
        due = maxOf(due, now) + frameNs
        return maxOf(0L, due - leadNs - now)
    }
}
