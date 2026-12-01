package com.nova.nova_local_ai

import android.app.Activity
import android.app.Application
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.io.File
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** One conversation turn. [images] are encoded pictures (JPEG, PNG, WebP, HEIF…) of a user turn. */
class LlmTurn(val role: String, val content: String, val images: List<ByteArray> = emptyList())

/**
 * The process's one llama.cpp model and at most one generation at a time, shared by every Flutter engine's plugin
 * instance, like the iOS `LlmEngine`. State is confined to the main thread; native work runs on one engine thread.
 * Events go to the observers registered by listening plugin instances: a generation's events to the instance that
 * started it, `llm_unloaded` to all. The model is dropped when the app leaves the foreground, as on iOS; memory
 * pressure drops only what is kept between turns.
 */
object LlmEngine {
    private const val TAG = "NovaLlm"

    /** Pictures are scaled to this many pixels on the long side before the projector sizes them itself. */
    private const val MAX_PICTURE_SIDE = 1792

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { runnable ->
        // Chat templates are rendered by a recursive interpreter: give it room.
        Thread(null, runnable, "nova-llm", 16L shl 20).apply { isDaemon = true }
    }
    private val observers = mutableMapOf<String, (Map<String, Any>) -> Unit>()
    private val operations = LlmOperations(isForeground = { startedActivities.isNotEmpty() }) { owner, id, fields ->
        observers[owner]?.invoke(fields + mapOf("type" to "llm", "id" to id))
    }
    private lateinit var appContext: Context
    private var attached = false
    /** Identities of the app's started activities: the app is in the foreground while there is one. */
    private val startedActivities = mutableSetOf<Int>()
    private var handle = 0L

    /** Native library state, touched only on the engine thread. */
    private var nativeReady: Boolean? = null

    /** Native engines not yet freed, touched only on the engine thread. */
    private val resident = mutableSetOf<Long>()

    /** Engine thread: frees [engine] once, however many paths ask. */
    private fun freeEngine(engine: Long) {
        if (resident.remove(engine)) LlamaNative.free(engine)
    }

    /** Memory pressure: what is kept between turns goes once the engine thread is free, the weights stay. */
    private fun trim() {
        val engine = handle
        if (engine != 0L) worker.execute { if (engine in resident) LlamaNative.trim(engine) }
    }

    /** Once per process, with the plugin's first engine. */
    fun attach(context: Context) {
        if (attached) return
        attached = true
        appContext = context.applicationContext
        val application = appContext as? Application ?: return
        application.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: Activity) {
                startedActivities.add(System.identityHashCode(activity))
            }

