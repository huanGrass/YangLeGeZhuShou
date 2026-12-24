package dev.huangrass.tile_snapshot

import android.content.Context
import android.graphics.*
import android.hardware.input.InputManager
import android.os.Build
import android.os.SystemClock
import android.view.*
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.PI

/** One non-interactive surface. All coordinates refer to the captured display. */
internal class HintLayer(context: Context, private val w: Int, private val h: Int,
                         private val screenW: Int, private val screenH: Int,
                         data: Map<*, *>) : View(context) {
    private val windows = context.getSystemService(WindowManager::class.java)
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.DEFAULT_BOLD
        textAlign = Paint.Align.CENTER
    }
    private val dark = Color.rgb(10, 36, 37)
    private val gold = Color.rgb(255, 211, 22)
    private val tip = data["tip"] as? String ?: ""
    private val tipY = ((data["y"] as? Number)?.toFloat() ?: 0f).coerceIn(w * .06f, h - w * .06f)
    private data class Mark(val x: Float, val y: Float, val size: Float, val label: String,
                            val kind: String, val width: Float, val height: Float)
    private val marks = (data["marks"] as? List<*>).orEmpty().map { raw ->
        val row = raw as List<*>
        val d = (row[2] as Number).toFloat()
        Mark((row[0] as Number).toFloat(), (row[1] as Number).toFloat(),
            d, row[3] as String, row[4] as String,
            (row.getOrNull(5) as? Number)?.toFloat() ?: d * .96f,
            (row.getOrNull(6) as? Number)?.toFloat() ?: d * .96f)
    }

    private val focus = marks.firstOrNull { it.kind == "first" || it.kind == "tool" }
    // Capture pixels for frame comparisons, physical pixels for window placement.
    // Empty on uncertain boards, where the whole display must still be watched.
    private val watch = (data["watch"] as? List<*>).orEmpty().map {
        val r = it as List<*>
        Rect(r[0] as Int, r[1] as Int, r[2] as Int, r[3] as Int)
    }
    val screenAreas = watch.map {
        Rect(it.left * screenW / w, it.top * screenH / h,
            it.right * screenW / w, it.bottom * screenH / h)
    }
    private val origin = IntArray(2)
    private val rect = RectF()
    private val rotation = Matrix()
    private val arrow = Path().apply {
        moveTo(0f,0f)
        lineTo(-.146f,-.159f); lineTo(-.062f,-.159f)
        lineTo(-.062f,-.279f); lineTo(.062f,-.279f)
        lineTo(.062f,-.159f); lineTo(.146f,-.159f)
        close()
    }
    private val sweep = focus?.let {
        val orange = Color.rgb(255,171,4)
        val amber = Color.rgb(255,182,0)
        val yellow = Color.rgb(255,232,50)
        val highlight = Color.rgb(255,255,241)
        SweepGradient(it.x, it.y,
            intArrayOf(orange, amber, yellow, highlight, highlight, orange,
                amber, yellow, highlight, highlight, orange),
            floatArrayOf(0f,.19f,.315f,.412f,.476f,.5f,.69f,.815f,.912f,.976f,1f))
    }
    private var startTime = 0L
    var onFirstDraw: (() -> Unit)? = null

    @Suppress("DEPRECATION")
    fun show() {
        val flags = WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        val type = if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                   else WindowManager.LayoutParams.TYPE_PHONE
        val params = WindowManager.LayoutParams(-1, -1, type, flags, PixelFormat.TRANSLUCENT)
        params.gravity = Gravity.TOP or Gravity.START
        if (Build.VERSION.SDK_INT >= 30) params.setFitInsetsTypes(0)
        if (Build.VERSION.SDK_INT >= 28)
            params.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        val maxAlpha = if (Build.VERSION.SDK_INT >= 31)
            context.getSystemService(InputManager::class.java).maximumObscuringOpacityForTouch else 1f
        params.alpha = minOf(.78f, maxAlpha)
        startTime = SystemClock.uptimeMillis()
        windows.addView(this, params)
    }

    fun hide() { windows.removeViewImmediate(this) }

    // Ignore unrelated animation as well as our own strokes. Keep sampling
    // the face inside the ring and the other cards, regardless of score mode.
    fun ignoreChange(x: Int, y: Int): Boolean {
        if (watch.isNotEmpty() && watch.none { it.contains(x, y) }) return true
        if (tip.isNotEmpty() && abs(y - tipY) < w * .05f) return true
        return marks.any {
            if (it.kind == "tool") {
                // Sample the button interior to catch dimming. The stroke and
                // the complete arrow sweep cannot invalidate their own hint.
                val edge = maxOf(abs(x - it.x) - it.width / 2, abs(y - it.y) - it.height / 2)
                return@any edge >= -.24f * it.size && edge <= .33f * it.size
            }
            val dx = (x - it.x) / it.size
            val dy = (y - it.y) / it.size
            val edge = maxOf(abs(dx), abs(dy))
            // Ignore the entire swept area, not just the instantaneous tip.
            // The centre and the nearby cards must still detect real moves.
            val corner = it.kind == "first" && edge < .81f &&
                minOf(abs(dx), abs(dy)) > .34f && abs(abs(dx) - abs(dy)) < .31f
            corner || edge < .63f && (edge > .32f || dy > .05f)
        }
    }

    override fun onDraw(canvas: Canvas) {
        getLocationOnScreen(origin)
        canvas.translate(-origin[0].toFloat(), -origin[1].toFloat())
        canvas.scale(screenW.toFloat() / w, screenH.toFloat() / h)
        for (i in marks.indices.reversed()) {
            val m = marks[i]
            if (m.kind == "tool") continue
            val first = m.kind == "first"
            val color = when (m.kind) {
                "first" -> gold
                "check" -> Color.rgb(198, 122, 255)
                else -> Color.rgb(68, 252, 255)
            }
            val d = m.size
            val r = d * .46f
            rect.set(m.x - r, m.y - r, m.x + r, m.y + r)
            if (m.kind == "check") {
                paint.style = Paint.Style.STROKE
                paint.color = dark
                paint.strokeWidth = d * .098f
                canvas.drawRoundRect(rect, d * .1f, d * .1f, paint)
                paint.color = color
                paint.strokeWidth = d * .05f
                canvas.drawRoundRect(rect, d * .1f, d * .1f, paint)
            }
            label(canvas, m.x, m.y + d * (if (first) .265f else .32f), m.label,
                d * (if (first) .25f else .23f), d * (if (first) .73f else .92f),
                if (m.kind == "score") dark else color, if (m.kind == "score") Color.WHITE else dark)
        }
        if (focus != null && sweep != null) {
            val phase = ((SystemClock.uptimeMillis() - startTime) % 1920L) / 1920f
            paintFocus(canvas, focus, sweep, phase)
            if (isAttachedToWindow) postInvalidateDelayed(32L)
        }
        if (tip.isNotEmpty()) label(canvas, w / 2f, tipY, tip, w * .038f, w * .93f, dark, gold)
        onFirstDraw?.let { callback ->
            onFirstDraw = null
            post { callback() }
        }
    }

    private fun paintFocus(c: Canvas, m: Mark, gradient: SweepGradient, phase: Float) {
        val d = m.size
        val rx = m.width / 2
        val ry = m.height / 2
        rect.set(m.x - rx, m.y - ry, m.x + rx, m.y + ry)
        val stroke = (d * .083f).coerceIn(3f, 15f)
        paint.style = Paint.Style.STROKE
        paint.strokeJoin = Paint.Join.ROUND
        paint.color = dark
        paint.strokeWidth = stroke * 1.78f
        c.drawRoundRect(rect, d * .14f, d * .14f, paint)
        rotation.setRotate(phase * 360f, m.x, m.y)
        gradient.setLocalMatrix(rotation)
        paint.shader = gradient
        paint.strokeWidth = stroke
        c.drawRoundRect(rect, d * .14f, d * .14f, paint)
        paint.shader = null
        val distance = .59f + .048f * (1f - cos(phase * 4 * PI).toFloat())
        c.save()
        c.translate(m.x, m.y)
        val dx = rx - .48f * d
        val dy = ry - .48f * d
        repeat(4) { i ->
            c.save()
            c.translate(if (i == 0 || i == 3) -dx else dx, if (i < 2) -dy else dy)
            c.scale(d, d)
            c.rotate(-45f + i * 90f)
            c.translate(0f, -distance)
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = .061f
            paint.color = dark
            c.drawPath(arrow, paint)
            paint.style = Paint.Style.FILL
            paint.color = gold
            c.drawPath(arrow, paint)
            c.restore()
        }
        c.restore()
    }

    private fun label(c: Canvas, x: Float, y: Float, text: String, size: Float, max: Float, bg: Int, fg: Int) {
        paint.style = Paint.Style.FILL
        paint.textSize = size
        val width = (paint.measureText(text) + size * .8f).coerceAtMost(max)
        val half = size * .72f
        paint.color = bg
        c.drawRoundRect(x - width/2, y - half, x + width/2, y + half, half * .6f, half * .6f, paint)
        paint.textSize *= minOf(1f, (width - size * .45f) / paint.measureText(text))
        paint.color = fg
        c.drawText(text, x, y - (paint.ascent() + paint.descent()) / 2, paint)
    }
}
