package com.nova.nova_mobile

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Toast

/**
 * Where the share sheet and the "发给 NearSide" launcher shortcut land. A share sheet starts its target in the sending
 * app's task; a second MainActivity there would take the retained FlutterEngine from the one in NearSide's own task and
 * leave that one unusable. So this invisible activity hands the share, with its read grant, to MainActivity in
 * NearSide's task (onNewIntent when it is already running) and finishes.
 *
 * The shortcut reads the clipboard here, once this window has focus (Android 10+ allows nothing sooner), and files
 * it in the inbox before NearSide opens: NearSide's resume then finds it, with nothing to re-announce.
 */
class ShareTargetActivity : Activity() {
    private val main = Handler(Looper.getMainLooper())
    private var clipboard = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) return finish()
        if (intent?.action == NovaShareInbox.SEND_TO_NOVA) {
            clipboard = true
            // Focus normally follows at once; open NearSide anyway if it never comes.
            main.postDelayed({ takeClipboard() }, 1500)
            return
        }
        open(intent?.let { NovaShareInbox.forwarded(this, it) })
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) takeClipboard()
    }

    private fun takeClipboard() {
        if (!clipboard) return
        clipboard = false
        main.removeCallbacksAndMessages(null)
        if (!runCatching { NovaShareInbox.acceptClipboard(this) }.getOrDefault(false)) {
            val zh = resources.configuration.locales[0].language == "zh"
            Toast.makeText(
                applicationContext,
                if (zh) "剪贴板是空的，先复制想发给 NearSide 的内容" else "The clipboard is empty. Copy something for NearSide first.",
                Toast.LENGTH_LONG,
            ).show()
        }
        open(null)
    }

    /** NearSide's own task, brought forward; [share] (or a plain open) delivered to its MainActivity. */
    private fun open(share: Intent?) {
        startActivity(
            (share ?: Intent(this, MainActivity::class.java).setAction(Intent.ACTION_MAIN)).addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP,
            ),
        )
        finish()
    }

    override fun onDestroy() {
        main.removeCallbacksAndMessages(null)
        super.onDestroy()
    }
}
