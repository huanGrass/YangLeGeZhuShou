package dev.huangrass.tile_snapshot

import android.app.*
import android.content.*
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.graphics.PixelFormat
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.*
import android.provider.Settings
import android.view.WindowManager
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/** Screen sharing only lives as long as the user-started session and its Flutter engine. */
class LiveService : Service() {
    companion object {
        var channel: MethodChannel? = null
        var running: LiveService? = null
            private set
        private var inAssistant = true
        fun setForegroundApp(visible: Boolean) {
            inAssistant = visible
            running?.let {
                // onStop may arrive after the destination's only frame.
                it.invalidateFrame(keepLatest = !visible)
                it.controls?.hide()
                it.feedback.ready(if (it.paused) "已暂停识别" else "等待游戏画面")
                if (!visible) {
                    it.showControls()
                    if (!it.paused && !it.closed) it.refreshBank()
                }
            }
        }
    }
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var reader: ImageReader? = null
    private var layer: HintLayer? = null
    private var controls: FloatingControls? = null
    private val feedback = LiveFeedback(
        SystemClock::uptimeMillis, { task, delay -> main.postDelayed(task, delay) },
        { main.removeCallbacks(it) },
        { text, alert -> controls?.setStatus(text, alert) },
        { text, cause -> warn(text, cause) })
    private val health = ProjectionHealth(
        SystemClock::uptimeMillis, { task, delay -> main.postDelayed(task, delay) },
        { main.removeCallbacks(it) }, { controls?.interacting == true },
        ::reconnect, ::projectionWarning)
    private var contentVisible = true
    private var boardSeen = false
    // A fast tutorial may finish before the first stable frame reaches Dart.
    // Do not warn about continuous movement until we see a full deal, or the
    // planner confirms that a smaller board is already in play.
    private var awaitingDeal = true
    private var paused = false
    private var inGame = false
    private var closed = false
    private var revision = 0
    private var bank: ByteArray? = null
    private lateinit var screen: CaptureGeometry
    private lateinit var orientation: CaptureOrientation
    private var suspended = false
    private val scanWidth get() = screen.scanWidth
    private val scanHeight get() = screen.scanHeight
    private var signature: IntArray? = null
    private var scanArea: BoardMotion? = null
    private var deferred: Image? = null
    private var scanning = false
    private var held: Image? = null
    private var heldId = -1
    private var canExport = false
    // Keep one accepted game frame for a later overlay or re-scoring error.
    // Do not send screen pixels to Flutter on the normal hint path.
    private var accepted: Image? = null
    private var acceptedId = -1
    private var timer: LiveFrameTimer? = null

    private fun timings(id: Int): Map<String, Any> {
        val frame = timer?.takeIf { it.id == id }
        return feedback.counters() + (frame?.snapshot(SystemClock.uptimeMillis()) ?: emptyMap())
    }
    // Finish outstanding channel replies even when finishSession cancels
    // the service's capture callbacks. Otherwise Dart keeps waiting on a scan.
    private val validations = Handler(Looper.getMainLooper())

    private fun clearAccepted() {
        accepted?.close()
        accepted = null
        acceptedId = -1
    }

    fun storedPixels(id: Int): ByteArray? {
        if (closed || id != acceptedId) return null
        val image = accepted ?: return null
        return runCatching { maskedPixels(image) }.getOrNull()
    }

    private fun releaseFrame(keepMotion: Boolean = false, retain: Boolean = false) {
        if (!keepMotion) scanArea = null
        if (retain && canExport && heldId == revision) {
            clearAccepted()
            accepted = held
            acceptedId = heldId
            held = null
        }
        canExport = false
        held?.close()
        held = null
        heldId = -1
    }

    // A static projection need not emit another frame. Motion invalidates
    // the held scan by incrementing revision and queues the newer image.
    private fun whenStable(id: Int, quietMs: Long, reply: (Boolean) -> Unit) {
        validations.postAtTime({
            // A throttled read may already contain the end of the slide.
            if (pending && !closed && id == revision && id == heldId) readLatest()
            reply(!closed && !paused && !inAssistant && id == revision && id == heldId)
        }, (timer?.takeIf { it.id == id }?.start ?: 0L) + quietMs)
    }

    fun confirmBoard(id: Int, reply: (Boolean) -> Unit) = whenStable(id, 480L, reply)

