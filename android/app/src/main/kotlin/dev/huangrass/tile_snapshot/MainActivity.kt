package dev.huangrass.tile_snapshot

import android.app.Activity
import android.content.pm.PackageManager
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.media.projection.MediaProjectionConfig
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.ContentValues
import android.provider.MediaStore
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private var channel: MethodChannel? = null
    private var pending: MethodChannel.Result? = null
    private var pendingImage: ByteArray? = null
    private val saveImage = 3071
    private val overlayRequest = 3072
    private val projectionRequest = 3073
    private val notificationRequest = 3074
    private var starting = false

    private fun launchCapture() {
        try {
            if (!Settings.canDrawOverlays(this)) {
                startActivityForResult(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:$packageName")), overlayRequest)
                return
            }
            if (Build.VERSION.SDK_INT >= 33 &&
                checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
                !getPreferences(0).getBoolean("askedNotifications", false)) {
                getPreferences(0).edit().putBoolean("askedNotifications", true).apply()
                requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), notificationRequest)
                return
            }
            requestScreen()
        } catch (_: Exception) { cancelled("未能打开系统授权，请检查悬浮窗权限。") }
    }

    private fun requestScreen() {
        try {
            val manager = getSystemService(MediaProjectionManager::class.java)
            // A full display keeps screen and overlay coordinates in the same space.
            val request = if (Build.VERSION.SDK_INT >= 34)
                manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            else manager.createScreenCaptureIntent()
            startActivityForResult(request, projectionRequest)
        } catch (_: Exception) { cancelled("当前系统无法启动屏幕共享。") }
    }

    private fun cancelled(reason: String) {
        starting = false
        channel?.invokeMethod("liveStopped", reason)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == notificationRequest && starting) requestScreen()
    }

    override fun onStart() {
        super.onStart()
        LiveService.setForegroundApp(true)
    }

    override fun onStop() {
        LiveService.setForegroundApp(false)
        super.onStop()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.huangrass.tiles/images")
        LiveService.channel = channel
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "startLive" -> {
                    if (starting || LiveService.running != null) {
                        result.error("busy", null, null)
                    } else {
                        starting = true
                        result.success(null)
                        launchCapture()
                    }
                }
                "stopLive" -> {
                    starting = false
                    LiveService.running?.finishSession()
                    result.success(null)
                }
                "resumeLive" -> {
                    LiveService.running?.changePause(false)
                    result.success(null)
                }
                "refreshOpening" -> {
                    LiveService.running?.refreshOpening()
                    result.success(null)
                }
                "dataFolder" -> result.success(java.io.File(filesDir, "tile_memory").absolutePath)
                "openProject" -> {
                    val path = call.arguments as? String
                    if (path == null || !path.matches(Regex("(?:/releases(?:/tag/[0-9a-zA-Z.+_-]{1,100})?)?"))) {
                        result.error("invalid_path", null, null)
                    } else {
                        val url = Uri.parse("https://github.com/huanGrass/YangLeGeZhuShou$path")
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, url))
                            result.success(null)
                        } catch (_: Exception) { result.error("browser", null, null) }
                    }
                }
                "boardStable" -> {
                    val id = call.arguments as? Int
                    val live = LiveService.running
                    if (id == null || live == null) result.success(false)
                    else live.confirmBoard(id) { result.success(it) }
                }
                "errorPixels" -> {
                    val id = call.arguments as? Int
                    val live = LiveService.running
                    if (id == null || live == null) result.success(null)
                    else live.confirmError(id) { result.success(it) }
                }
                "saveImage" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name")
                    val mime = when {
                        name == "tile-appreciation.jpg" -> "image/jpeg"
                        name != null && name.matches(Regex("tile-[0-9]+[.]png")) -> "image/png"
                        else -> null
                    }
                    if (bytes == null || name == null || mime == null) {
                        result.error("invalid_image", null, null)
                    } else if (pending != null) {
                        result.error("busy", null, null)
                    } else if (Build.VERSION.SDK_INT >= 29) {
                        worker.execute {
                            val values = ContentValues().apply {
                                put(MediaStore.Images.Media.DISPLAY_NAME, name)
                                put(MediaStore.Images.Media.MIME_TYPE, mime)
                                put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/YangLeGeZhuShou")
                                put(MediaStore.Images.Media.IS_PENDING, 1)
                            }
                            val uri = runCatching {
                                contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                            }.getOrNull()
                            val ok = uri != null && runCatching {
                                writeImage(uri, bytes)
                                val publish = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
                                check(contentResolver.update(uri, publish, null, null) == 1)
                            }.isSuccess
                            if (!ok && uri != null) runCatching { contentResolver.delete(uri, null, null) }
                            reportSave(result, ok, "相册的 YangLeGeZhuShou 目录")
                        }
                    } else {
                        pending = result
                        pendingImage = bytes
                        try {
                            val request = Intent(Intent.ACTION_CREATE_DOCUMENT)
                                .addCategory(Intent.CATEGORY_OPENABLE).setType(mime)
                                .putExtra(Intent.EXTRA_TITLE, name)
                            startActivityForResult(request, saveImage)
                        } catch (_: Exception) {
                            pending = null
                            pendingImage = null
                            result.error("save", null, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun writeImage(uri: Uri, bytes: ByteArray) {
        require(uri.scheme == "content")
        requireNotNull(contentResolver.openOutputStream(uri)).use { it.write(bytes) }
    }

    private fun reportSave(result: MethodChannel.Result, ok: Boolean, location: String) {
        runOnUiThread {
            if (!isDestroyed) {
                if (ok) result.success(location) else result.error("save", null, null)
            }
        }
    }

    @Deprecated("Document picker result from FlutterActivity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == overlayRequest && starting) {
            if (Settings.canDrawOverlays(this)) launchCapture()
            else cancelled("请在系统设置中找到「羊了个助手」，允许显示在其他应用上层后再启动。")
            return
        }
        if (requestCode == projectionRequest && starting) {
            starting = false
            if (resultCode != Activity.RESULT_OK || data == null) {
                cancelled("未共享屏幕，提示未启动。")
                return
            }
            val service = Intent(this, LiveService::class.java).putExtra("consent", data)
            try {
                if (Build.VERSION.SDK_INT >= 26) startForegroundService(service) else startService(service)
            } catch (_: Exception) { cancelled("系统未允许启动前台服务，请回到助手重试。") }
            return
        }
        if (requestCode != saveImage) return
        val result = pending ?: return
        val bytes = pendingImage
        pending = null
        pendingImage = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || bytes == null) {
            result.success(null)
        } else {
            worker.execute {
                reportSave(result, runCatching { writeImage(uri, bytes) }.isSuccess, "所选位置")
            }
        }
    }

    override fun onDestroy() {
        if (LiveService.channel === channel) {
            LiveService.running?.finishSession()
            LiveService.channel = null
        }
        channel?.setMethodCallHandler(null)
        worker.shutdownNow()
        super.onDestroy()
    }
}

