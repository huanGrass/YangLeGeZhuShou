package dev.huangrass.tile_snapshot

import kotlin.math.abs
import java.nio.ByteBuffer

// The projection includes our own labels. Look only at uncovered face
// samples. A prefix can keep the other badges visible briefly, never
// confirm a pick or replace a clean scan.
internal class PickMotion(private val width: Int, height: Int, private val length: Int) {
    companion object {
        // Cover both badge sizes even on the frame when a number changes
        // from small to large. Keep the sides of the icon available to scan.
        fun badge(dx: Float, dy: Float, size: Float): Boolean {
            val y = dy + .21f * size
            return dx * dx + y * y <= .25f * .25f * size * size
        }
    }
    private val step = maxOf(4, width / 100)
    private val cols = (width + step - 1) / step
    private val top = height / 20
    private val sites = mutableListOf<Pair<Int, IntArray>>()

    fun add(x: Int, y: Int, size: Int, number: Int, label: Boolean) {
        // With a score below and a large number above, the narrow centre
        // can leave only two grid samples. Include both sides of the icon
        // but stay inside the innermost edge of the moving outline.
        val d = (size * .35f).toInt()
        val bottom = if (label) y + (size * .04f).toInt() else y + d
        val points = mutableListOf<Int>()
        for (row in maxOf(0, (y - d - top + step - 1) / step)..(bottom - top) / step) {
            for (col in maxOf(0, (x - d + step - 1) / step)..minOf(cols - 1, (x + d) / step)) {
                if (number > 0 && badge((col * step - x).toFloat(),
                        (top + row * step - y).toFloat(), size.toFloat())) continue
                points.add(row * cols + col)
            }
        }
        sites.add(number to points.toIntArray())
    }

    // Without a tray reading a flying tile can cover the following badge.
    // A second sample of the same overlap cannot establish a second tap.
    private var overlap = false
    fun advance(shown: Int, count: Int): Int {
        if (count !in maxOf(1, shown) until length) return 0
        if (count == shown) overlap = false
        if (overlap) return shown
        overlap = count > shown + 1
        return minOf(shown + 1, count)
    }

    fun prefix(old: IntArray, next: IntArray): Int {
        if (old.size != next.size) return 0
        var mask = 0
        for ((number, points) in sites) {
            var changed = 0
            for (i in points) {
                if (i !in old.indices) return 0
                val p = next[i]
                val q = old[i]
                if (maxOf(abs((p and 255) - (q and 255)),
                        abs((p ushr 8 and 255) - (q ushr 8 and 255)),
                        abs((p ushr 16 and 255) - (q ushr 16 and 255))) <= 32) continue
                if (++changed < 3) continue
                if (number == 0) return 0
                mask = mask or (1 shl (number - 1))
                break
            }
        }
        val count = Integer.bitCount(mask)
        return if (count < length && mask == (1 shl count) - 1) count else 0
    }
}

// The ordinary motion grid deliberately excludes walking animals above the
// tray. A theme change can affect only the thin rim, and a small obstruction
// in an empty slot may fall between grid points. Probe only those locations
// on a known tray. Never infer a card or modify an input buffer here.
internal class TrayProbe(left: Int, top: Int, width: Int, pixels: ByteBuffer, stride: Int,
                         screen: CaptureGeometry) {
    private val xs = IntArray(84)
    private val ys = IntArray(84)
    private val reference = IntArray(84)

    init {
        val side = width / 7
        for (i in xs.indices) {
            if (i < 21) {
                xs[i] = left + (i + 1) * width / 22
                ys[i] = top - maxOf(1, width / 280)
            } else {
                val j = i - 21
                xs[i] = left + (2 * (j / 9) + 1) * width / 14 + (j % 3 - 1) * side / 16
                ys[i] = top + side / 2 + (j / 3 % 3 - 1) * side / 16
            }
            // Store screen coordinates for both subsequent reads and control hit tests.
            xs[i] = screen.sourceX(xs[i])
            ys[i] = screen.sourceY(ys[i])
            reference[i] = pixels.getInt(ys[i] * stride + xs[i] * 4)
        }
    }

    private fun delta(a: Int, b: Int) = maxOf(abs((a and 255) - (b and 255)),
        abs((a ushr 8 and 255) - (b ushr 8 and 255)),
        abs((a ushr 16 and 255) - (b ushr 16 and 255)))

    fun changed(pixels: ByteBuffer, stride: Int, covered: (Int, Int) -> Boolean): Boolean {
        fun sample(i: Int) = pixels.getInt(ys[i] * stride + xs[i] * 4)
        var rim = 0
        for (i in 0 until 21) {
            if (delta(reference[i], sample(i)) > 48 && !covered(xs[i], ys[i])) rim++
        }
        if (rim >= 15) return true
        for (start in 21 until xs.size step 9) {
            val center = start + 4
            if (delta(reference[center], sample(center)) <= 88) continue
            var before = 0
            var after = 0
            var changes = 0
            for (i in start until start + 9) {
                val p = sample(i)
                if (delta(reference[i], reference[center]) < 14) before++
                if (delta(p, sample(center)) < 14) after++
                if (delta(reference[i], p) > 88 && !covered(xs[i], ys[i])) changes++
            }
            if (changes >= 6 && (before == 9 || after == 9)) return true
        }
        return false
    }
}

