package com.nova.nova_mobile

import org.json.JSONObject

/**
 * An app that requires an account for the next step shows its sign-in page again every time it is dismissed. Closing
 * it is right once (many apps only suggest signing in); when it comes back the step cannot be done without the user.
 * The first arrival says so, the second tells the model to hand over, from the third on only handing over, waiting or
 * completing is accepted.
 * A read-only lookup never hands over: it ends with "not found, the app requires login" instead ([lookup]).
 * Judged from element names of a small page; the main tier's tree text is not judged.
 */
internal class LoginWall(private val lookup: Boolean = false) {
    private var arrivals = 0
    private var showing = false
    private var stays = 0

    /**
     * Counts an arrival on a sign-in page; returns a note for the model, or "". Staying on the page for [STAY_ROUNDS]
     * more reads counts as another arrival, so a model that neither dismisses nor hands over still reaches the user.
     */
    fun observe(observation: JSONObject): String {
        val now = isLoginPage(observation)
        if (now && !showing) { arrivals++; stays = 0 }
        else if (now && ++stays >= STAY_ROUNDS) { arrivals++; stays = 0 }
        showing = now
        return if (!showing) "" else if (lookup) (if (arrivals >= 2) LOOKUP_NOTE else LOOKUP_FIRST_NOTE) else if (arrivals >= 2) NOTE else FIRST_NOTE
    }

    /** Throws [CODE] for an action on a sign-in page that already came back twice; handing it to the user passes. */
    fun check(decision: ToolDecision) {
        if (!showing || arrivals < 3 || decision.kind != "action") return
        require(!lookup && decision.action?.optString("type") == "hand_to_user") { CODE }
    }

    companion object {
        const val CODE = "login_wall_needs_user"
        const val FIRST_NOTE = "This is a sign-in page and it will not go away by waiting. If the goal can go on without an account, dismiss it once (close, skip or back); if the goal needs the account, hand_to_user (wait on the main tier)."
        const val NOTE = "This sign-in page came back after it was dismissed: the app requires an account for this step. Do not dismiss it again or retry the same step. hand_to_user with that reason (wait on the main tier), or complete with what was achieved and that sign-in is required."
        const val LOOKUP_FIRST_NOTE = "This is a sign-in page and it will not go away by waiting. Press back once (or its close control); never sign in."
        const val LOOKUP_NOTE = "This sign-in page came back after it was dismissed: the app requires an account. Do not dismiss it again. Choose complete with found [] and say that the app requires login."
        const val LOOKUP_REPAIR = "The app keeps returning to its sign-in page. Only complete with found [] (saying the app requires login) is accepted now."
        const val REPAIR = "The app keeps returning to its sign-in page, so this step needs the user's account. Only hand_to_user (reason: sign-in required), wait or complete is accepted now."
        /** A sign-in page is small: a larger page that merely offers a login entry is not a wall. */
        private const val MAX_ELEMENTS = 24
        private const val STAY_ROUNDS = 3
        private val PHRASES = Regex(
            "一键登录|验证码登录|密码登录|手机号登录|其他登录方式|其他方式登录|请先登录|请登录|" +
                "log ?in to continue|sign ?in to continue|log ?in with|sign ?in with|continue with (google|apple|phone)",
            RegexOption.IGNORE_CASE,
        )

        fun isLoginPage(observation: JSONObject): Boolean {
            val elements = observation.optJSONArray("elements") ?: return false
            if (elements.length() == 0 || elements.length() > MAX_ELEMENTS) return false
            return (0 until elements.length()).any { PHRASES.containsMatchIn(elements.getJSONObject(it).optString("name")) }
        }
    }
}
