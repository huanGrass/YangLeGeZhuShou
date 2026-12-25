// Compile together with BoardMotion.kt and run on the JVM. No device required.
package dev.huangrass.tile_snapshot

fun main() {
    val board = BoardMotion(900, 2000, 1590).apply {
        tile(225, 550, 90)
        tile(450, 1470, 108) // reserve
        tile(450, 550, 90, marked = true)
        tile(765, 550, 90, marked = true)
    }
    val grass = 0x88aa44
    val white = 0xffffff
    val face = 0xc8fff8 // packed RGBA, low byte first
    fun moves(x: Int, y: Int, color: Int = white, area: BoardMotion? = board,
              ignored: Boolean = false, side: Int = 7): Boolean {
        val check = MotionCheck(true, area)
        val first = ((y - 100) / 9) * 100 + x / 9
        for (j in 0 until side) for (i in 0 until side) {
            if (check.changed(first + j * 100 + i, color, grass) { ignored }) return true
        }
        return false
    }

    check(!moves(600, 500)) // moving decoration on grass
    check(!moves(600, 1525)) // just above the tray
    check(moves(600, 500, face)) // new tile in an empty place
    check(moves(600, 500, area = null)) // no trustworthy board yet
    check(moves(600, 500, side = 26)) // screen transition
    check(moves(198, 523)) // a tile is picked or covered
    check(!moves(198, 523, ignored = true)) // overlay exclusion
    check(moves(423, 1446))
    check(moves(756, 1603)) // rightmost slot, even when empty
    check(moves(441, 1792)) // tools

    // A pale icon changing size produces only moderate differences.
    val pale = 0xb8da74
    check(!moves(198, 523, pale, side = 6)) // ordinary face keeps the original threshold
    check(moves(423, 523, pale, side = 6))
    check(!moves(423, 523, pale, ignored = true, side = 6))
    check(!moves(423, 523, pale, side = 2))
    val noise = MotionCheck(true, board)
    for (col in listOf(50, 85)) for (i in -2..2)
        check(!noise.changed(50 * 100 + col + i, pale, grass) { false })
}
