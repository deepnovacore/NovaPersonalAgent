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
     * Identity of a screen for loop detection: its package and the set of its elements' roles, ids and names without
     * digits. Null when the observation cannot be trusted as a state (read while changing, or empty).
     */
    fun signature(observation: JSONObject): String? {
        if (observation.optBoolean("changed_during_read")) return null
        val list = elements(observation)
        if (list == null) return observation.optString("tree").takeIf { it.isNotBlank() }?.let { observation.optString("package") + "\n" + it.hashCode() }
        if (list.isEmpty()) return null
        return observation.optString("package") + "\n" + list.map { key(it) + stateOf(it) }.toSortedSet().joinToString("\u001e").hashCode()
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
 * back, or a cycle through two or three screens (A-B-A-B, A-B-C-A-B-C). The first detections only return a note that
 * tells the model to take another route; the run is interrupted when it stays stuck after [limit] of them. A screen
 * never seen before is progress and clears the count.
 */
internal class StuckDetector(private val limit: Int = 4) {
    data class Result(val note: String = "", val interrupt: Boolean = false, val reason: String? = null)
    private val seen = ArrayDeque<String>()
    private var silent = 0
    private var strikes = 0

    /** [signature] of the screen after an action with [effect]; null signature (unstable read) is ignored. */
    fun observe(signature: String?, effect: ActionEffect.Kind): Result {
        if (effect == ActionEffect.Kind.NONE) silent++ else silent = 0
        if (signature == null) return judge(if (silent >= SILENT_ACTIONS) "silent" else null)
        val known = signature in seen
        seen.addLast(signature)
        if (seen.size > HISTORY) seen.removeFirst()
        if (!known) { strikes = 0; return Result() }
        val recent = seen.toList()
        val reason = when {
            silent >= SILENT_ACTIONS -> "silent"
            cycle(recent, 2) || cycle(recent, 3) -> "cycle"
            // The same screen for the third time among the last few, however it was reached.
            silent == 0 && recent.takeLast(REVISIT_WINDOW).count { it == signature } >= 3 -> "revisit"
            else -> null
        }
        return judge(reason)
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
    private fun cycle(recent: List<String>, period: Int): Boolean {
        if (recent.size < period * 2) return false
        val tail = recent.takeLast(period * 2)
        return tail.take(period) == tail.drop(period) && tail.take(period).toSet().size == period
    }

    private companion object {
        const val HISTORY = 12
        const val SILENT_ACTIONS = 2
        const val REVISIT_WINDOW = 8
    }
}
