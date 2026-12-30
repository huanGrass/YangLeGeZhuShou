package dev.huangrass.tile_snapshot

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.roundToInt

/** A small touchable window, separate from the full-screen, touch-through hints. */
internal class FloatingControls(
    context: Context,
    private val screenWidth: Int,
    private val screenHeight: Int,
    private val onPauseChanged: (Boolean) -> Unit,
    private val onClosed: () -> Unit,
    private val onSave: () -> Unit,
    private val onRetry: () -> Unit,
    private val onStop: () -> Unit,
) : LinearLayout(context) {
    companion object {
        private val menuColor = Color.rgb(12, 55, 48)

        // A queued projection can still contain the expanded pill after
        // ACTION_UP. Check the existing RGBA sample grid, including when
        // the menu was dragged to the other edge, before learning any icons.
        fun menuInFrame(samples: IntArray, width: Int): Boolean {
            val step = maxOf(4, width / 100)
            val cols = (width + step - 1) / step
            var rows = 0
            for (start in samples.indices step cols) {
                var matches = 0
                for (x in start until start + cols) {
                    val p = samples[x] // little-endian RGBA, red in low byte
                    if (abs((p and 255) - Color.red(menuColor)) <= 12 &&
                        abs((p ushr 8 and 255) - Color.green(menuColor)) <= 12 &&
                        abs((p ushr 16 and 255) - Color.blue(menuColor)) <= 12) matches++
                }
                if (matches * 10 >= cols * 3 && matches * 20 < cols * 19) {
                    if (++rows >= 3) return true
                } else rows = 0
            }
            return false
        }
    }
    private val wm = context.getSystemService(WindowManager::class.java)
    private val density = resources.displayMetrics.density
    private fun dp(n: Int) = (density * n).roundToInt()
    private val size = dp(48)
    private val tab = minOf(dp(29), screenWidth * 8 / 100)
    private val pad = dp(6)
    private val slop = ViewConfiguration.get(context).scaledTouchSlop
    private val green = Color.rgb(12, 86, 69)
    private val mint = Color.rgb(141, 235, 194)
    private val gold = Color.rgb(255, 212, 95)
    private val origin = IntArray(2)
    var boardAreas: List<Rect> = emptyList()
    private var paused = false
    private var compact = false
    private var warning = false
    var touching = false
        private set
    val interacting get() = shown && (touching || expanded)
    private var dockRight = true
    private var shown = false
    private var expanded = false
    private val fold = Runnable { expand(false) }
    private val circle = GradientDrawable().apply {
        shape = GradientDrawable.OVAL
        setColor(green)
        setStroke(dp(2), mint)
    }
    private val pill = GradientDrawable().apply {
        cornerRadius = size / 2f
        setColor(menuColor)
    }
    private val dock = GradientDrawable().apply {
        setColor(green)
        setStroke(dp(1), mint)
    }

    @Suppress("DEPRECATION")
    private val params = WindowManager.LayoutParams(
        size, size,
        if (android.os.Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else WindowManager.LayoutParams.TYPE_PHONE,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
        PixelFormat.TRANSLUCENT
    ).apply {
        gravity = Gravity.TOP or Gravity.LEFT
        y = screenHeight / 5
        setTitle("TileControls")
    }

    private fun action(label: String, color: Int, click: () -> Unit) = TextView(context).apply {
        text = label
        textSize = 14f
        gravity = Gravity.CENTER
        setTextColor(color)
        paint.isFakeBoldText = true
        isSingleLine = true
        if (android.os.Build.VERSION.SDK_INT >= 26)
            setAutoSizeTextTypeUniformWithConfiguration(10, 14, 1, android.util.TypedValue.COMPLEX_UNIT_SP)
        setOnClickListener { click() }
    }

    private val pause = action("暂停识别", mint) { onPauseChanged(!paused) }
    private val retry = action("重新检测", mint) {
        expand(false)
        onRetry()
    }.apply { visibility = GONE }
    private val stop = action("停止共享", Color.rgb(255, 193, 174), onStop)
    private val save = action("保存诊断图", gold, onSave).apply { visibility = GONE }
    private val status = TextView(context).apply {
        text = "等待游戏画面"
        setTextColor(Color.WHITE)
        textSize = 12f
        gravity = Gravity.CENTER
        isSingleLine = true
        if (android.os.Build.VERSION.SDK_INT >= 26)
            setAutoSizeTextTypeUniformWithConfiguration(9, 12, 1, android.util.TypedValue.COMPLEX_UNIT_SP)
    }
    private val menu = LinearLayout(context).apply {
        orientation = VERTICAL
        addView(status, LayoutParams(LayoutParams.MATCH_PARENT, dp(26)))
        val row = LinearLayout(context)
        row.addView(retry, LayoutParams(0, LayoutParams.MATCH_PARENT, 1f))
        row.addView(pause, LayoutParams(0, LayoutParams.MATCH_PARENT, 1f))
        row.addView(save, LayoutParams(0, LayoutParams.MATCH_PARENT, 1.25f))
        row.addView(stop, LayoutParams(0, LayoutParams.MATCH_PARENT, 1f))
        addView(row, LayoutParams(LayoutParams.MATCH_PARENT, dp(42)))
    }
    private val handle = object : View(context) {
        private val brush = Paint(Paint.ANTI_ALIAS_FLAG)
        private val logo = requireNotNull(context.getDrawable(R.drawable.tile_art))
        private var startX = 0f
        private var startY = 0f
        private var fromX = 0
        private var fromY = 0
        private var dragged = false

        init {
            background = circle
            setOnClickListener { expand(!expanded) }
        }

        override fun onDraw(canvas: Canvas) {
            canvas.save()
            val unit = minOf(width, height) / 48f
            canvas.translate(0f, (height - width) * .5f)
            canvas.scale(unit, unit)
            if (paused) {
                brush.color = gold
                canvas.drawRoundRect(15f, 14f, 21f, 34f, 2f, 2f, brush)
                canvas.drawRoundRect(27f, 14f, 33f, 34f, 2f, 2f, brush)
            } else if (warning) {
                brush.color = gold
                canvas.drawCircle(24f, 24f, 20f, brush)
                brush.color = Color.rgb(78, 45, 0)
                canvas.drawRoundRect(21f, 10f, 27f, 28f, 3f, 3f, brush)
                canvas.drawCircle(24f, 34f, 3f, brush)
            } else {
                val inset = if (width < height) 3 else 6
                logo.setBounds(inset, inset, 48 - inset, 48 - inset)
                logo.draw(canvas)
            }
            canvas.restore()
        }

        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    restoreAfterFrame()
                    touching = true
                    this@FloatingControls.removeCallbacks(fold)
                    startX = event.rawX
                    startY = event.rawY
                    fromX = params.x + if (dockRight) params.width - width else 0
                    fromY = params.y
                    dragged = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - startX
                    val dy = event.rawY - startY
                    if (!dragged && abs(dx) < slop && abs(dy) < slop) return true
                    dragged = true
                    if (expanded) expand(false)
                    params.x = (fromX + dx.roundToInt()).coerceIn(0, screenWidth - params.width)
                    params.y = (fromY + dy.roundToInt()).coerceIn(0, screenHeight - size)
                    updateWindow()
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    touching = false
                    if (!dragged && event.actionMasked == MotionEvent.ACTION_UP) performClick()
                    else {
                        dockRight = params.x + params.width / 2 >= screenWidth / 2
                        expand(false)
                        onClosed()
                    }
                }
            }
            return true
        }
    }

    init {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        layoutDirection = LAYOUT_DIRECTION_LTR
        addView(menu, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        addView(handle, LayoutParams(size, size))
    }

    fun setStatus(text: String, alert: Boolean) {
        if (status.text == text && warning == alert) return
        warning = alert
        status.text = text
        status.setTextColor(if (alert) gold else Color.WHITE)
        if (!expanded) handle.contentDescription = "羊了个助手，$text，点按展开"
        handle.invalidate()
    }

    fun enableSave(enabled: Boolean) {
        if ((save.visibility == VISIBLE) == enabled) return
        save.visibility = if (enabled) VISIBLE else GONE
        if (expanded) expand(true)
    }

    fun enableRetry(enabled: Boolean) {
        if ((retry.visibility == VISIBLE) == enabled) return
        retry.visibility = if (enabled) VISIBLE else GONE
        if (expanded) expand(true)
    }

    private fun expand(open: Boolean) {
        removeCallbacks(fold)
        val wasOpen = expanded
        expanded = open
        // Reorder children explicitly. Android can ignore RTL requests in
        // apps without RTL support, moving a left-hand handle on expansion.
        if (open) bringChildToFront(if (dockRight) handle else menu)
        background = if (open) pill else null
        val small = compact && !open
        val gap = if (small) 0 else pad
        if (small) {
            val l = if (dockRight) tab * .72f else 0f
            val r = if (dockRight) 0f else tab * .72f
            dock.cornerRadii = floatArrayOf(l, l, r, r, r, r, l, l)
        }
        handle.background = if (small) dock else circle
        handle.layoutParams = LayoutParams(if (small) tab else size, size)
        params.width = if (open) minOf(dp(when {
            retry.visibility == VISIBLE -> 372
            save.visibility == VISIBLE -> 338
            else -> 260
        }),
            screenWidth - pad * 2) else if (small) tab else size
        params.height = if (open) dp(72) else size
        params.y = params.y.coerceAtMost(maxOf(0, screenHeight - params.height))
        params.x = if (dockRight) screenWidth - params.width - gap else gap
        menu.visibility = if (open) VISIBLE else GONE
        handle.contentDescription = when {
            open -> "收起羊了个助手"
            paused -> "羊了个助手，识别已暂停，点按展开"
            else -> "羊了个助手，${status.text}，点按展开"
        }
        updateWindow()
        if (open) postDelayed(fold, 5000)
        else if (wasOpen && !touching) onClosed()
    }

    private fun updateWindow() {
        if (shown) runCatching { wm.updateViewLayout(this, params) }.onFailure { hide() }
    }

    fun show(isPaused: Boolean, inGame: Boolean) {
        restoreAfterFrame()
        if (shown && paused == isPaused && compact == inGame) return
        paused = isPaused
        compact = inGame
        pause.text = if (paused) "继续识别" else "暂停识别"
        pause.setTextColor(if (paused) gold else mint)
        circle.setStroke(dp(2), if (paused) gold else mint)
        dock.setStroke(dp(1), if (paused) gold else mint)
        handle.invalidate()
        expand(false)
        if (!shown) {
            wm.addView(this, params)
            shown = true
        }
    }

    fun hide() {
        if (!shown) return
        restoreAfterFrame()
        removeCallbacks(fold)
        touching = false
        shown = false
        runCatching { wm.removeViewImmediate(this) }
    }

    // Keep the touch target attached. A tap or a stalled projection
    // must never leave an invisible button.
    private val restore = Runnable { restoreAfterFrame() }
    val visible get() = shown && alpha > 0f
    val needsCleanFrame get() = visible && (!compact || expanded ||
        boardAreas.isEmpty() || boardAreas.any { overlaps(it) })

    fun clearForFrame(force: Boolean = false) {
        if (!shown || touching) return
        if (expanded) expand(false)
        if (!needsCleanFrame && !force) return
        alpha = 0f
        removeCallbacks(restore)
        postDelayed(restore, 450)
    }

    fun restoreAfterFrame() {
        removeCallbacks(restore)
        alpha = 1f
    }

    private fun overlaps(area: Rect) = area.intersects(
        origin[0], origin[1], origin[0] + width, origin[1] + height)

    fun locate() {
        getLocationOnScreen(origin)
        if (!compact || interacting || params.y == 0) return
        // If dragged onto a tray slot or edge tile, dock just above it.
        // Use the actual window origin, which includes the system bar inset.
        val top = boardAreas.filter(::overlaps).minOfOrNull { it.top } ?: return
        params.y = maxOf(0, params.y - (origin[1] + height + pad - top))
        updateWindow()
    }

    fun covers(x: Int, y: Int): Boolean {
        if (!shown) return false
        return x >= origin[0] - pad && x < origin[0] + width + pad &&
            y >= origin[1] - pad && y < origin[1] + height + pad
    }
}
