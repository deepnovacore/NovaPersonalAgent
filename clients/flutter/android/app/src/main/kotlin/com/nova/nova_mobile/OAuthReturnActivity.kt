package com.nova.nova_mobile

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Where a sign-in page's `nearside://oauth-return` lands once its loopback redirect has been answered. The browser
 * starts it outside NearSide's task; a second MainActivity there would take the retained FlutterEngine (see
 * ShareTargetActivity). So this invisible activity brings NearSide's own task forward, clearing the Custom Tab off the
 * top of it, and finishes. The sign-in result already travelled over the loopback listener; nothing is read here.
 */
class OAuthReturnActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        startActivity(
            Intent(this, MainActivity::class.java).setAction(Intent.ACTION_MAIN).addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP,
            ),
        )
        finish()
    }
}
