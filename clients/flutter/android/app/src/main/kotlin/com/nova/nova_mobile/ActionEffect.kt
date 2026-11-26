package com.nova.nova_mobile

import org.json.JSONArray
import org.json.JSONObject

/**
 * What a dispatched action did, measured from the screens before and after it. Refs, bounds, focus and digits (clocks,
 * counters) never count as a difference. The host may add [frameChanged]: the display's tree hash or its pixels moved,
 * which is the only evidence on canvas, map and WebView surfaces.
 */
internal object ActionEffect {
    enum class Kind(val wire: String) {
        /** The screen moved on. */
        CHANGED("changed"),
        /** A few elements or only pixels changed: a state flip, or a page that is still loading. */
        MINOR("minor"),
        /** Nothing changed: the action did not land. */
        NONE("none"),
        /** Another package is in front. */
        OTHER_APP("other_app"),
    }

    class Result(val kind: Kind, val added: List<String>, val removed: List<String>, val altered: List<String>) {
        /** Wire: {type, effect, added?, removed?, changed?, added_count, removed_count, note?}; names are screen text. */
        fun toJson(actionType: String, note: String?): JSONObject = JSONObject().put("type", actionType).put("effect", kind.wire)
            .apply { if (added.isNotEmpty()) put("added", JSONArray(added.take(LISTED).map { it.take(NAME_MAX) })) }
            .apply { if (removed.isNotEmpty()) put("removed", JSONArray(removed.take(LISTED).map { it.take(NAME_MAX) })) }
            .apply { if (altered.isNotEmpty()) put("changed", JSONArray(altered.take(LISTED).map { it.take(NAME_MAX * 2) })) }
            .put("added_count", added.size).put("removed_count", removed.size)
            .apply { if (!note.isNullOrEmpty()) put("note", note) }
    }

    private const val LISTED = 6
    private const val NAME_MAX = 40
    private val DIGITS = Regex("\\d")
    private val STATE_KEYS = listOf("checked", "selected", "enabled", "state_description", "input")

    /** Null when the two screens give no evidence either way (no element list, and no pixel evidence for an equal tree). */
    fun compare(before: JSONObject, after: JSONObject, frameChanged: Boolean? = null): Result? {
        if (before.optString("package") != after.optString("package"))
            return Result(Kind.OTHER_APP, emptyList(), emptyList(), emptyList())
        val old = elements(before)
        val now = elements(after)
        if (old == null || now == null) {
            // Main tier: one opaque tree text and no frame comparison. An equal tree proves nothing on a canvas.
            if (before.optString("tree").isBlank() && after.optString("tree").isBlank()) return null
            val same = before.optString("tree") == after.optString("tree")
            val kind = if (!same) Kind.CHANGED else when (frameChanged) { true -> Kind.MINOR; false -> Kind.NONE; null -> return null }
            return Result(kind, emptyList(), emptyList(), emptyList())
        }
        val oldByKey = old.groupBy(::key)
        val nowByKey = now.groupBy(::key)
        val added = mutableListOf<String>()
        val removed = mutableListOf<String>()
        val altered = mutableListOf<String>()
        for ((k, list) in nowByKey) {
            val prior = oldByKey[k].orEmpty()
            list.drop(prior.size).forEach { added += label(it) }
            // Same element, another state: likes, tabs, switches, a field that now holds text.
            list.zip(prior).forEach { (n, o) -> stateChange(o, n)?.let { altered += "${label(n)}: $it" } }
        }
        for ((k, list) in oldByKey) list.drop(nowByKey[k].orEmpty().size).forEach { removed += label(it) }
        val delta = added.size + removed.size + altered.size
        val kind = when {
            delta == 0 -> if (frameChanged == true) Kind.MINOR else Kind.NONE
            delta <= maxOf(2, maxOf(old.size, now.size) / 10) -> Kind.MINOR
            else -> Kind.CHANGED
        }
        return Result(kind, added.filter { it.isNotEmpty() }, removed.filter { it.isNotEmpty() }, altered)
    }

    /**
     * Identity of a screen for loop detection: its package and its elements' roles, ids, names without digits and
     * states, as a set, so two visits of a page that differ in a banner or a counter still compare as the same screen
     * ([StuckDetector]). Null when the observation cannot be trusted as a state (read while changing, or empty).
     */
    fun signature(observation: JSONObject): Set<String>? {
        if (observation.optBoolean("changed_during_read")) return null
        val pkg = "package\u001f" + observation.optString("package")
        val list = elements(observation)
        if (list == null) return observation.optString("tree").takeIf { it.isNotBlank() }?.let { setOf(pkg, "tree\u001f" + it.hashCode()) }
        if (list.isEmpty()) return null
        return list.mapTo(HashSet()) { key(it) + "\u001f" + stateOf(it) }.apply { add(pkg) }
    }

    private fun elements(o: JSONObject): List<JSONObject>? = o.optJSONArray("elements")?.let { a -> (0 until a.length()).map { a.getJSONObject(it) } }

