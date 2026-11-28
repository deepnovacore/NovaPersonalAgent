package com.nova.nova_local_ai

import android.app.Activity
import android.app.Application
import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Android side of `nova/local_ai/v1` and `nova/local_ai/events`, with the same arguments, results, error codes and
 * events as the iOS plugin. Downloads, hashing, archives and device facts are implemented; the on-device LLM is not
 * (yet) on Android, so every `llm.*` call fails with `unsupported`.
 */
class NovaLocalAiPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var context: Context
    private var methods: MethodChannel? = null
    private var events: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    /** Each Flutter engine registers its own instance; while it listens it is one of the download observers. */
    private val token = UUID.randomUUID().toString()
    private val main = Handler(Looper.getMainLooper())

    companion object {
        private val background = Executors.newCachedThreadPool { runnable -> Thread(runnable, "nova-local-ai").apply { isDaemon = true } }
        @Volatile private var watchingActivities = false

        /** Once per process: the app coming to the foreground renews the foreground-service allowance. */
        private fun watchActivities(context: Context) {
            val application = context as? Application ?: return
            if (watchingActivities) return
            watchingActivities = true
            application.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
                override fun onActivityResumed(activity: Activity) = ModelDownloadService.appResumed(activity.applicationContext)
                override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
                override fun onActivityStarted(activity: Activity) {}
                override fun onActivityPaused(activity: Activity) {}
                override fun onActivityStopped(activity: Activity) {}
                override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
                override fun onActivityDestroyed(activity: Activity) {}
            })
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        ModelDownloads.attach(context)
        watchActivities(context)
        methods = MethodChannel(binding.binaryMessenger, "nova/local_ai/v1").also { it.setMethodCallHandler(this) }
        events = EventChannel(binding.binaryMessenger, "nova/local_ai/events").also { it.setStreamHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        stopObserving()
        methods?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        methods = null
        events = null
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        ModelDownloads.observeProgress(token) { key, received ->
            sink?.success(mapOf("type" to "download", "key" to key, "receivedBytes" to received))
        }
    }

    override fun onCancel(arguments: Any?) = stopObserving()

    private fun stopObserving() {
        sink = null
        ModelDownloads.observeProgress(token, null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        fun string(name: String): String? = call.argument<Any>(name) as? String
        fun long(name: String): Long? = (call.argument<Any>(name) as? Number)?.toLong()
        fun invalid() = result.error("invalid_arguments", "Bad arguments for ${call.method}", null)
        when (call.method) {
            "fetch" -> {
                val key = string("key")
                val url = string("url")
                val partPath = string("partPath")
                val expected = long("expectedBytes")
                if (key == null || url == null || partPath == null || expected == null) return invalid()
                val job = DownloadJob(key, url, partPath, expected, call.argument<Any>("allowExpensive") as? Boolean ?: true)
                ModelDownloads.fetch(job) { error -> if (error == null) result.success(null) else result.error(error.code, error.message, null) }
            }
            "networkPath" -> result.success(NetworkPath.current(context))
            "cancelFetch" -> {
                val key = string("key") ?: return invalid()
                ModelDownloads.cancel(key) { result.success(null) }
            }
            "receivedBytes" -> {
                val partPath = string("partPath") ?: return invalid()
                result.success(ModelDownloads.receivedBytes(partPath))
            }
            "sha256" -> {
                val path = string("path") ?: return invalid()
                background(result) { ModelFiles.sha256(path) }
            }
            "extractTarBz2" -> {
                val archive = string("archive")
                val directory = string("directory")
                val rules = (call.argument<Any>("rules") as? List<*>)?.map { it as? String ?: return invalid() }
                if (archive == null || directory == null || rules == null) return invalid()
                background(result) { ModelFiles.extractTarBz2(archive, directory, rules) }
            }
            "freeDiskBytes" -> {
                val path = string("path") ?: return invalid()
                result.success(ModelFiles.freeDiskBytes(path))
            }
            "physicalMemoryBytes" -> result.success(ModelFiles.physicalMemoryBytes(context))
            // The app opts out of Android backup altogether (allowBackup="false"), so there is nothing to exclude.
            "excludeFromBackup" -> if (string("path") == null) invalid() else result.success(null)
            else -> if (call.method.startsWith("llm.")) {
                result.error("unsupported", "The on-device LLM is not available on Android yet", null)
            } else {
                result.notImplemented()
            }
        }
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        background.execute {
            val outcome = try {
                Result.success(work())
            } catch (error: Throwable) {
                Result.failure(error)
            }
            main.post {
                outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { error ->
                        val failure = error as? LocalAiError ?: LocalAiError("io_error", error.message ?: error.javaClass.simpleName)
                        result.error(failure.code, failure.message, null)
                    },
                )
            }
        }
    }
}
