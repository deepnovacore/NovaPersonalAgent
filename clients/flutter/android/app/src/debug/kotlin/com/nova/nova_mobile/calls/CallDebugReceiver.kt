package com.nova.nova_mobile.calls

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import com.nova.nova_mobile.phone.shell.HelperHub

/** Debug builds only, reachable from adb alone: drives call setup and the audio self-check before any UI exists. */
class CallDebugReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val app = context.applicationContext
        val pending = goAsync()
        Thread {
            try {
                val shell = HelperHub.of(app).shell.value
                val line = when (intent.action) {
                    PREPARE -> "prepare=" + (CallAccess.prepare(app, shell) ?: "ok")
                    REVOKE -> "revoke=" + CallAccess.revoke(shell)
                    STATUS -> "supported=${CallAccess.supported(app)} helper=${shell != null} granted=${CallAccess.granted(app)} " +
                        "phase=${CallLine.phase.value} probe=" + CallAccess.audio(shell)?.probe()?.let { "${it.getBoolean("direct")}/${it.getBoolean("redirect")} ${it.getString("reason")}" }
                    BACKEND -> {
                        CallAudioLink.preferredBackend = intent.getIntExtra("backend", 0).coerceIn(0, 2)
                        "backend=${CallAudioLink.preferredBackend} (until the app restarts)"
                    }
                    // Counts only: the lists hold the owner's numbers.
                    ANSWERING -> AnsweringConfig.load(app).let {
                        "answering enabled=${it.enabled} keepAlive=${it.keepAlive} running=${CallStandbyService.running} " +
                            "contactsPermission=${CallAnswering.contactsPermission(app)} always=${it.always.size} never=${it.never.size}"
                    }
                    CHECK -> "check=" + CallSelfCheck.run(app, intent.getIntExtra("seconds", 20), intent.getIntExtra("backend", 0))
                    else -> "unknown action"
                }
                Log.i("NovaCallDebug", line)
            } catch (e: Exception) {
                Log.e("NovaCallDebug", "failed", e)
            } finally { pending.finish() }
        }.start()
    }

    companion object {
        const val PREPARE = "com.nova.calls.debug.PREPARE"
        const val REVOKE = "com.nova.calls.debug.REVOKE"
        const val STATUS = "com.nova.calls.debug.STATUS"
        const val BACKEND = "com.nova.calls.debug.BACKEND"
        const val CHECK = "com.nova.calls.debug.CHECK"
        const val ANSWERING = "com.nova.calls.debug.ANSWERING"
    }
}
