package com.nova.nova_mobile

import com.nova.nova_mobile.phone.PhoneSnapshot
import com.nova.nova_mobile.phone.UiElement
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class PhoneLookupTest {
    private fun rejects(code: String, block: () -> Unit) {
        try { block(); fail("accepted") } catch (e: IllegalArgumentException) { assertEquals(code, e.message) }
    }

    @Test fun onlyTheExactLookupStringEnablesTheMode() {
        assertTrue(PhoneLookup.enabled("lookup"))
        for (mode in listOf(null, "", "Lookup", " lookup", "lookup ", "call", true, JSONObject.NULL)) assertFalse("$mode", PhoneLookup.enabled(mode))
    }

    @Test fun numbersMatchWithinOneTextWhateverTheSeparators() {
        assertEquals("01055550100", PhoneLookup.digits("010-5555-0100"))
        assertTrue(PhoneLookup.onScreen("010-5555-0100", listOf("010 5555 0100")))
        assertTrue(PhoneLookup.onScreen("(010) 5555-0100", listOf("01055550100")))
        assertTrue(PhoneLookup.onScreen("+1 555 555 0100", listOf("+1 (555) 555-0100")))
        assertTrue(PhoneLookup.onScreen("010-5555-0100", listOf("商家电话：010-5555-0100（营业时间内）")))
        assertFalse(PhoneLookup.onScreen("55-0100", listOf("55-0100")))
        assertFalse(PhoneLookup.onScreen("010-5555-0100", listOf("010-5555", "0100")))
        assertFalse(PhoneLookup.onScreen("010-5555-0199", listOf("010-5555-0100")))
        assertTrue(PhoneLookup.onScreen("010-5555-0100转8001", listOf("电话 010-55550100 转 8001")))
        assertFalse(PhoneLookup.onScreen("010-5555-0100 ext 8001", listOf("010-5555-0100")))
    }

    @Test fun foundAcceptsUpToThreeWellFormedItems() {
        val one = JSONObject().put("name", "示例餐厅").put("number", "010-5555-0100").put("address", "示例路 1 号")
        assertEquals(listOf(PhoneLookup.Found("示例餐厅", "010-5555-0100", "示例路 1 号")), PhoneLookup.parseFound(JSONArray().put(one)))
        assertEquals(emptyList<PhoneLookup.Found>(), PhoneLookup.parseFound(JSONArray()))
        for (number in listOf("+1 (555) 555-0100", "010-5555-0100转8001", "010 5555 0100 ext. 12", "+15555550100 x12", "01055550100"))
            assertEquals(number, PhoneLookup.parseFound(JSONArray().put(JSONObject().put("name", "A").put("number", number))).single().number)
        assertNull(PhoneLookup.parseFound(JSONArray().put(JSONObject().put("name", "A").put("number", "01055550100").put("address", JSONObject.NULL))).single().address)
        val ok = JSONObject().put("name", "A").put("number", "01055550100")
        val invalid = listOf<Any?>(
            null, ok, "[]", JSONArray().put(ok).put(ok).put(ok).put(ok), JSONArray().put("01055550100"),
            JSONArray().put(JSONObject().put("number", "01055550100")),
            JSONArray().put(JSONObject().put("name", " ").put("number", "01055550100")),
            JSONArray().put(JSONObject().put("name", "A".repeat(81)).put("number", "01055550100")),
            JSONArray().put(JSONObject().put("name", "A")),
            JSONArray().put(JSONObject().put("name", "A").put("number", "55-0100")),
            JSONArray().put(JSONObject().put("name", "A").put("number", "tel:01055550100")),
            JSONArray().put(JSONObject().put("name", "A").put("number", "010-5555-0100 call me")),
            JSONArray().put(JSONObject().put("name", "A").put("number", "1".repeat(41))),
            JSONArray().put(JSONObject().put("name", "A").put("number", 1055550100)),
            JSONArray().put(JSONObject().put("name", "A").put("number", "01055550100").put("address", "x".repeat(121))),
            JSONArray().put(JSONObject().put("name", "A").put("number", "01055550100").put("hours", "9-21")),
        )
        for (value in invalid) rejects(PhoneLookup.INVALID_FOUND) { PhoneLookup.parseFound(value) }
    }

    @Test fun verifyRequiresEveryNumberOnScreenAndPassesNotFound() {
        val found = listOf(PhoneLookup.Found("A", "010-5555-0100", null), PhoneLookup.Found("B", "010-5555-0101", null))
        PhoneLookup.verify(found, listOf("010-5555-0100", "电话 010 5555 0101"))
        rejects(PhoneLookup.NUMBER_NOT_ON_SCREEN) { PhoneLookup.verify(found, listOf("010-5555-0100")) }
        PhoneLookup.verify(emptyList(), emptyList())
    }

    @Test fun observationTextsKeepFieldsApartAndSkipTypedText() {
        val observation = JSONObject()
            .put("elements", JSONArray()
                .put(JSONObject().put("class", "android.widget.TextView").put("name", "示例餐厅").put("content_description", "010-5555-0100"))
                .put(JSONObject().put("class", "android.widget.EditText").put("name", "010-5555-0199").put("content_description", "")))
            .put("tree", "android.widget.TextView|id/phone|[0,1234][1080,2400]|010 5555 0102|\nandroid.widget.EditText|id/q|[0,0][1,1]|010-5555-0103|")
        val texts = PhoneLookup.observationTexts(observation)
        assertTrue(PhoneLookup.onScreen("010-5555-0100", texts))
        assertTrue(PhoneLookup.onScreen("010-5555-0102", texts))
        assertFalse(PhoneLookup.onScreen("010-5555-0199", texts))
        assertFalse(PhoneLookup.onScreen("010-5555-0103", texts))
        // Bounds digits never count.
        assertFalse(PhoneLookup.onScreen("1234108024", texts))
    }

    @Test fun snapshotTextsSkipAggregatedContainersAndFields() {
        fun e(name: String, editable: Boolean = false, aggregated: Boolean = false) =
            UiElement("@e1", "View", name, listOf(0, 0, 10, 10), null, true, editable, false, false, false, aggregated = aggregated)
        val snapshot = PhoneSnapshot("ph-1", "a.b", 1, 1, listOf(e("010-5555"), e("0100"), e("010-5555 0100", aggregated = true), e("010-5555-0101", editable = true), e("电话 010-5555-0102")), "", false, false)
        val texts = PhoneLookup.snapshotTexts(snapshot)
        assertFalse(PhoneLookup.onScreen("010-5555-0100", texts))
        assertFalse(PhoneLookup.onScreen("010-5555-0101", texts))
        assertTrue(PhoneLookup.onScreen("010-5555-0102", texts))
    }

    @Test fun lookupActionTypesAreTheReadOnlySet() {
        for (type in listOf("tap", "scroll", "swipe", "back", "type", "submit", "open_app", "hand_to_user")) assertTrue(type, PhoneLookup.allowsAction(type))
        for (type in listOf("launch", "home", "call", "long_press", "")) assertFalse(type, PhoneLookup.allowsAction(type))
    }

    @Test fun tapLabelsThatCouldDialOrChangeSomethingAreRefused() {
        for (label in listOf("010-5555-0100", "电话 010 5555 0100", "+1 (555) 555-0100", "呼叫", "拨打电话", "拨号", "立即拨打", "打电话给商家",
            "Call", "call now", "Calling", "Dial", "open dialer"))
            assertEquals(label, PhoneLookup.WOULD_PLACE_CALL, PhoneLookup.tapRefusal(label))
        for (label in listOf("下单", "立即支付", "付款", "购买", "立即预订", "预订", "订座", "提交", "收藏", "关注", "评论", "点评", "写评价", "发送", "分享", "领券", "抢购",
            "Order now", "Pay", "Buy", "Book a table", "Submit", "Send", "Share", "Follow", "Like"))
            assertEquals(label, PhoneLookup.READ_ONLY_TASK, PhoneLookup.tapRefusal(label))
        for (label in listOf("电话", "联系电话", "商家电话", "Phone", "phone", "示例餐厅", "4.8分 人均 88", "营业时间 09:00-21:00", "Callback", "Booking.example", "Dialog", ""))
            assertNull(label, PhoneLookup.tapRefusal(label))
    }

    @Test fun dialerPackagesIncludeTheDefaultDialer() {
        for (pkg in listOf("com.android.incallui", "com.android.server.telecom", "com.android.dialer", "com.google.android.dialer", "com.android.contacts", "com.android.phone"))
            assertTrue(pkg, PhoneLookup.isDialer(pkg, null))
        assertTrue(PhoneLookup.isDialer("com.example.dialer", "com.example.dialer"))
        assertFalse(PhoneLookup.isDialer("com.example.maps", "com.example.dialer"))
        assertFalse(PhoneLookup.isDialer("com.example.maps", null))
    }

    @Test fun loggingInIsNotReadOnly() {
        for (label in listOf("一键登录", "本机号码一键登录", "登录/注册", "同意并继续", "微信授权登录")) {
            assertEquals(label, PhoneLookup.READ_ONLY_TASK, PhoneLookup.tapRefusal(label))
        }
    }
}
