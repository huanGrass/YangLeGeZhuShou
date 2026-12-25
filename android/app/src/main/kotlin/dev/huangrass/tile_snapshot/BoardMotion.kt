package dev.huangrass.tile_snapshot

import kotlin.math.abs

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
        if (settling && board != null && !board.relevant(index, q, p)) {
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