/** Regions of a single clean scan, in the projection's sparse sample grid. */
internal class BoardMotion(width: Int, height: Int, trayY: Int) {
    private val step = maxOf(4, width / 100)
    private val cols = (width + step - 1) / step
    private val top = height / 20
    private val watched = BooleanArray(cols * ((height + step - 1) / step))
    private var panels: IntArray? = null
    var panelCount = 0
        private set

    init {
        // Include empty slots and all tool buttons. Sheep can walk immediately
        // above the tray, even between the last few isolated tiles.
        val first = (trayY - top + step - 1) / step
        watched.fill(true, (first * cols).coerceIn(0, watched.size))
    }

    fun tile(x: Int, y: Int, size: Int, marked: Boolean = false) {
        // Stay inside the face. Its outer shadow can expose the background.
        val r = size * 43 / 100
        val left = ((x - r + step - 1) / step).coerceIn(0, cols)
        val right = ((x + r) / step + 1).coerceIn(left, cols)
        val start = maxOf(0, (y - r - top + step - 1) / step)
        val last = minOf(watched.size / cols - 1, (y + r - top) / step)
        for (row in start..last) watched.fill(true, row * cols + left, row * cols + right)
        if (marked) {
            // A recoloring icon shrinks inside a stationary gold frame.
            // Count changes per panel so isolated noise cannot add up across tiles.
            val ids = panels ?: IntArray(watched.size).also { panels = it }
            val id = ++panelCount
            for (row in start..last) ids.fill(id, row * cols + left, row * cols + right)
        }
    }

    fun panel(index: Int) = panels?.get(index) ?: 0

    // Little-endian RGBA. Keep the tile surround test aligned with light()
    // in vision.cpp so a newly dealt face outside the old boxes is noticed.
    private fun face(p: Int) = (p and 255) >= 227 && (p ushr 8 and 255) >= 237 &&
        (p ushr 16 and 255) in 187..223

    fun relevant(index: Int, before: Int, after: Int) =
        watched[index] || face(before) || face(after)
}

/** Count changes against the original sample, never against a rolling frame. */
internal class MotionCheck(private val settling: Boolean, private val board: BoardMotion?) {
    private var changes = 0
    private var strong = 0
    private var outside = 0
    private val panelChanges = IntArray((board?.panelCount ?: 0) + 1)

    inline fun changed(index: Int, p: Int, q: Int, ignored: () -> Boolean): Boolean {
        if (p == q) return false
        val delta = maxOf(abs((p and 255) - (q and 255)),
            abs((p ushr 8 and 255) - (q ushr 8 and 255)),
            abs((p ushr 16 and 255) - (q ushr 16 and 255)))
        if (delta <= 32 || ignored()) return false
        // The same regions remain valid after a scan that needs more evidence
        // of a pick. Keep the lower movement threshold then, even for pale art.
        if (board != null && !board.relevant(index, q, p)) {
            // Scene changes and large overlays must still invalidate a scan.
            return ++outside >= 480
        }
        // Pale artwork can move without ever crossing the strong threshold.
        val panel = board?.panel(index) ?: 0
        if (panel != 0 && ++panelChanges[panel] >= 6) return true
        changes++
        if (delta >= 120) strong++
        return changes >= 8 && (!settling || strong >= 4 || changes >= 48)
    }
}
