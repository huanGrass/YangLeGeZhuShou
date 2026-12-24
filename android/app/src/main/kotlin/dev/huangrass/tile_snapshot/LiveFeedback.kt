package dev.huangrass.tile_snapshot

import android.os.Handler

/** Main-thread status only. No images or timers polling a static display. */
internal class LiveFeedback(
    private val main: Handler,
    private val display: (String, Boolean) -> Unit,
    private val remember: (String) -> Unit
) {
    private var pending: String? = null
    private var detail: String? = null
    private var warning = false
    private val alarm = Runnable {
        pending?.let {
            warning = true
            display(it, true)
            remember(if (detail.isNullOrBlank()) it else "$it。$detail")
        }
    }

    fun ready(text: String) {
        main.removeCallbacks(alarm)
        pending = null
        detail = null
        warning = false
        display(text, false)
    }

    fun holdForMenu() {
        if (!warning) ready("收起菜单后继续识别")
    }

    // A static screen may never produce a second frame. Arm once, even for
    // repeated reports of the same condition. Recovery cancels the alarm.
    fun waiting(text: String, reason: String, detail: String? = null) {
        this.detail = detail
        if (reason != pending) {
            main.removeCallbacks(alarm)
            pending = reason
            main.postDelayed(alarm, 3000L)
        }
        // Keep an existing warning readable while a retry is in flight,
        // particularly when the tap to open the controls causes a new frame.
        if (!warning) display(text, false)
    }
}
