package com.nova.nova_local_ai

/**
 * What `llm.load` asked for. The context is a generation parameter, so a change of it alone reuses the weights; the
 * picture options belong to the weights' vision projector and need a new load.
 */
data class LlmLoadRequest(
    val directory: String,
    val contextTokens: Int,
    val imageMaxTokens: Int? = null,
    val visionGpu: Boolean = false,
) {
    fun sameWeights(other: LlmLoadRequest?) =
        other != null && other.directory == directory && other.imageMaxTokens == imageMaxTokens && other.visionGpu == visionGpu
}

/**
 * Main-thread bookkeeping for [LlmEngine], free of llama.cpp so it can be tested; the same rules as the iOS
 * `LlmOperations`: admission, which load and which generation are current, and the configuration in effect. Every
 * async completion carries the token it started with and is dropped once that token is stale. Each generate id ends
 * with exactly one terminal `llm` event (`done` or `error`), sent to the plugin instance (`owner`) that started it.
 */
class LlmOperations(
    private val isForeground: () -> Boolean,
    private val send: (owner: String, id: String, fields: Map<String, Any>) -> Unit,
) {
    companion object {
        val background = LocalAiError("background", "On-device models run only while the app is in the foreground")
        val superseded = LocalAiError("cancelled", "A newer load of the same model replaced this one")
    }

    /** Models run only in the foreground: a backgrounded app unloads, so loads and generations are refused there. */
    fun admission(): LocalAiError? = if (isForeground()) null else background

    // Loads

    private class Load(val token: Int, var request: LlmLoadRequest, var waiters: MutableList<(LocalAiError?) -> Unit>)

    private var load: Load? = null
    private var lastToken = 0

    /** The model in memory, with the context of the most recent successful `llm.load`. */
    var loaded: LlmLoadRequest? = null
        private set
    val isLoading get() = load != null

    enum class LoadStep { ANSWERED, START }

    /**
     * Takes `llm.load` as far as bookkeeping can: refuses it in the background, applies a new context to the loaded
     * model at once, or joins the running load of the same weights. On [LoadStep.START] the caller releases whatever
     * is loaded and calls [beginLoad].
     */
    fun requestLoad(request: LlmLoadRequest, completion: (LocalAiError?) -> Unit): LoadStep {
        admission()?.let { completion(it); return LoadStep.ANSWERED }
        val current = load
        if (current == null && request.sameWeights(loaded)) {
            loaded = request
            completion(null)
            return LoadStep.ANSWERED
        }
        if (current == null || !request.sameWeights(current.request)) return LoadStep.START
        if (current.request == request) {
            current.waiters.add(completion)
            return LoadStep.ANSWERED
        }
        // Same weights, another context: the newest request is what the finished load applies, and only it succeeds.
        val replaced = current.waiters
        current.request = request
        current.waiters = mutableListOf(completion)
        replaced.forEach { it(superseded) }
        return LoadStep.ANSWERED
    }

    /** Starts a load; the caller must have released any previous one. */
    fun beginLoad(request: LlmLoadRequest, completion: (LocalAiError?) -> Unit): Int {
        lastToken += 1
        load = Load(lastToken, request, mutableListOf(completion))
        loaded = null
        return lastToken
    }

    sealed class LoadOutcome {
        data class Loaded(val request: LlmLoadRequest) : LoadOutcome()
        data class Failed(val error: LocalAiError) : LoadOutcome()
        object Background : LoadOutcome()
    }

    /**
     * Load [token] finished; null when it was abandoned (a later load must not be answered by it). A load that
     * completes after the app left the foreground is not kept. The caller answers the waiters.
     */
    fun finishLoad(token: Int, failure: LocalAiError?): Pair<LoadOutcome, List<(LocalAiError?) -> Unit>>? {
        val current = load ?: return null
        if (current.token != token) return null
        load = null
        if (failure != null) return LoadOutcome.Failed(failure) to current.waiters
        if (!isForeground()) return LoadOutcome.Background to current.waiters
        loaded = current.request
        return LoadOutcome.Loaded(current.request) to current.waiters
    }

    /** Forgets the model (unload): a running generation ends `cancelled` and the running load's waiters are returned. */
    fun release(): List<(LocalAiError?) -> Unit> {
        abort()
        loaded = null
        val waiters = load?.waiters ?: emptyList()
        load = null
        return waiters
    }

    // Generations

    private class Generation(val id: String, val owner: String, val serial: Int) {
        var stop: () -> Unit = {}
        var cancelled = false
        val acks = mutableListOf<() -> Unit>()
    }

    private var generation: Generation? = null
    private var lastSerial = 0
    val isGenerating get() = generation != null

    /**
     * Registers generation [id] for [owner]; [start] receives its serial and returns how to stop it. Refused in the
     * background or while another generation runs, and then [start] is not called.
     */
    fun beginGeneration(id: String, owner: String, start: (Int) -> () -> Unit): LocalAiError? {
        admission()?.let { return it }
        if (generation != null) return LocalAiError("busy", "A generation is already running")
        lastSerial += 1
        val created = Generation(id, owner, lastSerial)
        generation = created
        created.stop = start(lastSerial)
        return null
    }

    /** Streams a chunk unless generation [serial] was cancelled or has retired. */
    fun deliver(serial: Int, fields: Map<String, Any>) {
        val current = generation ?: return
        if (current.serial != serial || current.cancelled) return
        send(current.owner, current.id, fields)
    }

    /** [ack] runs once the matching generation has retired and sent its terminal event; at once when none matches. */
    fun cancel(id: String?, ack: () -> Unit) {
        val current = generation
        if (current == null || (id != null && id != current.id)) return ack()
        current.acks.add(ack)
        val wasCancelled = current.cancelled
        current.cancelled = true
        if (!wasCancelled) current.stop()
    }

    /** The work of generation [serial] finished. [onDone] runs only for a successful, uncancelled turn, before `done`. */
    fun retire(serial: Int, failure: String?, promptTokens: Int, outputTokens: Int, onDone: () -> Unit = {}) {
        val current = generation ?: return
        if (current.serial != serial) return
        generation = null
        when {
            current.cancelled -> send(current.owner, current.id, mapOf("error" to "cancelled"))
            failure != null -> send(current.owner, current.id, mapOf("error" to failure))
            else -> {
                onDone()
                send(current.owner, current.id, mapOf("done" to true, "promptTokens" to promptTokens, "outputTokens" to outputTokens))
            }
        }
        current.acks.forEach { it() }
    }

    /** Ends the running generation now (unload): one `cancelled` event; its work's late completion is then stale. */
    fun abort() {
        val current = generation ?: return
        generation = null
        if (!current.cancelled) current.stop()
        send(current.owner, current.id, mapOf("error" to "cancelled"))
        current.acks.forEach { it() }
    }
}
