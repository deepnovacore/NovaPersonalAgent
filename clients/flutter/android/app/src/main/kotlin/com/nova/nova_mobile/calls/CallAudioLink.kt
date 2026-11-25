package com.nova.nova_mobile.calls

import android.os.Binder
import android.os.Bundle
import android.os.ParcelFileDescriptor
import com.nova.nova_mobile.phone.shell.INovaCallAudio
import java.io.Closeable
import java.io.InputStream
import java.io.OutputStream

class CallAudioUnavailable(val code: String) : Exception(code)

/** App end of one call audio session: far-end PCM in (16 kHz), agent PCM out (24 kHz). */
class CallAudioLink private constructor(
    private val service: INovaCallAudio,
    val backend: Int,
    val farEnd: InputStream,
    val agent: OutputStream,
) : Closeable {
    fun interrupt() { runCatching { service.interrupt() } }
    fun stats(): Bundle = runCatching { service.stats() }.getOrDefault(Bundle())

    override fun close() {
        runCatching { agent.close() }
        runCatching { farEnd.close() }
        runCatching { service.close() }
    }

    companion object {
        /** The helper drops the session when this process dies. */
        private val owner = Binder()

        /** Which backend calls ask for; AUTO tries direct, then redirect. */
        @Volatile var preferredBackend = INovaCallAudio.BACKEND_AUTO

        /** Blocking. Waits briefly for the call's audio to come up after Telecom reports it active. */
        fun open(service: INovaCallAudio, backend: Int = preferredBackend, sleep: (Long) -> Unit = Thread::sleep): CallAudioLink {
            repeat(OPEN_ATTEMPTS) { attempt ->
                val result = service.open(backend, owner)
                if (result.getBoolean("ok")) {
                    val down = service.downlink()
                    val up = service.uplink()
                    if (down == null || up == null) {
                        runCatching { down?.close() }; runCatching { up?.close() }; runCatching { service.close() }
                        throw CallAudioUnavailable("audio_pipes_missing")
                    }
                    return CallAudioLink(service, result.getInt("backend"),
                        ParcelFileDescriptor.AutoCloseInputStream(down), ParcelFileDescriptor.AutoCloseOutputStream(up))
                }
                if (!result.getBoolean("retryable") || attempt == OPEN_ATTEMPTS - 1) {
                    throw CallAudioUnavailable(result.getString("error") ?: "open_failed")
                }
                sleep(OPEN_RETRY_MS)
            }
            throw CallAudioUnavailable("open_failed")
        }

        private const val OPEN_ATTEMPTS = 10
        private const val OPEN_RETRY_MS = 300L
    }
}
