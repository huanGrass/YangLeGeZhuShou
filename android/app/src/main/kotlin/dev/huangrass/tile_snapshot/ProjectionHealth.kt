package dev.huangrass.tile_snapshot

/** The system reports visibility, but never tells us why pixels are missing. */
internal enum class ProjectionProblem(val cause: String, val hint: String) {
    NO_FRAME("noFrame", "未收到画面，请回助手重新授权"),
    BLANK("projection", "画面为空，请检查屏幕共享保护"),
    BLURRED("blurredProjection", "共享画面模糊，疑似隐私保护"),
    COVERED("coveredProjection", "画面中部可能被遮挡，请检查共享保护"),
    HIDDEN("hiddenProjection", "共享内容不可见，请切回游戏"),
    UNKNOWN("noBoard", "未识别牌面，已进第二关请查看助手")
}

/** One retry budget and one deadline across changing off-board frames.
 * A static display may never send a second image. No polling after an alert. */
internal class ProjectionHealth(
    private val now: () -> Long,
    private val schedule: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
    private val interacting: () -> Boolean,
    private val reconnect: () -> Unit,
    private val report: (ProjectionProblem, Long) -> Unit
) {
    var problem: ProjectionProblem? = null
        private set
    private var reported: ProjectionProblem? = null
    val alerted get() = reported != null
    private var since = 0L
    private var attempted = false

    private val retry = Runnable { retryNow() }
    private val alarm = Runnable { diagnose() }
    private val clarify = Runnable {
        // The user may open a protected game after a long stay on the
        // launcher. Replace the generic advice only after a sustained mask.
        val current = problem
        if (reported == ProjectionProblem.UNKNOWN && current != null &&
            current != ProjectionProblem.UNKNOWN) {
            reported = current
            report(current, now() - since)
        }
    }

    fun watch(next: ProjectionProblem) {
        if (problem == null) {
            since = now()
            if (next != ProjectionProblem.HIDDEN) schedule(retry, 4_000L)
            schedule(alarm, 10_000L)
        } else if (reported == ProjectionProblem.UNKNOWN && next != problem) {
            cancel(clarify)
            if (next == ProjectionProblem.BLANK || next == ProjectionProblem.COVERED ||
                next == ProjectionProblem.BLURRED)
                schedule(clarify, 4_000L)
        }
        problem = next
    }

    fun retryNow() {
        if (problem == null || problem == ProjectionProblem.HIDDEN || attempted || alerted) return
        cancel(retry)
        if (interacting()) {
            schedule(retry, 500L)
            return
        }
        attempted = true
        reconnect()
    }

    private fun diagnose() {
        val current = problem ?: return
        if (alerted) return
        val elapsed = now() - since
        // Allow extra time to get past the launcher, loading screens and ads.
        if (current == ProjectionProblem.UNKNOWN && elapsed < 15_000L) {
            schedule(alarm, 15_000L - elapsed)
        } else if (interacting()) {
            schedule(alarm, 500L)
        } else {
            cancel(retry)
            reported = current
            report(current, elapsed)
        }
    }

    fun clear() {
        if (problem == null) return
        cancel(retry)
        cancel(alarm)
        cancel(clarify)
        problem = null
        attempted = false
        reported = null
    }
}
