package com.nova.nova_mobile

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.TextView

/**
 * A widget's settings: what the Days widget shows, which Space, and how
 * opaque. Android 12+ adds a widget without opening this (it is optional) and
 * long-press → Settings comes back; before that it opens once on adding, and
 * leaving it as it is keeps the defaults. Every change is saved and drawn at
 * once, so there is nothing to confirm.
 */
class NovaWidgetConfigActivity : Activity() {
    private var id = AppWidgetManager.INVALID_APPWIDGET_ID
    private var days = true
    private var settings = WidgetSettings()
    private lateinit var preview: FrameLayout
    private lateinit var percent: TextView
    private var zh = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        val info = AppWidgetManager.getInstance(this).getAppWidgetInfo(id)
        if (id == AppWidgetManager.INVALID_APPWIDGET_ID || info == null) {
            finish()
            return
        }
        days = info.provider.className.endsWith("NovaTodayWidget")
        // Backing out keeps the widget, as it is.
        setResult(RESULT_OK, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id))
        settings = WidgetSettings.load(this, id)
        val state = WidgetState(this, settings)
        zh = state.zh
        setContentView(content(state))
        refresh()
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    private fun t(zh: String, en: String) = if (this.zh) zh else en

    private fun label(text: String, size: Int, color: Int, bold: Boolean = false) = TextView(this).apply {
        this.text = text
        textSize = size.toFloat()
        setTextColor(color)
        if (bold) setTypeface(typeface, android.graphics.Typeface.BOLD)
    }

    private fun content(state: WidgetState): View {
        val text = getColor(R.color.nova_widget_text)
        val sec = getColor(R.color.nova_widget_sec)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(16), dp(20), dp(24))
            fitsSystemWindows = true
        }
        root.addView(label(if (days) t("朝暮 小组件", "Days widget") else t("问 ${state.assistant} 小组件", "Ask ${state.assistant} widget"), 22, text, true))
        root.addView(label(t("改动立即生效", "Changes apply right away"), 13, sec).apply { setPadding(0, dp(2), 0, dp(12)) })

        // The real widget, at the size it has on the home screen.
        preview = FrameLayout(this).apply {
            background = GradientDrawable(GradientDrawable.Orientation.TL_BR, intArrayOf(0xFF3D6A5C.toInt(), 0xFF7BA58F.toInt(), 0xFFE0C88F.toInt())).apply { cornerRadius = dp(18).toFloat() }
            setPadding(dp(16), dp(16), dp(16), dp(16))
        }
        root.addView(preview, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        if (days) {
            root.addView(section(t("显示内容", "Show")))
            root.addView(chips(
                listOf(t("自动", "Auto") to WidgetContent.AUTO.name, t("待办", "To-dos") to WidgetContent.TODOS.name, t("简报", "Briefs") to WidgetContent.BRIEFS.name),
                settings.content.name,
            ) { settings = settings.copy(content = WidgetContent.valueOf(it!!)); changed() })
            root.addView(label(t("自动：早上先看简报，其余时间先看待办", "Auto: briefs in the morning, to-dos the rest of the day"), 12, sec).apply { setPadding(0, dp(6), 0, 0) })
        }

        // Only worth a row when there is a choice.
        val spaces = NovaWidgetBridge.spaces(this)
        if (spaces.size >= 2) {
            root.addView(section(t("空间", "Space")))
            root.addView(chips(
                listOf(t("跟随当前", "Follow current") to null) + spaces.map { it.second to it.first },
                settings.space?.takeIf { pinned -> spaces.any { it.first == pinned } },
            ) { settings = settings.copy(space = it); changed() })
        }

        percent = label("", 14, text)
        root.addView(section(t("背景透明度", "Background opacity")))
        root.addView(percent)
        root.addView(SeekBar(this).apply {
            max = 20
            progress = settings.alpha / 5
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(bar: SeekBar, value: Int, fromUser: Boolean) {
                    if (!fromUser) return
                    settings = settings.copy(alpha = value * 5)
                    changed()
                }
                override fun onStartTrackingTouch(bar: SeekBar) {}
                override fun onStopTrackingTouch(bar: SeekBar) {}
            })
        })

        root.addView(label(t("完成", "Done"), 16, getColor(R.color.nova_widget_on_accent), true).apply {
            gravity = Gravity.CENTER
            background = GradientDrawable().apply { cornerRadius = dp(28).toFloat(); setColor(getColor(R.color.nova_widget_accent)) }
            setOnClickListener { finish() }
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(52)).apply { topMargin = dp(28) })
        return ScrollView(this).apply { addView(root) }
    }

    private fun section(title: String) = label(title, 13, getColor(R.color.nova_widget_ter)).apply { setPadding(0, dp(20), 0, dp(8)) }

    /** One choice out of a few; a null value is "follow the open Space". */
    private fun chips(options: List<Pair<String, String?>>, selected: String?, pick: (String?) -> Unit): View {
        val row = LinearLayout(this)
        val views = options.map { (name, value) ->
            label(name, 14, getColor(R.color.nova_widget_text)).apply {
                setPadding(dp(14), dp(8), dp(14), dp(8))
                setOnClickListener {
                    pick(value)
                    for ((view, option) in row.children().zip(options)) mark(view as TextView, option.second == value)
                }
            }
        }
        for ((view, option) in views.zip(options)) {
            mark(view, option.second == selected)
            row.addView(view, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { marginEnd = dp(8) })
        }
        return HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false; addView(row) }
    }

    private fun LinearLayout.children() = (0 until childCount).map { getChildAt(it) }

    private fun mark(view: TextView, on: Boolean) {
        view.background = GradientDrawable().apply {
            cornerRadius = dp(10).toFloat()
            if (on) setColor(getColor(R.color.nova_widget_inset)) else setColor(Color.TRANSPARENT)
            setStroke(dp(1), getColor(if (on) R.color.nova_widget_accent else R.color.nova_widget_sep))
        }
        view.setTextColor(getColor(if (on) R.color.nova_widget_accent else R.color.nova_widget_text))
    }

    private fun changed() {
        WidgetSettings.save(this, id, settings)
        refresh()
        val manager = AppWidgetManager.getInstance(this)
        manager.updateAppWidget(id, if (days) WidgetDraw.days(this, manager, id, settings) else WidgetDraw.ask(this, id, settings))
    }

    private fun refresh() {
        percent.text = "${settings.alpha}%"
        val manager = AppWidgetManager.getInstance(this)
        val options = manager.getAppWidgetOptions(id)
        val room = (resources.displayMetrics.widthPixels / resources.displayMetrics.density).toInt() - 72
        val width = (options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).takeIf { it > 0 } ?: if (days) 250 else 110).coerceAtMost(room)
        val height = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT).takeIf { it > 0 } ?: 110
        val state = WidgetState(this, settings)
        val views = if (days) WidgetViews.today(this, state, width.toFloat(), height.toFloat()) else WidgetViews.ask(this, state)
        preview.removeAllViews()
        preview.addView(views.apply(this, preview), FrameLayout.LayoutParams(dp(width), dp(height), Gravity.CENTER))
    }
}
