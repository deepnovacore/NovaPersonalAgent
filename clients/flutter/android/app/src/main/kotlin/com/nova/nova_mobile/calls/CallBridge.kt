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
    private var permissionReply: Pair<MethodChannel.Result, () -> Boolean>? = null
    private var permissionCode = PERMISSION
    private var permissionActivity = WeakReference<Activity>(null)
    private val supported get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU

    private fun attach(owner: Activity, flutter: FlutterEngine) {
        activity = WeakReference(owner)
        if (engine === flutter) return
        // A permission prompt asked by the previous engine can no longer be answered there.
        permissionReply?.first?.let { runCatching { it.error("engine_changed", null, null) } }
        permissionReply = null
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
                        "requestPhonePermission" -> {
                            requestPermission(result, arrayOf(Manifest.permission.CALL_PHONE, Manifest.permission.READ_PHONE_STATE)) { CallRuns.phonePermission(app) }
                            return@launch
                        }
                        "requestContactsPermission" -> {
                            requestPermission(result, arrayOf(Manifest.permission.READ_CONTACTS)) { CallAnswering.contactsPermission(app) }
                            return@launch
                        }
                        "configureAnswering" -> {
                            val config = AnsweringConfig.fromArgs(args)
                            config.save(app)
                            if (!config.enabled) CallAnswering.withdraw() else CallAnswering.reconfigured(app)
                            CallStandbyService.sync(app, config)
                            emptyMap()
                        }
                        "answeringStatus" -> AnsweringConfig.load(app).let {
                            mapOf("enabled" to it.enabled, "keepAlive" to it.keepAlive, "keepAliveRunning" to CallStandbyService.running,
                                "contactsPermission" to CallAnswering.contactsPermission(app), "always" to it.always.toList(), "never" to it.never.toList(),
                                "mode" to if (it.auto) "auto" else "ask", "waitSeconds" to it.waitSeconds, "scope" to it.scope.name.lowercase(),
                                "offerNotifications" to CallAnswering.offerVisible(app))
                        }
                        "answer" -> {
                            val offerId = args["offerId"] as? String ?: throw CallRefused("offer_gone")
                            val maxSeconds = (args["maxSeconds"] as? Number)?.toInt() ?: throw CallRefused("invalid_arguments")
                            mapOf("callId" to withContext(Dispatchers.IO) { CallRuns.answer(app, offerId, maxSeconds) })
                        }
                        "declineOffer" -> { (args["offerId"] as? String)?.let(CallAnswering::decline); emptyMap() }
                        "caption" -> { CallRuns.caption(args["callId"] as? String, args["text"] as? String ?: ""); emptyMap() }
                        "notifyResult" -> {
                            CallAnswering.notifyResult(app, args["title"] as? String ?: "", args["text"] as? String ?: ""); emptyMap()
                        }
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
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) CallAnswering.withdraw()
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

    private fun requestPermission(result: MethodChannel.Result, permissions: Array<String>, granted: () -> Boolean) {
        if (granted()) { result.success(mapOf("granted" to true)); return }
        // The activity that asked is gone without an answer (the same engine got a new activity):
        // settle that request with the state as it is now instead of refusing every new one.
        val asker = permissionActivity.get()
        if (permissionReply != null && (asker == null || asker.isDestroyed)) {
            permissionReply?.let { (reply, wasGranted) -> runCatching { reply.success(mapOf("granted" to wasGranted())) } }
            permissionReply = null
        }
        if (permissionReply != null) { result.error("permission_pending", null, null); return }
        val current = activity.get()?.takeUnless { it.isFinishing || it.isDestroyed }
            ?: run { result.error("activity_unavailable", null, null); return }
        permissionReply = result to granted
        permissionActivity = WeakReference(current)
        // Each prompt has its own code: a late answer to an earlier engine's prompt resolves nothing new.
        permissionCode = PERMISSION + (permissionCode - PERMISSION + 1) % PERMISSION_CODES
        current.requestPermissions(permissions, permissionCode)
    }

    private fun permissionsAnswered(code: Int) {
        if (code != permissionCode || permissionReply == null) return
        permissionReply?.let { (reply, granted) -> reply.success(mapOf("granted" to granted())) }
        permissionReply = null
    }

    companion object {
        const val METHODS = "nova/calls"
        const val EVENTS = "nova/calls/events"
        private const val PERMISSION = 48_533
        private const val PERMISSION_CODES = 8
        private const val HELPER_WAIT_MS = 10_000L
        @Volatile private var instance: CallBridge? = null
        private fun of(context: Context) = instance ?: synchronized(this) {
            instance ?: CallBridge(context.applicationContext).also { instance = it }
        }

        fun register(activity: Activity, engine: FlutterEngine) = of(activity).attach(activity, engine)
        fun onRequestPermissionsResult(code: Int) { instance?.permissionsAnswered(code) }
    }
}
