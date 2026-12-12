// Derived from Mika (https://github.com/wangzan101/Mika, Apache-2.0, commit 5f630d9),
// Copyright 2026 wangzan101. Modified by NearSide: rewritten subset of cap/phone/a11y/AndroidScreen.kt (resolve, tapRef,
// typeText, scroll, back, openApp) on INovaShell and LocalGuiService, blocking, split into prepare/dispatch so ref
// resolution happens before the action is journaled; no paste/IME/spill/multi-user/pacing logic.
package com.nova.nova_mobile.phone.a11y

import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.graphics.Rect
import android.os.Bundle
import android.os.RemoteException
import android.os.SystemClock
import android.view.KeyEvent
import android.view.accessibility.AccessibilityNodeInfo
import androidx.annotation.RequiresApi
import com.nova.nova_mobile.LocalGuiService
import com.nova.nova_mobile.phone.PhoneAction
import com.nova.nova_mobile.phone.PhoneActionErrors
import com.nova.nova_mobile.phone.PhoneSnapshot
import com.nova.nova_mobile.phone.ScrollDirection
import com.nova.nova_mobile.phone.ShellProvider
import com.nova.nova_mobile.phone.TakeoverPort
import com.nova.nova_mobile.phone.display.AgentDisplay
import com.nova.nova_mobile.phone.display.FrameMath
import com.nova.nova_mobile.phone.display.LazyAgentDisplay
import com.nova.nova_mobile.phone.shell.INovaShell
import kotlin.math.min

/**
 * The run's virtual display seen through accessibility (read, numbered refs) and driven through gestures with helper
 * injection as fallback. Every call blocks and must run off the main thread. Execution errors are
 * IllegalStateException(contract code); nothing here logs screen content or typed text.
 */
