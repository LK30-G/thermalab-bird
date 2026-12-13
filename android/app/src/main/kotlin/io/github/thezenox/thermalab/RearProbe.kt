package io.github.thezenox.thermalab

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.graphics.Rect
import android.graphics.SurfaceTexture
import android.hardware.camera2.*
import android.hardware.camera2.CameraCharacteristics as C
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.util.concurrent.atomic.AtomicLong

/** Independent Camera2 texture. All state except the raster counter lives on main. */
@Suppress("DEPRECATION")
class RearProbe(
    private val activity: Activity,
    engine: FlutterEngine,
    private val foreground: () -> Boolean,
) {
    private val manager = activity.getSystemService(CameraManager::class.java)
    private val textures = engine.renderer
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "bird/rear")
    private val main = Handler(Looper.getMainLooper())
    private var current: Run? = null

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "list" -> result.success(inventory())
                    "start" -> {
                        stop()
                        check(foreground()) { "Not in foreground" }
                        check(activity.checkSelfPermission(Manifest.permission.CAMERA) ==
                            PackageManager.PERMISSION_GRANTED) { "CAMERA permission denied" }
                        val run = Run(call.argument<String>("id")!!, call.argument("physical"),
                            call.argument<Boolean>("low") == true)
                        current = run
                        run.start()
                        result.success(run.info())
                    }
                    "zoom" -> { checkNotNull(current).repeat(call.arguments as Int); result.success(null) }
                    "stats" -> result.success(current?.stats())
                    "stop" -> { stop(); result.success(null) }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                if (call.method == "start") stop()
                result.error("camera", e.toString(), null)
            }
        }
    }

    fun stop() {
        val run = current
        current = null
        run?.close()
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        stop()
    }

    private fun sizes(c: C) = c[C.SCALER_STREAM_CONFIGURATION_MAP]
        ?.getOutputSizes(SurfaceTexture::class.java)?.toList().orEmpty()

    private fun inventory() = buildList<Map<String, Any?>> {
        for (id in manager.cameraIdList) {
            val parent = manager.getCameraCharacteristics(id)
            if (parent[C.LENS_FACING] != C.LENS_FACING_BACK) continue
            val children = if (Build.VERSION.SDK_INT >= 28) parent.physicalCameraIds else emptySet()
            for (physical in listOf(null) + children) {
                val c = runCatching { manager.getCameraCharacteristics(physical ?: id) }.getOrNull()
                val range = if (Build.VERSION.SDK_INT >= 30) c?.get(C.CONTROL_ZOOM_RATIO_RANGE) else null
                add(mapOf(
                    "id" to id, "physical" to physical, "logical" to children.isNotEmpty(),
                    "sizes" to c?.let { sizes(it).joinToString() },
                    "mm" to c?.get(C.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.joinToString(),
                    "af" to c?.get(C.CONTROL_AF_AVAILABLE_MODES)?.joinToString(),
                    "zoom" to range?.toString(), "digitalMax" to c?.get(C.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM),
                    "fps" to c?.get(C.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)?.joinToString(),
                ))
            }
        }
    }

    private inner class Run(val id: String, val physical: String?, val low: Boolean) {
        val parent = manager.getCameraCharacteristics(id)
        val lens = physical?.let { manager.getCameraCharacteristics(it) } ?: parent
        val size = sizes(lens).minBy { s ->
            kotlin.math.abs(s.width - if (low) 640 else 1280) +
                kotlin.math.abs(s.height - if (low) 480 else 720)
        }
        val ratio = if (Build.VERSION.SDK_INT >= 30 && physical == null)
            parent[C.CONTROL_ZOOM_RATIO_RANGE] else null
        val max = ratio?.upper ?: if (physical == null)
            parent[C.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM] ?: 1f else 1f
        val texture: TextureRegistry.SurfaceTextureEntry = textures.createSurfaceTexture()
        val consumed = AtomicLong()
        @Volatile private var firstUv: String? = null
        var surface: Surface? = null
        var device: CameraDevice? = null
        var session: CameraCaptureSession? = null
        var frames = 0L
        var failures = 0L
        var lost = 0L
        var active: String? = null
        var focal: Float? = null
        var actualRatio: Float? = null
        var crop: String? = null
        var physicalResults = ""

        fun info() = mapOf("texture" to texture.id(), "width" to size.width,
            "height" to size.height, "turns" to ((lens[C.SENSOR_ORIENTATION] ?: 90) / 90),
            "max" to max, "mode" to if (ratio != null) "系统" else "数字")

        fun stats() = mapOf("uv" to firstUv, "opened" to (device != null), "configured" to (session != null),
            "frames" to frames, "failures" to failures, "lost" to lost,
            "consumed" to consumed.get(), "active" to active, "mm" to focal,
            "ratio" to actualRatio, "crop" to crop, "physicalResults" to physicalResults)

        fun fail(reason: String) {
            if (current !== this) return
            channel.invokeMethod("failed", mapOf("texture" to texture.id(),
                "opened" to (device != null), "reason" to reason))
            stop()
        }

        @android.annotation.SuppressLint("MissingPermission")
        fun start() {
            texture.surfaceTexture().setDefaultBufferSize(size.width, size.height)
            texture.setOnFrameConsumedListener {
                // Flutter has just called updateTexImage on its raster thread.
                // Sample once on a real buffer, without advancing the texture.
                if (firstUv == null && texture.surfaceTexture().timestamp > 0L) {
                    val m = FloatArray(16)
                    texture.surfaceTexture().getTransformMatrix(m)
                    firstUv = "[${m[0]},${m[4]},${m[12]}; ${m[1]},${m[5]},${m[13]}]"
                }
                if (consumed.incrementAndGet() == 1L) main.post {
                    if (current === this@Run) channel.invokeMethod("first", texture.id())
                }
            }
            surface = Surface(texture.surfaceTexture())
            manager.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    if (current !== this@Run) return camera.close()
                    device = camera
                    try { configure(camera) } catch (e: Exception) { fail(e.toString()) }
                }
                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    fail("Camera disconnected")
                }
                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    fail("CameraDevice error $error")
                }
            }, main)
        }

        fun configure(camera: CameraDevice) {
            val callback = object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(s: CameraCaptureSession) {
                    if (current !== this@Run) return s.close()
                    session = s
                    try { repeat(1) } catch (e: Exception) { fail(e.toString()) }
                }
                override fun onConfigureFailed(s: CameraCaptureSession) {
                    s.close()
                    fail("Cannot configure $id / $physical at $size")
                }
            }
            val target = checkNotNull(surface)
            if (physical != null && Build.VERSION.SDK_INT >= 28) {
                val output = OutputConfiguration(target)
                output.setPhysicalCameraId(physical)
                camera.createCaptureSession(SessionConfiguration(SessionConfiguration.SESSION_REGULAR,
                    listOf(output), activity.mainExecutor, callback))
            } else {
                camera.createCaptureSession(listOf(target), callback, main)
            }
        }

        private val capture = object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, t: TotalCaptureResult) {
                frames++
                focal = t[CaptureResult.LENS_FOCAL_LENGTH]
                crop = t[CaptureResult.SCALER_CROP_REGION]?.toShortString()
                if (Build.VERSION.SDK_INT >= 29)
                    active = t[CaptureResult.LOGICAL_MULTI_CAMERA_ACTIVE_PHYSICAL_ID]
                if (Build.VERSION.SDK_INT >= 28) {
                    physicalResults = t.physicalCameraResults.entries.joinToString {
                        it.key + "=" + it.value[CaptureResult.LENS_FOCAL_LENGTH]
                    }
                }
                if (Build.VERSION.SDK_INT >= 30) actualRatio = t[CaptureResult.CONTROL_ZOOM_RATIO]
            }
            override fun onCaptureFailed(s: CameraCaptureSession, r: CaptureRequest, f: CaptureFailure) {
                failures++
            }
            override fun onCaptureBufferLost(s: CameraCaptureSession, r: CaptureRequest, target: Surface, n: Long) {
                lost++
            }
        }

        fun repeat(zoom: Int) {
            require(zoom in listOf(1, 3, 10) && zoom <= max)
            val request = checkNotNull(device).createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
            request.addTarget(checkNotNull(surface))
            val af = parent[C.CONTROL_AF_AVAILABLE_MODES]
            if (af?.contains(CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE) == true)
                request.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
            val target = if (low) 15 else 30
            parent[C.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES]?.filter { it.upper <= target }
                ?.maxByOrNull { it.upper * 1000 + it.lower }
                ?.let { request.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, it) }
            if (Build.VERSION.SDK_INT >= 30 && ratio != null) {
                request.set(CaptureRequest.CONTROL_ZOOM_RATIO, zoom.toFloat())
            } else if (zoom > 1) {
                val a = checkNotNull(parent[C.SENSOR_INFO_ACTIVE_ARRAY_SIZE])
                val dx = a.width() / (2 * zoom)
                val dy = a.height() / (2 * zoom)
                request.set(CaptureRequest.SCALER_CROP_REGION,
                    Rect(a.centerX()-dx, a.centerY()-dy, a.centerX()+dx, a.centerY()+dy))
            }
            checkNotNull(session).setRepeatingRequest(request.build(), capture, main)
        }

        fun close() {
            session?.close()
            device?.close()
            surface?.release()
            texture.release()
        }
    }
}
