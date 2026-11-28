package com.nova.nova_mobile

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** The inbox layout Dart reads (`share_inbox.dart`), item for item the same as iOS `NovaInbox`. */
class NovaShareInboxTest {
    private val root: File = Files.createTempDirectory("inbox").toFile()
    private val scratch: File = Files.createTempDirectory("incoming").toFile()
    private var n = 0
    private fun file(name: String, vararg bytes: Byte) = name to File(scratch, "${n++}").apply { writeBytes(bytes) }

    @Test fun anItemIsListedAsIosListsIt() {
        val id = NovaShareInbox.add(root, "看看这个", null, listOf(file("photo.jpg", 1, 2, 3), file("a/b:c.pdf", 4)), now = 42)
        assertTrue(Regex("^[A-F0-9-]{36}$").matches(id))
        val manifest = JSONObject(File(root, "$id/manifest.json").readText())
        assertEquals(setOf("id", "note", "files", "created_at", "text"), manifest.keys().asSequence().toSet())
        assertEquals("", manifest.getString("note"))
        assertEquals("1-photo.jpg", manifest.getJSONArray("files").getString(0))
        assertEquals("2-a_b_c.pdf", manifest.getJSONArray("files").getString(1))
        val item = NovaShareInbox.list(root).single()
        assertEquals(id, item["id"])
        assertEquals("看看这个", item["text"])
        assertEquals(42L, (item["created_at"] as Number).toLong())
        @Suppress("UNCHECKED_CAST") val files = item["files"] as List<Map<String, String>>
        assertEquals(listOf("photo.jpg", "a_b_c.pdf"), files.map { it["name"] })
        assertEquals(File(root, "$id/1-photo.jpg").absolutePath, files[0]["path"])
        assertFalse(root.list()!!.any { it.startsWith(".staging") })
        assertEquals("3 bytes moved, not copied", 0, scratch.list()!!.size)
        assertEquals(3L, File(root, "$id/1-photo.jpg").length())
    }

    @Test fun aLoneLinkIsTheUrlWithItsTitleAsText() {
        NovaShareInbox.add(root, "  https://example.com/a?b=1  ", "Example page", emptyList())
        val item = NovaShareInbox.list(root).single()
        assertEquals("https://example.com/a?b=1", item["url"])
        assertEquals("Example page", item["text"])
    }

    @Test fun textAroundALinkStaysText() {
        NovaShareInbox.add(root, "看这个 https://example.com", null, emptyList())
        val item = NovaShareInbox.list(root).single()
        assertEquals("看这个 https://example.com", item["text"])
        assertFalse(item.containsKey("url"))
    }

    @Test fun limitsMatchIos() {
        NovaShareInbox.add(root, "x".repeat(30_000), null, (1..6).map { file("$it.png", 1) })
        val item = NovaShareInbox.list(root).single()
        assertEquals(20_000, (item["text"] as String).length)
        assertEquals(4, (item["files"] as List<*>).size)
        assertTrue(runCatching { NovaShareInbox.add(root, "", null, listOf(file("e.png"))) }.isFailure)
        repeat(19) { NovaShareInbox.add(root, "t$it", null, emptyList()) }
        assertTrue(runCatching { NovaShareInbox.add(root, "full", null, emptyList()) }.isFailure)
    }

    @Test fun oldestFirstAndRemovedById() {
        val late = NovaShareInbox.add(root, "late", null, emptyList(), now = 200)
        val early = NovaShareInbox.add(root, "early", null, emptyList(), now = 100)
        assertEquals(listOf(early, late), NovaShareInbox.list(root).map { it["id"] })
        NovaShareInbox.remove(root, "../$late")
        NovaShareInbox.remove(root, early)
        assertEquals(listOf(late), NovaShareInbox.list(root).map { it["id"] })
    }

    @Test fun aBrokenItemIsDropped() {
        val id = NovaShareInbox.add(root, "ok", null, emptyList())
        File(root, "$id/manifest.json").writeText("{")
        assertTrue(NovaShareInbox.list(root).isEmpty())
        assertFalse(File(root, id).exists())
    }

    @Test fun namesAreMadeSafeAsOnIos() {
        assertEquals("file", NovaShareInbox.safeName(""))
        assertEquals("file.hidden", NovaShareInbox.safeName(".hidden"))
        assertEquals("a_b_c", NovaShareInbox.safeName("a/b\\c"))
        assertEquals(120, NovaShareInbox.safeName("y".repeat(200)).length)
    }
}
