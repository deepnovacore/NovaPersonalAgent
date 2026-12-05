package com.nova.nova_mobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/**
 * The home-screen widgets, matching iOS's NovaWidgets: the app writes a
 * snapshot of the user's todos and today's brief; the widgets pick what
 * belongs to today themselves, so a new day shows without the app.
 */
object NovaWidgetBridge {
    private const val CHANNEL = "nova/widget/v1"
    private const val EXTRA_ROUTE = "com.nova.widget.ROUTE"
    private val routes = setOf("timeline", "chat", "voice")

    /** A tap not yet taken by Dart. */
    @Volatile var pendingRoute: String? = null
    private var channel: MethodChannel? = null

    private const val EXTRA_TOKEN = "com.nova.widget.TOKEN"

    fun folder(context: Context) = File(context.filesDir, "widgets").apply { mkdirs() }

    /**
     * A per-install secret the widgets put in their taps. MainActivity is
     * exported, so any app can send it a route; only a tap carrying this may
     * start a voice call.
     */
    @Volatile private var token: String? = null
    private fun token(context: Context): String = token ?: synchronized(this) {
        token ?: run {
            val file = File(folder(context), "link-token")
            val saved = runCatching { file.readText() }.getOrNull()?.takeIf { it.length >= 32 }
            saved ?: java.security.SecureRandom().let { random ->
                val bytes = ByteArray(24).also(random::nextBytes)
                android.util.Base64.encodeToString(bytes, android.util.Base64.URL_SAFE or android.util.Base64.NO_WRAP)
                    .also { runCatching { write(file, it.toByteArray()) } }
            }
        }.also { token = it }
    }

    /** Replaces [file] whole, so a widget never reads half a write. */
    private fun write(file: File, bytes: ByteArray) {
        val partial = File(file.parentFile, file.name + ".partial")
        partial.writeBytes(bytes)
        if (!partial.renameTo(file)) { file.writeBytes(bytes); partial.delete() }
    }

    fun install(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "update" -> runCatching {
                        (call.arguments as? String)?.let { write(File(folder(app), "snapshot.json"), it.toByteArray()) }
                        refreshAll(app)
                    }.fold({ result.success(null) }, { result.error("write_failed", it.message, null) })
                    "avatar" -> runCatching {
                        val file = File(folder(app), "avatar.png")
                        val png = call.arguments as? ByteArray
                        if (png != null) write(file, png) else file.delete()
                        refreshAll(app)
                    }.fold({ result.success(null) }, { result.error("write_failed", it.message, null) })
                    "takeRoute" -> { result.success(pendingRoute); pendingRoute = null }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** Keeps a widget tap from [intent] for Dart; true when it was one. */
    fun opened(context: Context, intent: Intent?): Boolean {
        var route = intent?.getStringExtra(EXTRA_ROUTE)?.takeIf { it in routes } ?: return false
        // Without the widgets' token the intent may come from any app: it
        // opens the chat instead of turning the microphone on.
        if (route == "voice" && intent.getStringExtra(EXTRA_TOKEN) != token(context)) route = "chat"
        intent.removeExtra(EXTRA_ROUTE)
        intent.removeExtra(EXTRA_TOKEN)
        pendingRoute = route
        channel?.invokeMethod("route", null)
        return true
    }

    fun tap(context: Context, route: String): PendingIntent {
        val intent = Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EXTRA_ROUTE, route)
            .putExtra(EXTRA_TOKEN, token(context))
        return PendingIntent.getActivity(context, routes.indexOf(route) + 7100, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun refreshAll(context: Context) {
        val manager = AppWidgetManager.getInstance(context)
        for (provider in listOf(NovaTodayWidget::class.java, NovaAskWidget::class.java)) {
            val ids = manager.getAppWidgetIds(ComponentName(context, provider))
            if (ids.isEmpty()) continue
            context.sendBroadcast(Intent(context, provider)
                .setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids))
        }
    }
}

internal data class WidgetTodo(val id: String, val title: String, val due: String?)
internal data class WidgetBrief(val title: String, val detail: String?, val kind: String, val day: String)

/** The snapshot as of one moment: what is today's. */
internal class WidgetState(context: Context, val now: Date = Date()) {
    private val json = runCatching { JSONObject(File(NovaWidgetBridge.folder(context), "snapshot.json").readText()) }
        .getOrDefault(JSONObject())
    val zh = json.optString("lang").ifEmpty { if (Locale.getDefault().language == "zh") "zh" else "en" } == "zh"
    val assistant = json.optString("assistant").ifEmpty { "Nova" }
    val today = day(now)
    val todos = json.optJSONArray("todos").let { array ->
        (0 until (array?.length() ?: 0)).mapNotNull { i ->
            array!!.optJSONObject(i)?.let { WidgetTodo(it.optString("id"), it.optString("title"), it.optString("due").ifEmpty { null }) }
        }
    }
    val opening: String? = json.optJSONObject("opening")?.takeIf { it.optString("day") == today }?.optString("text")?.ifEmpty { null }
    val briefs = json.optJSONArray("briefs").let { array ->
        (0 until (array?.length() ?: 0)).mapNotNull { i ->
            array!!.optJSONObject(i)?.let {
                WidgetBrief(it.optString("title"), it.optString("detail").ifEmpty { null }, it.optString("kind"), it.optString("day"))
            }
        }.filter { it.day == today }
    }
    val dueNow get() = todos.filter { (it.due ?: "9999") <= today }
    val next get() = todos.firstOrNull()
    val moreToday get() = next?.let { n -> dueNow.count { it != n } } ?: 0
    val avatar: Bitmap? = File(NovaWidgetBridge.folder(context), "avatar.png").takeIf { it.exists() }
        ?.let { BitmapFactory.decodeFile(it.path) }?.let(::circle)

