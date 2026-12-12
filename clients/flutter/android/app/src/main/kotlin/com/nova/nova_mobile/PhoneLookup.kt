package com.nova.nova_mobile

import com.nova.nova_mobile.phone.PhoneSnapshot
import org.json.JSONArray
import org.json.JSONObject

/**
 * Read-only "lookup" runs: read a business's phone number from a maps or reviews app. The executor never places a
 * call; a reported number must literally be on screen. Pure: no Android types, so it is JVM-testable.
 */
object PhoneLookup {
    const val MODE = "lookup"
    const val MAX_STEPS = 20
    const val NUMBER_NOT_ON_SCREEN = "number_not_on_screen"
    const val READ_ONLY_TASK = "read_only_task"
    const val WOULD_PLACE_CALL = "would_place_call"
    const val FOUND_REQUIRED = "found_required"
    const val INVALID_FOUND = "invalid_found"
    const val LEFT_FOR_DIALER = "left_for_dialer"
    const val UNEXPECTED_CALL_BLOCKED = "unexpected_call_blocked"
    /** Refusals the model may repair; when the repair budget runs out they are the run's reason as they are. */
    val CODES = setOf(NUMBER_NOT_ON_SCREEN, READ_ONLY_TASK, WOULD_PLACE_CALL, FOUND_REQUIRED, INVALID_FOUND)

    data class Found(val name: String, val number: String, val address: String?)

    /** Only the exact string "lookup" enables the mode. */
    fun enabled(mode: Any?): Boolean = mode == MODE

    fun digits(text: String): String = text.filter { it in '0'..'9' }

    /** [number]'s digits (at least 7) occur within ONE of [texts]; digits are never joined across texts. */
    fun onScreen(number: String, texts: Iterable<String>): Boolean {
        val wanted = digits(number)
        return wanted.length >= 7 && texts.any { digits(it).contains(wanted) }
    }

    private val NUMBER = Regex("""^\+?[0-9 ()\-]+(\s*(转|分机|ext\.?|x|#|,)\s*[0-9]+)?$""", RegexOption.IGNORE_CASE)
    private val FOUND_KEYS = setOf("name", "number", "address")

    /** 0..3 items of {name, number, address?}; anything else throws [INVALID_FOUND]. */
    fun parseFound(value: Any?): List<Found> {
        require(value is JSONArray && value.length() <= 3) { INVALID_FOUND }
        return (0 until value.length()).map { i ->
            val item = value.opt(i)
            require(item is JSONObject && item.keys().asSequence().all { it in FOUND_KEYS }) { INVALID_FOUND }
            val name = (item.opt("name") as? String)?.trim()
            val number = (item.opt("number") as? String)?.trim()
            val address = item.opt("address").takeUnless { it == null || it == JSONObject.NULL }
            require(name != null && name.isNotEmpty() && name.length <= 80) { INVALID_FOUND }
            require(number != null && number.length <= 40 && NUMBER.matches(number) && digits(number).length >= 7) { INVALID_FOUND }
            require(address == null || (address is String && address.trim().length <= 120)) { INVALID_FOUND }
            Found(name, number, (address as String?)?.trim()?.takeIf { it.isNotEmpty() })
        }
    }

    /** Every reported number is on screen, else [NUMBER_NOT_ON_SCREEN]. An empty list (not found) passes. */
    fun verify(found: List<Found>, texts: List<String>) {
        require(found.all { onScreen(it.number, texts) }) { NUMBER_NOT_ON_SCREEN }
    }

    fun toJson(found: List<Found>): JSONArray = JSONArray().apply {
        found.forEach { f -> put(JSONObject().put("name", f.name).put("number", f.number).apply { if (f.address != null) put("address", f.address) }) }
    }

    /**
     * Texts of an observation, one per element field or tree field. Main tier: element name and content description,
     * plus each text field of the tree lines (class, resource id and bounds skipped). Editable fields are skipped: typed
     * text is not evidence.
     */
    fun observationTexts(observation: JSONObject): List<String> {
        val texts = mutableListOf<String>()
        observation.optJSONArray("elements")?.let { a ->
            for (i in 0 until a.length()) {
                val e = a.optJSONObject(i) ?: continue
                if (e.optBoolean("editable") || e.optBoolean("secret") || editableClass(e.optString("class"))) continue
                texts += e.optString("name")
                texts += e.optString("content_description")
            }
        }
        observation.optString("tree").lineSequence().forEach { line ->
            val fields = line.split('|')
            if (fields.size > 3 && !editableClass(fields[0])) texts += fields.drop(3)
        }
        return texts.filter { it.isNotBlank() }
    }

    /** Virtual tier: own names only. A container named by its descendants joins several elements' texts. */
    fun snapshotTexts(snapshot: PhoneSnapshot): List<String> =
        snapshot.elements.filter { !it.aggregated && !it.editable && !it.secret }.map { it.name }.filter { it.isNotBlank() }

    private fun editableClass(name: String) = name.endsWith("EditText") || name.endsWith("AutoCompleteTextView")

    private val ALLOWED = setOf("tap", "scroll", "swipe", "back", "type", "submit", "open_app", "hand_to_user")

    fun allowsAction(type: String): Boolean = type in ALLOWED

    private val FULL_NUMBER = Regex("""[0-9][0-9 ()+\-]*[0-9]""")
    private val CALL_WORDS = listOf("呼叫", "拨打", "拨号", "立即拨打", "打电话给")
    private val CALL_ENGLISH = Regex("""\b(call|calling|dial|dialing|dialer)\b""", RegexOption.IGNORE_CASE)
    private val EFFECT_WORDS = listOf("登录", "注册", "授权", "同意并", "下单", "支付", "付款", "购买", "立即预订", "预订", "订座", "提交", "收藏", "关注", "评论", "点评",
        "写评价", "发送", "分享", "领券", "抢购")
    private val EFFECT_ENGLISH = Regex("""\b(order|pay|buy|book|submit|send|share|follow|like)\b""", RegexOption.IGNORE_CASE)

    /**
     * Refusal code for tapping an element with [label] (name and content description), or null. A plain "电话"/"Phone"
     * button is allowed so the number can be revealed; a label carrying a full number or a call verb would dial.
     */
    fun tapRefusal(label: String): String? = when {
        FULL_NUMBER.findAll(label).any { digits(it.value).length >= 7 } -> WOULD_PLACE_CALL
        CALL_WORDS.any { it in label } || CALL_ENGLISH.containsMatchIn(label) -> WOULD_PLACE_CALL
        EFFECT_WORDS.any { it in label } || EFFECT_ENGLISH.containsMatchIn(label) -> READ_ONLY_TASK
        else -> null
    }

    private val DIALERS = setOf("com.android.incallui", "com.android.server.telecom", "com.android.dialer",
        "com.google.android.dialer", "com.android.contacts", "com.android.phone")

    fun isDialer(packageName: String, defaultDialer: String?): Boolean = packageName == defaultDialer || packageName in DIALERS
}

/** Net for lookups: a carrier call the run did not expect. The real one sits next to CallLine; JVM tests fake it. */
fun interface CallGuard {
    /** Disconnects a live outgoing call NearSide did not place; true when one was found. */
    fun blockUnexpected(): Boolean

    companion object {
        val NONE = CallGuard { false }
    }
}
