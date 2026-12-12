package com.nova.nova_mobile.calls

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.telecom.TelecomManager
import com.nova.nova_mobile.phone.shell.CallAudioService
import com.nova.nova_mobile.phone.shell.INovaCallAudio
import com.nova.nova_mobile.phone.shell.INovaShell

/** Whether NearSide may see and steer carrier calls, and the one-time setup that grants it. */
object CallAccess {
    fun supported(context: Context): Boolean = Build.VERSION.SDK_INT >= CallAudioService.MIN_SDK &&
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_TELEPHONY)

    fun granted(context: Context): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
        runCatching { context.getSystemService(TelecomManager::class.java).hasManageOngoingCallsPermission() }.getOrDefault(false)

    fun audio(shell: INovaShell?): INovaCallAudio? =
        runCatching { shell?.callAudio()?.let(INovaCallAudio.Stub::asInterface) }.getOrNull()

    /** Registers NearSide as a call companion through the helper. Returns a failure code, or null when granted. */
    fun prepare(context: Context, shell: INovaShell?): String? {
        if (!supported(context)) return "unsupported"
        val audio = audio(shell) ?: return "helper_unavailable"
        if (!runCatching { audio.setCallCompanion(true) }.getOrDefault(false)) return "companion_refused"
        return if (granted(context)) null else "companion_not_granted"
    }

    fun revoke(shell: INovaShell?): Boolean = runCatching { audio(shell)?.setCallCompanion(false) }.getOrNull() == true
}
