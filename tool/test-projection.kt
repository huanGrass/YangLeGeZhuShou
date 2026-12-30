// Compile with ProjectionCheck.kt and run on the JVM.
package dev.huangrass.tile_snapshot

fun main() {
    val width = 900
    val height = 2000
    val samples = IntArray(100 * 223)
    fun control(x: Int, y: Int) = x in 765..885 && y in 400..520
    for (background in listOf(0, 0xffffff, 0x282828)) {
        samples.fill(background)
        var i = 0
        for (y in 100 until 1920 step 9) for (x in 0 until 900 step 9) {
            if (control(x, y)) samples[i] = 0x45560c
            if (y < 200 || y >= 1840) samples[i] = 0x875e2d
            i++
        }
        check(!ProjectionCheck.blank(samples, width, height) { _, _ -> false })
        check(ProjectionCheck.blank(samples, width, height, ::control))
        samples.fill(0x83f1c1, 5500, 6500)
        check(!ProjectionCheck.blank(samples, width, height, ::control))
        check(!ProjectionCheck.coveredCentre(samples, width, height, ::control))
        samples.fill(background, 6300, 6500)
        check(ProjectionCheck.coveredCentre(samples, width, height, ::control))
    }
    samples.fill(0x257823)
    check(!ProjectionCheck.blank(samples, width, height, ::control))
    // Outside the mask both the status bar and the launcher are colourful.
    // A central lock icon and the edge control must not defeat this check.
    for (i in samples.indices) {
        val x = i % 100 * 9
        val y = 100 + i / 100 * 9
        samples[i] = when {
            control(x, y) -> 0x45560c
            x in 400..500 && y in 950..1050 -> 0xffffff
            x in 150..750 && y in 500..1500 -> 0x939393
            else -> i * 167
        }
    }
    check(!ProjectionCheck.blank(samples, width, height, ::control))
    check(ProjectionCheck.coveredCentre(samples, width, height, ::control))
    check(!ProjectionCheck.coveredCentre(samples, width, height) { _, _ -> true })
    for (i in samples.indices) samples[i] = i * 167
    check(!ProjectionCheck.coveredCentre(samples, width, height, ::control))
}
