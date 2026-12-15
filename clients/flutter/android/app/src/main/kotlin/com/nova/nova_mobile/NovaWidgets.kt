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
    /** The Space the tapped widget shows, so the tap opens that one. */
    private const val EXTRA_SPACE = "com.nova.widget.SPACE"
    private val routes = setOf("timeline", "chat", "voice", "news")

    /** A tap not yet taken by Dart: its route, and the Space it came from. */
    @Volatile var pendingRoute: Map<String, String>? = null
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
                        // Each Space keeps its own snapshot; `current` says which is
                        // open. An update without a Space means none is open.
                        val json = call.arguments as? String
                        val space = json?.let { runCatching { JSONObject(it).optString("space") }.getOrNull() }
                        if (json != null && space != null && validSpace(space)) {
                            write(File(folder(app), "snapshot-$space.json"), json.toByteArray())
                            write(File(folder(app), "current"), space.toByteArray())
                        } else {
                            File(folder(app), "current").delete()
                        }
                        refreshAll(app)
                    }.fold({ result.success(null) }, { result.error("write_failed", it.message, null) })
                    "avatar" -> runCatching {
                        val space = call.argument<String>("space")
                        if (space != null && validSpace(space)) {
                            val file = File(folder(app), "avatar-$space.png")
                            val png = call.argument<ByteArray>("png")
                            if (png != null) write(file, png) else file.delete()
                            refreshAll(app)
                        }
                    }.fold({ result.success(null) }, { result.error("write_failed", it.message, null) })
                    "spaces" -> runCatching {
                        (call.arguments as? String)?.let { setSpaces(app, it) }
                        refreshAll(app)
                    }.fold({ result.success(null) }, { result.error("write_failed", it.message, null) })
                    "takeRoute" -> { result.success(pendingRoute); pendingRoute = null }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** A Space id is a file-name part: letters, digits, `_` and `-` only. */
    fun validSpace(id: String) = Regex("^[A-Za-z0-9_-]{1,200}$").matches(id)

    /** The Spaces a widget may be pinned to, as (id, name). */
    fun spaces(context: Context): List<Pair<String, String>> = runCatching {
        val array = org.json.JSONArray(File(folder(context), "spaces.json").readText())
        (0 until array.length()).mapNotNull { i ->
            array.optJSONObject(i)?.let { it.optString("id") to it.optString("name") }
        }.filter { validSpace(it.first) }
    }.getOrDefault(emptyList())

    /** Keeps the list, and drops what the widgets hold of a Space no longer on it. */
    private fun setSpaces(context: Context, json: String) {
        val folder = folder(context)
        write(File(folder, "spaces.json"), json.toByteArray())
        val ids = spaces(context).map { it.first }.toSet()
        folder.listFiles()?.forEach { file ->
            val id = Regex("^(?:snapshot|avatar)-(.+)\\.(?:json|png)$").matchEntire(file.name)?.groupValues?.get(1)
            if (id != null && id !in ids) file.delete()
        }
        val current = File(folder, "current")
        if (runCatching { current.readText() }.getOrNull() !in ids) current.delete()
    }

    /** The Space a widget shows: the one it is pinned to while it has a snapshot, else the open one. */
    fun resolve(context: Context, pinned: String?): String? {
        val folder = folder(context)
        if (pinned != null && validSpace(pinned) && File(folder, "snapshot-$pinned.json").exists()) return pinned
        return runCatching { File(folder, "current").readText() }.getOrNull()?.takeIf { validSpace(it) }
    }

    /** Keeps a widget tap from [intent] for Dart; true when it was one. */
    fun opened(context: Context, intent: Intent?): Boolean {
        var route = intent?.getStringExtra(EXTRA_ROUTE)?.takeIf { it in routes } ?: return false
        // Without the widgets' token the intent may come from any app: it
        // opens the chat instead of turning the microphone on.
        if (route == "voice" && intent.getStringExtra(EXTRA_TOKEN) != token(context)) route = "chat"
        val space = intent.getStringExtra(EXTRA_SPACE)?.takeIf { validSpace(it) }
        intent.removeExtra(EXTRA_ROUTE)
        intent.removeExtra(EXTRA_TOKEN)
        intent.removeExtra(EXTRA_SPACE)
        pendingRoute = if (space != null) mapOf("route" to route, "space" to space) else mapOf("route" to route)
        channel?.invokeMethod("route", null)
        return true
    }

    /**
     * A tap to [route] in [space], the Space the widget shows. Each (Space,
     * route) gets its own PendingIntent: FLAG_UPDATE_CURRENT would otherwise
     * give every widget the extras of the one drawn last.
     */
    fun tap(context: Context, route: String, space: String?): PendingIntent {
        val pinned = space?.takeIf { validSpace(it) }
        val intent = Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EXTRA_ROUTE, route)
            .putExtra(EXTRA_TOKEN, token(context))
        if (pinned != null) intent.putExtra(EXTRA_SPACE, pinned)
        // Extras do not tell PendingIntents apart; the identifier does, so two
        // Spaces never share one even if their request codes collide.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) intent.identifier = "$route/${pinned ?: ""}"
        return PendingIntent.getActivity(context, "$route/${pinned ?: ""}".hashCode(), intent,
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

internal data class WidgetTodo(val id: String, val title: String, val due: String?, val remind: Long? = null, val note: String? = null)
internal data class WidgetBrief(val title: String, val detail: String?, val kind: String, val day: String)
internal data class WidgetGoal(val title: String, val done: Int, val total: Int, val next: String?)
internal data class WidgetNews(val title: String, val source: String?, val at: Long?)

/** What a widget shows when today has nothing, the first there is: the latest day's briefs, the next scheduled task, goals, then the news. */
internal sealed class WidgetFallback {
    data class Past(val day: String, val briefs: List<WidgetBrief>) : WidgetFallback()
    data class Schedule(val title: String, val at: Long) : WidgetFallback()
    data class Goals(val goals: List<WidgetGoal>) : WidgetFallback()
    data class News(val items: List<WidgetNews>) : WidgetFallback()
}

/** What the Days widget shows. Auto briefs first in the morning, to-dos first the rest of the day. */
internal enum class WidgetContent { AUTO, TODOS, BRIEFS }

/** One widget's settings; the defaults are how the widgets always looked. */
internal data class WidgetSettings(
    val content: WidgetContent = WidgetContent.AUTO,
    /** The Space it is pinned to; null follows the open one. */
    val space: String? = null,
    /** Background opacity, 0–100. */
    val alpha: Int = 100,
) {
    companion object {
        private fun prefs(context: Context) = context.getSharedPreferences("nova_widget_settings", Context.MODE_PRIVATE)

        fun load(context: Context, id: Int): WidgetSettings {
            val p = prefs(context)
            return WidgetSettings(
                runCatching { WidgetContent.valueOf(p.getString("$id.content", "AUTO")!!) }.getOrDefault(WidgetContent.AUTO),
                p.getString("$id.space", null)?.takeIf { it.isNotEmpty() },
                p.getInt("$id.alpha", 100).coerceIn(0, 100),
            )
        }

        fun save(context: Context, id: Int, settings: WidgetSettings) {
            prefs(context).edit()
                .putString("$id.content", settings.content.name)
                .putString("$id.space", settings.space ?: "")
                .putInt("$id.alpha", settings.alpha)
                .apply()
        }

        fun forget(context: Context, ids: IntArray) {
            val edit = prefs(context).edit()
            for (id in ids) edit.remove("$id.content").remove("$id.space").remove("$id.alpha")
            edit.apply()
        }
    }
}

/** The snapshot as of one moment: what is today's. */
internal class WidgetState(context: Context, val settings: WidgetSettings = WidgetSettings(), val now: Date = Date()) {
    /** The Space this widget shows; its taps open that one. */
    val space = NovaWidgetBridge.resolve(context, settings.space)
    // No Space yet (nothing written): an empty snapshot, not a file named after null.
    private val json = space?.let { runCatching { JSONObject(File(NovaWidgetBridge.folder(context), "snapshot-$it.json").readText()) }.getOrNull() }
        ?: JSONObject()
    val content = settings.content
    val zh = json.optString("lang").ifEmpty { if (Locale.getDefault().language == "zh") "zh" else "en" } == "zh"
    // The app writes the name as the interface reads it; with none yet, the default persona.
    val assistant = json.optString("assistant").let { if (it.isEmpty() || it == "NearSide") (if (zh) "诺诺" else "Nova") else it }
    val today = day(now)
    val todos = json.optJSONArray("todos").let { array ->
        (0 until (array?.length() ?: 0)).mapNotNull { i ->
            array!!.optJSONObject(i)?.let {
                WidgetTodo(it.optString("id"), it.optString("title"), it.optString("due").ifEmpty { null },
                    if (it.has("remind")) it.optLong("remind") else null)
            }
        }
    }
    val opening: String? = json.optJSONObject("opening")?.takeIf { it.optString("day") == today }?.optString("text")?.ifEmpty { null }
    private val allBriefs = json.optJSONArray("briefs").let { array ->
        (0 until (array?.length() ?: 0)).mapNotNull { i ->
            array!!.optJSONObject(i)?.let {
                WidgetBrief(it.optString("title"), it.optString("detail").ifEmpty { null }, it.optString("kind"), it.optString("day"))
            }
        }
    }
    val briefs = allBriefs.filter { it.day == today }

    /** What stands in for an empty widget; null when there is nothing at all. */
    val fallback: WidgetFallback? by lazy {
        allBriefs.map { it.day }.filter { it < today }.maxOrNull()?.let { day ->
            return@lazy WidgetFallback.Past(day, allBriefs.filter { it.day == day })
        }
        // The next scheduled tasks, soonest first: the first still ahead.
        json.optJSONArray("schedules")?.let { array ->
            for (i in 0 until array.length()) {
                val s = array.optJSONObject(i) ?: continue
                val at = s.optLong("at")
                if (s.optString("title").isNotEmpty() && at > now.time) return@lazy WidgetFallback.Schedule(s.optString("title"), at)
            }
        }
        val goals = json.optJSONArray("goals").let { array ->
            (0 until (array?.length() ?: 0)).mapNotNull { i ->
                array!!.optJSONObject(i)?.let { WidgetGoal(it.optString("title"), it.optInt("done"), it.optInt("total"), it.optString("next").ifEmpty { null }) }
            }
        }
        if (goals.isNotEmpty()) return@lazy WidgetFallback.Goals(goals)
        val news = json.optJSONArray("news").let { array ->
            (0 until (array?.length() ?: 0)).mapNotNull { i ->
                array!!.optJSONObject(i)?.let { WidgetNews(it.optString("title"), it.optString("source").ifEmpty { null }, if (it.has("at")) it.optLong("at") else null) }
            }
        }
        if (news.isNotEmpty()) WidgetFallback.News(news) else null
    }

    /** Where a tap on the fallback goes. */
    val fallbackRoute get() = if (fallback is WidgetFallback.News) "news" else "timeline"

    /** What the fallback is, as the label over it. */
    fun fallbackLabel(f: WidgetFallback) = when (f) {
        is WidgetFallback.Past -> t("最近简报 · ${dayLabel(f.day)}", "Latest briefs · ${dayLabel(f.day)}")
        is WidgetFallback.Schedule -> t("接下来", "Up next")
        is WidgetFallback.Goals -> t("目标", "Goals")
        is WidgetFallback.News -> t("资讯", "News")
    }

    /** The line under the date beside a fallback: what today lacks. */
    fun fallbackLine(f: WidgetFallback) = when {
        content == WidgetContent.TODOS -> t("待办都完成了", "All done")
        f is WidgetFallback.Past -> t("今天还没有简报", "No briefs yet today")
        else -> t("今天没有待办", "No to-dos today")
    }

    /** The fallback as rows: a title and, where it has one, a note on the right. */
    fun fallbackRows(f: WidgetFallback): List<WidgetTodo> = when (f) {
        is WidgetFallback.Past -> f.briefs.map { WidgetTodo("", it.title, null) }
        is WidgetFallback.Schedule -> listOf(WidgetTodo("", f.title, null, note = whenLabel(f.at)))
        is WidgetFallback.Goals -> f.goals.map { g ->
            val title = g.next?.let { t("${g.title} · 下一步：$it", "${g.title} · Next: $it") } ?: g.title
            WidgetTodo("", title, null, note = g.total.takeIf { it > 0 }?.let { "${g.done} / $it" })
        }
        is WidgetFallback.News -> f.items.map { WidgetTodo("", it.title, null, note = it.source) }
    }

    /** An earlier day as a label: yesterday, else its date. */
    fun dayLabel(day: String): String {
        val date = runCatching { SimpleDateFormat("yyyy-MM-dd", Locale.US).parse(day) }.getOrNull() ?: return day
        val days = Math.round((startOfDay(now).time - date.time) / 86_400_000.0).toInt()
        return if (days == 1) t("昨天", "Yesterday") else SimpleDateFormat(if (zh) "M月d日" else "MMM d", locale).format(date)
    }

    /** A moment as "今天 15:00", "明天 8:00" or "12月20日 8:00". */
    fun whenLabel(at: Long): String {
        val date = Date(at)
        val days = Math.round((startOfDay(date).time - startOfDay(now).time) / 86_400_000.0).toInt()
        val clock = SimpleDateFormat("H:mm", locale).format(date)
        return when (days) {
            0 -> t("今天 $clock", "Today $clock")
            1 -> t("明天 $clock", "Tomorrow $clock")
            else -> SimpleDateFormat(if (zh) "M月d日" else "MMM d", locale).format(date) + " " + clock
        }
    }

    /** A reminder's time beside its todo: the clock, today and still ahead. */
    fun remind(at: Long?): String? {
        if (at == null || at <= now.time || day(Date(at)) != today) return null
        return "🔔 " + SimpleDateFormat("H:mm", locale).format(Date(at))
    }
    val dueNow get() = todos.filter { (it.due ?: "9999") <= today }
    val next get() = todos.firstOrNull()
    val moreToday get() = next?.let { n -> dueNow.count { it != n } } ?: 0
    val avatar: Bitmap? = space?.let { File(NovaWidgetBridge.folder(context), "avatar-$it.png") }?.takeIf { it.exists() }
        ?.let { BitmapFactory.decodeFile(it.path) }?.let(::circle)

    /**
     * What leads: auto turns to the briefs in the morning, when there are any, and to the to-dos after;
     * with no to-dos, to today's briefs or opening whenever there are, before any fallback.
     */
    val lead: WidgetContent get() = when (content) {
        WidgetContent.AUTO -> {
            val hour = Calendar.getInstance().apply { time = now }.get(Calendar.HOUR_OF_DAY)
            when {
                hour in 5 until 11 && briefs.isNotEmpty() -> WidgetContent.BRIEFS
                todos.isNotEmpty() -> WidgetContent.TODOS
                opening != null || briefs.isNotEmpty() -> WidgetContent.BRIEFS
                else -> WidgetContent.TODOS
            }
        }
        else -> content
    }

    /** The small widget has room for one thing: the next to-do, or a brief when that is chosen or all there is today. */
    val smallShowsBriefs get() = content == WidgetContent.BRIEFS || content == WidgetContent.AUTO && next == null && lead == WidgetContent.BRIEFS

    /** What an empty widget says: with one kind chosen, that kind is what is missing. */
    val nothing: String get() = when (content) {
        WidgetContent.TODOS -> t("待办都完成了", "All done")
        WidgetContent.BRIEFS -> opening ?: t("今天还没有简报", "No briefs yet today")
        WidgetContent.AUTO -> opening ?: free
    }

    fun t(zh: String, en: String) = if (this.zh) zh else en
    val locale: Locale get() = if (zh) Locale.CHINA else Locale.US
    fun date() = SimpleDateFormat(if (zh) "M月d日 EEE" else "EEE, MMM d", locale).format(now)
    fun ask() = t("问 $assistant", "Ask $assistant")
    fun tellPlans() = t("跟 $assistant 说说计划 ›", "Tell $assistant your plans ›")
    fun tellToday() = t("跟 $assistant 说说今天的计划", "Tell $assistant about today")
    val free get() = t("今天没有安排，难得轻松", "A free day today")
    fun more(n: Int) = t("还有 $n 件安排", "$n more today")
    fun summary(): String? = listOfNotNull(
        dueNow.size.takeIf { it > 0 && content != WidgetContent.BRIEFS }?.let { t("$it 个安排", "$it ${if (it == 1) "plan" else "plans"}") },
        briefs.size.takeIf { it > 0 && content != WidgetContent.TODOS }?.let { t("$it 条晨间简报", "$it ${if (it == 1) "brief" else "briefs"}") },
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

private fun RemoteViews.askPill(context: Context, state: WidgetState, text: String) {
    setTextViewText(R.id.ask_text, text)
    setOnClickPendingIntent(R.id.ask_pill, NovaWidgetBridge.tap(context, "chat", state.space))
    setOnClickPendingIntent(R.id.mic, NovaWidgetBridge.tap(context, "voice", state.space))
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
        val bell = state.remind(todo.remind)
        val label = state.due(todo.due)?.let { (text, hot) -> (listOfNotNull(bell, text).joinToString(" ")) to hot }
            ?: (bell ?: todo.note)?.let { it to false }
        setTextViewText(title, todo.title)
        setImageViewResource(dot, if (label?.second == true) R.drawable.nova_widget_dot_star else R.drawable.nova_widget_dot_accent)
        setTextViewText(due, label?.first ?: "")
        setTextViewText(hot, label?.first ?: "")
        show(due, label != null && !label.second)
        show(hot, label?.second == true)
    }
}

/** The card's background, as opaque as the user set it. */
private fun RemoteViews.background(state: WidgetState) =
    setInt(R.id.bg, "setImageAlpha", state.settings.alpha * 255 / 100)

private fun header(views: RemoteViews, state: WidgetState) {
    views.background(state)
    views.setTextViewText(R.id.eyebrow, state.t("今天", "Today"))
    views.setTextViewText(R.id.date, state.date())
}

/** Briefs shown where to-dos go: a row each, no due day. */
private fun WidgetState.briefRows(): List<WidgetTodo> = briefs.map { WidgetTodo("", it.title, null) }

internal object WidgetViews {
    fun small(context: Context, state: WidgetState) = RemoteViews(context.packageName, R.layout.nova_widget_small).apply {
        header(this, state)
        setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, "timeline", state.space))
        if (state.smallShowsBriefs) {
            // The day's first brief, where the next to-do goes.
            val brief = state.briefs.firstOrNull()
            show(R.id.next_box, brief != null)
            show(R.id.free, brief == null)
            show(R.id.tell, false)
            show(R.id.more, brief != null && state.briefs.size > 1)
            if (brief == null) {
                val fallback = state.fallback
                if (state.opening == null && fallback != null) return@apply smallFallback(context, state, fallback)
                setTextViewText(R.id.free, state.opening ?: state.t("今天还没有简报", "No briefs yet today"))
                return@apply
            }
            setTextViewText(R.id.next_label, state.t("简报", "Brief"))
            show(R.id.next_label, true)
            show(R.id.next_label_hot, false)
            setImageViewResource(R.id.next_bar, R.drawable.nova_widget_bar_accent)
            setTextViewText(R.id.next_title, brief.title)
            setTextViewText(R.id.more, state.t("共 ${state.briefs.size} 条简报", "${state.briefs.size} briefs"))
            return@apply
        }
        val next = state.next
        show(R.id.next_box, next != null)
        show(R.id.free, next == null)
        show(R.id.tell, next == null)
        show(R.id.more, next != null && state.moreToday > 0)
        if (next == null) {
            state.fallback?.let { return@apply smallFallback(context, state, it) }
            setTextViewText(R.id.free, state.free)
            setTextViewText(R.id.tell, state.tellPlans())
            setOnClickPendingIntent(R.id.tell, NovaWidgetBridge.tap(context, "chat", state.space))
            return@apply
        }
        val (due, urgent) = state.nextLabel(next.due)
        val label = listOfNotNull(due, state.remind(next.remind)).joinToString(" · ")
        setTextViewText(R.id.next_label, label)
        setTextViewText(R.id.next_label_hot, label)
        show(R.id.next_label, !urgent)
        show(R.id.next_label_hot, urgent)
        setImageViewResource(R.id.next_bar, if (urgent) R.drawable.nova_widget_bar_star else R.drawable.nova_widget_bar_accent)
        setTextViewText(R.id.next_title, next.title)
        setTextViewText(R.id.more, state.more(state.moreToday))
    }

    /** The small widget's fallback, in the next to-do's place: its label above, one item, a note below. */
    private fun RemoteViews.smallFallback(context: Context, state: WidgetState, fallback: WidgetFallback) {
        setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, state.fallbackRoute, state.space))
        show(R.id.next_box, true)
        show(R.id.free, false)
        show(R.id.tell, false)
        show(R.id.next_label, true)
        show(R.id.next_label_hot, false)
        val (label, title, note) = when (fallback) {
            is WidgetFallback.Past -> Triple(state.dayLabel(fallback.day), fallback.briefs.first().title,
                fallback.briefs.size.takeIf { it > 1 }?.let { state.t("${state.dayLabel(fallback.day)} $it 条简报", "$it briefs") })
            is WidgetFallback.Schedule -> Triple(state.t("接下来 · ", "Up next · ") + state.whenLabel(fallback.at), fallback.title, null)
            is WidgetFallback.Goals -> fallback.goals.first().let { g ->
                Triple(state.t("目标", "Goal") + (if (g.total > 0) " · ${g.done} / ${g.total}" else ""), g.title,
                    g.next?.let { state.t("下一步：$it", "Next: $it") })
            }
            is WidgetFallback.News -> Triple(state.t("资讯", "News"), fallback.items.first().title, fallback.items.first().source)
        }
        setImageViewResource(R.id.next_bar, if (fallback is WidgetFallback.Schedule) R.drawable.nova_widget_bar_voice else R.drawable.nova_widget_bar_accent)
        setTextViewText(R.id.next_label, label)
        setTextViewText(R.id.next_title, title)
        show(R.id.more, note != null)
        setTextViewText(R.id.more, note ?: "")
    }

    fun medium(context: Context, state: WidgetState): RemoteViews {
        val briefsLead = state.lead == WidgetContent.BRIEFS
        val fallback = state.fallback
        if ((if (briefsLead) state.briefs.isEmpty() else state.todos.isEmpty()) && fallback != null) {
            // The to-do layout, its rows holding the fallback under a line that names it.
            return RemoteViews(context.packageName, R.layout.nova_widget_medium).apply {
                header(this, state)
                val opening = state.opening.takeIf { state.content != WidgetContent.TODOS }
                // The label first: a long opening is what gets cut, never the label.
                val line = state.fallbackLabel(fallback) + "\n" + (opening ?: state.fallbackLine(fallback))
                // The layout is shared with the to-do list, which may have hidden it.
                show(R.id.line, true)
                setTextViewText(R.id.line, line)
                setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, state.fallbackRoute, state.space))
                askPill(context, state, state.ask())
                rows(state, state.fallbackRows(fallback), 4)
            }
        }
        if (if (briefsLead) state.briefs.isEmpty() else state.todos.isEmpty()) {
            return RemoteViews(context.packageName, R.layout.nova_widget_medium_empty).apply {
                header(this, state)
                setTextViewText(R.id.line, state.nothing)
                setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, "timeline", state.space))
                askPill(context, state, state.tellToday())
            }
        }
        return RemoteViews(context.packageName, R.layout.nova_widget_medium).apply {
            header(this, state)
            val line = if (state.content == WidgetContent.TODOS) state.summary() else state.opening ?: state.summary()
            show(R.id.line, line != null)
            setTextViewText(R.id.line, line ?: "")
            setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, "timeline", state.space))
            askPill(context, state, state.ask())
            rows(state, if (briefsLead) state.briefRows() else state.todos, 4)
        }
    }

    fun large(context: Context, state: WidgetState) = RemoteViews(context.packageName, R.layout.nova_widget_large).apply {
        header(this, state)
        setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, "timeline", state.space))
        avatar(this, state, R.id.avatar)
        val content = state.content
        val opening = state.opening.takeIf { content != WidgetContent.TODOS }
        val summary = state.summary().takeIf { opening == null }
        show(R.id.summary, summary != null)
        setTextViewText(R.id.summary, summary ?: "")
        show(R.id.quote, opening != null)
        setTextViewText(R.id.quote_text, opening ?: "")
        // Nothing today: the fallback fills the body as rows under its label.
        val fallback = state.fallback.takeIf {
            state.briefs.isEmpty() && state.todos.isEmpty() || content == WidgetContent.BRIEFS && state.briefs.isEmpty() ||
                content == WidgetContent.TODOS && state.todos.isEmpty()
        }
        if (fallback != null) {
            setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, state.fallbackRoute, state.space))
            if (opening == null) {
                show(R.id.summary, true)
                setTextViewText(R.id.summary, state.fallbackLine(fallback))
            }
        }
        val briefs = if (fallback != null || content == WidgetContent.TODOS) emptyList() else state.briefs.take(2)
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
        val room = 6 - briefs.size * 2 - (if (opening == null) 0 else 1)
        // Briefs only: those past the two cards go below as rows.
        val todos = when {
            fallback != null -> state.fallbackRows(fallback).take(5)
            else -> when (content) {
            WidgetContent.BRIEFS -> state.briefRows().drop(2).take(5)
            WidgetContent.TODOS -> state.todos.take(5)
            WidgetContent.AUTO -> state.todos.take(maxOf(2, room).coerceAtMost(5))
            }
        }
        show(R.id.section, todos.isNotEmpty() || fallback != null)
        setTextViewText(R.id.section, when {
            fallback != null -> state.fallbackLabel(fallback)
            content == WidgetContent.BRIEFS -> state.t("更多简报", "More briefs")
            else -> state.t("我的安排", "My plans")
        })
        show(R.id.free, fallback == null && todos.isEmpty() && briefs.isEmpty() && opening == null)
        setTextViewText(R.id.free, state.nothing)
        rows(state, todos, 5)
        askPill(context, state, if (fallback == null && state.todos.isEmpty() && briefs.isEmpty()) state.tellToday() else state.ask())
    }

    fun ask(context: Context, state: WidgetState) = RemoteViews(context.packageName, R.layout.nova_widget_ask).apply {
        background(state)
        avatar(this, state, R.id.avatar)
        setTextViewText(R.id.line, state.opening ?: state.t("今天想做点什么？", "What's on your mind today?"))
        setTextViewText(R.id.ask_text, state.ask())
        setOnClickPendingIntent(R.id.root, NovaWidgetBridge.tap(context, "chat", state.space))
        setOnClickPendingIntent(R.id.mic, NovaWidgetBridge.tap(context, "voice", state.space))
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

/** Draws one widget from its own settings; the configuration page calls it too. */
internal object WidgetDraw {
    /** The Days widget [id] as the launcher sizes it. */
    fun days(context: Context, manager: AppWidgetManager, id: Int, settings: WidgetSettings = WidgetSettings.load(context, id)): RemoteViews {
        val state = WidgetState(context, settings)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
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
    }

    fun ask(context: Context, id: Int, settings: WidgetSettings = WidgetSettings.load(context, id)) =
        WidgetViews.ask(context, WidgetState(context, settings))
}

/** "Days": small, medium or large by the size the launcher gives it. */
class NovaTodayWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, WidgetDraw.days(context, manager, id))
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        manager.updateAppWidget(id, WidgetDraw.days(context, manager, id))
    }

    override fun onDeleted(context: Context, ids: IntArray) = WidgetSettings.forget(context, ids)
}

/** "Ask NearSide": the portrait and one tap into the chat. */
class NovaAskWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, WidgetDraw.ask(context, id))
    }

    override fun onDeleted(context: Context, ids: IntArray) = WidgetSettings.forget(context, ids)
}