    fun confirmError(id: Int, reply: (ByteArray?) -> Unit) {
        whenStable(id, 1000L) { stable ->
            // A failed pixel copy may still show the text, without a save
            // button. Only a superseded request returns null.
            reply(if (stable) runCatching { errorPixels(id) }.getOrDefault(ByteArray(0)) else null)
        }
    }

    private fun errorPixels(id: Int): ByteArray? {
        // A colour/shape guess alone never makes a screen exportable.
        if (!canExport) return ByteArray(0)
        val image = held ?: return null
        if (closed || id != heldId) return null
        return maskedPixels(image)
    }

    private fun maskedPixels(image: Image): ByteArray {
        val plane = image.planes[0]
        // Mask system bars. Preserve original dimensions for reproducing
        // failures, including the bottom of the game on tall phones.
        val bars = if (Build.VERSION.SDK_INT >= 30)
            getSystemService(WindowManager::class.java).maximumWindowMetrics.windowInsets
                .getInsetsIgnoringVisibility(android.view.WindowInsets.Type.systemBars())
            else null
        return screen.maskedPixels(plane.buffer, plane.rowStride,
            bars?.top ?: screen.height / 22, bars?.bottom ?: screen.height / 24)
    }
    private var pending = false
    private var lastRead = 0L
    private var settlingUntil = 0L
    private var active = false
    private val callback = object : MediaProjection.Callback() {
        override fun onStop() {
            finishSession("系统已停止共享，请回助手点「启动提示」，重新授权共享整个屏幕。")
        }
        override fun onCapturedContentVisibilityChanged(isVisible: Boolean) {
            if (closed || contentVisible == isVisible) return
            contentVisible = isVisible
            if (!active || inAssistant || paused || suspended) return
            // A content switch invalidates the old overlay and any late scan
            // replies. Keep the planner and its confirmed checkpoint.
            invalidateFrame(keepLatest = isVisible)
            clearAccepted()
            showControls()
            if (!closed) refreshBank()
        }
        override fun onCapturedContentResize(width: Int, height: Int) {
            if (closed || display == null) return
            // A cropped task cannot safely be aligned with a full-display overlay.
            if (!orientation.resize(width, height))
                finishSession("共享区域变化，请竖屏启动并共享整个屏幕。")
            else updateOrientation()
        }
    }
    private val screenOff = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            finishSession("锁屏后已停止共享。解锁后请点「启动提示」，重新授权共享整个屏幕。")
        }
    }

    override fun onBind(intent: Intent?) = null

    @Suppress("DEPRECATION")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "stop") {
            finishSession()
            return START_NOT_STICKY
        }
        if (active || closed) return START_NOT_STICKY
        running = this
        try {
            val consent = requireNotNull(intent?.getParcelableExtra<Intent>("consent"))
            val nm = getSystemService(NotificationManager::class.java)
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                nm.createNotificationChannel(NotificationChannel("live", "牌面提示", NotificationManager.IMPORTANCE_LOW))
                Notification.Builder(this, "live")
            } else Notification.Builder(this)
            val immutable = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            val stop = PendingIntent.getService(this, 1, Intent(this, LiveService::class.java).setAction("stop"), immutable)
            val open = PendingIntent.getActivity(this, 2, Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP), immutable)
            val notification = builder.setSmallIcon(R.drawable.tile_mono).setOngoing(true)
                .setContentTitle("选牌提示已开启").setContentText("正在本机识别屏幕，点此查看统计")
                .setContentIntent(open).addAction(R.drawable.ic_live, "停止共享", stop).build()
            if (Build.VERSION.SDK_INT >= 29)
                startForeground(16, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
            else startForeground(16, notification)
            check(channel != null && Settings.canDrawOverlays(this))
            System.loadLibrary("tiles")
            val projection = requireNotNull(getSystemService(MediaProjectionManager::class.java)
                .getMediaProjection(Activity.RESULT_OK, consent))
            this.projection = projection
            projection.registerCallback(callback, main)
            val wm = getSystemService(WindowManager::class.java)
            screen = if (Build.VERSION.SDK_INT >= 30) {
                val b = wm.maximumWindowMetrics.bounds
                CaptureGeometry(b.width(), b.height())
            } else {
                val size = Point()
                wm.defaultDisplay.getRealSize(size)
                CaptureGeometry(size.x, size.y)
            }
            check(screen.width < screen.height)
            orientation = CaptureOrientation(screen)
            controls = FloatingControls(this, screen.width, screen.height, ::changePause,
                ::menuClosed, ::saveDiagnostic, ::recheck) { finishSession() }
            // One retained board, one in-flight scan and a deferred frame
            // still leave two free slots for acquireLatestImage to drain.
            val source = ImageReader.newInstance(screen.width, screen.height, PixelFormat.RGBA_8888, 5)
            reader = source
            source.setOnImageAvailableListener({ scheduleRead() }, main)
            display = requireNotNull(projection.createVirtualDisplay("TileHints", screen.width, screen.height,
                resources.displayMetrics.densityDpi, DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                source.surface, null, main))
            val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
            if (Build.VERSION.SDK_INT >= 33) registerReceiver(screenOff, filter, RECEIVER_NOT_EXPORTED)
            else registerReceiver(screenOff, filter)
            active = true
            channel?.invokeMethod("liveStarted", mapOf("system" to "Android ${Build.VERSION.RELEASE}",
                "resolution" to "${screen.width}×${screen.height}"))
            if (!inAssistant) {
                showControls()
                if (!closed) refreshBank()
            }
        } catch (_: Exception) {
            finishSession("启动失败，请竖屏打开助手并检查屏幕共享和悬浮窗权限。")
        } catch (_: UnsatisfiedLinkError) { finishSession("当前设备无法加载识别模块。") }
        return START_NOT_STICKY
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (closed || !active || newConfig.orientation == Configuration.ORIENTATION_UNDEFINED) return
        orientation.landscape = newConfig.orientation == Configuration.ORIENTATION_LANDSCAPE
        updateOrientation()
    }

    private fun updateOrientation() {
        if (suspended == orientation.suspended) return
        suspended = orientation.suspended
        invalidateFrame()
        clearAccepted()
        controls?.hide()
        feedback.ready(if (suspended) "等待恢复竖屏" else if (paused) "已暂停识别" else "等待游戏画面")
        channel?.invokeMethod("liveLandscape", suspended)
        if (!suspended && !inAssistant) {
            showControls()
            if (!closed && !paused) refreshBank()
        }
    }

    private fun showControls() {
        if (closed || !active || inAssistant || suspended) return
        try {
            controls?.show(paused, inGame)
        } catch (_: Exception) {
            finishSession("无法显示悬浮球，请检查悬浮窗权限。")
        }
    }

    fun changePause(value: Boolean) {
        if (closed || !active || paused == value) return
        paused = value
        invalidateFrame()
        waitingForBoard = false
        feedback.ready(if (paused) "已暂停识别" else "等待游戏画面")
        try {
            // Detach the image sink while paused. Keep the original projection
            // and display so resuming never needs a second consent request.
            if (!value) reader?.acquireLatestImage()?.close()
            display?.surface = if (value) null else reader?.surface
        } catch (_: Exception) {
            finishSession("无法切换识别状态，已停止共享。")
            return
        }
        channel?.invokeMethod("livePaused", value)
        showControls()
        if (!paused && !inAssistant && !closed) refreshBank()
    }

    private fun invalidateFrame(keepLatest: Boolean = false) {
        revision++
        timer = null
        scanArea = null
        clearProjectionCheck()
        waitingForBoard = false
        boardSeen = false
        awaitingDeal = true
        inGame = false
        signature = null
        bank = null
        if (!keepLatest) {
            deferred?.close()
            deferred = null
        }
        hide()
    }

    private fun hide() {
        controls?.enableSave(false)
        if (layer != null) {
            runCatching { layer?.hide() }
            layer = null
            settlingUntil = SystemClock.uptimeMillis() + 115
        }
    }

    private abstract class Reply : MethodChannel.Result {
        override fun error(code: String, message: String?, details: Any?) = success(null)
        override fun notImplemented() = success(null)
    }

    private fun saveDiagnostic() {
        if (closed || paused || inAssistant || (layer?.diagnostic == null && !health.alerted)) return
        channel?.invokeMethod("saveDiagnostic", null, object : Reply() {
            override fun success(result: Any?) {
                val text = if (result == true) "诊断图已保存" else "保存未完成，可回助手重试"
                android.widget.Toast.makeText(this@LiveService, text, android.widget.Toast.LENGTH_SHORT).show()
            }
        })
    }

    private fun warn(text: String, cause: String?, projectionWait: Long? = null) {
        if (closed || paused || inAssistant) return
        val version = revision
        val elapsed = if (projectionWait == null) timings(version) else
            feedback.counters() + mapOf("wait" to projectionWait, "phase" to "projection",
                "projection" to projectionWait, "total" to projectionWait)
        // Only a timeout on this exact, identified game frame may attach an
        // image. Never substitute the last board for an empty projection.
        val pixels = if (cause == null || cause == "overlay") {
            if (heldId == version && canExport) runCatching { errorPixels(version) }.getOrNull()
            else storedPixels(version)
        } else null
        // A scan following a known board may still be running at the deadline.
        // Allow a text-only report in the app. The new screen is unverified,
        // so do not export it or put a diagnostic over it.
        val scanningOnly = cause == null && pixels == null && elapsed["phase"] == "scan" &&
            boardSeen && !awaitingDeal
        val details = screen.dimensions + mapOf("text" to text, "id" to version,
            "timing" to elapsed,
            "cause" to (cause ?: if (pixels != null || scanningOnly) "timeout" else null), "pixels" to pixels)
        channel?.invokeMethod("liveWarning", details, object : Reply() {
            override fun success(result: Any?) {
                if (scanningOnly) return
                val diagnostic = result as? Map<*, *> ?: return
                // No full-screen diagnostic over the launcher or other apps.
                // The floating menu can still save the text-only report.
                if (projectionWait != null) {
                    if (!closed && health.alerted) controls?.enableSave(true)
                    return
                }
                if (closed || paused || inAssistant || version != revision || layer != null) return
                val hints = HintLayer(this@LiveService, scanWidth, scanHeight, screen.width, screen.height,
                    mapOf("diagnostic" to diagnostic))
                runCatching { hints.show() }.onSuccess {
                    layer = hints
                    controls?.enableSave(true)
                }
            }
        })
    }

    private fun clearProjectionCheck() {
        if (health.problem == null) return
        if (health.alerted) {
            controls?.enableRetry(false)
            controls?.enableSave(false)
        }
        health.clear()
    }

    private fun watchProjection(problem: ProjectionProblem) {
        if (health.problem == null) feedback.ready(when (problem) {
            ProjectionProblem.NO_FRAME -> "等待共享画面"
            ProjectionProblem.HIDDEN -> "共享内容不可见，请切回游戏"
            else -> "等待游戏画面"
        })
        health.watch(problem)
    }

    private fun projectionWarning(problem: ProjectionProblem, elapsed: Long) {
        if (closed || paused || suspended || inAssistant) return
        controls?.setStatus(problem.hint, true)
        controls?.enableRetry(problem != ProjectionProblem.HIDDEN)
        android.widget.Toast.makeText(this, problem.hint, android.widget.Toast.LENGTH_LONG).show()
        warn(problem.hint, problem.cause, elapsed)
    }

    private fun reconnect() {
        if (closed || paused || suspended || inAssistant || !contentVisible || bank == null) return
        val failure = "无法恢复共享。请回助手点「启动提示」，重新授权共享整个屏幕。"
        try {
            // Reattach the existing sink. Never reuse the consent token or
            // close a reader whose planes may still be used by the worker.
            val target = requireNotNull(display)
            val surface = requireNotNull(reader).surface
            if (!scanning) signature = null
            controls?.setStatus("正在重新连接共享画面", false)
            target.surface = null
            // Back-to-back requests can be merged by the display service.
            // Give it a composition cycle before attaching the sink again.
            main.postDelayed({
                if (closed || paused || display !== target) return@postDelayed
                try {
                    target.surface = surface
                    scheduleRead()
                } catch (_: Exception) {
                    finishSession(failure)
                }
            }, 100L)
        } catch (_: Exception) {
            finishSession(failure)
        }
    }

    private fun recheck() {
        if (!health.alerted || closed || paused || suspended || inAssistant || !contentVisible) return
        clearProjectionCheck()
        channel?.invokeMethod("liveWaiting", null)
        watchProjection(ProjectionProblem.NO_FRAME)
        health.retryNow()
    }

    private fun refreshBank() {
        if (suspended) return
        if (!contentVisible) {
            channel?.invokeMethod("liveWaiting", null)
            watchProjection(ProjectionProblem.HIDDEN)
            return
        }
        val version = revision
        feedback.waiting("正在加载图案", "读取本地图案超时")
        channel?.invokeMethod("liveBank", null, object : Reply() {
            override fun success(result: Any?) {
                if (closed || version != revision) return
                bank = result as? ByteArray ?: return finishSession("无法读取本地图案，请重试。")
                watchProjection(ProjectionProblem.NO_FRAME)
                scheduleRead()
            }
        })
    }

    // A published map arrived after the first hint. Removing the old
    // overlay supplies a fresh frame even on a completely static board.
    fun refreshOpening() {
        if (closed || paused || inAssistant || layer == null || scanning) return
        hide()
        controls?.clearForFrame()
        signature = null
        scheduleRead()
    }

    private fun menuClosed() {
        if (closed || paused || inAssistant || bank == null || layer != null) return
        // A drag or open menu can consume the only frame of a static board.
        signature = null
        scheduleRead()
    }

    private fun scheduleRead() {
        if (pending || closed) return
        pending = true
        main.postAtTime({
            pending = false
            if (!closed) {
                if (SystemClock.uptimeMillis() < settlingUntil) scheduleRead()
                else readLatest()
            }
        }, maxOf(settlingUntil, lastRead + 135))
    }

    private external fun scan(data: ByteBuffer, sourceWidth: Int, sourceHeight: Int, stride: Int,
                              scanWidth: Int, scanHeight: Int, refs: ByteArray): String?

    private fun readLatest() {
        lastRead = SystemClock.uptimeMillis()
        val fresh = reader?.acquireLatestImage()
        if (fresh != null) deferred?.close()
        val image = fresh ?: deferred ?: return
        deferred = null
        var handedOff = false
        try {
            val refs = bank
            if (closed || paused || suspended || !contentVisible) return
            // Keep at most one pending projection buffer. The display may
            // already be static by the time the engine supplies its bank.
            if (inAssistant || refs == null) {
                deferred = image
                handedOff = true
                return
            }
            if (!Settings.canDrawOverlays(this) || getSystemService(KeyguardManager::class.java).isKeyguardLocked) {
                finishSession("屏幕已锁定或悬浮窗权限被关闭。")
                return
            }
            val plane = image.planes[0]
            check(image.width == screen.width && image.height == screen.height && plane.pixelStride == 4)
            val pixels = plane.buffer.order(java.nio.ByteOrder.LITTLE_ENDIAN)
            // Ignore dragging. While a suggestion is displayed, keep checking
            // the board outside the menu so a move retires stale suggestions.
            if (controls?.touching == true || (layer == null && controls?.interacting == true)) return
            if (health.problem == ProjectionProblem.NO_FRAME) {
                if (health.alerted) {
                    channel?.invokeMethod("liveWaiting", null)
                    clearProjectionCheck()
                }
                // The first image may itself be masked. Keep the original
                // retry budget until the scanner confirms a game layout.
                watchProjection(ProjectionProblem.UNKNOWN)
                controls?.setStatus("等待游戏画面", false)
            }
            // A slow scan may still be locating the tiles. Compare the latest
            // buffer once its regions are available, before delivering advice.
            if (scanning && held == null) {
                deferred = image
                handedOff = true
                return
            }
            if (!changed(pixels, plane.rowStride)) return
            scanArea = null
            revision++
            if (boardSeen && !awaitingDeal) feedback.waiting("等待牌面稳定", "画面持续变化，等待稳定")
            if (layer != null) {
                hide()
                controls?.clearForFrame()
                signature = null
                deferred?.close()
                deferred = null
                watchProjection(ProjectionProblem.NO_FRAME)
                scheduleRead()
                return
            }
            if (scanning) {
                deferred = image
                handedOff = true
                signature = null
                return
            }
            scanning = true
            val version = revision
            feedback.scanStarted()
            val frame = LiveFrameTimer(version, SystemClock.uptimeMillis())
            timer = frame
            val checkDeal = awaitingDeal
            val samples = signature
            val obstructed = controls?.needsCleanFrame == true
            val tabVisible = controls?.visible == true
            // Restore immediately after acquisition, before the planner runs.
            controls?.restoreAfterFrame()
            handedOff = true
            worker.execute {
                val serialized = runCatching {
                    if (samples != null && FloatingControls.menuInFrame(samples, scanWidth)) "menu"
                    else scan(pixels, screen.width, screen.height, plane.rowStride, scanWidth, scanHeight, refs)
                }.getOrNull()
                // A tutorial has at most nine playable tiles. Resume motion
                // diagnostics on a larger deal even if it never settles.
                val parsed = if (serialized?.startsWith("{") == true)
                    runCatching { org.json.JSONObject(serialized) }.getOrNull() else null
                val board = parsed?.takeIf { it.optString("error") == "" }
                val nextDeal = checkDeal && (board?.optJSONArray("cards")?.length() ?: 0) > 9
                val area = board?.let { runCatching { motionArea(it) }.getOrNull() }
                val tray = parsed?.let {
                    val span = it.optInt("trayWidth")
                    val top = it.optInt("trayY")
                    val left = it.optInt("left") + (it.optInt("playWidth") - span) / 2
                    if (span in 140..scanWidth && left in 0..(scanWidth - span) &&
                        top in (scanHeight / 2)..(scanHeight - span / 7)) {
                        TrayProbe(left, top, span, pixels, plane.rowStride, screen)
                    } else null
                }
                main.post {
                    if (closed) {
                        image.close()
                        return@post
                    }
                    held = image
                    heldId = version
                    canExport = parsed?.optBoolean("offBoard", true) == false
                    if (version == revision) {
                        frame.enter("settle", SystemClock.uptimeMillis())
                        scanArea = area
                        if (deferred != null) scheduleRead()
                    }
                    // Even superseded scans can establish game evidence while
                    // animations continuously invalidate results. Never report
                    // movement in arbitrary apps as a recognition failure.
                    if (!inAssistant && !paused && bank === refs && serialized?.startsWith("{") == true) {
                        clearProjectionCheck()
                        boardSeen = true
                        if (nextDeal) awaitingDeal = false
                        if (controls?.interacting != true) {
                            if (awaitingDeal) feedback.ready("等待牌面稳定")
                            else feedback.waiting("等待牌面稳定", "画面持续变化，等待稳定")
                        }
                    } else if (version != revision && bank === refs && !boardSeen &&
                        (serialized == "" || serialized == "blank")) {
                        // A moving non-game screen can supersede every deliver().
                        checkMissingBoard(serialized, samples)
                    }
                    val wait = when {
                        version != revision -> 0L
                        serialized?.startsWith("{") == true && !serialized.startsWith("{\"error\":\"\"") -> 520L
                        else -> 160L
                    }
                    // A failed layout cannot certify the old tab position.
                    val needsCleanFrame = obstructed || (tabVisible && board == null)
                    main.postDelayed({ deliver(frame, serialized, needsCleanFrame, tray) }, wait)
                }
            }
        } catch (_: Exception) { finishSession("读取屏幕失败，请重新启动。") }
        finally { if (!handedOff) image.close() }
    }

    // Use this scan's coordinates, not those of the previous recommendation.
    // Unknown frames retain the full-screen motion check.
    private fun motionArea(board: org.json.JSONObject): BoardMotion? {
        board.optJSONArray("grid")?.let { grid ->
            // The fuse keeps moving while the route is being calculated.
            // Monitor the numbers and empty cells, excluding the header.
            val area = BoardMotion(scanWidth, scanHeight, scanHeight)
            val size = grid.getInt(2) / 10
            for (row in 0 until 16) for (col in 0 until 10) {
                area.tile(grid.getInt(0) + (2 * col + 1) * grid.getInt(2) / 20,
                    grid.getInt(1) + (2 * row + 1) * grid.getInt(3) / 32, size)
            }
            return area
        }
        val tray = board.getInt("trayY")
        val cards = board.getJSONArray("cards")
        if (tray !in 1 until scanHeight || cards.length() == 0) return null
        val area = BoardMotion(scanWidth, scanHeight, tray)
        val observed = board.getJSONArray("observed")
        for (i in 0 until cards.length()) {
            val tile = cards.getJSONArray(i)
            val card = observed.getJSONObject(i)
            val x = tile.getInt(0)
            val y = tile.getInt(1)
            val size = tile.getInt(2)
            area.tile(x, y, size, card.optBoolean("marked"))
            // A slide may only change the exposed strips behind an identical
            // top. The recognizer reports their offsets in eighths of a tile.
            val path = card.optJSONObject("stack")?.optJSONArray("path")
            if (path != null) {
                for (j in 1 until path.length()) {
                    val offset = path.getJSONArray(j)
                    area.tile(x + offset.getInt(0) * size / 8, y + offset.getInt(1) * size / 8, size)
                }
            } else card.optJSONObject("rim")?.let { rim ->
                for (j in 1 until rim.getInt("count"))
                    area.tile(x + j * rim.getInt("dx") * size / 8, y, size)
            }
        }
        for (i in cards.length() until observed.length()) {
            val tile = observed.getJSONObject(i)
            area.tile(tile.getInt("x"), tile.getInt("y"), board.getInt("pitch"))
        }
        return area
    }

    // A static projection need not emit identical frames. Hold the reference
    // until the board moves, even while animals cross the empty background.
    private fun changed(data: ByteBuffer, stride: Int): Boolean {
        val step = maxOf(4, scanWidth / 100)
        val cols = (scanWidth + step - 1) / step
        val next = IntArray(cols * ((scanHeight + step - 1) / step))
        val old = signature
        val control = controls?.takeIf { it.visible }
        control?.locate()
        val check = MotionCheck(scanning && layer == null, scanArea)
        var changed = old == null
        var i = 0
        for (y in scanHeight / 20 until scanHeight * 96 / 100 step step) {
            val sy = screen.sourceY(y)
            for (x in 0 until scanWidth step step) {
                val sx = screen.sourceX(x)
                val p = data.getInt(sy * stride + sx * 4)
                next[i] = p
                if (old != null && !changed) {
                    changed = check.changed(i, p, old[i]) {
                        layer?.ignoreChange(x, y) == true ||
                            control?.covers(sx, sy) == true
                    }
                }
                i++
            }
        }
        if (!changed && control?.interacting != true) {
            changed = layer?.tray?.changed(data, stride) { x, y ->
                control?.covers(x, y) == true
            } == true
        }
        if (!changed) return false
        val current = layer
        if (old != null && current != null && current.keepNumbers(old, next, { skipped ->
                channel?.invokeMethod("liveProgress", mapOf("id" to revision, "skipped" to skipped))
            }) {
                if (layer === current) refreshOpening()
            }) return false
        signature = next
        return true
    }

    private var waitingForBoard = false

    private fun checkMissingBoard(json: String, samples: IntArray?) {
        fun covered(x: Int, y: Int) =
            controls?.covers(screen.sourceX(x), screen.sourceY(y)) == true
        val problem = when {
            json == "blank" || (samples != null &&
                ProjectionCheck.blank(samples, scanWidth, scanHeight, ::covered)) -> ProjectionProblem.BLANK
            samples != null && ProjectionCheck.coveredCentre(samples, scanWidth, scanHeight, ::covered) ->
                ProjectionProblem.COVERED
            else -> ProjectionProblem.UNKNOWN
        }
        if (!waitingForBoard) channel?.invokeMethod("liveWaiting", null)
        waitingForBoard = true
        boardSeen = false
        awaitingDeal = true
        watchProjection(problem)
    }

    private fun deliver(frame: LiveFrameTimer, json: String?, obstructed: Boolean, tray: TrayProbe?) {
        if (closed) return
        val version = frame.id
        if (version != revision || inAssistant || paused) {
            releaseFrame()
            scanning = false
            if (deferred != null) scheduleRead()
            return
        }
        if (json == null) return finishSession("识别核心异常，请重新启动。")
        if (json == "menu") {
            releaseFrame()
            scanning = false
            if (health.problem == null) feedback.holdForMenu()
            if (deferred != null) scheduleRead()
            return
        }
        if (!json.startsWith("{")) {
            frame.enter("projection", SystemClock.uptimeMillis())
            clearAccepted()
            releaseFrame()
            scanning = false
            // The native filter found no game board. No pixels or other
            // screen contents are passed to the assistant in this state.
            // The regular recognizer always runs first. Only an unrecognized
            // projection can reach the overlay-aware fallback, never a board.
            checkMissingBoard(json, signature)
            inGame = false
            showControls()
            if (deferred != null) scheduleRead()
            return
        }
        // Before the first confirmed layout, or when the controls overlap
        // the board, take a clean frame. A docked tab in the margin can stay.
        if (obstructed || controls?.interacting == true) {
            releaseFrame(retain = controls?.interacting != true)
            scanning = false
            if (controls?.interacting == true) {
                feedback.holdForMenu()
                signature = null
                return
            }
            controls?.clearForFrame(force = true)
            frame.enter("uncovered", SystemClock.uptimeMillis())
            watchProjection(ProjectionProblem.NO_FRAME)
            signature = null
            deferred?.close()
            deferred = null
            settlingUntil = SystemClock.uptimeMillis() + 115
            scheduleRead()
            return
        }
        waitingForBoard = false
        frame.enter("flutter", SystemClock.uptimeMillis())
        feedback.waiting(if (json.startsWith("{\"error\":\"\"")) "已识别牌面，正在计算" else "正在核对牌面",
            "未收到评分结果")
        channel?.invokeMethod("liveBoard", screen.dimensions + mapOf("id" to version,
            "json" to json, "timing" to timings(version)), object : Reply() {
            override fun success(result: Any?) {
                if (closed) return
                val data = result as? Map<*, *>
                val settling = data?.get("settling") == true
                // Error and delayed-pick replies already own their pixels in
                // Dart. Keep the native image only for a possible later error.
                val retain = !settling && data?.get("diagnostic") == null && data?.get("intro") != true
                if (version == revision && !retain) clearAccepted()
                // Keep only the sample grid while awaiting a pick. Otherwise
                // walking animals can restart verification and hide its warning.
                releaseFrame(keepMotion = version == revision && settling, retain = retain)
                scanning = false
                if (deferred != null) scheduleRead()
                if (inAssistant || bank == null) return
                if (data == null) {
                    if (version == revision) {
                        frame.enter("retry", SystemClock.uptimeMillis())
                        feedback.waiting("等待重新识别", "未收到评分结果")
                    }
                    return
                }
                (data["bank"] as? ByteArray)?.let { bank = it }
                if (version != revision) return
                // A slow planner may have finished after its timeout banner.
                if (layer?.diagnostic != null) hide()
                awaitingDeal = data["intro"] == true
                inGame = settling || data["marks"] != null
                showControls()
                if (closed) return
                if (settling) {
                    frame.enter("move", SystemClock.uptimeMillis())
                    // Only a header after timeout. Keep watching the full stack.
                    if (data["payout"] == true) {
                        feedback.ready("等待闪电奖励结算")
                    } else {
                        feedback.waiting("等待牌面稳定", "核对取牌未恢复，建议在游戏中重开", cause = "move")
                    }
                    return
                }
                if (!inGame) {
                    feedback.ready(if (awaitingDeal) "已跳过第一关，等待第二关" else "等待游戏画面")
                    return
                }
                val issue = data["issue"] as? String
                frame.enter("draw", SystemClock.uptimeMillis())
                try {
                    val hints = HintLayer(this@LiveService, scanWidth, scanHeight, screen.width, screen.height, data, tray)
                    controls?.boardAreas = hints.screenAreas
                    feedback.waiting("正在显示提示", "悬浮提示未完成绘制", cause = "overlay")
                    hints.onFirstDraw = {
                        if (!closed && layer === hints && version == revision) {
                            frame.enter("done", SystemClock.uptimeMillis())
                            if (issue != null) {
                                channel?.invokeMethod("liveDrawn", mapOf("id" to version,
                                    "timing" to timings(version)))
                                feedback.waiting("正在核对牌面", issue, data["detail"] as? String)
                            } else if (data["tenScore"] != null) {
                                feedback.ready("合了个十 · 预计 ${data["tenScore"]} 分")
                            } else feedback.ready("已显示提示 · ${data["count"]} 张可选")
                        }
                    }
                    hints.show()
                    layer = hints
                    controls?.enableSave(hints.diagnostic != null)
                } catch (_: Exception) {
                    frame.enter("drawFailed", SystemClock.uptimeMillis())
                    inGame = false
                    showControls()
                    if (!closed) feedback.waiting("正在显示提示", "悬浮提示显示失败，请检查权限", cause = "overlay")
                }
            }
        })
    }

    fun finishSession(reason: String = "") {
        if (closed) return
        if (!inAssistant && reason.isNotEmpty()) {
            android.widget.Toast.makeText(this, reason, android.widget.Toast.LENGTH_LONG).show()
        }
        closed = true
        controls?.hide()
        controls = null
        clearAccepted()
        releaseFrame()
        invalidateFrame()
        if (running === this) running = null
        if (active) runCatching { unregisterReceiver(screenOff) }
        main.removeCallbacksAndMessages(null)
        reader?.setOnImageAvailableListener(null, null)
        display?.release()
        val source = reader
        // Closing the reader invalidates every direct plane. Wait for scan().
        worker.execute { source?.close() }
        worker.shutdown()
        projection?.unregisterCallback(callback)
        projection?.stop()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        channel?.invokeMethod("liveStopped", reason)
    }

    override fun onDestroy() {
        finishSession()
        super.onDestroy()
    }
}