            override fun onActivityStopped(activity: Activity) {
                if (startedActivities.remove(System.identityHashCode(activity)) && startedActivities.isEmpty()) {
                    unload("background")
                }
            }

            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        })
        application.registerComponentCallbacks(object : ComponentCallbacks2 {
            @Deprecated("Deprecated in Java")
            override fun onTrimMemory(level: Int) {
                @Suppress("DEPRECATION")
                if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) trim()
            }

            override fun onConfigurationChanged(newConfig: Configuration) {}

            @Deprecated("Deprecated in Java")
            override fun onLowMemory() = trim()
        })
    }

    /**
     * A plugin instance was attached to [activity], which is started or about to be: it counts before its own
     * start callback, which the engine may have been created too late to see.
     */
    fun activityAttached(activity: Activity) {
        startedActivities.add(System.identityHashCode(activity))
    }

    /** Adds (or with null removes) the event observer of one plugin instance. */
    fun observe(token: String, observer: ((Map<String, Any>) -> Unit)?) {
        if (observer == null) observers.remove(token) else observers[token] = observer
    }

    fun load(request: LlmLoadRequest, completion: (LocalAiError?) -> Unit) {
        if (operations.requestLoad(request, completion) != LlmOperations.LoadStep.START) return
        // Another model was in memory or on its way: every engine that thought it loaded must load again.
        val replaced = handle != 0L || operations.isLoading
        release()
        if (replaced) broadcast(mapOf("type" to "llm_unloaded", "reason" to "request"))
        val token = operations.beginLoad(request, completion)
        worker.execute {
            // A load this one superseded may have finished after it was queued: its model leaves memory first.
            resident.toList().forEach(::freeEngine)
            val outcome = runCatching {
                ensureNative()
                val model = File(request.directory, "model.gguf")
                val mmproj = File(request.directory, "mmproj.gguf")
                if (!model.isFile || !mmproj.isFile) throw LlamaException("load_failed", "Model files are missing")
                val loaded = LlamaNative.load(model.path, mmproj.path, threads, request.imageMaxTokens ?: 0, request.visionGpu)
                resident.add(loaded)
                if (request.visionGpu && !LlamaNative.visionOnGpu(loaded)) Log.w(TAG, "Vision encoder on the CPU")
                loaded
            }
            main.post {
                val failure = outcome.exceptionOrNull()?.let(::failureOf)
                val finished = operations.finishLoad(token, failure)
                val loaded = outcome.getOrNull()
                if (finished == null) {
                    if (loaded != null) worker.execute { freeEngine(loaded) }
                    return@post
                }
                val (result, waiters) = finished
                when (result) {
                    is LlmOperations.LoadOutcome.Loaded -> {
                        handle = loaded!!
                        waiters.forEach { it(null) }
                    }
                    is LlmOperations.LoadOutcome.Failed -> waiters.forEach { it(result.error) }
                    LlmOperations.LoadOutcome.Background -> {
                        // Finished after the app left the foreground: the weights are not kept.
                        if (loaded != null) worker.execute { freeEngine(loaded) }
                        waiters.forEach { it(LlmOperations.background) }
                        broadcast(mapOf("type" to "llm_unloaded", "reason" to "background"))
                    }
                }
            }
        }
    }

    fun generate(id: String, owner: String, messages: List<LlmTurn>, maxTokens: Int, thinking: Boolean): LocalAiError? {
        operations.admission()?.let { return it }
        val engine = handle
        val contextTokens = operations.loaded?.contextTokens
        if (engine == 0L || contextTokens == null) return LocalAiError("not_loaded", "No local model is loaded")
        if (messages.lastOrNull()?.role != "user") return LocalAiError("invalid_arguments", "The last message must be from the user")
        return operations.beginGeneration(id, owner) { serial ->
            // A stop before the native turn starts is seen here; one after it, by the native cancel.
            val stopped = AtomicBoolean(false)
            worker.execute {
                var failure: String? = null
                var counts = intArrayOf(0, 0)
                try {
                    LlamaNative.resetCancel(engine)
                    if (stopped.get()) throw LlamaException("cancelled", "Cancelled")
                    val pictures = messages.flatMap { it.images }.map(::decodePicture)
                    if (stopped.get()) throw LlamaException("cancelled", "Cancelled")
                    val sink = object : LlamaSink {
                        override fun text(bytes: ByteArray) = deliver(serial, "text", String(bytes, Charsets.UTF_8))
                        override fun reasoning(bytes: ByteArray) = deliver(serial, "reasoning", String(bytes, Charsets.UTF_8))
                        override fun picture(index: Int, count: Int) {
                            main.post { operations.deliver(serial, mapOf("image" to index, "images" to count)) }
                        }
                    }
                    counts = LlamaNative.generate(
                        engine,
                        messages.map { it.role }.toTypedArray(),
                        messages.map { it.content }.toTypedArray(),
                        messages.map { it.images.size }.toIntArray(),
                        pictures.map { it.id }.toTypedArray(),
                        pictures.map { it.width }.toIntArray(),
                        pictures.map { it.height }.toIntArray(),
                        pictures.map { it.rgb }.toTypedArray(),
                        contextTokens,
                        maxTokens,
                        thinking,
                        sink,
                    )
                } catch (error: LlamaException) {
                    failure = error.code
                } catch (error: Throwable) {
                    Log.e(TAG, "Generation failed", error)
                    failure = "generation_failed"
                }
                val (prompt, output) = counts[0] to counts[1]
                main.post { operations.retire(serial, failure, prompt, output) }
            }
            return@beginGeneration {
                stopped.set(true)
                LlamaNative.cancel(engine)
            }
        }
    }

    /** [ack] runs once the cancelled generation has sent its terminal event and a new one can start. */
    fun cancel(id: String?, ack: () -> Unit) = operations.cancel(id, ack)

    /** Drops the weights and what is kept between turns. [reason] is reported to every listener. */
    fun unload(reason: String) {
        val had = handle != 0L || operations.isLoading
        release()
        if (had) broadcast(mapOf("type" to "llm_unloaded", "reason" to reason))
    }

    private fun release() {
        val waiters = operations.release() // ends a running generation with `cancelled` first
        val engine = handle
        handle = 0L
        // Freed after the generation that was running has left the engine.
        if (engine != 0L) worker.execute { freeEngine(engine) }
        waiters.forEach { it(LocalAiError("cancelled", "The model was unloaded while loading")) }
    }

    private fun deliver(serial: Int, key: String, text: String) {
        if (text.isEmpty()) return
        main.post { operations.deliver(serial, mapOf(key to text)) }
    }

    private fun broadcast(event: Map<String, Any>) = observers.values.toList().forEach { it(event) }

    private fun failureOf(error: Throwable): LocalAiError = when (error) {
        is LlamaException -> LocalAiError(error.code, error.message ?: error.code)
        is LocalAiError -> error
        else -> LocalAiError("load_failed", error.message ?: error.javaClass.simpleName)
    }

    /** Engine thread. */
    private fun ensureNative() {
        when (nativeReady) {
            true -> return
            false -> throw LlamaException("engine_unavailable", "The on-device engine is not available on this phone")
            null -> {}
        }
        nativeReady = try {
            System.loadLibrary("nova_llm")
            val cache = File(appContext.cacheDir, "opencl-kernels").apply { mkdirs() }
            LlamaNative.init(appContext.applicationInfo.nativeLibraryDir, cache.path)
            true
        } catch (error: Throwable) {
            Log.e(TAG, "Engine unavailable", error)
            false
        }
        ensureNative()
    }

    /**
     * Threads for prompt and reply: the cores outside the slowest cluster (6 on a Snapdragon 8 Gen 3). Using the
     * efficiency cores too makes every step wait for them.
     */
    private val threads: Int by lazy {
        val speeds = (0 until Runtime.getRuntime().availableProcessors()).mapNotNull { cpu ->
            runCatching { File("/sys/devices/system/cpu/cpu$cpu/cpufreq/cpuinfo_max_freq").readText().trim().toLong() }.getOrNull()
        }
        val fast = if (speeds.isEmpty() || speeds.distinct().size == 1) {
            maxOf(1, Runtime.getRuntime().availableProcessors() / 2)
        } else {
            speeds.count { it > speeds.minOrNull()!! }
        }
        fast.coerceIn(2, 8)
    }

    private class DecodedPicture(val id: String, val width: Int, val height: Int, val rgb: ByteArray)

    /** RGB pixels upright (EXIF orientation applied where the system decoder does), transparency on white. */
    private fun decodePicture(bytes: ByteArray): DecodedPicture {
        val id = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }.take(32)
        val decoded: Bitmap = try {
            if (Build.VERSION.SDK_INT >= 28) {
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes))) { decoder, info, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    val side = maxOf(info.size.width, info.size.height)
                    if (side > MAX_PICTURE_SIDE) {
                        val scale = MAX_PICTURE_SIDE.toDouble() / side
                        decoder.setTargetSize(
                            maxOf(1, (info.size.width * scale).toInt()),
                            maxOf(1, (info.size.height * scale).toInt()),
                        )
                    }
                }
            } else {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                var sample = 1
                while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= MAX_PICTURE_SIDE) sample *= 2
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
                    ?: throw LlamaException("invalid_arguments", "Unreadable picture")
            }
        } catch (error: LlamaException) {
            throw error
        } catch (error: Exception) {
            throw LlamaException("invalid_arguments", "Unreadable picture")
        }
        val bitmap = if (decoded.config == Bitmap.Config.ARGB_8888 && !decoded.hasAlpha()) {
            decoded
        } else {
            Bitmap.createBitmap(decoded.width, decoded.height, Bitmap.Config.ARGB_8888).also {
                Canvas(it).apply {
                    drawColor(Color.WHITE)
                    drawBitmap(decoded, 0f, 0f, null)
                }
            }
        }
        val width = bitmap.width
        val height = bitmap.height
        val argb = IntArray(width * height)
        bitmap.getPixels(argb, 0, width, 0, 0, width, height)
        val rgb = ByteArray(width * height * 3)
        for (i in argb.indices) {
            val pixel = argb[i]
            rgb[i * 3] = (pixel shr 16).toByte()
            rgb[i * 3 + 1] = (pixel shr 8).toByte()
            rgb[i * 3 + 2] = pixel.toByte()
        }
        return DecodedPicture(id, width, height, rgb)
    }
}
