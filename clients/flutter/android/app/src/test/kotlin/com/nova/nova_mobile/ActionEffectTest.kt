package com.nova.nova_mobile

import com.nova.nova_mobile.ActionEffect.Kind
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ActionEffectTest {
    private fun element(name: String, id: String = "app:id/row", role: String = "TextView") = JSONObject()
        .put("ref", "@e1").put("role", role).put("name", name).put("resource_id", id).put("bounds", JSONArray(listOf(0, 0, 10, 10)))
    private fun screen(vararg elements: JSONObject, pkg: String = "test.app") = JSONObject().put("package", pkg).put("elements", JSONArray(elements.toList()))
    private fun list(prefix: String, count: Int) = (1..count).map { element("$prefix item ${('a' + it)}") }.toTypedArray()

    @Test fun anUnchangedScreenIsNoEffect() {
        val result = ActionEffect.compare(screen(*list("Shop", 5)), screen(*list("Shop", 5)), frameChanged = false)!!
        assertEquals(Kind.NONE, result.kind)
        assertEquals("none", result.toJson("tap", null).getString("effect"))
    }

    @Test fun refsBoundsFocusAndDigitsAreNotADifference() {
        val before = screen(element("12:30"), element("Unread 3"))
        val after = screen(element("12:31").put("ref", "@e9").put("bounds", JSONArray(listOf(5, 5, 20, 20))).put("focused", true), element("Unread 4"))
        assertEquals(Kind.NONE, ActionEffect.compare(before, after)!!.kind)
    }

    @Test fun onlyPixelsMovingIsAMinorChange() {
        // A map or canvas: the tree is the same, the frame is not.
        assertEquals(Kind.MINOR, ActionEffect.compare(screen(element("Map")), screen(element("Map")), frameChanged = true)!!.kind)
    }

    @Test fun aNewPageIsAChangeWithANamedDiff() {
        val result = ActionEffect.compare(screen(*list("Result", 6)), screen(element("Opening hours"), element("Address"), element("Reviews"), element("Route")))!!
        assertEquals(Kind.CHANGED, result.kind)
        assertEquals(listOf("Opening hours", "Address", "Reviews", "Route"), result.added)
        assertEquals(6, result.removed.size)
        val json = result.toJson("tap", "moved")
        assertEquals("tap", json.getString("type"))
        assertEquals(4, json.getInt("added_count"))
        assertEquals(6, json.getInt("removed_count"))
        assertEquals("Address", json.getJSONArray("added").getString(1))
        assertEquals("moved", json.getString("note"))
    }

    @Test fun aFlippedStateOrOneNewElementIsMinor() {
        val before = screen(*list("Note", 12), element("Like", "app:id/like").put("selected", false))
        val liked = screen(*list("Note", 12), element("Like", "app:id/like").put("selected", true))
        val result = ActionEffect.compare(before, liked)!!
        assertEquals(Kind.MINOR, result.kind)
        assertEquals(listOf("Like: selected false -> true"), result.altered)
        assertEquals(Kind.MINOR, ActionEffect.compare(before, screen(*list("Note", 12), element("Like", "app:id/like").put("selected", false), element("Loading"))) !!.kind)
        // A field that now holds the run's text.
        val field = { state: String -> screen(element("Search", "app:id/input", "EditText").put("input", state)) }
        assertEquals(listOf("Search: input empty -> typed_by_you"), ActionEffect.compare(field("empty"), field("typed_by_you"))!!.altered)
    }

    @Test fun anotherPackageInFrontIsReportedAsSuch() {
        assertEquals(Kind.OTHER_APP, ActionEffect.compare(screen(element("A")), screen(element("A"), pkg = "com.example.permissions"))!!.kind)
    }

    @Test fun theMainTierTreeIsComparedAsAWhole() {
        val tree = { text: String -> JSONObject().put("package", "test.app").put("tree", text) }
        assertEquals(Kind.CHANGED, ActionEffect.compare(tree("list"), tree("details"))!!.kind)
        // No frame comparison on the main tier: an equal tree is not evidence that nothing happened.
        assertNull(ActionEffect.compare(tree("list"), tree("list")))
        assertNull(ActionEffect.compare(JSONObject().put("fingerprint", "a"), JSONObject().put("fingerprint", "b")))
        assertEquals(Kind.NONE, ActionEffect.compare(tree("list"), tree("list"), frameChanged = false)!!.kind)
    }

    @Test fun diffNamesAreCappedInCountAndLength() {
        val json = ActionEffect.compare(screen(), screen(*(1..40).map { element("x".repeat(100) + ('a' + it % 26) + it.toString().map { c -> 'a' + (c - '0') }.joinToString("")) }.toTypedArray()))!!.toJson("scroll", null)
        assertEquals(6, json.getJSONArray("added").length())
        assertEquals(40, json.getJSONArray("added").getString(0).length)
        assertEquals(40, json.getInt("added_count"))
        assertFalse(json.has("note"))
    }

    @Test fun signatureIdentifiesAScreenByContentAndState() {
        val a = screen(element("Home"), element("Search"))
        assertEquals(ActionEffect.signature(a), ActionEffect.signature(screen(element("Search").put("bounds", JSONArray(listOf(1, 2, 3, 4))), element("Home"))))
        assertNotEquals(ActionEffect.signature(a), ActionEffect.signature(screen(element("Home"), element("Results"))))
        assertNotEquals(ActionEffect.signature(a), ActionEffect.signature(screen(element("Home"), element("Search").put("selected", true))))
        assertNotEquals(ActionEffect.signature(a), ActionEffect.signature(screen(element("Home"), element("Search"), pkg = "other.app")))
        assertNull(ActionEffect.signature(screen(element("Home")).put("changed_during_read", true)))
        assertNull(ActionEffect.signature(screen()))
        assertTrue(ActionEffect.signature(JSONObject().put("package", "p").put("tree", "t")) != null)
        assertNotEquals(ActionEffect.signature(JSONObject().put("package", "p").put("tree", "t")), ActionEffect.signature(JSONObject().put("package", "p").put("tree", "u")))
    }
}
