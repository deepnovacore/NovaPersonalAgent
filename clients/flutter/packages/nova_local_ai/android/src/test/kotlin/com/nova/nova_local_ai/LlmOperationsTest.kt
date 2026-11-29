package com.nova.nova_local_ai

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The same cases as the iOS `LlmOperationsTests`, plus the Android load options. */
class LlmOperationsTest {
    private val log = mutableListOf<String>()
    private val routes = mutableListOf<String>()
    private var foreground = true
    private var stops = 0
    private val ops = LlmOperations(isForeground = { foreground }) { owner, id, fields ->
        val kind = when {
            fields["done"] != null -> "done"
            fields["error"] != null -> "error=${fields["error"]}"
            fields["text"] != null -> "text=${fields["text"]}"
            fields["image"] != null -> "image=${fields["image"]}/${fields["images"]}"
            else -> "?"
        }
        log.add("$id:$kind")
        routes.add("$owner>$id")
    }

    private fun begin(id: String, owner: String = "A"): Int? {
        var serial: Int? = null
        val error = ops.beginGeneration(id, owner) { value -> serial = value; { stops += 1 } }
        return if (error == null) serial else null
    }

    private fun retire(serial: Int, failure: String? = null) =
        ops.retire(serial, failure, promptTokens = 3, outputTokens = 5) { log.add("saved") }

    @Test
    fun cancelAcknowledgesOnlyAfterTheGenerationRetires() {
        val serial = begin("g1")!!
        ops.deliver(serial, mapOf("text" to "a"))
        ops.cancel("g1") { log.add("ack") }
        assertEquals(1, stops)
        assertEquals(listOf("g1:text=a"), log)
        assertNull("still busy until the work retires", begin("g2"))
        ops.cancel(null) { log.add("ack2") }
        assertEquals(1, stops)
        retire(serial)
        assertEquals(listOf("g1:text=a", "g1:error=cancelled", "ack", "ack2"), log)
        assertFalse(ops.isGenerating)
    }

    @Test
    fun cancelThenGenerateSucceeds() {
        val first = begin("g1")!!
        ops.cancel("g1") { assertNotNull("the ack means a new generation can start", begin("g2")) }
        retire(first)
        assertTrue(ops.isGenerating)
        assertEquals(listOf("g1:error=cancelled"), log)
    }

    @Test
    fun completionThatRacesACancelReportsCancelled() {
        val serial = begin("g1")!!
        ops.cancel(null) {}
        retire(serial)
        assertEquals(listOf("g1:error=cancelled"), log)
    }

    @Test
    fun exactlyOneTerminalEventAndStaleCallbacksAreDropped() {
        val serial = begin("g1")!!
        retire(serial)
        assertEquals(listOf("saved", "g1:done"), log)
        ops.deliver(serial, mapOf("text" to "late"))
        retire(serial, "generation_failed")
        ops.cancel("g1") { log.add("ack") }
        assertEquals(listOf("saved", "g1:done", "ack"), log)
        val failing = begin("g2")!!
        retire(failing, "generation_failed")
        assertEquals("g2:error=generation_failed", log.last())
    }

    @Test
    fun cancelForAnotherIdIsIgnored() {
        val serial = begin("g1")!!
        ops.cancel("other") { log.add("ack") }
        assertEquals(0, stops)
        retire(serial)
        assertEquals(listOf("ack", "saved", "g1:done"), log)
    }

    @Test
    fun abortEndsOnceAndFreesTheEngineImmediately() {
        val serial = begin("g1")!!
        ops.cancel("g1") { log.add("ack") }
        ops.abort()
        assertEquals("already stopped by the cancel", 1, stops)
        assertEquals(listOf("g1:error=cancelled", "ack"), log)
        val next = begin("g2")!!
        ops.deliver(serial, mapOf("text" to "stale"))
        retire(serial)
        assertTrue(ops.isGenerating)
        ops.deliver(next, mapOf("image" to 1, "images" to 2))
        ops.deliver(next, mapOf("text" to "b"))
        retire(next)
        assertEquals(listOf("g1:error=cancelled", "ack", "g2:image=1/2", "g2:text=b", "saved", "g2:done"), log)
        ops.abort()
        assertEquals(6, log.size)
    }

    // Loads

    private val answers = mutableListOf<String>()
    private fun waiter(name: String): (LocalAiError?) -> Unit = { answers.add("$name:${it?.code ?: "ok"}") }
    private fun request(directory: String = "/m/a", context: Int = 4096, imageMaxTokens: Int? = null, visionGpu: Boolean = false) =
        LlmLoadRequest(directory, context, imageMaxTokens, visionGpu)

    private fun answer(finished: Pair<LlmOperations.LoadOutcome, List<(LocalAiError?) -> Unit>>?) {
        finished ?: return
        val error = when (val outcome = finished.first) {
            is LlmOperations.LoadOutcome.Loaded -> null
            is LlmOperations.LoadOutcome.Failed -> outcome.error
            LlmOperations.LoadOutcome.Background -> LlmOperations.background
        }
        finished.second.forEach { it(error) }
    }

