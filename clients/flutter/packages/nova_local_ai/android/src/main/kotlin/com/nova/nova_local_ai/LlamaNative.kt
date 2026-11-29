package com.nova.nova_local_ai

/** A failure of the native engine, with one of the `llm.*` error codes. */
class LlamaException(val code: String, message: String) : Exception(message)

/** Receives one generation's output on the engine thread. Text arrives as whole UTF-8 characters. */
interface LlamaSink {
    fun text(bytes: ByteArray)
    fun reasoning(bytes: ByteArray)

    /** Reading picture [index] (1-based) of the [count] this turn has to read. */
    fun picture(index: Int, count: Int)
}

/**
 * llama.cpp through `libnova_llm.so` (src/main/cpp). Every call but [cancel] runs on the engine thread; failures
 * throw [LlamaException].
 */
object LlamaNative {
    /** Loads the ggml backends from [libraryDir] (the CPU module this phone runs, OpenCL where the phone has it). */
    external fun init(libraryDir: String, kernelCacheDir: String)

    /** [imageMaxTokens] 0: the projector's own limit. [visionGpu]: the vision encoder on the GPU when there is one. */
    external fun load(model: String, mmproj: String, threads: Int, imageMaxTokens: Int, visionGpu: Boolean): Long

    external fun visionOnGpu(handle: Long): Boolean

    /**
     * Returns [prompt tokens, output tokens]. Pictures are RGB, in the order the turns carry them. A [cancel] since
     * the last [resetCancel] ends it with `cancelled`.
     */
    external fun generate(
        handle: Long,
        roles: Array<String>,
        contents: Array<String>,
        pictureCounts: IntArray,
        pictureIds: Array<String>,
        widths: IntArray,
        heights: IntArray,
        pixels: Array<ByteArray>,
        contextTokens: Int,
        maxTokens: Int,
        thinking: Boolean,
        sink: LlamaSink,
    ): IntArray

    /** Any thread: the running generation ends with `cancelled`, also while it reads a picture. */
    external fun cancel(handle: Long)

    /** Before a turn's own work starts: cancels from now on end that turn. */
    external fun resetCancel(handle: Long)

    /** Between turns: what the engine keeps between turns (checkpoint, read pictures) is dropped now. */
    external fun trim(handle: Long)

    external fun free(handle: Long)
}
