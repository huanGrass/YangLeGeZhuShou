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
    private val onStop: () -> Unit,
) : LinearLayout(context) {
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
        setColor(Color.rgb(12, 55, 48))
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
        setOnClickListener { click() }
    }

    private val pause = action("暂停识别", mint) { onPauseChanged(!paused) }
    private val stop = action("停止共享", Color.rgb(255, 193, 174), onStop)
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
                    }
                }
            }
            return true
        }
    }

    init {
        orientation = HORIZONTAL
        layoutDirection = LAYOUT_DIRECTION_LTR
        addView(pause, LayoutParams(0, size, 1f))
        addView(stop, LayoutParams(0, size, 1f))
        addView(handle, LayoutParams(size, size))
    }

    private fun expand(open: Boolean) {
        removeCallbacks(fold)
        expanded = open
        // Reorder children explicitly. Android can ignore RTL requests in
        // apps without RTL support, moving a left-hand handle on expansion.
        if (open) {
            bringChildToFront(if (dockRight) pause else stop)
            bringChildToFront(if (dockRight) stop else pause)
            if (dockRight) bringChildToFront(handle)
        }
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
        params.width = if (open) minOf(dp(242), screenWidth - pad * 2) else if (small) tab else size
        params.x = if (dockRight) screenWidth - params.width - gap else gap
        pause.visibility = if (open) VISIBLE else GONE
        stop.visibility = pause.visibility
        handle.contentDescription = when {
            open -> "收起羊了个助手"
            paused -> "羊了个助手，识别已暂停，点按展开"
            compact -> "羊了个助手，正在识别，点按展开"
            else -> "羊了个助手，等待开局，点按展开"
        }
        updateWindow()
        if (open) postDelayed(fold, 5000)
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

    fun clearForFrame() {
        if (!shown || touching) return
        if (expanded) expand(false)
        if (!needsCleanFrame) return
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
