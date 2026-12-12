package com.nova.nova_mobile.calls

import android.content.Intent
import android.os.Build
import android.telecom.Call
import android.telecom.CallAudioState
import android.telecom.InCallService
import androidx.annotation.RequiresApi

/**
 * Companion view of carrier calls. It shows no UI: the system dialer keeps its own call screen
 * and ringtone. Telecom binds it only while a call exists and NearSide holds the companion grant.
 */
@RequiresApi(Build.VERSION_CODES.S)
class NovaInCallService : InCallService() {
    private val watcher = object : Call.Callback() {
        override fun onStateChanged(call: Call, state: Int) {
            if (state == Call.STATE_DISCONNECTED) CallLine.ended(call, removed = false)
            CallLine.changed()
        }
    }

    /** The one live call, or null when there is none or several (never guess between calls). */
    @Suppress("DEPRECATION")
    fun onlyCall(): Call? = calls.filter { it.details.state != Call.STATE_DISCONNECTED }.singleOrNull()

    @Suppress("DEPRECATION")
    fun micMuted(): Boolean = callAudioState?.isMuted == true

    override fun onCallAdded(call: Call) {
        call.registerCallback(watcher)
        CallLine.added(call)
        CallLine.attach(this)
        CallAnswering.added(this, call)
    }

    override fun onCallRemoved(call: Call) {
        call.unregisterCallback(watcher)
        CallLine.ended(call, removed = true)
        CallLine.changed()
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onCallAudioStateChanged(audioState: CallAudioState?) = CallLine.changed()

    override fun onUnbind(intent: Intent?): Boolean {
        CallLine.detach(this)
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        CallLine.detach(this)
        super.onDestroy()
    }
}
