package com.nova.nova_mobile.calls

import android.Manifest
import android.app.Activity
import android.content.Context
import android.os.Build
import com.nova.nova_mobile.phone.PhoneBridge
import com.nova.nova_mobile.phone.shell.HelperHub
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** `nova/calls` and `nova/calls/events`: Dart drives the agent's side of a carrier call. */
class CallBridge private constructor(private val app: Context) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var activity = WeakReference<Activity>(null)
    private var engine: FlutterEngine? = null
    private var permissionReply: MethodChannel.Result? = null
    private val supported get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU

    private fun attach(owner: Activity, flutter: FlutterEngine) {
        activity = WeakReference(owner)
        if (engine === flutter) return
        engine = flutter
        val messenger = flutter.dartExecutor.binaryMessenger
        MethodChannel(messenger, METHODS).setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
            scope.launch {
                try {
                    if (call.method != "status" && call.method != "validate" && !supported) throw CallRefused("unsupported")
                    val answer: Map<String, Any?> = when (call.method) {
                        "status" -> status()
                        "prepare" -> mapOf("error" to withContext(Dispatchers.IO) { prepare() })
                        "requestPhonePermission" -> { requestPermission(result); return@launch }
                        "validate" -> when (val checked = CallRuns.dialable(app, args["number"] as? String ?: "")) {
                            is CallNumbers.Result.Number -> mapOf("number" to checked.number)
                            is CallNumbers.Result.Refused -> mapOf("error" to checked.code)
                        }
                        "start" -> {
                            val number = args["number"] as? String ?: throw CallRefused("invalid_number")
                            val maxSeconds = (args["maxSeconds"] as? Number)?.toInt() ?: throw CallRefused("invalid_arguments")
                            val monitor = MonitorMode.parse(args["monitor"] as? String)
                            mapOf("callId" to withContext(Dispatchers.IO) { CallRuns.start(app, number, maxSeconds, monitor) })
                        }
                        "write" -> { runFor(args)?.write(args["pcm"] as? ByteArray ?: throw CallRefused("invalid_arguments")); emptyMap() }
                        "interrupt" -> mapOf("playedMs" to withContext(Dispatchers.IO) { runFor(args)?.interrupt() ?: 0 })
                        "dtmf" -> {
                            val digits = args["digits"] as? String ?: ""
                            if (!CallNumbers.dtmfValid(digits)) throw CallRefused("invalid_digits")
                            runFor(args)?.dtmf(digits); emptyMap()
                        }
                        "setMonitor" -> { runFor(args)?.setMonitor(MonitorMode.parse(args["mode"] as? String)); emptyMap() }
                        "hangup" -> { withContext(Dispatchers.IO) { runFor(args)?.hangup() }; emptyMap() }
                        "takeover" -> { withContext(Dispatchers.IO) { runFor(args)?.takeover() }; emptyMap() }
                        else -> { result.notImplemented(); return@launch }
                    }
                    result.success(answer)
                } catch (e: CallRefused) {
                    result.error(e.code, null, null)
                } catch (e: Exception) {
                    result.error("call_error", e.javaClass.simpleName, null)
                }
            }
        }
        EventChannel(messenger, EVENTS).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink) { CallRuns.listener = { sink.success(it) } }
            override fun onCancel(arguments: Any?) { CallRuns.listener = null }
        })
        flutter.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
            // Nobody is left to speak for the agent: end the call rather than leave the far end in silence.
            override fun onPreEngineRestart() = abandon()
            override fun onEngineWillDestroy() { abandon(); if (engine === flutter) engine = null }
        })
    }

    private fun abandon() {
        CallRuns.listener = null
        CallRuns.current?.let { run -> Thread { run.hangup() }.start() }
    }

    private fun runFor(args: Map<*, *>): CallRun? = CallRuns.run(args["callId"] as? String)

    private suspend fun status(): Map<String, Any?> = withContext(Dispatchers.IO) {
        val on = supported && CallAccess.supported(app)
        mapOf(
            "supported" to on,
            "helper" to (on && CallAccess.audio(HelperHub.of(app).shell.value) != null),
            "granted" to (on && CallAccess.granted(app)),
            "phonePermission" to CallRuns.phonePermission(app),
            "phase" to (if (on) CallLine.phase.value else CallPhase.NONE).name.lowercase(),
            "active" to CallRuns.current?.id,
        )
    }

    /** Asks for the shell helper like the phone screen does, then registers the call companion. */
    private suspend fun prepare(): String? {
        if (!CallAccess.supported(app)) return "unsupported"
        val hub = HelperHub.of(app)
        if (hub.shell.value == null) {
            PhoneBridge.of(app).need()
            withTimeoutOrNull(HELPER_WAIT_MS) { hub.shell.filterNotNull().first() }
        }
        return CallAccess.prepare(app, hub.shell.value)
    }

    private fun requestPermission(result: MethodChannel.Result) {
        if (CallRuns.phonePermission(app)) { result.success(mapOf("granted" to true)); return }
        if (permissionReply != null) { result.error("permission_pending", null, null); return }
        val current = activity.get()?.takeUnless { it.isFinishing || it.isDestroyed }
            ?: run { result.error("activity_unavailable", null, null); return }
        permissionReply = result
        current.requestPermissions(arrayOf(Manifest.permission.CALL_PHONE, Manifest.permission.READ_PHONE_STATE), PERMISSION)
    }

    private fun permissionsAnswered(code: Int) {
        if (code != PERMISSION) return
        permissionReply?.success(mapOf("granted" to CallRuns.phonePermission(app)))
        permissionReply = null
    }

    companion object {
        const val METHODS = "nova/calls"
        const val EVENTS = "nova/calls/events"
        private const val PERMISSION = 48_533
        private const val HELPER_WAIT_MS = 10_000L
        @Volatile private var instance: CallBridge? = null
        private fun of(context: Context) = instance ?: synchronized(this) {
            instance ?: CallBridge(context.applicationContext).also { instance = it }
        }

        fun register(activity: Activity, engine: FlutterEngine) = of(activity).attach(activity, engine)
        fun onRequestPermissionsResult(code: Int) { instance?.permissionsAnswered(code) }
    }
}
