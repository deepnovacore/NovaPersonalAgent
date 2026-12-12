package com.nova.nova_mobile

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import org.json.JSONObject

/**
 * The Connectors rows' OS permissions on Android, in the iOS vocabulary
 * (`granted`, `not_determined`, `denied`). Android has no Reminders: NearSide
 * keeps reminders as calendar events with an alert, so `reminders` follows
 * calendar. There is no Photos row on Android. One dialog at a time, and
 * only while NearSide's activity is on screen.
 */
object NovaPermissions {
    private const val CODE = 28201
    private const val PREFS = "nova_permissions_v1"
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var activity: Activity? = null
    private var pending: Pair<String, (Boolean) -> Unit>? = null
    private val queue = ArrayDeque<Pair<String, (Boolean) -> Unit>>()

    fun attach(value: Activity) { activity = value }
    fun detach(value: Activity) {
        if (activity !== value) return
        activity = null
        // Nobody can answer a dialog of a gone activity.
        pending?.second?.invoke(false); pending = null
        while (queue.isNotEmpty()) queue.removeFirst().second(false)
    }

    /** Another native caller showed this dialog: later statuses must know it was asked. */
    fun markAsked(context: Context, name: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(name, true).apply()
    }

    fun permissions(name: String): Array<String> = when (name) {
        "calendar" -> arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
        "location" -> arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION)
        "notifications" -> if (Build.VERSION.SDK_INT >= 33) arrayOf(Manifest.permission.POST_NOTIFICATIONS) else emptyArray()
        else -> throw IllegalArgumentException("invalid_permission")
    }

    fun granted(context: Context, name: String): Boolean {
        if (name == "notifications") {
            val manager = context.getSystemService(NotificationManager::class.java)
            return manager?.areNotificationsEnabled() ?: false
        }
        return permissions(name).all { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
    }

    /** Never asked yet, or asked and Android would still show the dialog. */
    fun status(context: Context, name: String): String {
        if (granted(context, name)) return "granted"
        val perms = permissions(name)
        // Below Android 13 notifications are only a Settings switch.
        if (perms.isEmpty()) return "denied"
        val asked = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(name, false)
        if (!asked) return "not_determined"
        val current = activity ?: return "denied"
        return if (perms.any { current.shouldShowRequestPermissionRationale(it) }) "not_determined" else "denied"
    }

    fun statuses(context: Context): JSONObject {
        val calendar = status(context, "calendar")
        return JSONObject().put("calendar", calendar).put("reminders", calendar)
            .put("notifications", status(context, "notifications")).put("location", status(context, "location"))
    }

    /**
     * Asks for [name] when still undecided. [done] runs on the main thread:
     * true once a dialog was answered (or nothing needed asking), false when
     * no dialog could be shown because NearSide was not on screen.
     */
    fun request(context: Context, name: String, done: (Boolean) -> Unit) {
        main.post {
            val current = activity
            if (current == null || current.isFinishing || current.isDestroyed) { done(false); return@post }
            if (status(context, name) != "not_determined") { done(true); return@post }
            queue.addLast(name to done)
            next()
        }
    }

    private fun next() {
        if (pending != null) return
        val item = queue.removeFirstOrNull() ?: return
        val current = activity
        if (current == null) { item.second(false); next(); return }
        if (status(current, item.first) != "not_determined") { item.second(true); next(); return }
        pending = item
        current.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(item.first, true).apply()
        current.requestPermissions(permissions(item.first), CODE)
    }

    fun onRequestPermissionsResult(code: Int): Boolean {
        if (code != CODE) return false
        val item = pending
        pending = null
        item?.second?.invoke(true)
        next()
        return true
    }
}