    fun t(zh: String, en: String) = if (this.zh) zh else en
    val locale: Locale get() = if (zh) Locale.CHINA else Locale.US
    fun date() = SimpleDateFormat(if (zh) "M月d日 EEE" else "EEE, MMM d", locale).format(now)
    fun ask() = t("问 $assistant", "Ask $assistant")
    fun tellPlans() = t("跟 $assistant 说说计划 ›", "Tell $assistant your plans ›")
    fun tellToday() = t("跟 $assistant 说说今天的计划", "Tell $assistant about today")
    val free get() = t("今天没有安排，难得轻松", "A free day today")
    fun more(n: Int) = t("还有 $n 件安排", "$n more today")
    fun summary(): String? = listOfNotNull(
        dueNow.size.takeIf { it > 0 }?.let { t("$it 个安排", "$it ${if (it == 1) "plan" else "plans"}") },
        briefs.size.takeIf { it > 0 }?.let { t("$it 条晨间简报", "$it ${if (it == 1) "brief" else "briefs"}") },
    ).joinToString(" · ").ifEmpty { null }

    /** How a due day reads beside a todo, and whether it is pressing. */
    fun due(due: String?): Pair<String, Boolean>? {
        val day = due?.let { runCatching { SimpleDateFormat("yyyy-MM-dd", Locale.US).parse(it) }.getOrNull() } ?: return null
        val days = Math.round((day.time - startOfDay(now).time) / 86_400_000.0).toInt()
        return when {
            days < 0 -> t("已逾期", "Overdue") to true
            days == 0 -> t("今天", "Today") to true
            days == 1 -> t("明天", "Tomorrow") to false
            days <= 6 -> SimpleDateFormat("EEE", locale).format(day) to false
            else -> SimpleDateFormat(if (zh) "M/d" else "MMM d", locale).format(day) to false
        }
    }

    fun nextLabel(due: String?): Pair<String, Boolean> {
        val label = due(due) ?: return t("待办", "To-do") to false
        return if (label.first == t("今天", "Today")) t("今天截止", "Due today") to true else label
    }

    companion object {
        fun day(date: Date): String = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(date)
        fun startOfDay(date: Date): Date = Calendar.getInstance().apply {
            time = date; set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
        }.time

        fun circle(source: Bitmap): Bitmap {
            val size = minOf(source.width, source.height)
            val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(out)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG)
            canvas.drawCircle(size / 2f, size / 2f, size / 2f, paint)
            paint.xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC_IN)
            canvas.drawBitmap(source, ((size - source.width) / 2).toFloat(), ((size - source.height) / 2).toFloat(), paint)
            return out
        }
    }
}