    @Test
    fun abandonedLoadCannotCompleteALaterLoad() {
        assertEquals(LlmOperations.LoadStep.START, ops.requestLoad(request(), waiter("a")))
        val a = ops.beginLoad(request(), waiter("a"))
        ops.release().forEach { it(LocalAiError("cancelled", "unloaded")) }
        assertEquals(LlmOperations.LoadStep.START, ops.requestLoad(request(), waiter("b")))
        val b = ops.beginLoad(request(), waiter("b"))
        assertEquals(LlmOperations.LoadStep.ANSWERED, ops.requestLoad(request(), waiter("b2")))
        assertNull(ops.finishLoad(a, null))
        assertTrue(ops.isLoading)
        answer(ops.finishLoad(b, null))
        assertNull(ops.finishLoad(b, null))
        assertFalse(ops.isLoading)
        assertEquals(request(), ops.loaded)
        assertEquals(listOf("a:cancelled", "b:ok", "b2:ok"), answers)
        assertEquals(LlmOperations.LoadStep.START, ops.requestLoad(request("/m/other"), waiter("c")))
    }

    @Test
    fun joinedLoadSucceedsOnlyWithItsOwnContext() {
        assertEquals(LlmOperations.LoadStep.START, ops.requestLoad(request(), waiter("a")))
        val token = ops.beginLoad(request(), waiter("a"))
        assertEquals(LlmOperations.LoadStep.ANSWERED, ops.requestLoad(request(), waiter("a2")))
        assertEquals(LlmOperations.LoadStep.ANSWERED, ops.requestLoad(request(context = 8192), waiter("b")))
        assertEquals(listOf("a:cancelled", "a2:cancelled"), answers)
        val finished = ops.finishLoad(token, null)
        assertEquals(LlmOperations.LoadOutcome.Loaded(request(context = 8192)), finished?.first)
        answer(finished)
        assertEquals("b:ok", answers.last())
        assertEquals(8192, ops.loaded?.contextTokens)
    }

    @Test
    fun loadedModelTakesTheMostRecentContext() {
        ops.requestLoad(request(), waiter("a"))
        answer(ops.finishLoad(ops.beginLoad(request(), waiter("a")), null))
        assertEquals(LlmOperations.LoadStep.ANSWERED, ops.requestLoad(request(context = 2048), waiter("b")))
        assertEquals(request(context = 2048), ops.loaded)
        val failed = ops.beginLoad(request("/m/z"), waiter("z"))
        answer(ops.finishLoad(failed, LocalAiError("load_failed", "x")))
        assertNull(ops.loaded)
        assertEquals(listOf("a:ok", "b:ok", "z:load_failed"), answers)
    }

    @Test
    fun otherPictureOptionsLoadTheWeightsAnew() {
        ops.requestLoad(request(imageMaxTokens = 256), waiter("a"))
        answer(ops.finishLoad(ops.beginLoad(request(imageMaxTokens = 256), waiter("a")), null))
        assertEquals(LlmOperations.LoadStep.ANSWERED, ops.requestLoad(request(context = 2048, imageMaxTokens = 256), waiter("b")))
        assertEquals(LlmOperations.LoadStep.START, ops.requestLoad(request(), waiter("c")))
        assertEquals(LlmOperations.LoadStep.START, ops.requestLoad(request(imageMaxTokens = 256, visionGpu = true), waiter("d")))
    }

    @Test
    fun backgroundRefusesLoadAndGenerate() {
        foreground = false
        assertEquals(LlmOperations.LoadStep.ANSWERED, ops.requestLoad(request(), waiter("a")))
        assertEquals(listOf("a:background"), answers)
        assertEquals("background", ops.admission()?.code)
        var started = false
        assertEquals("background", ops.beginGeneration("g1", "A") { started = true; {} }?.code)
        assertFalse(started)
        assertFalse(ops.isGenerating)
        assertEquals(emptyList<String>(), log)
        foreground = true
        assertNotNull(begin("g2"))
        assertEquals("busy", ops.beginGeneration("g3", "A") { {} }?.code)
    }

    @Test
    fun loadThatFinishesInTheBackgroundIsNotKept() {
        assertEquals(LlmOperations.LoadStep.START, ops.requestLoad(request(), waiter("a")))
        val token = ops.beginLoad(request(), waiter("a"))
        foreground = false
        val finished = ops.finishLoad(token, null)
        assertEquals(LlmOperations.LoadOutcome.Background, finished?.first)
        answer(finished)
        assertNull(ops.loaded)
        assertEquals(listOf("a:background"), answers)
    }

    @Test
    fun eventsGoToTheInstanceThatStartedTheGeneration() {
        val first = begin("g1", owner = "app")!!
        ops.deliver(first, mapOf("text" to "a"))
        retire(first)
        val second = begin("g2", owner = "schedule")!!
        ops.cancel(null) {}
        retire(second)
        assertEquals(listOf("app>g1", "app>g1", "schedule>g2"), routes)
    }

    @Test
    fun releaseEndsTheGenerationAndAbandonsTheLoad() {
        ops.requestLoad(request(), waiter("a"))
        answer(ops.finishLoad(ops.beginLoad(request(), waiter("a")), null))
        val serial = begin("g1")!!
        val token = ops.beginLoad(request("/m/b"), waiter("b"))
        ops.release().forEach { it(LocalAiError("cancelled", "unloaded")) }
        assertEquals(listOf("g1:error=cancelled"), log)
        assertNull(ops.finishLoad(token, null))
        retire(serial)
        assertNull(ops.loaded)
        assertFalse(ops.isLoading)
        assertEquals(listOf("a:ok", "b:cancelled"), answers)
        assertEquals(listOf("g1:error=cancelled"), log)
    }
}
