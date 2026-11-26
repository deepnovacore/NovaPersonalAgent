package com.nova.nova_mobile

import com.nova.nova_mobile.ActionEffect.Kind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StuckDetectorTest {
    /** A screen of ten elements named after [name]. */
    private fun screen(name: String, extra: String? = null): Set<String> = ((1..10).map { "$name-$it" } + listOfNotNull(extra)).toSet()
    private fun StuckDetector.observe(name: String?, effect: Kind) = observe(name?.let { screen(it) }, effect)

    @Test fun repeatingAnActionThatKeepsHavingAnEffectIsNeverStuck() {
        val stuck = StuckDetector()
        // Paging a list: the same scroll, a new screen every time.
        repeat(30) { page -> assertEquals(StuckDetector.Result(), stuck.observe("page-$page", Kind.CHANGED)) }
    }

    @Test fun actionsWithoutEffectWarnFirstAndInterruptOnlyAfterSeveral() {
        val stuck = StuckDetector()
        assertEquals("", stuck.observe("list", Kind.CHANGED).note)
        assertEquals("", stuck.observe("list", Kind.NONE).note)
        val results = (1..4).map { stuck.observe("list", Kind.NONE) }
        assertTrue(results[0].note.contains("Stuck warning 1 of 3") && results[0].note.contains("changed nothing"))
        assertTrue(results[0].note.contains("another route"))
        assertEquals(listOf(false, false, false, true), results.map { it.interrupt })
        assertEquals("silent", results[3].reason)
    }

    @Test fun oneNewScreenDoesNotClearTheWarnings() {
        val stuck = StuckDetector()
        stuck.observe("list", Kind.CHANGED)
        repeat(4) { stuck.observe("list", Kind.NONE) }
        assertEquals(StuckDetector.Result(), stuck.observe("details", Kind.CHANGED))
        stuck.observe("details", Kind.NONE)
        // One new screen is not yet progress (a loop can pass through one): the count goes on.
        assertTrue(stuck.observe("details", Kind.NONE).interrupt)
    }

    @Test fun severalNewScreensInARowClearTheWarnings() {
        val stuck = StuckDetector()
        stuck.observe("list", Kind.CHANGED)
        repeat(4) { stuck.observe("list", Kind.NONE) }
        listOf("details", "menu", "cart").forEach { assertEquals(StuckDetector.Result(), stuck.observe(it, Kind.CHANGED)) }
        stuck.observe("cart", Kind.NONE)
        val again = stuck.observe("cart", Kind.NONE)
        assertTrue(again.note.contains("Stuck warning 1 of 3"))
        assertFalse(again.interrupt)
    }

    @Test fun aPageThatComesBackWithABannerOrCounterChangedIsTheSameScreen() {
        val stuck = StuckDetector()
        // A-B-C again and again; each visit of every page differs in one element.
        val seen = (0 until 9).map { i -> stuck.observe(screen(listOf("login", "home", "results")[i % 3], extra = "banner-$i"), Kind.CHANGED) }
        assertTrue(seen.take(5).all { it.reason == null })
        assertEquals("cycle", seen[5].reason)
        assertTrue(seen.drop(5).all { it.reason == "cycle" })
        assertEquals(listOf(false, false, false, true), seen.drop(5).map { it.interrupt })
    }

    @Test fun aTwoScreenCycleIsDetected() {
        val stuck = StuckDetector()
        val seen = listOf("login", "home", "login", "home").map { stuck.observe(it, Kind.CHANGED) }
        assertEquals(listOf("", "", ""), seen.take(3).map { it.note })
        assertEquals("cycle", seen[3].reason)
        assertTrue(seen[3].note.contains("going around") && seen[3].note.contains("hand_to_user"))
        // It keeps cycling: three more detections end the run.
        val more = listOf("login", "home", "login").map { stuck.observe(it, Kind.CHANGED) }
        assertEquals(listOf(false, false, true), more.map { it.interrupt })
    }

    @Test fun aThreeScreenCycleIsDetected() {
        val stuck = StuckDetector()
        val seen = listOf("a", "b", "c", "a", "b", "c").map { stuck.observe(it, Kind.CHANGED) }
        assertTrue(seen.take(5).all { it.reason == null })
        assertEquals("cycle", seen[5].reason)
    }

    @Test fun goingBackToAListOnceOrTwiceIsNormalNavigation() {
        val stuck = StuckDetector()
        val seen = listOf("list", "item-1", "list", "item-2").map { stuck.observe(it, Kind.CHANGED) }
        assertTrue(seen.all { it.note.isEmpty() && !it.interrupt })
        // The third time on the same list is worth a warning; a new screen after it is progress again.
        assertEquals("revisit", stuck.observe("list", Kind.CHANGED).reason)
        assertEquals(StuckDetector.Result(), stuck.observe("item-3", Kind.CHANGED))
    }

    @Test fun anUnstableReadStillCountsSilentActions() {
        val stuck = StuckDetector()
        stuck.observe(null, Kind.NONE)
        assertEquals("silent", stuck.observe(null, Kind.NONE).reason)
        assertEquals(null, stuck.observe(null, Kind.MINOR).reason)
    }
}