private fun RemoteViews.show(id: Int, visible: Boolean) = setViewVisibility(id, if (visible) View.VISIBLE else View.GONE)

private fun RemoteViews.askPill(context: Context, text: String) {
    setTextViewText(R.id.ask_text, text)
    setOnClickPendingIntent(R.id.ask_pill, NovaWidgetBridge.tap(context, "chat"))
    setOnClickPendingIntent(R.id.mic, NovaWidgetBridge.tap(context, "voice"))
}

private val rowIds = listOf(
    arrayOf(R.id.row1, R.id.dot1, R.id.title1, R.id.due1, R.id.due_hot1, 0),
    arrayOf(R.id.row2, R.id.dot2, R.id.title2, R.id.due2, R.id.due_hot2, R.id.sep2),
    arrayOf(R.id.row3, R.id.dot3, R.id.title3, R.id.due3, R.id.due_hot3, R.id.sep3),
    arrayOf(R.id.row4, R.id.dot4, R.id.title4, R.id.due4, R.id.due_hot4, R.id.sep4),
    arrayOf(R.id.row5, R.id.dot5, R.id.title5, R.id.due5, R.id.due_hot5, R.id.sep5),
)

private fun RemoteViews.rows(state: WidgetState, todos: List<WidgetTodo>, slots: Int) {
    for ((index, ids) in rowIds.take(slots).withIndex()) {
        val row = ids[0]; val dot = ids[1]; val title = ids[2]; val due = ids[3]; val hot = ids[4]; val sep = ids[5]
        val todo = todos.getOrNull(index)
        show(row, todo != null)
        if (sep != 0) show(sep, todo != null)
        if (todo == null) continue
        val label = state.due(todo.due)
        setTextViewText(title, todo.title)
        setImageViewResource(dot, if (label?.second == true) R.drawable.nova_widget_dot_star else R.drawable.nova_widget_dot_accent)
        setTextViewText(due, label?.first ?: "")
        setTextViewText(hot, label?.first ?: "")
        show(due, label != null && !label.second)
        show(hot, label?.second == true)
    }
}

private fun header(views: RemoteViews, state: WidgetState) {
    views.setTextViewText(R.id.eyebrow, state.t("今天", "Today"))
    views.setTextViewText(R.id.date, state.date())
}

