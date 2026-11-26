package com.nova.nova_mobile

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.accessibilityservice.GestureDescription
import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import android.view.Display
import android.view.Gravity
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import androidx.annotation.RequiresApi
import android.widget.ImageButton
import com.nova.nova_mobile.phone.a11y.GestureOutcome
import com.nova.nova_mobile.phone.a11y.MainSpill
import com.nova.nova_mobile.phone.a11y.RuntimeFlagLeases
import com.nova.nova_mobile.phone.a11y.normalize
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.Executors

/** Android owns observation and input; no ADB, host process or Hub is used. */
class LocalGuiService : AccessibilityService() {
    companion object {
        @Volatile var current: LocalGuiService?=null
        private val generations=java.util.concurrent.atomic.AtomicLong()
        private const val PAIRING_MAX_NODES=400
        private val MAIN_SIGNAL_TYPES=setOf(AccessibilityEvent.TYPE_VIEW_CLICKED,AccessibilityEvent.TYPE_VIEW_LONG_CLICKED,
            AccessibilityEvent.TYPE_VIEW_SCROLLED,AccessibilityEvent.TYPE_TOUCH_INTERACTION_START,AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED)
    }
    private val main=Handler(Looper.getMainLooper())
    private val observations=Executors.newSingleThreadExecutor()
    private var stopButton: ImageButton?=null
    private var nextScreenshotAt=0L
    var onStop: (() -> Unit)?=null
    var onUnavailable: ((String) -> Unit)?=null
    @Volatile var generation: Long=0; private set
    override fun onServiceConnected(){
        generation=generations.incrementAndGet()
        // A reconnect may keep or reset the runtime configuration: stop virtual work that relied on it, restore the saved flags.
        flagLeases.reconnect()
        displayEvents.clear()
        current=this
    }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Only virtual-tier runs consume events; the main-tier path ignores them as before.
        if(event==null||flagLeases.held==0)return
        val displayId=displayOf(event)
        if(displayId!=Display.INVALID_DISPLAY&&displayId!=Display.DEFAULT_DISPLAY)displayEvents[displayId]=SystemClock.uptimeMillis()
        // What the user does on the main display while a virtual run is active: type and package only, never content.
        else if(displayId==Display.DEFAULT_DISPLAY&&event.eventType in MAIN_SIGNAL_TYPES)
            mainSignals.add(MainSpill.Signal(SystemClock.uptimeMillis(),event.eventType,event.packageName?.toString()))
    }
    override fun onInterrupt(){onUnavailable?.invoke("a11y_interrupted")}
    override fun onDestroy(){onUnavailable?.invoke("a11y_destroyed");hideStop();if(current===this)current=null;observations.shutdownNow();gestureThread.quitSafely();super.onDestroy()}

    private fun <T> onMain(run: () -> T): T {
        check(Looper.myLooper()!=Looper.getMainLooper()) { "blocking_gui_call_on_main" }
        val result=CompletableFuture<T>()
        main.post { try { result.complete(run()) }catch(error:Exception){result.completeExceptionally(error)} }
        return result.get(10,TimeUnit.SECONDS)
    }
    private fun screen():JSONObject {
        val root=rootInActiveWindow?:throw IllegalStateException("screen_unavailable")
        val tree=StringBuilder();var count=0
        val elements=JSONArray()
        val metrics=resources.displayMetrics
        fun visit(node: AccessibilityNodeInfo?, depth: Int) {
            if(node==null||depth>15||count++>250||tree.length>12000)return
            val bounds=Rect();node.getBoundsInScreen(bounds)
            val text=if(node.isPassword)"[private input]" else node.text?.toString()?.take(300).orEmpty()
            val description=if(node.isPassword)"" else node.contentDescription?.toString()?.take(200).orEmpty()
            val stateDescription=if(Build.VERSION.SDK_INT>=30&&!node.isPassword&&!node.isEditable)node.stateDescription?.toString()?.take(200).orEmpty() else ""
            tree.append("${node.className}|${node.viewIdResourceName}|${bounds.toShortString()}|$text|$description")
            if(node.isCheckable)tree.append("|checkable=true")
            if(node.isChecked)tree.append("|checked=true")
            if(node.isSelected)tree.append("|selected=true")
            if(!node.isEnabled)tree.append("|enabled=false")
            if(stateDescription.isNotEmpty())tree.append("|stateDescription=$stateDescription")
            tree.append('\n')
            if(node.isVisibleToUser && !bounds.isEmpty) elements.put(JSONObject()
                .put("package",node.packageName?.toString()).put("class",node.className?.toString())
                .put("resource_id",node.viewIdResourceName).put("name",text.ifBlank { description })
                .put("content_description",description).put("clickable",node.isClickable)
                .put("bounds",JSONArray(listOf(normalize(bounds.left,metrics.widthPixels),normalize(bounds.top,metrics.heightPixels),normalize(bounds.right,metrics.widthPixels),normalize(bounds.bottom,metrics.heightPixels))))
                .put("checkable",node.isCheckable).put("checked",node.isChecked).put("selected",node.isSelected)
                .put("state_description",stateDescription))
            for(i in 0 until node.childCount)visit(node.getChild(i),depth+1)
        }
        visit(root,0)
        val pkg=root.packageName?.toString().orEmpty()
        val fingerprint=MessageDigest.getInstance("SHA-256").digest((pkg+tree).toByteArray()).joinToString(""){"%02x".format(it)}
        return JSONObject().put("package",pkg).put("tree",tree.toString()).put("elements",elements).put("fingerprint",fingerprint)
    }
    fun observe(expectedPackage:String?=null): JSONObject {
        check(Looper.myLooper()!=Looper.getMainLooper()) { "blocking_gui_call_on_main" }
        check(Build.VERSION.SDK_INT>=30) { "Android 11 or newer is required for screenshots" }
        // Android rejects back-to-back screenshots (error 3). Space observations
        // on the worker; the main thread and native Stop remain responsive.
        val delay=synchronized(this) {
            val now=SystemClock.elapsedRealtime()
            val scheduled=maxOf(now,nextScreenshotAt)
            nextScreenshotAt=scheduled+500
            scheduled-now
        }
        if(delay>0)Thread.sleep(delay)
        val result=CompletableFuture<JSONObject>()
        // Accessibility IPC and image encoding must not starve voice platform messages.
        try {
                val observed=screen()
                check(expectedPackage==null||observed.getString("package")==expectedPackage){"outside_target_app"}
                takeScreenshot(Display.DEFAULT_DISPLAY,observations,object:TakeScreenshotCallback {
                    override fun onFailure(errorCode: Int){result.completeExceptionally(IllegalStateException("screenshot_unavailable_$errorCode"))}
                    override fun onSuccess(screenshot: ScreenshotResult){
                        val hardware=screenshot.hardwareBuffer
                        try {
                            if(screen().getString("fingerprint")!=observed.getString("fingerprint")){
                                throw IllegalStateException("screen_changed_during_capture")
                            }
                            val wrapped=Bitmap.wrapHardwareBuffer(hardware,screenshot.colorSpace)?:throw IllegalStateException("screenshot_unavailable")
                            val bitmap=try { wrapped.copy(Bitmap.Config.ARGB_8888,false) } finally { wrapped.recycle() }
                            val width=bitmap.width;val height=bitmap.height
                            val darkFraction=com.nova.nova_mobile.phone.display.FrameMath.darkFraction(width,height,bitmap::getPixel)
                            observed.put("dark_region",com.nova.nova_mobile.phone.display.FrameMath.hasDarkRegion(darkFraction,observed.getString("tree").isNotBlank(),darkFraction>=0.995))
                            val scaled=if(maxOf(width,height)>1280)Bitmap.createScaledBitmap(bitmap,(width*1280.0/maxOf(width,height)).toInt(),(height*1280.0/maxOf(width,height)).toInt(),true)else bitmap
                            val bytes=ByteArrayOutputStream();scaled.compress(Bitmap.CompressFormat.JPEG,75,bytes)
                            if(scaled!==bitmap)scaled.recycle();bitmap.recycle()
                            result.complete(observed.put("width",width).put("height",height).put("image",Base64.encodeToString(bytes.toByteArray(),Base64.NO_WRAP)))
                        }catch(error:Exception){result.completeExceptionally(error)}finally{hardware.close()}
                    }
                })
        }catch(error:Exception){result.completeExceptionally(error)}
        return result.get(10,TimeUnit.SECONDS)
    }
    /** Package of the active window, read off the main thread. */
    fun foregroundPackage(): String? = onMain { rootInActiveWindow?.packageName?.toString() }
    /** One global back, outside any observation: a lookup leaving a dialer. */
    fun back(): String = onMain { if(performGlobalAction(GLOBAL_ACTION_BACK)) "dispatched" else "rejected" }
    fun launch(packageName: String) = onMain {
        val intent=packageManager.getLaunchIntentForPackage(packageName)?:throw IllegalArgumentException("app_not_launchable")
        startActivity(intent.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK));true
    }
    fun perform(action: JSONObject, observation: JSONObject, allowed: () -> Boolean): String {
        val future=CompletableFuture<String>()
        main.post {
            try {
                check(allowed()) { "execution_stopped" }
                if(action.getString("type")!="launch") {
                    check(screen().getString("fingerprint")==observation.getString("fingerprint")){"screen_changed_before_dispatch"}
                }
                when(action.getString("type")){
                    "tap","swipe" -> {
                        fun coordinate(key: String,size: Int):Float { val n=action.getDouble(key);require(n.isFinite()&&n>=0&&n<=1){"invalid_coordinate"};return (n*(size-1)).toFloat() }
                        val width=observation.getInt("width");val height=observation.getInt("height")
                        val path=Path().apply { moveTo(coordinate("x",width),coordinate("y",height));if(action.getString("type")=="swipe")lineTo(coordinate("to_x",width),coordinate("to_y",height)) }
                        val gesture=GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path,0,if(action.getString("type")=="tap")80 else 450)).build()
                        val accepted=dispatchGesture(gesture,object:GestureResultCallback(){
                            override fun onCompleted(gestureDescription:GestureDescription?){future.complete("dispatched")}
                            override fun onCancelled(gestureDescription:GestureDescription?){future.complete("unknown")}
                        },main)
                        if(!accepted)future.complete("rejected")
                    }
                    "type" -> {
                        val text=action.getString("text");require(text.length<=4000){"text_too_long"}
                        val node=rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?:throw IllegalStateException("no_focused_input")
                        check(!node.isPassword){"private_input_requires_user"}
                        val args=Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,text) }
                        future.complete(if(node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT,args))"dispatched" else "rejected")
                    }
                    "back" -> future.complete(if(performGlobalAction(GLOBAL_ACTION_BACK))"dispatched" else "rejected")
                    "home" -> future.complete(if(performGlobalAction(GLOBAL_ACTION_HOME))"dispatched" else "rejected")
                    "launch" -> {
                        val intent=packageManager.getLaunchIntentForPackage(action.getString("package"))?:throw IllegalArgumentException("app_not_launchable")
                        startActivity(intent.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK));future.complete("dispatched")
                    }
                    else -> throw IllegalArgumentException("unsupported_action")
                }
            }catch(error:Exception){future.completeExceptionally(error)}
        }
        val outcome=future.get(10,TimeUnit.SECONDS)
        // Dispatch acknowledgement can precede the app transition. Space the
        // next observation from dispatch too, not only from the last capture.
        synchronized(this) { nextScreenshotAt=maxOf(nextScreenshotAt,SystemClock.elapsedRealtime()+500) }
        return outcome
    }
    fun showStop(){
        main.post {
            if(stopButton!=null)return@post
            val density=resources.displayMetrics.density
            val size=kotlin.math.ceil(48*density).toInt()
            val button=ImageButton(this).apply {
                setImageResource(R.drawable.ic_task_stop)
                setBackgroundResource(R.drawable.task_stop_background)
                contentDescription=getString(R.string.local_task_stop)
                val padding=(14*density).toInt()
                setPadding(padding,padding,padding,padding)
                elevation=6*density
                setOnClickListener{onStop?.invoke()}
            }
            val params=WindowManager.LayoutParams(size,size,WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,android.graphics.PixelFormat.TRANSLUCENT)
            // Keep the user stop control away from app search/back navigation.
            params.gravity=Gravity.CENTER_VERTICAL or Gravity.END
            getSystemService(WindowManager::class.java).addView(button,params);stopButton=button
        }
    }
    fun hideStop(){main.post{stopButton?.let { getSystemService(WindowManager::class.java).removeView(it) };stopButton=null}}

    // ---- Virtual display (derived from Mika ScreenAccessibility, Apache-2.0, commit 5f630d9; see phone/a11y) ----

    private val displayEvents=java.util.concurrent.ConcurrentHashMap<Int,Long>()
    private val mainSignals=MainSpill.Signals()
    /** Recent main-display events of a virtual run that can show the user acting there (see [MainSpill]). */
    internal fun mainSignals():List<MainSpill.Signal> = mainSignals.snapshot()
    /** Gesture callbacks of virtual runs: never the main thread, which may be waiting for a takeover move. */
    private val gestureThread=android.os.HandlerThread("nova-virtual-gestures").apply { start() }
    private val gestureHandler=Handler(gestureThread.looper)
    private val flagLeases=RuntimeFlagLeases(object:RuntimeFlagLeases.Store {
        override fun read():Int? = serviceInfo?.flags
        override fun write(flags:Int) {
            val info=serviceInfo?:return
            if(info.flags!=flags){ info.flags=flags;serviceInfo=info }
        }
    },AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS)

    /**
     * Many apps mark result text as not important for accessibility. Include those views only while a virtual run or
     * the self-check holds a lease, so the main-tier tree and fingerprint stay unchanged; releasing the last lease
     * restores the original flags synchronously. Throws when the flags cannot be set (no lease is held then).
     * [onVoided] runs when a service reconnect voids the lease; the holder must stop its virtual work.
     */
    fun acquireVirtualFlags(onVoided:()->Unit):RuntimeFlagLeases.Lease {
        if(flagLeases.held==0){displayEvents.clear();mainSignals.clear()}
        return flagLeases.acquire(onVoided)
    }

    /** Leases held by virtual runs and the self-check; a new run is not admitted while any is held. */
    val virtualFlagLeases:Int get()=flagLeases.held

    /**
     * Retries a failed restoration of the runtime flags. False while it still fails: the main-tier tree may then include
     * not-important views, so no run of either tier is admitted (`accessibility_flags_failed`).
     */
    fun restoreVirtualFlags():Boolean = flagLeases.restore()

    /** Windows on [displayId] (empty when the display has none or does not exist). Never the active main window. */
    @RequiresApi(30)
    fun windowsOn(displayId:Int):List<AccessibilityWindowInfo> = windowsOnAllDisplays.get(displayId).orEmpty()

    /** Uptime of the last accessibility event on [displayId] during a virtual run, or 0. */
    fun lastEventAt(displayId:Int):Long = displayEvents[displayId]?:0L

    /**
     * One gesture on [displayId]; blocks until it is done. REFUSED only when the system rejected it before dispatch;
     * a cancelled, timed-out or interrupted gesture is UNCERTAIN (it may have acted) and must not be injected again.
     */
    @RequiresApi(30)
    fun gesture(displayId:Int,strokes:List<GestureDescription.StrokeDescription>):GestureOutcome {
        check(Looper.myLooper()!=Looper.getMainLooper()) { "blocking_gui_call_on_main" }
        val gesture=GestureDescription.Builder().setDisplayId(displayId).apply { strokes.forEach(::addStroke) }.build()
        val done=CompletableFuture<Boolean>()
        val accepted=dispatchGesture(gesture,object:GestureResultCallback(){
            override fun onCompleted(gestureDescription:GestureDescription?){done.complete(true)}
            override fun onCancelled(gestureDescription:GestureDescription?){done.complete(false)}
        },gestureHandler)
        if(!accepted)return GestureOutcome.REFUSED
        return try { if(done.get(15,TimeUnit.SECONDS)) GestureOutcome.COMPLETED else GestureOutcome.UNCERTAIN } catch(_:Exception) { GestureOutcome.UNCERTAIN }
    }

    /**
     * Pairing-code reader for the wireless-debugging pairing dialog (M2 `PairingWindowReader.settingsWindowTexts`):
     * the non-blank, non-password text of each system Settings window on the main display, one list per window, at most
     * [PAIRING_MAX_NODES] nodes each. Other apps' windows are never read. Derived from Mika cap/phone/setup/PairingCodeReader.
     */
    fun settingsWindowTexts():List<List<String>> = onMain {
        val settings=runCatching { packageManager.resolveActivity(android.content.Intent(android.provider.Settings.ACTION_SETTINGS),0)?.activityInfo?.packageName }.getOrNull()?:"com.android.settings"
        val mainWindows=if(Build.VERSION.SDK_INT>=30)windowsOnAllDisplays.get(Display.DEFAULT_DISPLAY).orEmpty() else windows
        mainWindows.mapNotNull { window ->
            val root=runCatching { window.root }.getOrNull()?:return@mapNotNull null
            if(root.packageName?.toString()!=settings)return@mapNotNull null
            val texts=mutableListOf<String>()
            val queue=ArrayDeque(listOf(root))
            var seen=0
            while(queue.isNotEmpty()&&seen++<PAIRING_MAX_NODES) {
                val node=queue.removeFirst()
                if(node.isVisibleToUser&&!node.isPassword)node.text?.toString()?.takeIf { it.isNotBlank() }?.let(texts::add)
                for(i in 0 until node.childCount)node.getChild(i)?.let(queue::add)
            }
            texts
        }
    }

    /** Display of an event: from API 33 the event carries it; earlier, look its window up on every display. */
    private fun displayOf(event:AccessibilityEvent):Int {
        if(Build.VERSION.SDK_INT>=33)return event.displayId
        if(Build.VERSION.SDK_INT<30)return Display.INVALID_DISPLAY
        val windowId=event.windowId
        if(windowId==-1)return Display.INVALID_DISPLAY
        val all=windowsOnAllDisplays
        for(i in 0 until all.size()) if(all.valueAt(i).any { it.id==windowId }) return all.keyAt(i)
        return Display.INVALID_DISPLAY
    }
}
