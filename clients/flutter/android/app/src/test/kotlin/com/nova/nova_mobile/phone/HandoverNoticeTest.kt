package com.nova.nova_mobile.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HandoverNoticeTest {
    private fun event(state: TakeoverState, byModel: Boolean) = PhoneTakeoverEvent("t1", state, byModel, "sign-in required")

    @Test fun onlyAModelRequestThatIsStillWaitingNotifies() {
        assertTrue(HandoverNotice.shows(event(TakeoverState.REQUESTED, byModel = true)))
        // The user took over themselves, or the wait is over.
        assertFalse(HandoverNotice.shows(event(TakeoverState.REQUESTED, byModel = false)))
        for (state in TakeoverState.entries - TakeoverState.REQUESTED) assertFalse(HandoverNotice.shows(event(state, byModel = true)))
    }

    @Test fun hostCodesGetCopyAndAModelReasonIsShownShortened() {
        assertEquals("NearSide 需要你来处理", HandoverNotice.copy(null, chinese = true).first)
        assertTrue(HandoverNotice.copy("secure_page", chinese = true).second.contains("受保护"))
        assertTrue(HandoverNotice.copy("outside_target_app", chinese = false).second.contains("another app"))
        assertEquals("需要 登录 后继续", HandoverNotice.copy("  需要\n登录   后继续 ", chinese = true).second)
        assertEquals(120, HandoverNotice.copy("x y ".repeat(100), chinese = false).second.length)
        // Numbers quoted from the screen are masked.
        assertEquals("登录页显示 *** 需要验证码", HandoverNotice.copy("登录页显示 155 **** 0100 需要验证码", chinese = true).second)
        assertEquals("Call *** to confirm", HandoverNotice.copy("Call 010-5555-0100 to confirm", chinese = false).second)
        assertEquals("余额 ¥*** 尾号 ***", HandoverNotice.copy("余额 ¥1,234.50 尾号 7", chinese = true).second)
        assertEquals("Pay $*** now", HandoverNotice.copy("Pay $12.34 now", chinese = false).second)
        // A code without copy is never shown raw.
        assertFalse(HandoverNotice.copy("some_future_code", chinese = false).second.contains("some_future_code"))
        assertEquals(HandoverNotice.copy("", chinese = true), HandoverNotice.copy("some_future_code", chinese = true))
    }
}
