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
import android.hardware.camera2.params.MeteringRectangle
import android.os.SystemClock
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.min
import kotlin.math.roundToInt

// Camera2 zoomRatio uses post-zoom coordinates for 3A. Legacy cropRegion
// uses sensor coordinates, so only that path needs a second, centered crop.
internal fun meteringBounds(
    x: Double, y: Double, orientation: Int, width: Int, height: Int,
    previewAspect: Double, zoom: Double, postZoom: Boolean,
): IntArray {
    val (u, v) = when (orientation) {
        90 -> y to 1.0 - x
        180 -> 1.0 - x to 1.0 - y
        270 -> 1.0 - y to x
        else -> x to y
    }
    val scale = if (postZoom) 1.0 else zoom.coerceAtLeast(1.0)
    val w = min(width.toDouble(), height * previewAspect) / scale
    val h = min(height.toDouble(), width / previewAspect) / scale
    val cx = (width / 2.0 + (u - 0.5) * w).roundToInt()
    val cy = (height / 2.0 + (v - 0.5) * h).roundToInt()
    val r = (0.075 * min(w, h)).roundToInt().coerceAtLeast(1)
    return intArrayOf((cx - r).coerceAtLeast(0), (cy - r).coerceAtLeast(0),
        (cx + r).coerceAtMost(width), (cy + r).coerceAtMost(height))
}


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
                        val id = requireNotNull(call.argument<String>("id"))
                        val physical = call.argument<String>("physical")
                        require(id in manager.cameraIdList) { "Camera is not publicly listed" }
                        val parent = manager.getCameraCharacteristics(id)
                        require(parent[C.LENS_FACING] == C.LENS_FACING_BACK)
                        require(physical == null ||
                            (Build.VERSION.SDK_INT >= 28 && physical in parent.physicalCameraIds)) {
                            "Camera is not a member of this logical camera"
                        }
                        val run = Run(id, physical, parent, call.argument<Boolean>("low") == true,
                            call.argument<Boolean>("trial") == true)
                        current = run
                        run.zoom(call.argument<Int>("zoom") ?: 1)
                        run.start()
                        result.success(run.info())
                    }
                    "zoom" -> { checkNotNull(current).zoom(call.arguments as Int); result.success(null) }
                    "ev" -> result.success(checkNotNull(current).exposure(call.arguments as Int))
                    "focus" -> result.success(current?.focus(
                        call.argument<Double>("x")!!, call.argument<Double>("y")!!) ?: false)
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

    private fun previewSize(c: C, low: Boolean, strict: Boolean) = sizes(c).let { options ->
        val i = rearPreviewIndex(IntArray(options.size) { options[it].width },
            IntArray(options.size) { options[it].height }, low, strict)
        options.getOrNull(i)
    }

    private fun inventory() = buildList<Map<String, Any?>> {
        for (id in manager.cameraIdList) {
            val parent = runCatching { manager.getCameraCharacteristics(id) }.getOrNull() ?: continue
            if (parent[C.LENS_FACING] != C.LENS_FACING_BACK) continue
            val children = if (Build.VERSION.SDK_INT >= 28) parent.physicalCameraIds else emptySet()
            for (physical in listOf(null) + children) {
                val c = if (physical == null) parent else
                    runCatching { manager.getCameraCharacteristics(physical) }.getOrNull()
                val focalLengths = c?.get(C.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)
                val sensor = c?.get(C.SENSOR_INFO_PHYSICAL_SIZE)
                val range = if (Build.VERSION.SDK_INT >= 30) c?.get(C.CONTROL_ZOOM_RATIO_RANGE) else null
                add(mapOf(
                    "id" to id, "physical" to physical, "logical" to children.isNotEmpty(),
                    "sizes" to c?.let { sizes(it).joinToString() },
                    "jpegSizes" to c?.get(C.SCALER_STREAM_CONFIGURATION_MAP)
                        ?.getOutputSizes(android.graphics.ImageFormat.JPEG)?.joinToString(),
                    "standard" to (c != null && previewSize(c, false, true) != null),
                    "mm" to focalLengths?.joinToString(), "fixedMm" to focalLengths?.singleOrNull(),
                    "sensorWidth" to sensor?.width, "sensorHeight" to sensor?.height,
                    "apertures" to c?.get(C.LENS_INFO_AVAILABLE_APERTURES)?.joinToString(),
                    "af" to c?.get(C.CONTROL_AF_AVAILABLE_MODES)?.joinToString(),
                    "zoom" to range?.toString(), "digitalMax" to c?.get(C.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM),
                    "fps" to c?.get(C.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)?.joinToString(),
                ))
            }
        }
    }

    private inner class Run(
        val id: String, val physical: String?, val parent: C, val low: Boolean, trial: Boolean,
    ) {
        val lens = physical?.let { manager.getCameraCharacteristics(it) } ?: parent
        val size = requireNotNull(previewSize(lens, low, trial || physical != null)) {
            "No compatible SurfaceTexture preview size for $id / $physical"
        }
        val ratio = if (Build.VERSION.SDK_INT >= 30 && physical == null)
            parent[C.CONTROL_ZOOM_RATIO_RANGE] else null
        val max = ratio?.upper ?: if (physical == null)
            parent[C.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM] ?: 1f else 1f
        private val isLogical = Build.VERSION.SDK_INT >= 28 && parent.physicalCameraIds.isNotEmpty()
        private val orientation = lens[C.SENSOR_ORIENTATION] ?: 90
        private val evRange = parent[C.CONTROL_AE_COMPENSATION_RANGE]
        private val evStep = parent[C.CONTROL_AE_COMPENSATION_STEP]?.toDouble()
            ?.takeIf { evRange != null && it.isFinite() && it > 0 } ?: 0.0
        private val cap = if (evStep > 0) (2.0 / evStep).roundToInt() else 0
        private val evMin = maxOf(evRange?.lower ?: 0, -cap)
        private val evMax = minOf(evRange?.upper ?: 0, cap)
        private val maxAfRegions = parent[C.CONTROL_MAX_REGIONS_AF] ?: 0
        private val maxAeRegions = parent[C.CONTROL_MAX_REGIONS_AE] ?: 0
        private val af = parent[C.CONTROL_AF_AVAILABLE_MODES] ?: intArrayOf()
        private val hasAutoAf = CaptureRequest.CONTROL_AF_MODE_AUTO in af
        private var pendingZoom = 1
        private var evIndex = 0
        private var actualEv: Int? = null
        private var afState: Int? = null
        private var activeRegion: MeteringRectangle? = null
        private var afHold = false
        private var focusGen = 0
        @Volatile private var closed = false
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
        private var boundMm: Float? = null
        private var requestZoom: Int? = null
        var actualRatio: Float? = null
        var crop: String? = null
        var physicalResults = ""

        fun info() = mapOf("texture" to texture.id(), "width" to size.width,
            "height" to size.height, "turns" to (orientation / 90),
            "model" to Build.MODEL, "build" to Build.DISPLAY, "sdk" to Build.VERSION.SDK_INT,
            "evMin" to evMin, "evMax" to evMax, "evStep" to evStep,
            "afRegions" to maxAfRegions, "aeRegions" to maxAeRegions,
            "max" to max, "mode" to if (isLogical && physical == null && ratio != null) "系统" else "数字")

        fun stats() = mapOf("uv" to firstUv, "opened" to (device != null), "configured" to (session != null),
            "openedId" to device?.id,
            "ev" to actualEv, "afState" to afState, "frames" to frames, "failures" to failures, "lost" to lost,
            "consumed" to consumed.get(), "active" to active, "mm" to focal,
            "requestZoom" to requestZoom, "boundMm" to boundMm,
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
                if (!closed && firstUv == null) runCatching {
                    if (texture.surfaceTexture().timestamp <= 0L) return@runCatching
                    val m = FloatArray(16)
                    texture.surfaceTexture().getTransformMatrix(m)
                    firstUv = "[${m[0]},${m[4]},${m[12]}; ${m[1]},${m[5]},${m[13]}]"
                }
                if (!closed && consumed.incrementAndGet() == 1L) main.post {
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
                    try { repeat() } catch (e: Exception) { fail(e.toString()) }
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
                requestZoom = r.tag as? Int
                frames++
                actualEv = t[CaptureResult.CONTROL_AE_EXPOSURE_COMPENSATION]
                afState = t[CaptureResult.CONTROL_AF_STATE]
                focal = t[CaptureResult.LENS_FOCAL_LENGTH]
                crop = t[CaptureResult.SCALER_CROP_REGION]?.toShortString()
                if (Build.VERSION.SDK_INT >= 29)
                    active = t[CaptureResult.LOGICAL_MULTI_CAMERA_ACTIVE_PHYSICAL_ID]
                if (Build.VERSION.SDK_INT >= 28) {
                    // ACTIVE_PHYSICAL_ID describes logical output, not a pinned stream.
                    val results = t.physicalCameraResults
                    boundMm = physical?.let { results[it]?.get(CaptureResult.LENS_FOCAL_LENGTH) }
                    physicalResults = results.entries.joinToString {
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

        fun zoom(z: Int) {
            require(z >= 1 && z <= max)
            val previous = pendingZoom
            pendingZoom = z
            try {
                if (device != null && session != null) repeat()
            } catch (e: Exception) {
                pendingZoom = previous
                throw e
            }
        }

        fun exposure(index: Int): Int {
            val previous = evIndex
            evIndex = index.coerceIn(evMin, evMax)
            try {
                if (device != null && session != null) repeat()
            } catch (e: Exception) {
                evIndex = previous
                throw e
            }
            return evIndex
        }

        fun focus(x: Double, y: Double): Boolean {
            if (closed || device == null || session == null ||
                (maxAfRegions == 0 && maxAeRegions == 0)) return false
            val a = parent[C.SENSOR_INFO_ACTIVE_ARRAY_SIZE] ?: return false
            val bounds = meteringBounds(x.coerceIn(0.0, 1.0), y.coerceIn(0.0, 1.0),
                orientation, a.width(), a.height(), size.width.toDouble() / size.height,
                if (ratio == null) pendingZoom.toDouble() else actualRatio?.toDouble() ?: pendingZoom.toDouble(),
                ratio != null)
            activeRegion = MeteringRectangle(Rect(a.left + bounds[0], a.top + bounds[1],
                a.left + bounds[2], a.top + bounds[3]), MeteringRectangle.METERING_WEIGHT_MAX)
            afHold = hasAutoAf && maxAfRegions > 0
            val generation = ++focusGen
            main.removeCallbacksAndMessages(this)
            try {
                if (afHold) trigger(CaptureRequest.CONTROL_AF_TRIGGER_START)
                repeat()
            } finally {
                main.postAtTime({
                    if (current === this && !closed && focusGen == generation) {
                        val cancel = afHold
                        afHold = false
                        activeRegion = null
                        if (cancel) runCatching { trigger(CaptureRequest.CONTROL_AF_TRIGGER_CANCEL) }
                        try { repeat() } catch (e: Exception) { fail(e.toString()) }
                    }
                }, this, SystemClock.uptimeMillis() + 3000L)
            }
            return true
        }

        private fun trigger(value: Int) {
            val builder = preview()
            builder.set(CaptureRequest.CONTROL_AF_TRIGGER, value)
            checkNotNull(session).capture(builder.build(), capture, main)
        }

        private fun repeat() {
            checkNotNull(session).setRepeatingRequest(preview().build(), capture, main)
        }

        private fun preview(): CaptureRequest.Builder {
            val zoom = pendingZoom
            val request = checkNotNull(device).createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
            request.setTag(zoom)
            request.addTarget(checkNotNull(surface))
            if (evMin < evMax) request.set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, evIndex)
            if (afHold && hasAutoAf) {
                request.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_AUTO)
            } else if (CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE in af) {
                request.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
            }
            activeRegion?.let {
                if (maxAfRegions > 0) request.set(CaptureRequest.CONTROL_AF_REGIONS, arrayOf(it))
                if (maxAeRegions > 0) request.set(CaptureRequest.CONTROL_AE_REGIONS, arrayOf(it))
            }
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
            return request
        }

        fun close() {
            closed = true
            main.removeCallbacksAndMessages(this)
            session?.close()
            device?.close()
            surface?.release()
            texture.release()
        }
    }
}
