package com.nova.nova_local_ai

import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class ModelFilesTest {
    /** The same cases as the iOS `testSelectArchiveEntryMatchesDesktop`. */
    @Test
    fun selectArchiveEntryMatchesDesktop() {
        val s = ModelFiles::selectArchiveEntry
        assertEquals("encoder.onnx", s("model/encoder.onnx", listOf("encoder.onnx")))
        assertEquals("encoder.onnx", s("./model/encoder.onnx", listOf("*")))
        assertEquals("test_wavs/0.wav", s("model/test_wavs/0.wav", listOf("test_wavs/")))
        assertNull(s("model/test_wavs/0.wav", listOf("test_wavs")))
        assertNull(s("model/other.txt", listOf("encoder.onnx", "dir/")))
        assertNull(s("model", listOf("*")))
        assertNull(s("model/", listOf("*")))
        assertNull(s("model/../escape", listOf("*")))
        assertNull(s("model/./x", listOf("*")))
        assertNull(s("/abs/file", listOf("*")))
        assertEquals("a/b", s("model//a//b", listOf("a/b")))
    }

    @Test
    fun namesWithControlCharactersAreRefused() {
        assertEquals("m/tokens.txt", ModelFiles.validName("m/tokens.txt"))
        for (name in listOf("m/a\u0000b", "m/a\nb", "m/\u007f")) {
            try {
                ModelFiles.validName(name)
                fail("accepted $name")
            } catch (error: LocalAiError) {
                assertEquals("archive_invalid", error.code)
            }
        }
    }

    @Test
    fun resumeRecordsOnlyMatchTheSameUrlAndSize() {
        val directory = Files.createTempDirectory("sidecars").toFile()
        try {
            val part = File(directory, "model.part").path
            val job = DownloadJob("k", "https://a.example/model", part, 10, true)
            val sidecars = DownloadSidecars(part)
            assertFalse(sidecars.matches(job))
            sidecars.save(job)
            assertTrue(sidecars.matches(job))
            assertTrue(sidecars.matches(job.copy(key = "other", allowsExpensive = false)))
            assertFalse(sidecars.matches(job.copy(url = "https://b.example/model")))
            assertFalse(sidecars.matches(job.copy(expectedBytes = 11)))
            sidecars.bytes.writeBytes(ByteArray(4))
            assertEquals(4L, sidecars.storedBytes())
            sidecars.clear()
            assertNull(sidecars.storedBytes())
            assertFalse(sidecars.matches(job))
        } finally {
            directory.deleteRecursively()
        }
    }
}
