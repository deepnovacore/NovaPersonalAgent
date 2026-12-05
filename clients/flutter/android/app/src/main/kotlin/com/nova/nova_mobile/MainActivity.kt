package com.nova.nova_mobile

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import com.nova.nova_mobile.calls.CallBridge
import com.nova.nova_mobile.phone.PhoneBridge

class MainActivity : FlutterActivity() {
    private val runtime get() = (application as NovaPushApplication).runtime
    private var spacePush: NovaSpacePush? = null
    private var spaceTools: NovaSpaceTools? = null
    private var artifactHost: ArtifactWebHost? = null
    private var browserHost: BrowserWebHost? = null
    override fun provideFlutterEngine(context: Context): FlutterEngine = runtime.engine
    override fun shouldDestroyEngineWithHost() = false
    override fun onResume() {
        super.onResume()
        artifactHost?.resume()
        browserHost?.resume()
    }
    override fun onPause() {
        artifactHost?.pause()
        browserHost?.pause()
        super.onPause()
    }
    override fun onDestroy() {
        NovaPermissions.detach(this)
        spacePush?.detach(this)
        spaceTools?.close()
        artifactHost?.dispose()
        artifactHost = null
        browserHost?.dispose()
        browserHost = null
        super.onDestroy()
        android.util.Log.i("NovaRuntime", "Activity detached; engine retained")
    }
    override fun onCreate(savedInstanceState:android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        NovaPermissions.attach(this)
        NovaScheduleBridge.opened(intent)
        // A recreated activity, or one relaunched from Recents, gets its first
        // intent again: that share is in the inbox, that widget tap was taken.
        val replayed = savedInstanceState != null ||
            intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (!replayed) NovaWidgetBridge.opened(this, intent)
        if (savedInstanceState == null) takeShared(intent)
        // The isolated acceptance package stays visible while waiting for consent.
        // Production app and device-wide screen timeout are unaffected.
        if(packageName.endsWith(".autonomy") && applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent); setIntent(intent); NovaSpacePush.opened(intent)
        takeShared(intent)
        NovaWidgetBridge.opened(this, intent)
        if (NovaScheduleBridge.opened(intent)) flutterEngine?.dartExecutor?.binaryMessenger?.let {
            io.flutter.plugin.common.MethodChannel(it, NovaScheduleBridge.OPENED_CHANNEL).invokeMethod("opened", null)
        }
    }
    /** A share handed on by ShareTargetActivity goes to the inbox, where Dart looks on resume. */
    private fun takeShared(intent: Intent?) {
        NovaShareInbox.accept(this, intent)
    }
    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(code, permissions, grantResults)
        spacePush?.onRequestPermissionsResult(code, grantResults)
        spaceTools?.onRequestPermissionsResult(code, grantResults)
        NovaPermissions.onRequestPermissionsResult(code)
        CallBridge.onRequestPermissionsResult(code)
    }
    override fun onActivityResult(code: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(code, resultCode, data)
        spaceTools?.onActivityResult(code, resultCode, data)
    }
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        PhoneBridge.register(this, flutterEngine)
        CallBridge.register(this, flutterEngine)
        NovaImageBridge.register(applicationContext, flutterEngine)
        NovaScheduleBridge.install(this, flutterEngine)
        NovaWidgetBridge.install(this, flutterEngine)
        spacePush = runtime.attachPush(this)
        spaceTools = NovaSpaceTools(this, flutterEngine.dartExecutor.binaryMessenger)
        artifactHost = ArtifactWebHost(this, flutterEngine.dartExecutor.binaryMessenger)
        browserHost = BrowserWebHost.install(this, flutterEngine)
        android.util.Log.i("NovaRuntime", "Activity attached to retained engine")
    }
}
