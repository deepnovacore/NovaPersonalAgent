package com.nova.nova_mobile

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class BrowserWebContractTest {
    private val c = BrowserWebContract

    @Test fun onlyWebSchemesLoadAtTopLevel() {
        assertTrue(c.topLevelAllowed("https://example.com/a?b=1"))
        assertTrue(c.topLevelAllowed("http://example.com"))
        assertTrue(c.topLevelAllowed("HTTPS://Example.com/"))
        for (url in listOf(null, "", "intent://scan/#Intent;scheme=zxing;package=com.x;end", "market://details?id=com.x",
            "file:///data/data/x", "content://com.x/y", "data:text/html,hi", "javascript:alert(1)", "about:blank",
            "weixin://dl/business", "https://", "https:///path", "example.com", "https://" + "a".repeat(9000) + ".com")) {
            assertFalse(url.toString(), c.topLevelAllowed(url))
        }
        assertTrue(c.subframeAllowed("about:blank"))
        assertTrue(c.subframeAllowed("blob:https://example.com/1"))
        assertFalse(c.subframeAllowed("intent://x"))
        assertFalse(c.subframeAllowed("file:///etc/hosts"))
        assertEquals("example.com", c.host("https://Example.COM./x"))
        assertNull(c.host("ftp://example.com"))
    }

    @Test fun nothingLoadsFromThisDeviceOrTheLocalNetwork() {
        for (host in listOf("localhost", "a.localhost", "printer.local", "127.0.0.1", "10.1.2.3", "192.168.0.1",
            "172.16.5.5", "169.254.169.254", "100.64.0.1", "0.0.0.0", "224.0.0.1", "[::1]", "::1", "2130706433", "0x7f.1", "127.1", "999.1.1.1", "", null)) {
            assertTrue("$host", c.localHost(host))
            if (host != null) assertFalse(host, c.topLevelAllowed("http://$host/"))
        }
        for (host in listOf("example.com", "8.8.8.8", "172.32.0.1", "100.128.0.1", "local.example.com", "a1.example.com.")) {
            assertFalse(host, c.localHost(host))
        }
        assertTrue(c.topLevelAllowed("http://127.0.0.1:8080/", loopback = true))
        assertTrue(c.topLevelAllowed("http://localhost/", loopback = true))
        assertFalse(c.topLevelAllowed("http://192.168.0.1/", loopback = true))
        assertTrue(c.subframeAllowed("about:blank"))
        assertFalse(c.subframeAllowed("http://10.0.0.1/"))
    }

    @Test fun argumentsAreValidated() {
        assertEquals("https://example.com", c.url("https://example.com"))
        assertNull(c.url(42))
        assertEquals("tree", c.function("tree"))
        for (bad in listOf("", "1tree", "tree()", "a.b", "__proto__x;", "constructor ", "x".repeat(65), 3)) assertNull(c.function(bad))
        assertEquals("[]", c.argsJson("[]"))
        assertEquals("""["s7",4]""", c.argsJson("""["s7",4]"""))
        for (bad in listOf("{}", "1", "[1] [2]", "[1", "not json", null, "[".repeat(40) + "]".repeat(40))) assertNull(bad.toString(), c.argsJson(bad))
        assertNull(c.argsJson("[\"" + "a".repeat(c.maxResultBytes) + "\"]"))
        assertEquals(3.0, c.number(3)!!, 0.0)
        assertEquals(2.5, c.number(2.5)!!, 0.0)
        for (bad in listOf(Double.NaN, Double.POSITIVE_INFINITY, 2e6, "3", true, null)) assertNull(c.number(bad))
        assertEquals("enter", c.key("enter"))
        assertNull(c.key("escape"))
        assertNull(c.text("x".repeat(c.maxTextChars + 1)))
        assertNull(c.script(""))
        assertEquals(true to null, c.clearHost(null))
        assertEquals(true to null, c.clearHost(mapOf("host" to null)))
        assertEquals(true to "example.com", c.clearHost(mapOf("host" to "Example.com")))
        assertFalse(c.clearHost(mapOf("host" to "exa mple.com")).first)
        assertFalse(c.clearHost(mapOf("host" to 5)).first)
    }

    @Test fun cookieAndStorageMatchingStaysWithinTheHost() {
        assertTrue(c.hostMatches("example.com", "example.com"))
        assertTrue(c.hostMatches(".www.example.com", "example.com"))
        assertFalse(c.hostMatches("badexample.com", "example.com"))
        assertFalse(c.hostMatches("example.com", "www.example.com"))
        assertEquals(listOf("www.example.com", "example.com"), c.cookieDomains("www.example.com"))
        assertEquals(listOf("example.com"), c.cookieDomains("example.com"))
        assertEquals(listOf("a", "b"), c.cookieNames("a=1; b=x=y; a=2"))
        val expired = c.expiredCookies("sid", listOf("www.example.com", "example.com"), secure = true)
        assertEquals(3, expired.size)
        assertTrue(expired.all { it.startsWith("sid=;") && it.contains("Max-Age=0") && it.contains("Secure") })
        assertEquals(1, c.expiredCookies("__Host-id", listOf("example.com"), secure = true).size)
    }

    @Test fun decodingIsBoundedAndMapsErrorCodes() {
        fun raw(value: JSONObject) = value.toString()
        assertEquals(BrowserWebContract.Outcome(null, """{"a":1}"""), c.decode(raw(JSONObject().put("k", "ok").put("j", """{"a":1}"""))))
        assertEquals(c.SCRIPT_UNAVAILABLE, c.decode(null).code)
        assertEquals(c.SCRIPT_UNAVAILABLE, c.decode("null").code)
        assertEquals(c.SCRIPT_UNAVAILABLE, c.decode(raw(JSONObject().put("k", "missing"))).code)
        assertEquals(c.INVALID_ARGUMENT, c.decode(raw(JSONObject().put("k", "unknown"))).code)
        assertEquals(c.RESULT_TOO_LARGE, c.decode(raw(JSONObject().put("k", "big"))).code)
        assertEquals(c.SCRIPT_ERROR, c.decode(raw(JSONObject().put("k", "error"))).code)
        assertEquals(c.SCRIPT_ERROR, c.decode("\"text\"").code)
        assertEquals(c.SCRIPT_ERROR, c.decode(raw(JSONObject().put("k", "ok").put("j", 3))).code)
        val huge = raw(JSONObject().put("k", "ok").put("j", "\"" + "a".repeat(c.maxResultBytes) + "\""))
        assertEquals(c.RESULT_TOO_LARGE, c.decode(huge).code)
        assertEquals(c.RESULT_TOO_LARGE, c.decode("x".repeat(c.maxResultBytes * 6 + 300)).code)
        assertEquals(c.RESULT_TOO_LARGE, c.decode("[".repeat(10000)).code)
        // Multi-byte text counts in UTF-8 bytes.
        val wide = raw(JSONObject().put("k", "ok").put("j", "\"" + "你".repeat(c.maxResultBytes / 3 + 1) + "\""))
        assertEquals(c.RESULT_TOO_LARGE, c.decode(wide).code)
    }

    @Test fun wrappersQuoteHostileNamesAndArguments() {
        val hostile = "\"];alert(1);//</script> \u0000"
        val quoted = c.js(hostile)
        assertEquals(hostile, JSONArray("[$quoted]").getString(0))
        assertFalse(quoted.contains("</script>"))
        assertFalse(quoted.contains(' '))
        assertTrue(quoted.all { it.code in 0x20..0x7e })
        val call = c.call("_abc", "sec\"ret", "tree", """["x\"]);evil();//"]""")
        // Arguments travel as one string literal to the bridge, which parses them itself.
        assertTrue(call.contains("g(" + c.js("sec\"ret") + ",\"tree\"," + c.js("""["x\"]);evil();//"]""") + ")"))
        assertFalse(call.contains("evil();//\"]))"))
        // Nothing the page can redefine takes part in the call.
        assertFalse(call.contains("JSON."))
        assertFalse(call.contains(".apply("))
        assertFalse(call.contains("hasOwnProperty"))
        val boot = c.bootstrap("(function (NAME, SECRET) {})", "_abc", "s")
        assertTrue(boot.contains("window.top.location.origin!==location.origin"))
        assertTrue(boot.contains(".call(null,\"_abc\",\"s\")"))
        assertTrue(boot.indexOf("(function (NAME, SECRET) {})") > boot.indexOf("typeof window[\"_abc\"]"))
        assertEquals("_0123456789abcdef", c.newBridgeName("01234567-89AB-CDEF-0123-456789abcdef"))
    }

    @Test fun framesAndSwipesStayInBounds() {
        assertEquals(1f, c.frameScale(700, 500), 0f)
        assertEquals(720f, 2400 * c.frameScale(1080, 2400), 0.5f)
        assertEquals(1f to 1f, c.swipeEnd(100f, 100f, 500f, 900f, 300f.toInt(), 600))
        assertEquals(298f to 598f, c.swipeEnd(100f, 100f, -500f, -900f, 300, 600))
        assertEquals(100f to 50f, c.swipeEnd(100f, 100f, 0f, 50f, 300, 600))
        assertEquals("name_not_resolved", c.loadError(-2))
        assertEquals("tls_error", c.loadError(-11))
        assertEquals("load_failed:-1", c.loadError(-1))
    }
}
