package com.nova.nova_mobile.calls

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.ContactsContract.PhoneLookup
import android.telecom.Call
import android.telecom.TelecomManager
import androidx.annotation.RequiresApi
import com.nova.nova_mobile.R
import com.nova.nova_mobile.phone.shell.HelperHub
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/** Whether Nova may offer to take a ringing call. Nova only ever asks; the owner decides. */
object AnswerPolicy {
    enum class Decision { IGNORE, ASK }

    private val SEPARATORS = setOf(' ', '-', '.', '(', ')')
    private val PLAIN = Regex("\\+?[0-9]{3,15}")
    private val BARE = Regex("[0-9]{3,15}")

    /** The number without separators, or null when it is not a plain number. */
    fun clean(number: String?): String? = number?.filterNot { it in SEPARATORS || it.isWhitespace() }?.takeIf(PLAIN::matches)

    /** Equal keys mean the same line: +86 / 0086 mainland numbers equal their bare form. Never a suffix match. */
    fun matchKey(number: String?): String? {
        val n = clean(number) ?: return null
        val bare = when {
            n.startsWith("+86") -> n.drop(3)
            n.startsWith("0086") -> n.drop(4)
            else -> return n
        }
        return bare.takeIf(BARE::matches)
    }

    fun decide(number: String?, inContacts: Boolean?, always: Set<String>, never: Set<String>, enabled: Boolean): Decision {
        if (!enabled) return Decision.IGNORE
        val key = matchKey(number) ?: return Decision.ASK
        if (never.any { matchKey(it) == key }) return Decision.IGNORE
        if (always.any { matchKey(it) == key }) return Decision.ASK
        return if (inContacts == true) Decision.IGNORE else Decision.ASK
    }
}

/** The owner's answering settings, readable without Dart. */
data class AnsweringConfig(
    val enabled: Boolean = false,
    val keepAlive: Boolean = false,
    val always: Set<String> = emptySet(),
    val never: Set<String> = emptySet(),
) {
    fun save(context: Context) {
        prefs(context).edit().putBoolean("enabled", enabled).putBoolean("keepAlive", keepAlive)
            .putStringSet("always", always).putStringSet("never", never).apply()
    }

    companion object {
        const val MAX_NUMBERS = 100
        private fun prefs(context: Context) = context.getSharedPreferences("nova_call_answering", Context.MODE_PRIVATE)

        fun load(context: Context): AnsweringConfig = prefs(context).run {
            AnsweringConfig(getBoolean("enabled", false), getBoolean("keepAlive", false),
                getStringSet("always", null).orEmpty().toSet(), getStringSet("never", null).orEmpty().toSet())
        }

        /** Valid numbers only, one per line, at most [MAX_NUMBERS]. */
        fun numbers(raw: List<*>?): Set<String> = raw.orEmpty().filterIsInstance<String>()
            .mapNotNull { n -> AnswerPolicy.clean(n)?.takeIf { AnswerPolicy.matchKey(it) != null } }
            .distinctBy { AnswerPolicy.matchKey(it) }.take(MAX_NUMBERS).toCollection(LinkedHashSet())
    }
}

/**
 * The one open offer to take a ringing call. Its call is only handed out by [take], and only after
 * [accept] (the owner's tap) and within [acceptMs] of it: there is no other way to reach the call.
 */
internal class OfferBook<C : Any>(private val acceptMs: Long = ACCEPT_MS) {
    data class Gone(val id: String, val accepted: Boolean)
    private class Offer<C>(val id: String, val call: C) { var acceptedAt: Long? = null }
    private var open: Offer<C>? = null

    /** Opens a new offer; returns the one it replaced, if any. */
    @Synchronized fun open(id: String, call: C): Gone? = close().also { open = Offer(id, call) }

    @Synchronized fun accept(id: String, now: Long): Boolean {
        val offer = open?.takeIf { it.id == id && it.acceptedAt == null } ?: return false
        offer.acceptedAt = now
        return true
    }

