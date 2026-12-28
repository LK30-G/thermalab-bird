package io.github.thezenox.thermalab

import android.content.ComponentName
import android.content.pm.PackageManager
import android.content.ContentValues
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.view.KeyEvent
import android.view.OrientationEventListener
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

class MainActivity : FlutterActivity() {
    private var probe: RearProbe? = null
    private var resumed = false
    private lateinit var keyChannel: MethodChannel
    private var volumeKeysEnabled = false
    private val capturedVolumeKeys = mutableSetOf<Int>()

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode in capturedVolumeKeys) return true
        if (resumed && volumeKeysEnabled && event.repeatCount == 0) {
            val action = when (keyCode) {
                KeyEvent.KEYCODE_VOLUME_UP -> "volume_up"
                KeyEvent.KEYCODE_VOLUME_DOWN -> "volume_down"
                else -> null
            }
            if (action != null) {
                capturedVolumeKeys.add(keyCode)
                keyChannel.invokeMethod(action, null)
                return true
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
        if (capturedVolumeKeys.remove(keyCode)) return true
        return super.onKeyUp(keyCode, event)
    }
    private var orientationListener: OrientationEventListener? = null
    private val videoLock = Any()
    private var videoDestroyed = false
    private var encoder: VideoEncoder? = null

    private fun takeEncoder(): VideoEncoder? = synchronized(videoLock) {
        encoder.also { encoder = null }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A live camera view: keep the screen on while the app is in front.
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    private val launchers by lazy {
        mapOf(
            "ironbow" to "LauncherIronbow",
            "lens" to "LauncherLens",
            "scops_ironbow" to "LauncherScopsIronbow",
            "scops_forest" to "LauncherScopsForest",
        ).mapValues { ComponentName(packageName, "io.github.thezenox.thermalab." + it.value) }
    }

    private fun currentIcon(): String = launchers.entries.firstOrNull {
        packageManager.getComponentEnabledSetting(it.value) ==
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED
    }?.key ?: "ironbow"

    private fun selectIcon(id: String) {
        val target = requireNotNull(launchers[id])
        // Enable first so an interrupted update never removes the last launcher.
        for (alias in listOf(target) + (launchers.values - target)) {
            val state = if (alias == target) PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                else PackageManager.COMPONENT_ENABLED_STATE_DISABLED
            if (packageManager.getComponentEnabledSetting(alias) != state) {
                packageManager.setComponentEnabledSetting(alias, state, PackageManager.DONT_KILL_APP)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        probe = RearProbe(this, flutterEngine) { resumed }
        MethodChannel(messenger, "t2s_thermal/icon").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "getIcon" -> result.success(currentIcon())
                    "setIcon" -> {
                        selectIcon(call.arguments as String)
                        result.success(currentIcon())
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("icon_failed", e.message, null)
            }
        }

        keyChannel = MethodChannel(messenger, "t2s_thermal/keys")
        keyChannel.setMethodCallHandler { call, result ->
            if (call.method == "setVolumeKeysEnabled") {
                volumeKeysEnabled = call.arguments == true
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
        EventChannel(messenger, "t2s_thermal/orientation")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    orientationListener?.disable()
                    var currentTurns = 0
                    orientationListener = object : OrientationEventListener(this@MainActivity) {
                        override fun onOrientationChanged(angle: Int) {
                            val turns = when (angle) {
                                in 330..359, in 0..30 -> 0
                                in 60..120 -> 3
                                in 150..210 -> 2
                                in 240..300 -> 1
                                else -> currentTurns
                            }
                            if (turns != currentTurns) {
                                currentTurns = turns
                                events.success(turns)
                            }
                        }
                    }.also { if (resumed && it.canDetectOrientation()) it.enable() }
                }

                override fun onCancel(arguments: Any?) {
                    orientationListener?.disable()
                    orientationListener = null
                }
            })
        MethodChannel(messenger, "t2s_thermal/storage", io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler { call, result ->
                if (call.method != "saveToDownloads") {
                    result.notImplemented()
                } else {
                    try {
                        result.success(saveToDownloads(
                            requireNotNull(call.argument<String>("filename")),
                            requireNotNull(call.argument<String>("mimeType")),
                            requireNotNull(call.argument<ByteArray>("bytes")),
                            call.argument<String>("subfolder") ?: "thermaLab_Bird",
                        ))
                    } catch (e: Exception) {
                        result.error("storage", e.message, null)
                    }
                }
            }
        MethodChannel(
            messenger,
            "t2s_thermal/video",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        )
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "start" -> {
                            val path = requireNotNull(call.argument<String>("path"))
                            require(path.isNotBlank())
                            val width = requireNotNull(call.argument<Int>("width"))
                            val height = requireNotNull(call.argument<Int>("height"))
                            // The channel queue is serial. Only destruction can race start.
                            synchronized(videoLock) {
                                check(!videoDestroyed && encoder == null) { "Video encoder unavailable" }
                            }
                            val next = VideoEncoder(path, width, height, call.argument<Int>("fps") ?: 15)
                            // Destruction can race with construction on the task queue.
                            val accepted = synchronized(videoLock) {
                                if (!videoDestroyed) encoder = next
                                !videoDestroyed
                            }
                            if (!accepted) {
                                next.finish()
                                throw IllegalStateException("Activity destroyed")
                            }
                            result.success(null)
                        }
                        "frame" -> {
                            val bytes = call.arguments as? ByteArray
                                ?: throw IllegalArgumentException("Expected RGBA bytes")
                            val active = synchronized(videoLock) { encoder }
                            active?.addFrame(bytes)
                            result.success(null)
                        }
                        "stop" -> {
                            val active = takeEncoder()
                            if (active == null) {
                                result.success(null)
                            } else {
                                val path = active.finish()
                                if (path == null) {
                                    result.error("no_frames", "No frames were recorded", null)
                                } else {
                                    result.success(path)
                                }
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("video", e.message, null)
                }
            }
    }

    private fun saveToDownloads(filename: String, mimeType: String, bytes: ByteArray, subfolder: String): String {
        for (segment in listOf(filename, subfolder)) {
            require(segment.isNotBlank() && segment != "." && segment != ".." && '/' !in segment && '\\' !in segment)
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            val downloads = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
                ?: throw IOException("App downloads directory unavailable")
            val folder = File(downloads, subfolder)
            if (!folder.isDirectory && !folder.mkdirs()) throw IOException("Cannot create ${folder.path}")
            val file = File(folder, filename)
            try {
                file.writeBytes(bytes)
            } catch (e: Exception) {
                file.delete()
                throw e
            }
            return folder.path
        }
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, filename)
            put(MediaStore.Downloads.MIME_TYPE, mimeType)
            put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/$subfolder")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val resolver = contentResolver
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IOException("Cannot create download")
        try {
            val stream = resolver.openOutputStream(uri) ?: throw IOException("Cannot open download")
            stream.use { it.write(bytes) }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            if (resolver.update(uri, values, null, null) != 1) throw IOException("Cannot publish download")
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
        return "Downloads/$subfolder"
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        orientationListener?.let { if (it.canDetectOrientation()) it.enable() }
    }

    override fun onPause() {
        resumed = false
        probe?.stop()
        capturedVolumeKeys.clear()
        orientationListener?.disable()
        super.onPause()
    }

    override fun onDestroy() {
        orientationListener?.disable()
        orientationListener = null
        probe?.dispose()
        val active = synchronized(videoLock) {
            videoDestroyed = true
            encoder.also { encoder = null }
        }
        if (active != null) {
            Thread({
                try { active.finish() } catch (_: Exception) {}
            }, "t2s-video-cleanup").apply {
                isDaemon = true
                start()
            }
        }
        super.onDestroy()
    }
}