    private fun key(e: JSONObject) = listOf(e.optString("class", e.optString("role")), e.optString("resource_id"),
        e.optString("name").replace(DIGITS, "")).joinToString("\u001f")

    private fun label(e: JSONObject) = e.optString("name").ifEmpty { e.optString("resource_id").substringAfterLast('/') }

    private fun stateOf(e: JSONObject) = STATE_KEYS.joinToString("|") { e.opt(it)?.toString() ?: "" }

    private fun stateChange(old: JSONObject, now: JSONObject): String? =
        STATE_KEYS.filter { (old.opt(it)?.toString() ?: "") != (now.opt(it)?.toString() ?: "") }
            .takeIf { it.isNotEmpty() }?.joinToString(", ") { "$it ${old.opt(it) ?: "-"} -> ${now.opt(it) ?: "-"}" }
}

/**
 * Decides that a run is stuck from what its actions did, not from which action it chose: repeating an action is normal
 * (paging a list repeats the same scroll). Stuck is: consecutive actions without any effect, a screen that keeps coming
 * back, or a cycle through two or three screens (A-B-A-B, A-B-C-A-B-C). Two observations are the same screen when
 * their element sets mostly overlap ([SAME_SCREEN]): pages rarely come back identical (banners, counters, one more
 * row). The first detections only return a note that tells the model to take another route; the run is interrupted
 * when it stays stuck after [limit] of them. Only several new screens in a row count as progress and clear the count,
 * since a loop can pass through a page that looks new once.
 */
internal class StuckDetector(private val limit: Int = 4) {
    data class Result(val note: String = "", val interrupt: Boolean = false, val reason: String? = null)
    /** Distinct screens met so far, oldest dropped first; a screen's index in [visits] is its position here plus [dropped]. */
    private val screens = ArrayDeque<Set<String>>()
    private var dropped = 0
    private val visits = ArrayDeque<Int>()
    private var silent = 0
    private var strikes = 0
    private var fresh = 0

    /** [signature] of the screen after an action with [effect] ([ActionEffect.signature]); null (unstable read) is ignored. */
    fun observe(signature: Set<String>?, effect: ActionEffect.Kind): Result {
        if (effect == ActionEffect.Kind.NONE) silent++ else silent = 0
        if (signature == null) return judge(if (silent >= SILENT_ACTIONS) "silent" else null)
        var id = screens.indexOfFirst { same(it, signature) }
        val known = id >= 0
        if (known) id += dropped else {
            screens.addLast(signature)
            if (screens.size > SCREENS) { screens.removeFirst(); dropped++ }
            id = dropped + screens.size - 1
        }
        visits.addLast(id)
        if (visits.size > HISTORY) visits.removeFirst()
        if (!known) {
            if (++fresh >= FRESH_TO_CLEAR) strikes = 0
            return Result()
        }
        fresh = 0
        val recent = visits.toList()
        val reason = when {
            silent >= SILENT_ACTIONS -> "silent"
            cycle(recent, 2) || cycle(recent, 3) -> "cycle"
            // The same screen for the third time among the last few, however it was reached.
            silent == 0 && recent.takeLast(REVISIT_WINDOW).count { it == id } >= 3 -> "revisit"
            else -> null
        }
        return judge(reason)
    }

    private fun same(a: Set<String>, b: Set<String>): Boolean {
        if (a == b) return true
        val shared = a.count { it in b }
        return shared.toDouble() / (a.size + b.size - shared) >= SAME_SCREEN
    }

    private fun judge(reason: String?): Result {
        if (reason == null) return Result()
        if (++strikes >= limit) return Result(interrupt = true, reason = reason)
        val hint = when (reason) {
            "silent" -> "Your last $silent actions changed nothing on the screen. The element you used is not the working control here. Take another route: act on a different element of the same item (its title, a child or its container), scroll to bring the target fully into view, or use the search field and type your own query."
            "cycle" -> "You are going around between the same screens. Stop repeating this path. Take another route: a different entry (search instead of browsing, a tab, a menu), or if a login, verification, permission or promotional page keeps coming back, close it once or hand_to_user."
            else -> "You are back on a screen you have already been on several times without getting further. Do not redo what you did here before; choose a different element or route."
        }
        return Result("Stuck warning $strikes of ${limit - 1}: $hint If no route is left, hand_to_user or complete with what is verified and what is not.", reason = reason)
    }

    /** The last 2*[period] screens repeat with [period] and are not all the same screen. */
    private fun cycle(recent: List<Int>, period: Int): Boolean {
        if (recent.size < period * 2) return false
        val tail = recent.takeLast(period * 2)
        return tail.take(period) == tail.drop(period) && tail.take(period).toSet().size == period
    }

    private companion object {
        const val HISTORY = 12
        const val SCREENS = 24
        const val SILENT_ACTIONS = 2
        const val REVISIT_WINDOW = 8
        const val FRESH_TO_CLEAR = 3
        /** Jaccard overlap of two element sets from which they are the same screen. */
        const val SAME_SCREEN = 0.8
    }
}