    /** Accepted, not yet taken and not expired. */
    @Synchronized fun answerable(id: String, now: Long): Boolean =
        open?.takeIf { it.id == id }?.acceptedAt?.let { now - it < acceptMs } == true

    /** Hands the call over exactly once; the offer ends without being reported as gone. */
    @Synchronized fun take(id: String, now: Long): C? {
        if (!answerable(id, now)) return null
        return open!!.call.also { open = null }
    }

    @Synchronized fun decline(id: String): Gone? = if (open?.id == id) close() else null

    /** Ends the offer once its call stops ringing alone or its acceptance expires. */
    @Synchronized fun sweep(now: Long, ringing: (C) -> Boolean): Gone? {
        val offer = open ?: return null
        val expired = offer.acceptedAt?.let { now - it >= acceptMs } == true
        return if (expired || !ringing(offer.call)) close() else null
    }

    @Synchronized fun close(): Gone? = open?.let { Gone(it.id, it.acceptedAt != null) }.also { open = null }

    companion object { const val ACCEPT_MS = 10_000L }
}

/** Offers to take a ringing call, fed by [NovaInCallService]. Never answers anything itself. */
@RequiresApi(Build.VERSION_CODES.S)
object CallAnswering {
    private val offers = OfferBook<Call>()
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val resultIds = AtomicInteger(4500)
    @Volatile private var app: Context? = null

    private const val ASK_ID = 4418
    private const val ASK_CHANNEL = "nova_call_offer"
    private const val RESULT_CHANNEL = "nova_call_results"
    internal const val ACCEPT = "nova.calls.offer.ACCEPT"
    internal const val DECLINE = "nova.calls.offer.DECLINE"
    internal const val EXTRA_OFFER = "offer_id"

    /** A call Telecom just reported, on the main thread. */
    internal fun added(context: Context, call: Call) {
        val ctx = context.applicationContext.also { app = it }
        if (call.details.callDirection != Call.Details.DIRECTION_INCOMING || !eligible(ctx, call)) return
        val number = numberOf(call)
        worker.execute {
            val config = AnsweringConfig.load(ctx)
            if (!config.enabled || !CallAccess.granted(ctx) || CallAccess.audio(HelperHub.of(ctx).shell.value) == null) return@execute
            val decision = AnswerPolicy.decide(number, inContacts(ctx, number), config.always, config.never, config.enabled)
            if (decision == AnswerPolicy.Decision.ASK) main.post { if (eligible(ctx, call)) ask(ctx, call) }
        }
    }

    private fun eligible(ctx: Context, call: Call) = CallAccess.supported(ctx) && CallLine.ringingAlone(call) &&
        CallRuns.current == null && CallRuns.listener != null

    private fun ask(ctx: Context, call: Call) {
        val id = UUID.randomUUID().toString()
        offers.open(id, call)?.let(::gone)
        notifyAsk(ctx, id, accepted = false)
    }

    /** Any change on the line: an offer whose call no longer rings alone is over. */
    internal fun changed() { offers.sweep(SystemClock.elapsedRealtime(), CallLine::ringingAlone)?.let(::gone) }

    /** The owner tapped "Let Nova answer". The only way an offer becomes answerable. */
    internal fun accept(context: Context, id: String) {
        changed()
        val ctx = context.applicationContext
        if (!offers.accept(id, SystemClock.elapsedRealtime())) return
        notifyAsk(ctx, id, accepted = true)
        CallRuns.emit(mapOf("type" to "incoming_offer", "offerId" to id))
        main.postDelayed(::changed, OfferBook.ACCEPT_MS)
    }

    fun decline(id: String) { offers.decline(id)?.let(::gone) }
    fun withdraw() { offers.close()?.let(::gone) }

    internal fun answerable(id: String): Boolean { changed(); return offers.answerable(id, SystemClock.elapsedRealtime()) }

