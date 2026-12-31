// Compile with ProjectionHealth.kt. Virtual main-thread time, no sleeping.
package dev.huangrass.tile_snapshot

private class Frame : AutoCloseable {
    var closed = false
    override fun close() {
        check(!closed)
        closed = true
    }
}

fun main() {
    var now = 0L
    val pending = mutableMapOf<Runnable, Long>()
    fun advance(delta: Long) {
        val stop = now + delta
        while (true) {
            val entry = pending.minByOrNull { it.value } ?: break
            if (entry.value > stop) break
            now = entry.value
            pending.remove(entry.key)
            entry.key.run()
        }
        now = stop
    }

    var interacting = false
    var retries = 0
    val reports = mutableListOf<Pair<String, Long>>()
    val frames = mutableListOf<Frame?>()
    val health = ProjectionHealth<Frame>({ now }, { task, delay -> pending[task] = now + delay },
        { pending.remove(it) }, { interacting }, { retries++ },
        { problem, wait, frame ->
            check(frame?.closed != true)
            frames += frame
            reports += problem.cause to wait
        })

    for (problem in ProjectionProblem.entries) {
        retries = 0
        reports.clear()
        val first = Frame()
        health.watch(problem, first)
        advance(3999)
        check(retries == 0 && reports.isEmpty())
        advance(1)
        check(retries == if (problem == ProjectionProblem.HIDDEN) 0 else 1)
        val wait = if (problem == ProjectionProblem.UNKNOWN) 15000L else 10000L
        advance(wait - 4001)
        check(!health.alerted)
        advance(1)
        check(health.alerted && reports.single() == (problem.cause to wait))
        val unavailable = problem == ProjectionProblem.NO_FRAME || problem == ProjectionProblem.HIDDEN
        check(frames.last() === (if (unavailable) null else first))
        check(first.closed)
        repeat(120) {
            val ignored = Frame()
            health.watch(problem, ignored)
            check(ignored.closed)
            advance(1000)
        }
        check(pending.isEmpty() && reports.size == 1 && retries <= 1)
        health.clear()
    }

    // Blank and partially obscured frames alternate as system UI is drawn.
    retries = 0
    reports.clear()
    val moving = List(100) { Frame() }
    repeat(moving.size) {
        health.watch(if (it % 2 == 0) ProjectionProblem.BLANK else ProjectionProblem.COVERED, moving[it])
        if (it > 0) check(moving[it - 1].closed)
        advance(100)
    }
    check(reports.single() == ("coveredProjection" to 10000L) && retries == 1)
    check(frames.last() === moving.last() && moving.last().closed)
    health.clear()

    // Pause, returning to the assistant, rotation, a board or a stopped
    // projection cancel both callbacks, including after a successful retry.
    reports.clear()
    retries = 0
    for (delay in listOf(0L, 3999L, 4001L, 9999L)) {
        val pendingFrame = Frame()
        health.watch(ProjectionProblem.UNKNOWN, pendingFrame)
        advance(delay)
        health.clear()
        check(pendingFrame.closed)
        advance(60000)
        check(pending.isEmpty() && reports.isEmpty())
    }
    check(retries == 2)

    interacting = true
    health.watch(ProjectionProblem.BLANK)
    advance(5500)
    check(retries == 2)
    interacting = false
    advance(500)
    check(retries == 3)
    interacting = true
    advance(4500)
    check(reports.isEmpty())
    interacting = false
    advance(500)
    check(reports.single() == ("projection" to 11000L))
    health.clear()

    health.watch(ProjectionProblem.NO_FRAME)
    health.retryNow()
    health.retryNow()
    advance(5000)
    check(retries == 4)
    health.clear()
    check(pending.isEmpty())

    // A first frame after the retry must not buy a second reconnect.
    reports.clear()
    retries = 0
    health.watch(ProjectionProblem.NO_FRAME)
    advance(4200)
    health.watch(ProjectionProblem.UNKNOWN)
    advance(10800)
    check(retries == 1 && reports.single() == ("noBoard" to 15000L))
    health.watch(ProjectionProblem.COVERED)
    advance(3000)
    health.watch(ProjectionProblem.UNKNOWN)
    advance(1000)
    check(reports.size == 1)
    health.watch(ProjectionProblem.BLANK)
    advance(4000)
    check(reports.size == 2 && reports.last() == ("projection" to 23000L))
    health.watch(ProjectionProblem.UNKNOWN)
    health.watch(ProjectionProblem.BLANK)
    advance(20000)
    check(reports.size == 2 && retries == 1 && pending.isEmpty())
    health.clear()

    // A short blurred transition must not replace a launcher warning.
    // A persistent privacy blur should offer the specific sharing checks.
    reports.clear()
    health.watch(ProjectionProblem.UNKNOWN)
    advance(15000)
    val transient = Frame()
    health.watch(ProjectionProblem.BLURRED, transient)
    advance(3000)
    health.watch(ProjectionProblem.UNKNOWN)
    check(transient.closed)
    advance(1000)
    check(reports.single().first == "noBoard")
    val blurred = Frame()
    health.watch(ProjectionProblem.BLURRED, blurred)
    advance(4000)
    check(reports.last() == ("blurredProjection" to 23000L))
    check(frames.last() === blurred && blurred.closed)
    health.clear()
}
