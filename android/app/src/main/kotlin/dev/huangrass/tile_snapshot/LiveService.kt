package dev.huangrass.tile_snapshot

import android.app.*
import android.content.*
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.graphics.PixelFormat
import android.graphics.Color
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
import kotlin.math.abs
import kotlin.math.roundToInt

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
    private var paused = false
    private var inGame = false
    private var closed = false
    private var revision = 0
    private var bank: ByteArray? = null
    private var screen = Point()
    private var width = 0
    private var height = 0
    private var signature: IntArray? = null
    private var deferred: Image? = null
    private var scanning = false
    private var held: Image? = null
    private var heldId = -1
    private var issueAfter = 0L

    private fun releaseFrame() {
        held?.close()
        held = null
        heldId = -1
    }

    // Only requested by Flutter on an error. The very same clean game
    // image used by scan() remains leased until that board's reply.
    // A still projection need not send another frame. Wait only on the
    // error path and invalidate the request on movement, pause or exit.
    fun confirmError(id: Int, reply: (ByteArray?) -> Unit) {
        main.postAtTime({
            if (closed || paused || inAssistant || id != revision || id != heldId) {
                reply(null)
            } else {
                // A failed pixel copy may still show the text, without a save
                // button. Only a superseded request returns null.
                reply(runCatching { errorPixels(id) }.getOrDefault(ByteArray(0)))
            }
        }, issueAfter)
    }

    private fun errorPixels(id: Int): ByteArray? {
        val image = held ?: return null
        if (closed || id != heldId) return null
        val plane = image.planes[0]
        val src = plane.buffer.duplicate()
        val row = width * 4
        val bytes = ByteArray(row * height)
        // Mask system bars. Preserve original dimensions for reproducing
        // failures, including the bottom of the game on tall phones.
        val bars = if (Build.VERSION.SDK_INT >= 30)
            getSystemService(WindowManager::class.java).maximumWindowMetrics.windowInsets
                .getInsetsIgnoringVisibility(android.view.WindowInsets.Type.systemBars())
            else null
        val top = ((bars?.top ?: screen.y / 22) * height / screen.y).coerceIn(0, height)
        val bottom = (height - (bars?.bottom ?: screen.y / 24) * height / screen.y).coerceIn(top, height)
        for (y in top until bottom) {
            src.position(y * plane.rowStride)
            src.get(bytes, y * row, row)
        }
        return bytes
    }
    private var pending = false
    private var lastRead = 0L
    private var settlingUntil = 0L
    private var active = false
    private val callback = object : MediaProjection.Callback() {
        override fun onStop() { finishSession("屏幕共享已停止。") }
        override fun onCapturedContentResize(width: Int, height: Int) {
            if (closed || display == null) return
            // A cropped task cannot safely be aligned with a full-display overlay.
            if (width != screen.x || height != screen.y)
                finishSession("共享区域变化，请竖屏启动并共享整个屏幕。")
        }
    }
    private val screenOff = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { finishSession("锁屏后已停止共享。") }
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
            if (Build.VERSION.SDK_INT >= 30) {
                val b = wm.maximumWindowMetrics.bounds
                screen = Point(b.width(), b.height())
            } else wm.defaultDisplay.getRealSize(screen)
            check(screen.x < screen.y)
            controls = FloatingControls(this, screen.x, screen.y, ::changePause) { finishSession() }
            width = minOf(900, screen.x)
            height = (screen.y * width.toDouble() / screen.x).roundToInt()
            val source = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 4)
            reader = source
            source.setOnImageAvailableListener({ scheduleRead() }, main)
            display = requireNotNull(projection.createVirtualDisplay("TileHints", width, height,
                resources.displayMetrics.densityDpi, DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                source.surface, null, main))
            val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
            if (Build.VERSION.SDK_INT >= 33) registerReceiver(screenOff, filter, RECEIVER_NOT_EXPORTED)
            else registerReceiver(screenOff, filter)
            active = true
            channel?.invokeMethod("liveStarted", null)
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
        if (newConfig.orientation == Configuration.ORIENTATION_LANDSCAPE) finishSession("请回到竖屏重新启动。")
    }

    private fun showControls() {
        if (closed || !active || inAssistant) return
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
        signature = null
        bank = null
        if (!keepLatest) {
            deferred?.close()
            deferred = null
        }
        hide()
    }

    private fun hide() {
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

    private fun refreshBank() {
        val version = revision
        channel?.invokeMethod("liveBank", null, object : Reply() {
            override fun success(result: Any?) {
                if (closed || version != revision) return
                bank = result as? ByteArray ?: return finishSession("无法读取本地图案，请重试。")
                scheduleRead()
            }
        })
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

    private external fun scan(data: ByteBuffer, w: Int, h: Int, stride: Int, refs: ByteArray): String?

    private fun readLatest() {
        lastRead = SystemClock.uptimeMillis()
        val fresh = reader?.acquireLatestImage()
        if (fresh != null) deferred?.close()
        val image = fresh ?: deferred ?: return
        deferred = null
        var handedOff = false
        try {
            val refs = bank
            if (closed || paused) return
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
            check(plane.pixelStride == 4)
            val pixels = plane.buffer.order(java.nio.ByteOrder.LITTLE_ENDIAN)
            // Ignore dragging. While a suggestion is displayed, keep checking
            // the board outside the menu so a move retires stale suggestions.
            if (controls?.touching == true || (layer == null && controls?.interacting == true)) return
            if (!changed(pixels, plane.rowStride)) return
            revision++
            if (layer != null) {
                hide()
                controls?.clearForFrame()
                signature = null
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
            issueAfter = SystemClock.uptimeMillis() + 1000
            val version = revision
            val obstructed = controls?.needsCleanFrame == true
            // Restore immediately after acquisition, before the planner runs.
            controls?.restoreAfterFrame()
            handedOff = true
            worker.execute {
                val serialized = runCatching { scan(pixels, width, height, plane.rowStride, refs) }.getOrNull()
                main.post {
                    if (closed) {
                        image.close()
                        return@post
                    }
                    held = image
                    heldId = version
                    val wait = when {
                        version != revision -> 0L
                        !serialized.isNullOrEmpty() && !serialized.startsWith("{\"error\":\"\"") -> 520L
                        else -> 160L
                    }
                    main.postDelayed({ deliver(version, serialized, obstructed) }, wait)
                }
            }
        } catch (_: Exception) { finishSession("读取屏幕失败，请重新启动。") }
        finally { if (!handedOff) image.close() }
    }

    // Keep a sparse, in-memory reference to the last clean frame. A static
    // projection need not emit identical frames. Any change during settling
    // invalidates the pending recommendation, even while the planner is busy.
    private fun changed(data: ByteBuffer, stride: Int): Boolean {
        val step = maxOf(4, width / 100)
        val cols = (width + step - 1) / step
        val next = IntArray(cols * ((height + step - 1) / step))
        val old = signature
        val control = controls?.takeIf { it.visible }
        control?.locate()
        var changes = 0
        var i = 0
        for (y in height / 20 until height * 96 / 100 step step) {
            for (x in 0 until width step step) {
                val p = data.getInt(y * stride + x * 4)
                next[i] = p
                if (old != null && p != old[i] && changes < 8) {
                    val q = old[i]
                    if ((abs(Color.red(p) - Color.red(q)) > 32 ||
                        abs(Color.green(p) - Color.green(q)) > 32 ||
                        abs(Color.blue(p) - Color.blue(q)) > 32) &&
                        layer?.ignoreChange(x, y) != true &&
                        control?.covers(x * screen.x / width, y * screen.y / height) != true) changes++
                }
                i++
            }
        }
        if (old != null && changes < 8) return false
        signature = next
        return true
    }

    private var waitingForBoard = false

    private fun deliver(version: Int, json: String?, obstructed: Boolean) {
        if (closed) return
        if (version != revision || inAssistant || paused) {
            releaseFrame()
            scanning = false
            if (deferred != null) scheduleRead()
            return
        }
        if (json == null) return finishSession("识别核心异常，请重新启动。")
        if (!json.startsWith("{")) {
            releaseFrame()
            scanning = false
            // The native filter found no game board. No pixels or other
            // screen contents are passed to the assistant in this state.
            if (!waitingForBoard) channel?.invokeMethod("liveWaiting", null)
            waitingForBoard = true
            inGame = false
            showControls()
            if (deferred != null) scheduleRead()
            return
        }
        // Before the first confirmed layout, or when the controls overlap
        // the board, take a clean frame. A docked tab in the margin can stay.
        if (obstructed) {
            releaseFrame()
            scanning = false
            if (controls?.interacting == true) {
                signature = null
                return
            }
            controls?.clearForFrame()
            signature = null
            deferred?.close()
            deferred = null
            settlingUntil = SystemClock.uptimeMillis() + 115
            scheduleRead()
            return
        }
        waitingForBoard = false
        channel?.invokeMethod("liveBoard", mapOf("id" to version, "json" to json), object : Reply() {
            override fun success(result: Any?) {
                if (closed) return
                releaseFrame()
                scanning = false
                if (deferred != null) scheduleRead()
                if (inAssistant || bank == null) return
                val data = result as? Map<*, *> ?: return
                (data["bank"] as? ByteArray)?.let { bank = it }
                if (version != revision) return
                inGame = data["marks"] != null
                showControls()
                if (closed || !inGame) return
                try {
                    val hints = HintLayer(this@LiveService, width, height, screen.x, screen.y, data)
                    controls?.boardAreas = hints.screenAreas
                    hints.show()
                    layer = hints
                } catch (_: Exception) { finishSession("无法显示提示，请检查悬浮窗权限。") }
            }
        })
    }

    fun finishSession(reason: String = "") {
        if (closed) return
        closed = true
        controls?.hide()
        controls = null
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
