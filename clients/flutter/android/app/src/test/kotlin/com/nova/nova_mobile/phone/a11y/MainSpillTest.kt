package com.nova.nova_mobile.phone.a11y

import android.view.accessibility.AccessibilityEvent
import com.nova.nova_mobile.phone.a11y.MainSpill.Signal
import com.nova.nova_mobile.phone.a11y.MainSpill.Verdict
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MainSpillTest {
    private val target = "com.example.maps"
    private val own = "com.nova.app"
    private fun decide(topNow: Int, topBefore: Int = -1, actionAt: Long = 10_000, now: Long = 11_000, signals: List<Signal> = emptyList()) =
        MainSpill.decide(topNow, topBefore, actionAt, now, signals, target, own)

    @Test fun aTargetTaskThatArrivesOnMainRightAfterTheActionIsReclaimed() {
        assertEquals(Verdict.RECLAIM, decide(topNow = 42))
        // The page's own window coming up on the main display is the arrival itself, not the user.
        assertEquals(Verdict.RECLAIM, decide(42, signals = listOf(Signal(10_400, AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED, target))))
        // NearSide's own overlay (stop control, floating pet) does not make the arrival the user's.
        assertEquals(Verdict.RECLAIM, decide(42, signals = listOf(Signal(10_400, AccessibilityEvent.TYPE_VIEW_CLICKED, own))))
    }

    @Test fun nothingOfTheTargetOnMainMeansNothingToDo() {
        assertEquals(Verdict.NONE, decide(topNow = -1))
    }

    @Test fun aTaskThatWasAlreadyOnTopOfMainBeforeTheActionIsTheUsers() {
        assertEquals(Verdict.USERS, decide(topNow = 42, topBefore = 42))
        // Another task of the target replacing it is a new arrival.
        assertEquals(Verdict.RECLAIM, decide(topNow = 43, topBefore = 42))
    }

    @Test fun userInputOnMainAroundTheActionLeavesTheTaskWithTheUser() {
        for (type in listOf(AccessibilityEvent.TYPE_VIEW_CLICKED, AccessibilityEvent.TYPE_VIEW_LONG_CLICKED, AccessibilityEvent.TYPE_TOUCH_INTERACTION_START)) {
            assertEquals(Verdict.USERS, decide(42, signals = listOf(Signal(10_500, type, "com.example.launcher"))))
            assertEquals(Verdict.USERS, decide(42, signals = listOf(Signal(10_500, type, target))))
        }
        // Shortly before the action: the user was opening it themselves.
        assertEquals(Verdict.USERS, decide(42, signals = listOf(Signal(10_000 - MainSpill.USER_LEAD_MS, AccessibilityEvent.TYPE_VIEW_CLICKED, "com.example.launcher"))))
        // Long before: unrelated.
        assertEquals(Verdict.RECLAIM, decide(42, signals = listOf(Signal(10_000 - MainSpill.USER_LEAD_MS - 1, AccessibilityEvent.TYPE_VIEW_CLICKED, "com.example.launcher"))))
        // The user navigating on the main display (launcher, recents, another app) shows as that app's window.
        assertEquals(Verdict.USERS, decide(42, signals = listOf(Signal(10_300, AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED, "com.example.launcher"))))
    }

    @Test fun anArrivalOutsideTheWindowIsNotAttributedToTheAction() {
        assertEquals(Verdict.RECLAIM, decide(42, now = 10_000 + MainSpill.WINDOW_MS))
        assertEquals(Verdict.NONE, decide(42, now = 10_000 + MainSpill.WINDOW_MS + 1))
        assertEquals(Verdict.NONE, decide(42, now = 9_000))
    }

    @Test fun contentChangesAndUnknownPackagesAreNotUserSignals() {
        assertFalse(MainSpill.isUserSignal(Signal(1, AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED, "com.example.clock"), target, own))
        assertFalse(MainSpill.isUserSignal(Signal(1, AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED, null), target, own))
        assertTrue(MainSpill.isUserSignal(Signal(1, AccessibilityEvent.TYPE_VIEW_CLICKED, null), target, own))
    }

    @Test fun signalsAreBounded() {
        val signals = MainSpill.Signals()
        repeat(100) { signals.add(Signal(it.toLong(), AccessibilityEvent.TYPE_VIEW_CLICKED, "p")) }
        assertEquals(24, signals.snapshot().size)
        assertEquals(99L, signals.snapshot().last().at)
        signals.clear()
        assertTrue(signals.snapshot().isEmpty())
    }
}
