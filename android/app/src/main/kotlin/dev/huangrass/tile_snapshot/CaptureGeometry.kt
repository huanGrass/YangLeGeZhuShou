package dev.huangrass.tile_snapshot

import java.nio.ByteBuffer
import kotlin.math.roundToInt

// Display and projection callbacks can arrive in either order. Older devices
// only report the display orientation. Never accept a cropped task as a turn.
internal class CaptureOrientation(private val screen: CaptureGeometry) {
    var landscape = false
    private var rotatedContent = false
    val suspended get() = landscape || rotatedContent

    fun resize(width: Int, height: Int): Boolean {
        rotatedContent = when {
            width == screen.width && height == screen.height -> false
            width == screen.height && height == screen.width -> true
            else -> return false
        }
        return true
    }
}

/** The projection and saved RGBA rows use screen pixels. Board coordinates,
 * the sparse motion grid and the overlay use the smaller scan dimensions. */
internal class CaptureGeometry(val width: Int, val height: Int) {
    val scanWidth = minOf(900, width)
    val scanHeight = (height * scanWidth.toDouble() / width).roundToInt()
    val dimensions = mapOf("w" to scanWidth, "h" to scanHeight,
        "captureWidth" to width, "captureHeight" to height)

    // Nearest source pixel to the centre used by the native bilinear filter.
    // Motion checks don't need to scale an entire frame on the main thread.
    fun sourceX(x: Int) = (2 * x + 1) * width / (2 * scanWidth)
    fun sourceY(y: Int) = (2 * y + 1) * height / (2 * scanHeight)

    fun maskedPixels(buffer: ByteBuffer, stride: Int, topInset: Int, bottomInset: Int): ByteArray {
        val src = buffer.duplicate()
        val row = width * 4
        require(stride >= row && (height - 1L) * stride + row <= src.limit())
        val bytes = ByteArray(row * height)
        val top = topInset.coerceIn(0, height)
        val bottom = (height - bottomInset).coerceIn(top, height)
        for (y in top until bottom) {
            src.position(y * stride)
            src.get(bytes, y * row, row)
        }
        return bytes
    }
}