internal object WidgetViews {
    fun small(context: Context, state: WidgetState) = RemoteViews(context.packageName, R.layout.nova_widget_small).apply {
        header(this, state)
        setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, "timeline"))
        val next = state.next
        show(R.id.next_box, next != null)
        show(R.id.free, next == null)
        show(R.id.tell, next == null)
        show(R.id.more, next != null && state.moreToday > 0)
        if (next == null) {
            setTextViewText(R.id.free, state.free)
            setTextViewText(R.id.tell, state.tellPlans())
            setOnClickPendingIntent(R.id.tell, NovaWidgetBridge.tap(context, "chat"))
            return@apply
        }
        val (label, urgent) = state.nextLabel(next.due)
        setTextViewText(R.id.next_label, label)
        setTextViewText(R.id.next_label_hot, label)
        show(R.id.next_label, !urgent)
        show(R.id.next_label_hot, urgent)
        setImageViewResource(R.id.next_bar, if (urgent) R.drawable.nova_widget_bar_star else R.drawable.nova_widget_bar_accent)
        setTextViewText(R.id.next_title, next.title)
        setTextViewText(R.id.more, state.more(state.moreToday))
    }

    fun medium(context: Context, state: WidgetState): RemoteViews {
        if (state.todos.isEmpty()) return RemoteViews(context.packageName, R.layout.nova_widget_medium_empty).apply {
            header(this, state)
            setTextViewText(R.id.line, state.opening ?: state.free)
            setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, "timeline"))
            askPill(context, state.tellToday())
        }
        return RemoteViews(context.packageName, R.layout.nova_widget_medium).apply {
            header(this, state)
            val line = state.opening ?: state.summary()
            show(R.id.line, line != null)
            setTextViewText(R.id.line, line ?: "")
            setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, "timeline"))
            askPill(context, state.ask())
            rows(state, state.todos, 4)
        }
    }

    fun large(context: Context, state: WidgetState) = RemoteViews(context.packageName, R.layout.nova_widget_large).apply {
        header(this, state)
        setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, "timeline"))
        avatar(this, state, R.id.avatar)
        val summary = state.summary().takeIf { state.opening == null }
        show(R.id.summary, summary != null)
        setTextViewText(R.id.summary, summary ?: "")
        show(R.id.quote, state.opening != null)
        setTextViewText(R.id.quote_text, state.opening ?: "")
        val briefs = state.briefs.take(2)
        for ((i, ids) in listOf(
            listOf(R.id.brief1, R.id.brief_bg1, R.id.brief_ic1, R.id.brief_title1, R.id.brief_detail1),
            listOf(R.id.brief2, R.id.brief_bg2, R.id.brief_ic2, R.id.brief_title2, R.id.brief_detail2),
        ).withIndex()) {
            val brief = briefs.getOrNull(i)
            show(ids[0], brief != null)
            if (brief == null) continue
            val kind = brief.kind.takeIf { it in setOf("attention", "deadline", "progress") } ?: "insight"
            val (wash, icon) = when (kind) {
                "attention" -> R.drawable.nova_widget_wash_attention to R.drawable.nova_widget_ic_attention
                "deadline" -> R.drawable.nova_widget_wash_deadline to R.drawable.nova_widget_ic_deadline
                "progress" -> R.drawable.nova_widget_wash_progress to R.drawable.nova_widget_ic_progress
                else -> R.drawable.nova_widget_wash_insight to R.drawable.nova_widget_ic_insight
            }
            setImageViewResource(ids[1], wash)
            setImageViewResource(ids[2], icon)
            setTextViewText(ids[3], brief.title)
            show(ids[4], brief.detail != null)
            setTextViewText(ids[4], brief.detail ?: "")
        }
        val room = 6 - briefs.size * 2 - (if (state.opening == null) 0 else 1)
        val todos = state.todos.take(maxOf(2, room).coerceAtMost(5))
        show(R.id.section, todos.isNotEmpty())
        setTextViewText(R.id.section, state.t("我的安排", "My plans"))
        show(R.id.free, todos.isEmpty() && briefs.isEmpty())
        setTextViewText(R.id.free, state.free)
        rows(state, todos, 5)
        askPill(context, if (state.todos.isEmpty() && briefs.isEmpty()) state.tellToday() else state.ask())
    }

    fun ask(context: Context, state: WidgetState) = RemoteViews(context.packageName, R.layout.nova_widget_ask).apply {
        avatar(this, state, R.id.avatar)
        setTextViewText(R.id.line, state.opening ?: state.t("今天想做点什么？", "What's on your mind today?"))
        setTextViewText(R.id.ask_text, state.ask())
        setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, "chat"))
        setOnClickPendingIntent(R.id.mic, NovaWidgetBridge.tap(context, "voice"))
    }

    private fun avatar(views: RemoteViews, state: WidgetState, id: Int) {
        val bitmap = state.avatar
        if (bitmap != null) views.setImageViewBitmap(id, bitmap) else views.setImageViewResource(id, R.drawable.nova_widget_dot_voice)
    }

    /** The layout for a widget of [width] × [height] dp. */
    fun today(context: Context, state: WidgetState, width: Float, height: Float) = when {
        height >= 250 && width >= 250 -> large(context, state)
        width >= 250 -> medium(context, state)
        else -> small(context, state)
    }
}

/** "Today": small, medium or large by the size the launcher gives it. */
class NovaTodayWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) draw(context, manager, id)
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        draw(context, manager, id)
    }

    private fun draw(context: Context, manager: AppWidgetManager, id: Int) {
        val state = WidgetState(context)
        val views = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            RemoteViews(mapOf(
                SizeF(110f, 110f) to WidgetViews.small(context, state),
                SizeF(250f, 110f) to WidgetViews.medium(context, state),
                SizeF(250f, 250f) to WidgetViews.large(context, state),
            ))
        } else {
            val options = manager.getAppWidgetOptions(id)
            WidgetViews.today(context, state,
                options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).toFloat(),
                options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT).toFloat())
        }
        manager.updateAppWidget(id, views)
    }
}

/** "Ask Nova": the portrait and one tap into the chat. */
class NovaAskWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val views = WidgetViews.ask(context, WidgetState(context))
        for (id in ids) manager.updateAppWidget(id, views)
    }
}
