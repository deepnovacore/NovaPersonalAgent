package com.nova.nova_mobile.calls

import android.telecom.DisconnectCause

/** The clock of one agent call, in elapsed-realtime milliseconds. */
internal class CallDeadlines(
    private val placedAt: Long,
    maxSeconds: Int,
    private val answerMs: Long = ANSWER_MS,
    private val unanswered: String = "unanswered",
) {
    private val limitMs = maxSeconds.coerceIn(60, 1800) * 1000L + GRACE_MS
    @Volatile var activeAt: Long? = null
        private set

    fun active(now: Long) { if (activeAt == null) activeAt = now }

    /** A reason to end the call now, or null. [seen]: the companion service has reported the call. */
    fun due(now: Long, seen: Boolean): String? {
        val connected = activeAt
        return when {
            connected != null -> if (now - connected >= limitMs) "time_limit" else null
            !seen && now - placedAt >= SEEN_MS -> "call_not_seen"
            now - placedAt >= answerMs -> unanswered
            else -> null
        }
    }

    fun connectedMs(now: Long): Long = activeAt?.let { now - it } ?: 0

    companion object {
        /** Dart says goodbye before the limit; this is the hard stop after it. */
        const val GRACE_MS = 20_000L
        const val SEEN_MS = 10_000L
        const val ANSWER_MS = 60_000L
        /** An incoming call NearSide answered that is still not connected after this has failed to answer. */
        const val ANSWERING_MS = 10_000L

        fun answering(at: Long, maxSeconds: Int) = CallDeadlines(at, maxSeconds, ANSWERING_MS, "answer_failed")
    }
}

/** Why a call NearSide did not end itself ended, from Telecom's disconnect cause. */
internal fun endReason(cause: Int?, connected: Boolean): String = when (cause) {
    DisconnectCause.BUSY -> "busy"
    DisconnectCause.REJECTED -> "rejected"
    DisconnectCause.MISSED -> "unanswered"
    DisconnectCause.CANCELED -> "canceled"
    DisconnectCause.LOCAL -> "local_hangup"
    DisconnectCause.ERROR -> "network_error"
    DisconnectCause.RESTRICTED -> "restricted"
    DisconnectCause.REMOTE -> if (connected) "remote_hangup" else "rejected"
    else -> if (connected) "remote_hangup" else "call_failed"
}

/**
 * Everything a run must undo, undone exactly once by whichever ending path gets there first.
 * Steps run newest first; a step added after the end is refused so its owner can undo it alone.
 */
internal class CallTeardown {
    private val steps = ArrayList<() -> Unit>()
    @Volatile var finished = false
        private set

    @Synchronized fun add(step: () -> Unit): Boolean {
        if (finished) return false
        steps += step
        return true
    }

    /** True only for the caller that ended the run; [first] runs before any other step. */
    fun finish(first: () -> Unit = {}): Boolean {
        val run = synchronized(this) {
            if (finished) return false
            finished = true
            steps.toList().also { steps.clear() }
        }
        runCatching(first)
        run.asReversed().forEach { runCatching(it) }
        return true
    }
}
