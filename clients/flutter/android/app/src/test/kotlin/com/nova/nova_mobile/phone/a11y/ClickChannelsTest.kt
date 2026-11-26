package com.nova.nova_mobile.phone.a11y

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class ClickChannelsTest {
    private val calls = mutableListOf<String>()
    private val open = object : EffectAdmission { override fun <T> admit(effect: () -> T): T = effect() }
    private fun tap(click: Boolean? = true, consequential: Boolean = false, silent: Boolean = true, touch: () -> Boolean = { true }, effects: EffectAdmission = open) =
        clickThenTouch(effects, click?.let { accepted -> { calls += "click"; accepted } }, consequential,
            { calls += "wait"; silent }, { calls += "touch"; touch() })

    @Test fun aClickThatChangesTheScreenIsEnough() {
        assertTrue(tap(silent = false))
        assertEquals(listOf("click", "wait"), calls)
    }

    @Test fun aSilentClickIsFollowedByOneRealTouch() {
        assertTrue(tap(silent = true))
        assertEquals(listOf("click", "wait", "touch"), calls)
    }

    @Test fun sendPayConfirmAndToggleControlsNeverGetTheSecondChannel() {
        assertTrue(tap(consequential = true, silent = true))
        // Not even the wait: nothing after the click may act again.
        assertEquals(listOf("click"), calls)
    }

    @Test fun aRefusedClickOrNoClickableAncestorTouchesAtOnce() {
        assertTrue(tap(click = false))
        assertEquals(listOf("click", "touch"), calls)
        calls.clear()
        assertTrue(tap(click = null, consequential = true))
        assertEquals(listOf("touch"), calls)
        calls.clear()
        assertFalse(tap(click = false, touch = { false }))
    }

    @Test fun aFailedSecondTouchNeverFailsTheDispatchedClick() {
        assertTrue(tap(touch = { throw IllegalStateException(EFFECT_UNKNOWN) }))
        assertTrue(tap(touch = { throw EffectRefused(SCREEN_CHANGED) }))
        assertTrue(tap(touch = { false }))
    }

    @Test fun anUncertainFirstTouchStaysUnknown() {
        try { tap(click = false, touch = { throw IllegalStateException(EFFECT_UNKNOWN) }); fail("accepted") } catch (e: IllegalStateException) {
            assertEquals(EFFECT_UNKNOWN, e.message)
        }
    }

    @Test fun aStoppedRunRefusesTheClickBeforeAnyEffect() {
        val closed = object : EffectAdmission { override fun <T> admit(effect: () -> T): T = throw EffectRefused(EXECUTION_STOPPED) }
        try { tap(effects = closed); fail("accepted") } catch (e: EffectRefused) { assertEquals(EXECUTION_STOPPED, e.message) }
        assertTrue(calls.isEmpty())
    }

    @Test fun consequentialControlsAreRecognisedByShortLabelIdOrCheckableState() {
        for (name in listOf("发送", "立即支付", "确认", "关注", "收藏", "点赞", "赞 128", "Send", "Pay now", "Follow", "Like"))
            assertTrue(name, ConsequentialControl.matches(name, null, false))
        assertTrue(ConsequentialControl.matches("", "com.example:id/btn_follow", false))
        assertTrue(ConsequentialControl.matches("", "com.example:id/likeButton", false))
        assertTrue(ConsequentialControl.matches("Dark mode", null, checkable = true))
        // Navigation: rows, tabs, search fields and titles.
        for (name in listOf("肯德基(示例路店)", "搜索", "First result", "Details", "Open", "附近", ""))
            assertFalse(name, ConsequentialControl.matches(name, "com.example:id/row_title", false))
        // A long row that merely mentions such a word is a row, not the control.
        assertFalse(ConsequentialControl.matches("示例餐厅 人均50元 1234人收藏 距离500米", null, false))
        assertFalse(ConsequentialControl.matches("", "com.example:id/likely_results", false))
        assertFalse(ConsequentialControl.matches("", "com.example:id/callback_view", false))
    }
}
