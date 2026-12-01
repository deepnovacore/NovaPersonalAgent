package com.nova.nova_mobile.phone.a11y

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertNull
import org.junit.Test

class SnapshotReaderTest {
    @Test fun normalizeMapsPixelsToTheSnapshotRange() {
        assertEquals(0, normalize(0, 1080))
        assertEquals(999, normalize(1079, 1080))
        assertEquals(999, normalize(5000, 1080))
        assertEquals(0, normalize(-3, 1080))
        assertEquals(0, normalize(10, 1))
    }

    @Test fun fieldsAreNeverNamedByTheirContents() {
        assertEquals("Search", nodeName("hunter2", "hunter2", "Search", field = true) { "Query" })
        assertEquals("Query", nodeName("hunter2", "hunter2", null, field = true) { "Query" })
        assertNull(nodeName("hunter2", "hunter2", " ", field = true) { null })
    }

    @Test fun secureFrameNeedsABlackFrameAndReadableAppElements() {
        assertTrue(isSecureFrame(black = true, appWindowElements = 3))
        // Only system windows (for example the status bar) have elements: a black app without content is not secure.
        assertFalse(isSecureFrame(black = true, appWindowElements = 0))
        assertFalse(isSecureFrame(black = false, appWindowElements = 3))
    }

    @Test fun unnamedNodesAreListedOnlyWhenInteractiveOrCarryingState() {
        assertTrue(isListed(named = false, interactive = false, selectedOrChecked = true))
        assertTrue(isListed(named = false, interactive = true, selectedOrChecked = false))
        assertTrue(isListed(named = true, interactive = false, selectedOrChecked = false))
        assertFalse(isListed(named = false, interactive = false, selectedOrChecked = false))
    }

    // Amap's 联系商家 sheet on a Xiaomi 14: drawn last, its numbers were listed elements 403 and 409 of 410.
    @Test fun aDenseScreenKeepsItsLastDrawnSheet() {
        assertTrue(hasRoomFor(listed = 409))
        assertFalse(hasRoomFor(listed = 1000))
    }

    @Test fun otherNodesAreNamedByTextThenDescriptionThenHint() {
        assertEquals("Buy", nodeName(" Buy ", "Purchase", "hint", field = false) { "label" })
        assertEquals("Purchase", nodeName("", "Purchase", "hint", field = false) { "label" })
        assertEquals("hint", nodeName(null, null, "hint", field = false) { "label" })
        assertNull(nodeName(null, null, null, field = false) { "label" })
    }

    @Test fun inputStateTellsWhatAFieldHoldsWithoutItsContent() {
        assertEquals("empty", inputState(null, "kfc"))
        assertEquals("empty", inputState("  ", null))
        assertEquals("typed_by_you", inputState("kfc", "kfc"))
        assertEquals("typed_by_you", inputState(" kfc ", "kfc"))
        assertEquals("other_text", inputState("something else", "kfc"))
        assertEquals("other_text", inputState("kfc", null))
    }
}