@RequiresApi(31)
class VirtualScreen(
    private val service: LocalGuiService,
    private val shells: ShellProvider,
    val display: LazyAgentDisplay,
    val scope: VirtualScope,
    private val active: () -> Boolean = { true },
) : VirtualDevice {
    private val ids = NodeIds<AccessibilityNodeInfo>()
    private var previousSecureFrame = false
    /** Task of the last app `open_app` brought to the front of the display, or -1. */
    @Volatile private var launchedTask = -1
    /** Tasks the run launched or brought back from the main display; pages on top of them are the target's own flow. */
    private val runTasks = java.util.concurrent.ConcurrentHashMap.newKeySet<Int>()
    /** The last action's start and the target's task on top of the main display just before it (-1: none). */
    private class SpillWatch(val at: Long, val topBefore: Int)
    @Volatile private var spill: SpillWatch? = null

    /** A resolved action ready to dispatch on this screen. */
    class Prepared internal constructor(
        tool: String,
        ref: String?,
        label: String?,
        internal val changeWaitMs: Long,
        /** Performs the action; every effect, fallbacks included, goes through the [EffectAdmission]. */
        internal val run: (AgentDisplay, EffectAdmission) -> Boolean,
        internal val settled: ((AgentDisplay) -> Boolean)? = null,
        /** [run] throws contract codes only for refusals that started nothing (`startApp` results). */
        internal val refusalsAreDefinite: Boolean = false,
    ) : PreparedAction(tool, ref, label)

    /** The helper binder the display was created with; a missing or different binder means the helper died or restarted. */
    private fun shell(): INovaShell {
        val now = shells.shell ?: throw IllegalStateException(PhoneActionErrors.HELPER_UNAVAILABLE)
        val made = display.current
        if (made != null && made.shell.asBinder() !== now.asBinder()) throw IllegalStateException(PhoneActionErrors.HELPER_UNAVAILABLE)
        return now
    }

    private fun requireDisplay(): AgentDisplay = display.current ?: throw IllegalStateException(PhoneActionErrors.DISPLAY_UNAVAILABLE)

    private fun windows(d: AgentDisplay) = service.windowsOn(d.displayId)

    /** The text of the run's last dispatched `type`; only compared to field contents, never logged or emitted. */
    @Volatile private var lastTyped: String? = null

    private fun read(d: AgentDisplay) = SnapshotReader.read(windows(d), d.width, d.height, lastTyped)

    override fun topPackage(): String? = display.current?.let { SnapshotReader.topPackage(windows(it)) }

    override fun snapshot(): PhoneSnapshot = helperCall {
        check(active()) { "execution_stopped" }
        val s = shell()
        val d = requireDisplay()
        // Some apps relaunch themselves onto the main display; the run cannot follow them there.
        val task = launchedTask
        if (task >= 0 && s.displayOfTask(task) == android.view.Display.DEFAULT_DISPLAY) throw IllegalStateException(PhoneActionErrors.DISPLAY_UNAVAILABLE)
        if (!d.awaitFrame(FIRST_FRAME_MS, active=active)) {
            check(active()) { "execution_stopped" }
            throw IllegalStateException(SCREEN_UNAVAILABLE)
        }
        var r = read(d)
        var image = d.modelImage() ?: throw IllegalStateException(SCREEN_UNAVAILABLE)
        // A first/transition frame can be black. Re-read only; never replay the preceding effect.
        if (!(previousSecureFrame && isSecureFrame(image.black,r.appWindowElements))) {
            for (delay in longArrayOf(200, 400, 800)) {
                check(active()) { "execution_stopped" }
                if (!image.black) break
                // Wait for a new ImageReader frame, not another encoding of the same cached bitmap.
                val fresh=d.awaitFrame(delay,afterSequence=image.sequence,active=active)
                check(active()) { "execution_stopped" }
                shell()
                if (!fresh) continue
                r = read(d)
                image = d.modelImage() ?: throw IllegalStateException(SCREEN_UNAVAILABLE)
            }
        }
        check(active()) { "execution_stopped" }
        if (r.missingRoot) throw IllegalStateException(SCREEN_UNAVAILABLE)
        // A readable root without a package (or no windows yet) retains the host's launch grace.
        val after = SnapshotReader.hash(windows(d))
        // Debug builds only: the labels of a small page (dialogs, sign-in walls), shortened and with digits masked.
        if (r.entries.size in 1..SMALL_PAGE) debug("small page: " + r.entries.joinToString("|") { "${it.element.role}:${it.element.name.take(14).replace(Regex("\\d"), "#")}" })
        val snap = NodeSnapshot(snapshotId(), r.entries)
        ids.put(snap)
        previousSecureFrame = isSecureFrame(image.black, r.appWindowElements)
        PhoneSnapshot(
            snapshotId = snap.id,
            packageName = r.topPackage,
            width = d.width,
            height = d.height,
            elements = r.entries.map { it.element },
            image = image.jpegBase64,
            changedDuringRead = after != r.hash,
            secureFrame = previousSecureFrame,
            darkRegion = FrameMath.hasDarkRegion(image.darkFraction, r.appWindowElements > 0, previousSecureFrame),
        )
    }

    override fun forgetRefs() { ids.clear(); previousSecureFrame=false; spill=null }

    override fun inRunTask(): Boolean = helperCall {
        val d = display.current ?: return@helperCall false
        val top = shell().topTaskId(d.displayId)
        top >= 0 && top in runTasks
    }

    override fun recover(effects: EffectAdmission): String? = helperCall { display.current?.let { reclaim(it, effects) } }

    /**
     * Moves the target's task that the last action brought up on the main display (see [MainSpill]) to this display and
     * waits for it to be on top here. Null when there is none, it is the user's, or it could not be moved.
     */
    private fun reclaim(d: AgentDisplay, effects: EffectAdmission): String? {
        val watch = spill ?: return null
        val now = SystemClock.uptimeMillis()
        if (now - watch.at > MainSpill.WINDOW_MS) { spill = null; return null }
        val s = shell()
        val top = s.mainTopTask(d.displayId, scope.target)
        val verdict = MainSpill.decide(top, watch.topBefore, watch.at, now, service.mainSignals(), scope.target, service.packageName)
        if (verdict != MainSpill.Verdict.NONE) debug("spill verdict=$verdict after_ms=${now - watch.at}")
        if (verdict == MainSpill.Verdict.USERS) spill = null
        if (verdict != MainSpill.Verdict.RECLAIM) return null
        val moved = effects.admit { s.moveTask(top, d.displayId) }
        debug("spill moved=$moved")
        if (!moved) return null
        // One action spills at most once: a later arrival in the window is the user's, never pulled back again.
        spill = null
        runTasks += top
        val start = SystemClock.uptimeMillis()
        while (SystemClock.uptimeMillis() - start < RECLAIM_WAIT_MS && active()) {
            if (s.topTaskId(d.displayId) == top && SnapshotReader.topPackage(windows(d)) != null) break
            Thread.sleep(POLL_MS)
        }
        quiet(d)
        return SPILL_NOTE
    }

    /** Debug builds only; fixed words, counters and enums, never screen content. */
    private fun debug(message: String) {
        if (com.nova.nova_mobile.BuildConfig.DEBUG) runCatching { android.util.Log.i("NovaAgentStep", message) }
    }

    override fun prepare(action: PhoneAction): Prepared = helperCall {
        shell()
        when (action) {
            is PhoneAction.OpenApp -> prepareOpenApp(action.packageName)
            is PhoneAction.TapRef -> {
                val d = requireDisplay()
                val target = resolve(d, action.ref, action.snapshotId)
                // App UI labels, shortened and with digits masked; debug builds only.
                debug("tap role=${target.element.role} id=${target.element.resourceId?.substringAfterLast('/')} label=${target.element.name.take(16).replace(Regex("\\d"), "#")}")
                Prepared("tap", action.ref, target.element.name, CHANGE_WAIT_MS, { shown, effects -> click(shown, target, effects) })
            }
            is PhoneAction.TapPoint -> {
                val d = requireDisplay()
                val x = pixel(action.x, d.width)
                val y = pixel(action.y, d.height)
                Prepared("tap", null, null, CHANGE_WAIT_MS, { shown, effects -> touch(shown, x, y, effects) })
            }
            is PhoneAction.Swipe -> {
                val d = requireDisplay()
                val from = pixel(action.x, d.width) to pixel(action.y, d.height)
                val to = pixel(action.toX, d.width) to pixel(action.toY, d.height)
                Prepared("swipe", null, null, CHANGE_WAIT_MS, { shown, effects -> drag(shown, from, to, effects) })
            }
            is PhoneAction.Type -> prepareType(requireDisplay(), action)
            is PhoneAction.Scroll -> prepareScroll(requireDisplay(), action)
            PhoneAction.Back -> {
                requireDisplay()
                Prepared("back", null, null, CHANGE_WAIT_MS, { shown, effects -> effects.admit { shell().injectKey(shown.displayId, KeyEvent.KEYCODE_BACK) } })
            }
            PhoneAction.Submit -> {
                requireDisplay()
                Prepared("submit", null, null, CHANGE_WAIT_MS, { shown, effects -> effects.admit { shell().injectKey(shown.displayId, KeyEvent.KEYCODE_ENTER) } })
            }
            is PhoneAction.HandToUser -> throw IllegalArgumentException("unsupported_action")
        }
    }

    override fun dispatch(prepared: PreparedAction, effects: EffectAdmission): DispatchResult {
        val action = prepared as Prepared
        shell()
        val d = requireDisplay()
        val before = SnapshotReader.hash(windows(d))
        val frameBefore = d.frameGrid()
        // Unknown on a helper that predates the query: nothing is watched then.
        spill = runCatching { SpillWatch(SystemClock.uptimeMillis(), shell().mainTopTask(d.displayId, scope.target)) }.getOrNull()
        val done = try { action.run(d, effects) } catch (e: EffectRefused) {
            // Admission refused before any effect of this action (every earlier try was refused too).
            throw e
        } catch (e: IllegalStateException) {
            // A failure in the middle of a gesture or injection may already have had an effect.
            if (action.refusalsAreDefinite) throw e
            throw IllegalStateException(EFFECT_UNKNOWN)
        }
        if (!done) return DispatchResult("rejected", null)
        val changed = settle(d, before, frameBefore, action)
        // The effect is dispatched: a failed or refused move back never changes its outcome.
        val note = runCatching { reclaim(d, effects) }.getOrNull()
        return DispatchResult("dispatched", changed || note != null, note)
    }

    /** Ends the run's display: later calls fail with `display_unavailable`. */
    fun close() {
        ids.clear()
        display.close()?.release()
    }

    /** Takeover moves on this run's display: its top task to the main display (0) and back. */
    fun takeoverPort(): TakeoverPort = object : TakeoverPort {
        override fun topTask(): Int {
            val d = display.current ?: return -1
            return shell().topTaskId(d.displayId)
        }
        override fun moveToMain(taskId: Int): Boolean = shell().moveTask(taskId, android.view.Display.DEFAULT_DISPLAY)
        override fun moveBack(taskId: Int): Boolean {
            val d = display.current ?: return false
            return shell().moveTask(taskId, d.displayId)
        }
        override fun paused(paused: Boolean) { display.current?.previewPaused = paused }
    }

    private fun prepareOpenApp(packageName: String): Prepared {
        scope.checkOpenApp(packageName)
        val d = try {
            display.get()
        } catch (e: RemoteException) {
            throw IllegalStateException(PhoneActionErrors.HELPER_UNAVAILABLE)
        } catch (e: IllegalStateException) {
            throw e.takeIf { it.message == PhoneActionErrors.HELPER_UNAVAILABLE } ?: IllegalStateException(PhoneActionErrors.DISPLAY_UNAVAILABLE)
        } catch (e: Exception) {
            throw IllegalStateException(PhoneActionErrors.DISPLAY_UNAVAILABLE)
        }
        shell()
        return Prepared("open_app", null, packageName, LAUNCH_WAIT_MS, run = { _, effects ->
            startAppError(effects.admit { shell().startApp(d.displayId, packageName) })?.let { code -> throw IllegalStateException(code) }
            true
        }, settled = { shown ->
            (SnapshotReader.topPackage(windows(shown)) == packageName).also { onTop ->
                if (onTop) launchedTask = runCatching { shell().topTaskId(shown.displayId) }.getOrDefault(-1).also { if (it >= 0) runTasks += it }
            }
        }, refusalsAreDefinite = true)
    }

    private fun prepareType(d: AgentDisplay, action: PhoneAction.Type): Prepared {
        val field: AccessibilityNodeInfo
        if (action.ref != null && action.snapshotId != null) {
            val target = resolve(d, action.ref, action.snapshotId)
            field = if (target.node.isEditable) target.node else descendant(target.node) { it.isEditable }
                ?: throw IllegalStateException(PhoneActionErrors.REF_NOT_EDITABLE)
        } else {
            field = focusedEditable(d) ?: throw IllegalStateException(PhoneActionErrors.NO_FOCUSED_INPUT)
        }
        if (field.isPassword) throw IllegalStateException(PhoneActionErrors.PRIVATE_INPUT_REQUIRES_USER)
        val text = action.text
        // No label: the host labels typing with a fixed text.
        return Prepared("type", action.ref, null, CHANGE_WAIT_MS, { _, effects ->
            val args = Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text) }
            focusThenSetText(effects, needsFocus = !field.isFocused,
                { field.performAction(AccessibilityNodeInfo.ACTION_FOCUS) },
                { field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args) }).also { done -> if (done) lastTyped = text }
        })
    }

    private fun prepareScroll(d: AgentDisplay, action: PhoneAction.Scroll): Prepared {
        var label: String? = null
        val node: AccessibilityNodeInfo? = if (action.ref != null && action.snapshotId != null) {
            val target = resolve(d, action.ref, action.snapshotId)
            label = target.element.name
            ancestorOrSelf(target.node) { it.isScrollable } ?: throw IllegalStateException(PhoneActionErrors.REF_NOT_SCROLLABLE)
        } else {
            // Without a ref: the largest scrollable area on the display, else a swipe across the middle.
            read(d).entries.filter { it.element.scrollable }
                .maxByOrNull { e -> Rect().also { e.node.getBoundsInScreen(it) }.let { it.width().toLong() * it.height() } }?.node
        }
        val direction = action.direction
        return Prepared("scroll", action.ref, label, CHANGE_WAIT_MS, { shown, effects ->
            val area = node?.let { n -> Rect().also { n.getBoundsInScreen(it) } }?.takeIf { it.intersect(0, 0, shown.width, shown.height) }
                ?: Rect(0, 0, shown.width, shown.height)
            val (from, to) = swipeFor(area, direction)
            (node != null && scrollAction(node, direction, effects)) || drag(shown, from, to, effects)
        })
    }

    private fun resolve(d: AgentDisplay, ref: String, snapshotId: String): ResolvedRef<AccessibilityNodeInfo> =
        resolveRef(ids, ref, snapshotId, min(d.width, d.height),
            unchanged = { entry -> entry.node.refresh() && SnapshotReader.locatorOf(entry.node, d.width, d.height) == entry.locator.copy(context = null) },
            readNow = { read(d).entries },
        ) ?: throw IllegalStateException(PhoneActionErrors.REF_EXPIRED)

    /** Input focus inside this display's windows only (never rootInActiveWindow, which is the main screen). */
    private fun focusedEditable(d: AgentDisplay): AccessibilityNodeInfo? {
        for (w in SnapshotReader.contentWindows(windows(d))) {
            val focused = w.root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: continue
            if (focused.isEditable) return focused
            descendant(focused) { it.isFocused && it.isEditable }?.let { return it }
        }
        return null
    }

    /**
     * Waits for the tree or the frame to change after an action (canvas, WebView and game screens change only in the
     * frame), then for the display's events to go quiet (both capped).
     */
    private fun settle(d: AgentDisplay, before: Long, frameBefore: IntArray?, prepared: Prepared): Boolean {
        val start = SystemClock.uptimeMillis()
        var changed = false
        while (SystemClock.uptimeMillis() - start < prepared.changeWaitMs) {
            val done = prepared.settled?.invoke(d) ?: true
            if (done && (SnapshotReader.hash(windows(d)) != before || FrameMath.differs(frameBefore, d.frameGrid()))) { changed = true; break }
            Thread.sleep(POLL_MS)
        }
        if (changed) quiet(d)
        return changed
    }

    /** Waits (capped) until the display's accessibility events go quiet. */
    private fun quiet(d: AgentDisplay) {
        val quietStart = SystemClock.uptimeMillis()
        while (SystemClock.uptimeMillis() - quietStart < SETTLE_CAP_MS &&
            SystemClock.uptimeMillis() - service.lastEventAt(d.displayId) < QUIET_MS) Thread.sleep(POLL_MS)
    }

    // ---------- low-level input ----------

    /**
     * Click the element's nearest clickable ancestor, then, when that was refused or left the display silent, touch the
     * element's centre ([clickThenTouch]).
     */
    private fun click(d: AgentDisplay, target: ResolvedRef<AccessibilityNodeInfo>, effects: EffectAdmission): Boolean {
        val clickable = ancestorOrSelf(target.node) { it.isClickable && it.isEnabled }
        val rect = Rect().also { target.node.getBoundsInScreen(it) }
        val onScreen = rect.intersect(0, 0, d.width, d.height)
        val element = target.element
        @Suppress("DEPRECATION")
        val consequential = ConsequentialControl.matches(element.name, element.resourceId, element.checkable || clickable?.isCheckable == true)
        val before = SnapshotReader.hash(windows(d))
        val frameBefore = d.frameGrid()
        return clickThenTouch(effects,
            click = clickable?.let { node -> { node.performAction(AccessibilityNodeInfo.ACTION_CLICK) } },
            consequential = consequential,
            silentAfterClick = { onScreen && silent(d, before, frameBefore).also { debug("click silent=$it") } },
            touch = { onScreen && touch(d, rect.centerX(), rect.centerY(), effects) })
    }

    /**
     * True when neither the tree nor the frame changed for [CLICK_SILENCE_MS] and the click did not bring the target up
     * on the main display either (that page is moved here afterwards; a second tap would open it twice).
     */
    private fun silent(d: AgentDisplay, before: Long, frameBefore: IntArray?): Boolean {
        val start = SystemClock.uptimeMillis()
        while (SystemClock.uptimeMillis() - start < CLICK_SILENCE_MS) {
            if (!active()) return false
            if (SnapshotReader.hash(windows(d)) != before || FrameMath.differs(frameBefore, d.frameGrid())) return false
            Thread.sleep(SILENCE_POLL_MS)
        }
        val watch = spill ?: return true
        return runCatching { shell().mainTopTask(d.displayId, scope.target) }.getOrDefault(watch.topBefore) == watch.topBefore
    }

    /** A tap by accessibility gesture on the display; helper injection only when the gesture was refused. */
    private fun touch(d: AgentDisplay, x: Int, y: Int, effects: EffectAdmission): Boolean {
        val path = Path().apply { moveTo(x.toFloat(), y.toFloat()) }
        return gestureOrInjection(effects,
            { service.gesture(d.displayId, listOf(GestureDescription.StrokeDescription(path, 0, TAP_MS))) },
            { shell().injectTap(d.displayId, x, y) })
    }

    /** One-finger swipe by accessibility gesture; helper stroke injection only when the gesture was refused. */
    private fun drag(d: AgentDisplay, from: Pair<Int, Int>, to: Pair<Int, Int>, effects: EffectAdmission): Boolean {
        val path = Path().apply { moveTo(from.first.toFloat(), from.second.toFloat()); lineTo(to.first.toFloat(), to.second.toFloat()) }
        return gestureOrInjection(effects,
            { service.gesture(d.displayId, listOf(GestureDescription.StrokeDescription(path, 0, SWIPE_MS))) },
            { shell().injectStroke(d.displayId, intArrayOf(from.first, to.first), intArrayOf(from.second, to.second), longArrayOf(0, SWIPE_MS)) })
    }

    /** [direction] is where the view moves in the content: `down` shows what is below. False: every action was refused. */
    private fun scrollAction(node: AccessibilityNodeInfo, direction: ScrollDirection, effects: EffectAdmission): Boolean {
        val directional = when (direction) {
            ScrollDirection.UP -> AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_UP
            ScrollDirection.DOWN -> AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_DOWN
            ScrollDirection.LEFT -> AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_LEFT
            ScrollDirection.RIGHT -> AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_RIGHT
        }
        if (node.actionList.any { it.id == directional.id } && effects.admit { node.performAction(directional.id) }) return true
        return when (direction) {
            ScrollDirection.DOWN -> effects.admit { node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD) }
            ScrollDirection.UP -> effects.admit { node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD) }
            else -> false
        }
    }

    private fun pixel(normalized: Double, size: Int) = (normalized * (size - 1)).toInt()

    private inline fun ancestorOrSelf(node: AccessibilityNodeInfo, test: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        var n: AccessibilityNodeInfo? = node
        var depth = 0
        while (n != null && depth <= MAX_ANCESTORS) {
            if (test(n)) return n
            n = n.parent
            depth++
        }
        return null
    }

    private fun descendant(node: AccessibilityNodeInfo, test: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        val queue = ArrayDeque<AccessibilityNodeInfo>().apply { add(node) }
        var visited = 0
        while (queue.isNotEmpty() && visited++ < MAX_DESCENDANTS) {
            val n = queue.removeFirst()
            if (test(n)) return n
            for (i in 0 until n.childCount) n.getChild(i)?.let(queue::add)
        }
        return null
    }

    /** A dead helper binder becomes `helper_unavailable`; every other failure keeps its own type and code. */
    private inline fun <T> helperCall(block: () -> T): T = try {
        block()
    } catch (e: RemoteException) {
        throw IllegalStateException(PhoneActionErrors.HELPER_UNAVAILABLE)
    }

    companion object {
        /** Existing safe observation code, reused when the display has no frame yet. */
        const val SCREEN_UNAVAILABLE = "screen_unavailable"
        private const val FIRST_FRAME_MS = 2_000L
        private const val CHANGE_WAIT_MS = 1_500L
        private const val LAUNCH_WAIT_MS = 5_000L
        private const val SETTLE_CAP_MS = 1_500L
        private const val QUIET_MS = 300L
        private const val POLL_MS = 100L
        private const val SMALL_PAGE = 12
        private const val SILENCE_POLL_MS = 50L
        private const val RECLAIM_WAIT_MS = 2_000L
        /** Told to the model after a page was moved back from the main display. */
        const val SPILL_NOTE = "The app opened its next page on the phone's main screen instead of your display; it was moved to your display. The screen you see now is that page: continue from it and do not repeat the action."
        /** Same tap and swipe durations as the main-tier gestures. */
        private const val TAP_MS = 80L
        private const val SWIPE_MS = 450L
        private const val MAX_ANCESTORS = 8
        private const val MAX_DESCENDANTS = 500

        /** Finger path inside [area] that moves the view toward [direction] (the finger moves the opposite way). */
        internal fun swipeFor(area: Rect, direction: ScrollDirection): Pair<Pair<Int, Int>, Pair<Int, Int>> {
            val cx = area.centerX()
            val cy = area.centerY()
            val dy = area.height() / 4
            val dx = area.width() / 4
            return when (direction) {
                ScrollDirection.DOWN -> (cx to cy + dy) to (cx to cy - dy)
                ScrollDirection.UP -> (cx to cy - dy) to (cx to cy + dy)
                ScrollDirection.RIGHT -> (cx + dx to cy) to (cx - dx to cy)
                ScrollDirection.LEFT -> (cx - dx to cy) to (cx + dx to cy)
            }
        }
    }
}
