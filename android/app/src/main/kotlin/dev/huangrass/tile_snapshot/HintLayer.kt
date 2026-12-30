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
                         data: Map<*, *>, val tray: TrayProbe? = null) : View(context) {
    private val windows = context.getSystemService(WindowManager::class.java)
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.DEFAULT_BOLD
        textAlign = Paint.Align.CENTER
    }
    private val dark = Color.rgb(10, 36, 37)
    private val gold = Color.rgb(255, 211, 22)
    private val tip = data["tip"] as? String ?: ""
    val diagnostic = data["diagnostic"] as? Map<*, *>
    private val slot = diagnostic?.get("slot") as? List<*>
    // Only use the header. Keep the phone's status bar above the first line.
    private val headerTop = if (diagnostic != null && Build.VERSION.SDK_INT >= 30) {
        val insets = windows.maximumWindowMetrics.windowInsets
            .getInsetsIgnoringVisibility(WindowInsets.Type.statusBars() or WindowInsets.Type.displayCutout())
        (insets.top * h.toFloat() / screenH + 3f).coerceIn(h * .02f, h * .055f)
    } else h * .042f
    private val unit = minOf(w * .038f, (h * .105f - headerTop) / 2.85f)
    private val header = RectF(w * .025f, headerTop, w * .975f, headerTop + unit * 2.85f)
    private val failedSlot = slot?.let {
        val x = (it[0] as Number).toFloat()
        val y = (it[1] as Number).toFloat()
        val r = (it[2] as Number).toFloat() * .49f
        RectF(x-r, y-r, x+r, y+r)
    }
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
    private val pickOffset = (data["pickOffset"] as? Int) ?: 0
    private val stepCount = (data["stepCount"] as? Int)?.takeIf {
        pickOffset in 0..5 && it in 1..marks.size &&
            pickOffset + it in 2..6 && diagnostic == null
    } ?: 0
    private val numbered = marks.take(stepCount)
    private var skipped = 0
    private val pickMotion = if (stepCount > 0)
        PickMotion(w, h, stepCount).apply {
            // The tray is the final watch area. It will be verified on the clean scan.
            for (area in watch.dropLast(1)) {
                val x = area.centerX()
                val y = area.centerY()
                val i = marks.indexOfFirst { it.x == x.toFloat() && it.y == y.toFloat() }
                add(x, y, (area.width() / .86f).toInt(), if (i in 0 until stepCount) i + 1 else 0,
                    i >= 0 && marks[i].label.isNotEmpty())
            }
        } else null

    fun keepNumbers(old: IntArray, next: IntArray, progress: (Int) -> Unit,
                    expire: () -> Unit): Boolean {
        val motion = pickMotion ?: return false
        val seen = motion.prefix(old, next)
        val count = motion.advance(skipped, seen)
        if (count == 0) return false
        if (count > skipped) {
            skipped = count
            progress(count)
            invalidate()
            // A quiet display may never send another projection buffer.
            // Re-read a possible overlap promptly. A clear prefix can stay
            // visible during a short pause, just like the Windows overlay.
            val wait = if (seen > count) 320L else 2000L
            postDelayed({ if (skipped == count && isAttachedToWindow) expire() }, wait)
        }
        return true
    }
    private val origin = IntArray(2)
    private val rect = RectF()
    private val corner = Path()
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
        // Translate the sweep to the live focus on each draw.
        SweepGradient(0f, 0f,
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
        if (diagnostic != null) {
            if (x >= header.left - 3 && x <= header.right + 3 &&
                y >= header.top - 3 && y <= header.bottom + 3) return true
            failedSlot?.let {
                val edge = maxOf(abs(x - it.centerX()), abs(y - it.centerY()))
                // Keep monitoring the entire slot interior, including corners.
                if (abs(edge - it.width() / 2) <= it.width() * .10f + 2) return true
            }
        }
        if (watch.isNotEmpty() && watch.none { it.contains(x, y) }) return true
        if (tip.isNotEmpty() && abs(y - tipY) < w * .05f) return true
        if (numbered.any { PickMotion.badge(x - it.x, y - it.y, it.size) }) return true
        return marks.any {
            if (it.kind == "ten" || it.kind == "tenNext") {
                val edge = maxOf(abs(x - it.x) - it.width / 2, abs(y - it.y) - it.height / 2)
                return@any abs(edge + it.size * .04f) < it.size * .11f + 2
            }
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
            val corner = stepCount == 0 && it.kind == "first" && edge < .81f &&
                minOf(abs(dx), abs(dy)) > .34f && abs(abs(dx) - abs(dy)) < .31f
            val interior = if (stepCount > 0) .36f else .32f
            corner || edge < .63f && (edge > interior || it.label.isNotEmpty() && dy > .05f)
        }
    }

    override fun onDraw(canvas: Canvas) {
        getLocationOnScreen(origin)
        canvas.translate(-origin[0].toFloat(), -origin[1].toFloat())
        canvas.scale(screenW.toFloat() / w, screenH.toFloat() / h)
        for (i in marks.indices.reversed()) {
            val m = marks[i]
            if (m.kind == "tool" || i < skipped) continue
            val first = if (stepCount > 0) i == skipped else m.kind == "first"
            val d = m.size
            if (m.kind == "ten" || m.kind == "tenNext") {
                val rx = m.width / 2 - d * .04f
                val ry = m.height / 2 - d * .04f
                val current = m.kind == "ten"
                rect.set(m.x - rx, m.y - ry, m.x + rx, m.y + ry)
                paint.style = Paint.Style.STROKE
                paint.color = dark
                paint.strokeWidth = d * (if (current) .15f else .10f)
                canvas.drawRoundRect(rect, d * .13f, d * .13f, paint)
                paint.color = if (current) gold else Color.rgb(83, 238, 255)
                paint.strokeWidth = d * (if (current) .085f else .055f)
                canvas.drawRoundRect(rect, d * .13f, d * .13f, paint)
                continue
            }
            if (i < stepCount) {
                val next = i == skipped + 1
                val large = first || next
                if (next) {
                    val r = d * .47f
                    rect.set(m.x - r, m.y - r, m.x + r, m.y + r)
                    paint.style = Paint.Style.STROKE
                    paint.color = dark
                    paint.strokeWidth = d * .099f
                    canvas.drawRoundRect(rect, d * .14f, d * .14f, paint)
                    paint.color = Color.rgb(83, 238, 255)
                    paint.strokeWidth = d * .053f
                    canvas.drawRoundRect(rect, d * .14f, d * .14f, paint)
                }
                val y = m.y - (if (large) .205f else .245f) * d
                paint.style = Paint.Style.FILL
                paint.color = dark
                canvas.drawCircle(m.x, y, (if (large) .223f else .177f) * d, paint)
                paint.color = when {
                    first -> gold
                    next -> Color.rgb(0, 102, 188)
                    else -> Color.rgb(34, 87, 162)
                }
                canvas.drawCircle(m.x, y, (if (large) .194f else .15f) * d, paint)
                paint.textSize = d * (if (large) .328f else .245f)
                paint.color = if (first) dark else Color.WHITE
                canvas.drawText((pickOffset + i + 1).toString(), m.x,
                    y - (paint.ascent() + paint.descent()) / 2, paint)
            }
            if (skipped == 0 && m.label.isNotEmpty()) label(canvas, m.x, m.y + d * (if (first) .265f else .32f), m.label,
                d * (if (first) .25f else .23f), d * (if (first) .73f else .92f),
                if (first) gold else dark, if (first) dark else Color.WHITE)
        }
        val current = numbered.getOrNull(skipped) ?: focus
        if (current != null && sweep != null) {
            val phase = ((SystemClock.uptimeMillis() - startTime) % 1920L) / 1920f
            paintFocus(canvas, current, sweep, phase)
            if (isAttachedToWindow) postInvalidateDelayed(32L)
        }
        if (tip.isNotEmpty()) label(canvas, w / 2f, tipY, tip, w * .038f, w * .93f, dark, gold)
        diagnostic?.let { drawDiagnostic(canvas, it) }
        onFirstDraw?.let { callback ->
            onFirstDraw = null
            post { callback() }
        }
    }

    private fun drawDiagnostic(canvas: Canvas, info: Map<*, *>) {
        paint.style = Paint.Style.FILL
        paint.color = Color.rgb(16, 47, 43)
        canvas.drawRoundRect(header, unit * .42f, unit * .42f, paint)
        paint.textAlign = Paint.Align.LEFT
        fun line(key: String, left: Float, y: Float, font: Float, width: Float, color: Int) {
            val text = info[key] as? String ?: return
            paint.textSize = font * unit
            paint.textSize *= minOf(1f, w * width / paint.measureText(text))
            paint.color = color
            canvas.drawText(text, left * w, header.top + unit * y - (paint.ascent() + paint.descent()) / 2, paint)
        }
        line("heading", .05f, .77f, 1f, .55f, Color.rgb(255, 212, 114))
        line("label", .62f, .77f, .68f, .33f, Color.rgb(188, 233, 214))
        line("action", .05f, 2.04f, .90f, .90f, Color.WHITE)
        paint.textAlign = Paint.Align.CENTER
        failedSlot?.let {
            val d = it.width()
            paint.color = Color.rgb(255, 50, 50)
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = d * .062f
            paint.pathEffect = DashPathEffect(floatArrayOf(d * .16f, d * .09f), 0f)
            canvas.drawRoundRect(it, d * .14f, d * .14f, paint)
            paint.pathEffect = null
        }
    }

    private fun paintFocus(c: Canvas, m: Mark, gradient: SweepGradient, phase: Float) {
        val d = m.size
        val rx = m.width / 2
        val ry = m.height / 2
        rect.set(m.x - rx, m.y - ry, m.x + rx, m.y + ry)
        val stroke = (d * (if (stepCount > 0) .063f else .083f)).coerceIn(3f, 15f)
        paint.style = Paint.Style.STROKE
        paint.strokeJoin = Paint.Join.ROUND
        paint.color = dark
        paint.strokeWidth = stroke * 1.78f
        c.drawRoundRect(rect, d * .14f, d * .14f, paint)
        rotation.setRotate(phase * 360f)
        rotation.postTranslate(m.x, m.y)
        gradient.setLocalMatrix(rotation)
        paint.shader = gradient
        paint.strokeWidth = stroke
        c.drawRoundRect(rect, d * .14f, d * .14f, paint)
        paint.shader = null
        if (stepCount > 0) {
            val r = .50f + .011f * (1f - cos(phase * 4 * PI).toFloat())
            corner.rewind()
            corner.moveTo(-r, -r + .14f)
            corner.lineTo(-r, -r)
            corner.lineTo(-r + .14f, -r)
            c.save()
            c.translate(m.x, m.y)
            c.scale(d, d)
            repeat(4) {
                paint.color = dark
                paint.strokeWidth = .095f
                c.drawPath(corner, paint)
                paint.color = gold
                paint.strokeWidth = .048f
                c.drawPath(corner, paint)
                c.rotate(90f)
            }
            c.restore()
            return
        }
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
