package com.nova.nova_mobile.calls

import android.content.Context
import android.os.Build
import androidx.annotation.RequiresApi
import com.nova.nova_mobile.phone.shell.CallAudioService
import com.nova.nova_mobile.phone.shell.HelperHub
import com.nova.nova_mobile.phone.shell.INovaCallAudio
import java.io.InputStream
import org.json.JSONObject
import kotlin.math.PI
import kotlin.math.sin

/**
 * Proves call audio on this phone during a call the owner placed to a second phone of theirs:
 * the far end first hears beeps, then its own voice about a second late. Only ears can confirm
 * it; the returned counters say what the phone believes happened.
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
object CallSelfCheck {
    const val BEEP_MS = 4_000
    private const val ECHO_DELAY_FRAMES = 50

    /** Blocking, at most [seconds]. Always releases the microphone and the audio session. */
    fun run(context: Context, seconds: Int = 20, backend: Int = INovaCallAudio.BACKEND_AUTO): JSONObject {
        val report = JSONObject()
        val audio = CallAccess.audio(HelperHub.of(context).shell.value) ?: return report.put("error", "helper_unavailable")
        runCatching { audio.probe() }.getOrNull()?.let {
            report.put("direct", it.getBoolean("direct")).put("redirect", it.getBoolean("redirect")).put("reason", it.getString("reason"))
        }
        if (!CallAccess.granted(context)) return report.put("error", "companion_not_granted")
        if (CallLine.activeCall() == null) return report.put("error", if (CallLine.watching) "call_not_active" else "no_call_seen")
        val lease = CallLine.holdMute() ?: return report.put("error", "call_not_active")
        var link: CallAudioLink? = null
        try {
            link = CallAudioLink.open(audio, backend)
            report.put("backend", CallAudioService.backendName(link.backend))
            val frames = seconds.coerceIn(5, 60) * 50
            val delay = ArrayDeque<ByteArray>()
            var done = 0
            val far = ByteArray(CallAudioService.DOWN_FRAME)
            while (done < frames && CallLine.activeCall() != null && readFully(link.farEnd, far)) {
                val out = if (done * 20 < BEEP_MS) beep(done) else {
                    delay.addLast(upsample(far))
                    if (delay.size > ECHO_DELAY_FRAMES) delay.removeFirst() else ByteArray(CallAudioService.UP_FRAME)
                }
                link.agent.write(out)
                done++
            }
            report.put("frames", done)
        } catch (e: CallAudioUnavailable) {
            report.put("error", e.code)
        } catch (e: Exception) {
            report.put("error", "audio_failed").put("detail", e.javaClass.simpleName)
        } finally {
            val stats = link?.stats()
            link?.close()
            lease.release()
            stats?.let { s -> for (key in s.keySet()) report.put(key, s.get(key)) }
        }
        return report
    }

    private fun readFully(input: InputStream, into: ByteArray): Boolean {
        var at = 0
        while (at < into.size) {
            val n = input.read(into, at, into.size - at)
            if (n < 0) return false
            at += n
        }
        return true
    }

    /** 20 ms of a gated 880 Hz tone at 24 kHz: 200 ms on, 300 ms off. */
    internal fun beep(frame: Int): ByteArray {
        val out = ByteArray(CallAudioService.UP_FRAME)
        if (frame % 25 >= 10) return out
        val samples = out.size / 2
        for (i in 0 until samples) {
            val n = frame.toLong() * samples + i
            val value = (6000 * sin(2 * PI * 880 * n / CallAudioService.UP_RATE)).toInt()
            out[2 * i] = value.toByte(); out[2 * i + 1] = (value shr 8).toByte()
        }
        return out
    }

    /** One 16 kHz PCM16 frame to 24 kHz by linear interpolation; frames are converted independently. */
    internal fun upsample(pcm: ByteArray): ByteArray {
        val input = pcm.size / 2
        val output = input * 3 / 2
        val out = ByteArray(output * 2)
        fun sample(i: Int) = ((pcm[2 * i + 1].toInt() shl 8) or (pcm[2 * i].toInt() and 0xff)).toShort().toInt()
        for (j in 0 until output) {
            val position = j * 2
            val index = position / 3
            val next = minOf(index + 1, input - 1)
            val value = sample(index) + (sample(next) - sample(index)) * (position % 3) / 3
            out[2 * j] = value.toByte(); out[2 * j + 1] = (value shr 8).toByte()
        }
        return out
    }
}
