package com.nova.nova_mobile

import com.nova.nova_mobile.phone.PhoneTier
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class LoginWallTest {
    private fun screen(vararg names: String) = JSONObject().put("package", "test.app").put("snapshot_id", "ph-1")
        .put("elements", JSONArray(names.map { JSONObject().put("ref", "@e1").put("role", "TextView").put("name", it).put("bounds", JSONArray(listOf(0, 0, 10, 10))) }))
    private val login = { screen("关闭", "本机号码一键登录", "其他登录方式") }
    private val results = { screen("搜索", "First result", "Second result") }
    private fun decision(json: String) = ToolDecision.parse(JSONObject(json), PhoneTier.VIRTUAL)
    private val close = { decision("""{"kind":"action","summary":"Close","action":{"type":"tap","ref":"@e1","snapshot_id":"ph-1"}}""") }
    private val handOver = { decision("""{"kind":"action","summary":"Needs sign-in","action":{"type":"hand_to_user","reason":"sign-in required"}}""") }

    @Test fun aSmallPageWithSignInPhrasesIsALoginPage() {
        assertTrue(LoginWall.isLoginPage(login()))
        assertTrue(LoginWall.isLoginPage(screen("Sign in with Google", "Skip")))
        assertFalse(LoginWall.isLoginPage(results()))
        // A full page that merely offers a login entry is not a wall.
        assertFalse(LoginWall.isLoginPage(screen(*(listOf("请登录") + (1..30).map { "Row ${'a' + it % 26}$it" }).toTypedArray())))
        assertFalse(LoginWall.isLoginPage(JSONObject().put("tree", "一键登录")))
    }

    @Test fun dismissingOnceIsFreeTheSecondArrivalIsNotedTheThirdNeedsTheUser() {
        val wall = LoginWall()
        assertEquals(LoginWall.FIRST_NOTE, wall.observe(login()))
        wall.check(close())
        assertEquals("", wall.observe(results()))
        // A couple of reads on the same page are still one arrival.
        assertEquals(LoginWall.NOTE, wall.observe(login()))
        assertEquals(LoginWall.NOTE, wall.observe(login()))
        wall.check(close())
        wall.observe(results())
        wall.check(close())
        assertEquals(LoginWall.NOTE, wall.observe(login()))
        try { wall.check(close()); fail("dismissed again") } catch (e: IllegalArgumentException) { assertEquals(LoginWall.CODE, e.message) }
        wall.check(handOver())
        wall.check(decision("""{"kind":"complete","summary":"Sign-in is required"}"""))
        wall.check(decision("""{"kind":"wait","summary":"Sign-in is required"}"""))
        // Off the wall every action is free again.
        wall.observe(results())
        wall.check(close())
    }

    @Test fun aBannerThatMentionsSigningInIsNotAWall() {
        assertFalse(LoginWall.isLoginPage(screen("首页", "登录后享更多权益", "推荐")))
    }

    @Test fun stayingOnTheWallWithoutDismissingItStillReachesTheUser() {
        val wall = LoginWall()
        assertEquals(LoginWall.FIRST_NOTE, wall.observe(login()))
        wall.observe(login())
        wall.observe(login())
        assertEquals(LoginWall.NOTE, wall.observe(login()))
        repeat(3) { wall.observe(login()) }
        try { wall.check(close()); fail("dismissed again") } catch (e: IllegalArgumentException) { assertEquals(LoginWall.CODE, e.message) }
        wall.check(handOver())
    }

    @Test fun aLookupNeverHandsOverItEndsAsNotFound() {
        val wall = LoginWall(lookup = true)
        assertEquals(LoginWall.LOOKUP_FIRST_NOTE, wall.observe(login()))
        wall.check(close())
        wall.observe(results())
        assertEquals(LoginWall.LOOKUP_NOTE, wall.observe(login()))
        wall.check(close())
        wall.observe(results())
        wall.observe(login())
        for (refused in listOf(close(), handOver())) {
            try { wall.check(refused); fail("accepted") } catch (e: IllegalArgumentException) { assertEquals(LoginWall.CODE, e.message) }
        }
        wall.check(decision("""{"kind":"complete","summary":"The app requires login"}"""))
    }

    @Test fun theLoopRepairsADismissalIntoAHandOver() {
        var n = 0
        var reason = ""
        val executed = mutableListOf<String>()
        val errors = mutableListOf<String>()
        val host = object : LocalToolLoop.Host {
            override fun active() = reason.isEmpty()
            // login, results, login, results, login: the third arrival is the fifth observation.
            override fun observe() = if (n++ % 2 == 0) login() else results().put("elements", results().getJSONArray("elements").put(JSONObject().put("name", "Row ${'a' + n}").put("bounds", JSONArray(listOf(0, 0, 10, 10)))))
            override fun approve(decision: ToolDecision, observation: JSONObject) = true
            override fun execute(action: JSONObject): String { executed += action.getString("type"); if (action.getString("type") == "hand_to_user") reason = "handed"; return "dispatched" }
            override fun finish(summary: String) { reason = "finished" }
            override fun interrupt(value: String) { reason = value }
        }
        LoginWall().let { _ ->
            LocalToolLoop(host, { observation, _ ->
                val error = observation.optString("previous_error")
                if (error.isNotEmpty()) errors += error
                if (error.contains(LoginWall.CODE)) handOver() else close()
            }).run()
        }
        assertEquals("handed", reason)
        assertEquals(listOf("tap", "tap", "tap", "tap", "hand_to_user"), executed)
        assertEquals(1, errors.size)
        assertTrue(errors.single().contains("Only hand_to_user"))
    }
}