    /** The ringing call of an accepted offer, handed out once. */
    internal fun take(id: String): Call? = offers.take(id, SystemClock.elapsedRealtime())?.also { cancelAsk() }

    private fun gone(offer: OfferBook.Gone) {
        cancelAsk()
        if (offer.accepted) CallRuns.emit(mapOf("type" to "offer_gone", "offerId" to offer.id))
    }

    private fun cancelAsk() { app?.getSystemService(NotificationManager::class.java)?.cancel(ASK_ID) }

    private fun numberOf(call: Call): String? = call.details.takeIf { it.handlePresentation == TelecomManager.PRESENTATION_ALLOWED }
        ?.handle?.schemeSpecificPart?.takeIf { it.isNotBlank() }

    /** Whether the number is a saved contact; null without permission or on any error. Reads row ids only. */
    private fun inContacts(ctx: Context, number: String?): Boolean? {
        if (number == null || !contactsPermission(ctx)) return null
        return runCatching {
            ctx.contentResolver.query(Uri.withAppendedPath(PhoneLookup.CONTENT_FILTER_URI, Uri.encode(number)),
                arrayOf(PhoneLookup._ID), null, null, null)?.use { it.count > 0 }
        }.getOrNull()
    }

    fun contactsPermission(ctx: Context) = ctx.checkSelfPermission(Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED

    private fun notifyAsk(ctx: Context, id: String, accepted: Boolean) {
        val manager = ctx.getSystemService(NotificationManager::class.java)
        // Heads-up over the dialer, silent: the phone is already ringing.
        manager.createNotificationChannel(NotificationChannel(ASK_CHANNEL, ctx.getString(R.string.answer_ask_channel), NotificationManager.IMPORTANCE_HIGH)
            .apply { setSound(null, null); enableVibration(false) })
        fun action(action: String, label: Int, code: Int) = Notification.Action.Builder(null, ctx.getString(label),
            PendingIntent.getBroadcast(ctx, code, Intent(ctx, CallOfferActions::class.java).setAction(action).putExtra(EXTRA_OFFER, id),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)).build()
        val builder = Notification.Builder(ctx, ASK_CHANNEL).setSmallIcon(android.R.drawable.sym_call_incoming)
            .setVisibility(Notification.VISIBILITY_PUBLIC).setOnlyAlertOnce(true)
        if (accepted) builder.setContentTitle(ctx.getString(R.string.answer_ask_answering)).setOngoing(true)
        else builder.setContentTitle(ctx.getString(R.string.answer_ask_title)).setContentText(ctx.getString(R.string.answer_ask_text))
            .addAction(action(ACCEPT, R.string.answer_ask_accept, 11)).addAction(action(DECLINE, R.string.answer_ask_decline, 12))
        runCatching { manager.notify(ASK_ID, builder.build()) }
    }

    /** A finished call's outcome for the owner; the text may hold a number, so it is never logged. */
    fun notifyResult(context: Context, title: String, text: String) {
        val ctx = context.applicationContext
        val manager = ctx.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(RESULT_CHANNEL, ctx.getString(R.string.answer_results_channel), NotificationManager.IMPORTANCE_DEFAULT))
        val open = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
            ?.let { PendingIntent.getActivity(ctx, 13, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE) }
        val notification = Notification.Builder(ctx, RESULT_CHANNEL).setSmallIcon(android.R.drawable.sym_action_call)
            .setContentTitle(title).setContentText(text).setStyle(Notification.BigTextStyle().bigText(text))
            .setAutoCancel(true).setContentIntent(open).build()
        runCatching { manager.notify(resultIds.incrementAndGet(), notification) }
    }
}

/** The ask notification's two buttons. Not exported: only Nova's own pending intents reach it. */
class CallOfferActions : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        val id = intent.getStringExtra(CallAnswering.EXTRA_OFFER) ?: return
        when (intent.action) {
            CallAnswering.ACCEPT -> CallAnswering.accept(context, id)
            CallAnswering.DECLINE -> CallAnswering.decline(id)
        }
    }
}
