package com.nova.nova_mobile.phone.a11y

/**
 * Controls whose activation has an effect outside the screen or flips a state: sending, paying, confirming, following,
 * saving, liking. A second activation is never tried on these, by a tap guard or by a second click channel.
 */
object ConsequentialControl {
    private val WORDS = listOf(
        "发送", "发布", "发表", "支付", "付款", "转账", "下单", "购买", "提交", "确认", "确定", "关注", "收藏", "点赞", "赞", "订阅", "删除", "拨打", "呼叫",
        "send", "post", "publish", "pay", "buy", "purchase", "order", "submit", "confirm", "follow", "subscribe", "favorite", "favourite",
        "like", "save", "delete", "call",
    )
    private val ID_PARTS = listOf("send", "publish", "pay", "buy", "order", "submit", "confirm", "follow", "subscribe", "fav", "collect", "like", "praise", "delete", "call")
    /** A row or card can mention such a word in passing; a control's own label is short. */
    private const val LABEL_MAX = 10

    fun matches(name: String, resourceId: String?, checkable: Boolean): Boolean {
        if (checkable) return true
        val label = name.trim().lowercase()
        if (label.isNotEmpty() && label.length <= LABEL_MAX && WORDS.any { label.contains(it) }) return true
        val id = resourceId?.substringAfterLast('/') ?: return false
        // Whole words of the id only: snake_case and camelCase parts.
        val parts = id.replace(Regex("([a-z0-9])([A-Z])"), "$1_$2").lowercase().split(Regex("[^a-z0-9]+"))
        return ID_PARTS.any { it in parts }
    }
}

/** How long the tree and the frame may stay unchanged after an accessibility click before a touch is tried. */
const val CLICK_SILENCE_MS = 550L

/**
 * A tap on an element through two channels. First the accessibility click on its clickable ancestor ([click]; null when
 * there is none); a refused click falls through to [touch] at once, as nothing happened. An accepted click that leaves
 * the tree and the frame unchanged for [CLICK_SILENCE_MS] ([silentAfterClick]) was most likely ignored by the app
 * (custom views, WebView and map surfaces report click success without handling it): then one real [touch] inside the
 * element follows. Never for a [consequential] control, where a second activation could send, pay or toggle twice.
 * A second-channel touch that is refused or uncertain does not fail the tap: the click itself was dispatched.
 */
fun clickThenTouch(
    effects: EffectAdmission,
    click: (() -> Boolean)?,
    consequential: Boolean,
    silentAfterClick: () -> Boolean,
    touch: () -> Boolean,
): Boolean {
    if (click == null || !effects.admit(click)) return touch()
    if (consequential || !silentAfterClick()) return true
    try { touch() } catch (_: IllegalStateException) { }
    return true
}
