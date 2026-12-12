package com.nova.nova_mobile.phone.a11y

import android.view.accessibility.AccessibilityEvent

/**
 * Android puts an activity started from a non-activity context (a service, an application context, a notification
 * trampoline) on the default display, not on the display of the app's visible task. The run's display then shows no
 * change after a tap. This decides, without I/O, whether a task of the run's target that came to the top of the main
 * display belongs to the run's last action (it is then moved back to the run's display) or to the user.
 */
internal object MainSpill {
    /** An arrival later than this after the action is not attributed to it. */
    const val WINDOW_MS = 6_000L
    /** User input on the main display this long before the action still makes the arrival the user's. */
    const val USER_LEAD_MS = 2_500L
    private const val KEPT = 24

    enum class Verdict {
        /** Nothing of the target arrived on the main display. */
        NONE,
        /** The action opened it there: move it to the run's display. */
        RECLAIM,
        /** The user opened or is using it on the main display: leave it. */
        USERS,
    }

    /** One main-display accessibility event that may show the user acting there. */
    data class Signal(val at: Long, val type: Int, val packageName: String?)

    /** Bounded record of main-display signals; written on the accessibility thread, read by the run's worker. */
    class Signals {
        private val kept = ArrayDeque<Signal>()
        @Synchronized fun add(signal: Signal) { kept.addLast(signal); if (kept.size > KEPT) kept.removeFirst() }
        @Synchronized fun clear() = kept.clear()
        @Synchronized fun snapshot(): List<Signal> = kept.toList()
    }

    /**
     * A touch, click or long click on the main display is the user's (the run never acts there). So is a window of
     * another app coming up there: the user navigating (launcher, recents, another app). Windows of [target] are what
     * the action itself opens, and [own] is NearSide's overlay; neither counts.
     */
    fun isUserSignal(signal: Signal, target: String, own: String): Boolean = when (signal.type) {
        AccessibilityEvent.TYPE_VIEW_CLICKED,
        AccessibilityEvent.TYPE_VIEW_LONG_CLICKED,
        // Touch exploration is usually off, so touch-start rarely arrives; a scroll there is the user's hand too.
        AccessibilityEvent.TYPE_VIEW_SCROLLED,
        AccessibilityEvent.TYPE_TOUCH_INTERACTION_START -> signal.packageName != own
        AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> signal.packageName != null && signal.packageName != target && signal.packageName != own
        else -> false
    }

    /**
     * [topNow] is the target's task on top of the main display (-1: none), [topBefore] the same just before the action
     * at [actionAt]. A task that was already there is the user's; so is one that arrived while the user was acting on
     * the main display.
     */
    fun decide(topNow: Int, topBefore: Int, actionAt: Long, now: Long, signals: List<Signal>, target: String, own: String): Verdict {
        if (topNow < 0 || now < actionAt || now - actionAt > WINDOW_MS) return Verdict.NONE
        if (topNow == topBefore) return Verdict.USERS
        if (signals.any { it.at >= actionAt - USER_LEAD_MS && it.at <= now && isUserSignal(it, target, own) }) return Verdict.USERS
        return Verdict.RECLAIM
    }
}
