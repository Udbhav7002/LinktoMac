package com.linktomac.android

import android.Manifest
import android.accessibilityservice.AccessibilityService
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.*
import android.hardware.camera2.*
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.ImageReader
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.util.Size
import android.view.Surface
import android.view.WindowManager
import kotlinx.coroutines.*
import java.io.ByteArrayOutputStream
import kotlin.math.abs
import kotlin.math.min

object ScreenCameraStreamer {
    private const val TAG = "ScreenCamStreamer"

    private val stateLock = Any()
    @Volatile private var streamJob: Job? = null
    @Volatile private var cameraDevice: CameraDevice? = null
    @Volatile private var cameraCaptureSession: CameraCaptureSession? = null
    @Volatile private var imageReader: ImageReader? = null
    @Volatile private var workerThread: HandlerThread? = null
    @Volatile private var virtualDisplay: VirtualDisplay? = null
    @Volatile private var projectionCallback: MediaProjection.Callback? = null
    @Volatile private var projectionCallbackOwner: MediaProjection? = null
    @Volatile private var remoteEncoder: MediaCodec? = null
    @Volatile private var remoteEncoderVd: VirtualDisplay? = null
    @Volatile private var remoteInputSurface: Surface? = null

    // Monotonic generation bumped on every stopAllStreams() so async callbacks
    // from a dying camera/encoder/projection session never clobber a newer one.
    @Volatile
    private var streamGeneration: Long = 0L

    @Volatile
    var activeMediaProjection: MediaProjection? = null

    /**
     * Set when the Mac asks for local MediaProjection consent while no
     * projection is active. MainActivity polls/checks this when foregrounded
     * and launches the system screen-capture consent dialog once.
     */
    @Volatile
    var pendingLocalProjectionRequest: Boolean = false

    /**
     * The stream mode actually in flight (one of MIRROR, WEBCAM_BACK,
     * WEBCAM_FRONT, MIC_STREAM, or NONE). Reported to the Mac in every
     * STATUS_UPDATE (`streamMode`) so its checkmarks follow the phone's REAL
     * state instead of its optimistic request (Mac fixlist T19).
     */
    enum class MirrorQuality(
        val id: String,
        val shortEdge: Int,
        val jpegQuality: Int,
        val h264Width: Int,
        val h264Height: Int,
        val h264Bitrate: Int,
        val h264Fps: Int,
        val frameIntervalMs: Long
    ) {
        FAST("fast", 360, 40, 368, 640, 600_000, 20, 45L),
        BALANCED("balanced", 480, 55, 544, 960, 1_100_000, 24, 50L),
        SHARP("sharp", 720, 72, 720, 1280, 2_000_000, 30, 50L);

        companion object {
            fun fromId(raw: String): MirrorQuality = when (raw.lowercase().trim()) {
                "balanced" -> BALANCED
                "sharp" -> SHARP
                else -> FAST
            }
        }
    }

    @Volatile
    var currentQuality: MirrorQuality = MirrorQuality.FAST

    @Volatile
    var activeStreamMode: String = "NONE"

    fun handleStreamControl(context: Context, mode: String) {
        handleStreamControl(context, org.json.JSONObject().put("mode", mode))
    }

    fun handleStreamControl(context: Context, payload: org.json.JSONObject) {
        val mode = payload.optString("mode")
        when (mode) {
            "REMOTE_TAP" -> {
                val normX = payload.optString("x").toFloatOrNull()?.takeIf { it.isFinite() } ?: return
                val normY = payload.optString("y").toFloatOrNull()?.takeIf { it.isFinite() } ?: return
                if (!requireAccessibility()) return
                LinkTouchAccessibilityService.instance?.performNormalizedTap(normX, normY)
            }
            "REMOTE_LONG_PRESS" -> {
                val normX = payload.optString("x").toFloatOrNull()?.takeIf { it.isFinite() } ?: return
                val normY = payload.optString("y").toFloatOrNull()?.takeIf { it.isFinite() } ?: return
                val durationMs = payload.optString("durationMs").toLongOrNull() ?: 650L
                if (!requireAccessibility()) return
                LinkTouchAccessibilityService.instance?.performNormalizedLongPress(normX, normY, durationMs)
            }
            "REMOTE_TOUCH" -> {
                // Continuous live mouse drag / swipe from the Mac.
                val normX = payload.optString("x").toFloatOrNull()?.takeIf { it.isFinite() } ?: return
                val normY = payload.optString("y").toFloatOrNull()?.takeIf { it.isFinite() } ?: return
                if (!requireAccessibility()) return
                when (payload.optString("phase")) {
                    "began" -> LinkTouchAccessibilityService.instance?.beginRemoteDrag(normX, normY)
                    "moved" -> LinkTouchAccessibilityService.instance?.continueRemoteDrag(normX, normY)
                    "ended" -> LinkTouchAccessibilityService.instance?.endRemoteDrag()
                    "cancelled" -> LinkTouchAccessibilityService.instance?.cancelRemoteDrag()
                }
            }
            "REMOTE_SCROLL" -> {
                val normX = payload.optString("x").toFloatOrNull()?.takeIf { it.isFinite() } ?: 0.5f
                val normY = payload.optString("y").toFloatOrNull()?.takeIf { it.isFinite() } ?: 0.5f
                val dx = payload.optString("dx").toFloatOrNull()?.takeIf { it.isFinite() } ?: 0f
                val dy = payload.optString("dy").toFloatOrNull()?.takeIf { it.isFinite() } ?: 0f
                val phase = payload.optString("phase", "wheel").ifBlank { "wheel" }
                if (!requireAccessibility()) return
                LinkTouchAccessibilityService.instance?.performNormalizedScroll(normX, normY, dx, dy, phase)
            }
            "REMOTE_PINCH" -> {
                val normX = payload.optString("x").toFloatOrNull()?.takeIf { it.isFinite() } ?: 0.5f
                val normY = payload.optString("y").toFloatOrNull()?.takeIf { it.isFinite() } ?: 0.5f
                val scale = payload.optString("scale").toFloatOrNull()?.takeIf { it.isFinite() } ?: return
                if (!requireAccessibility()) return
                LinkTouchAccessibilityService.instance?.performNormalizedPinch(normX, normY, scale)
            }
            "REMOTE_TEXT" -> {
                val text = payload.optString("text")
                if (text.isEmpty() || !requireAccessibility()) return
                LinkTouchAccessibilityService.instance?.performRemoteText(text)
            }
            "REMOTE_ACTION" -> {
                val action = payload.optString("action")
                if (action.isEmpty() || !requireAccessibility()) return
                LinkTouchAccessibilityService.instance?.performRemoteAction(action)
            }
            "REMOTE_KEY" -> {
                val keyCode = payload.optString("keyCode").toIntOrNull() ?: return
                if (!requireAccessibility()) return
                LinkTouchAccessibilityService.instance?.performRemoteKey(keyCode)
            }
            "WEBCAM_BACK" -> {
                stopAllStreams()
                activeStreamMode = "WEBCAM_BACK"
                val hasCam = context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
                if (hasCam) LinkConnectionService.instance?.upgradeForegroundTypes(camera = true, microphone = false)
                startCameraStream(context, CameraCharacteristics.LENS_FACING_BACK)
            }
            "WEBCAM_FRONT" -> {
                stopAllStreams()
                activeStreamMode = "WEBCAM_FRONT"
                val hasCam = context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
                if (hasCam) LinkConnectionService.instance?.upgradeForegroundTypes(camera = true, microphone = false)
                startCameraStream(context, CameraCharacteristics.LENS_FACING_FRONT)
            }
            "MIC_STREAM" -> {
                stopAllStreams()
                activeStreamMode = "MIC_STREAM"
                val hasMic = context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
                if (hasMic) LinkConnectionService.instance?.upgradeForegroundTypes(camera = false, microphone = true)
                startMicrophoneStream(context)
            }
            "MIRROR" -> {
                stopAllStreams()
                activeStreamMode = "MIRROR"
                startMirrorStatusPreview(context)
            }
            "REQUEST_MEDIA_PROJECTION" -> {
                val proj = activeMediaProjection
                if (proj == null) {
                    pendingLocalProjectionRequest = true
                    LinkConnectionService.statusMessage = StatusCatalog.S.SCREEN_APPROVAL_NEEDED
                } else {
                    pendingLocalProjectionRequest = false
                    stopAllStreams()
                    activeStreamMode = "MIRROR"
                    pushStreamStatus()
                    startMediaProjectionMirror(context, proj)
                }
            }
            "SET_QUALITY" -> {
                val next = MirrorQuality.fromId(payload.optString("quality"))
                val changed = next != currentQuality
                currentQuality = next
                if (changed && activeStreamMode == "MIRROR" && !remoteClientActive) {
                    val proj = activeMediaProjection
                    if (proj != null) {
                        stopAllStreams()
                        activeStreamMode = "MIRROR"
                        pushStreamStatus()
                        startMediaProjectionMirror(context, proj)
                    }
                }
            }
            "REFRESH_FRAME" -> {
                if (activeStreamMode == "MIRROR" &&
                    activeMediaProjection == null &&
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
                ) {
                    val q = currentQuality
                    LinkTouchAccessibilityService.instance?.captureScreenJpeg(
                        shortEdgeTarget = q.shortEdge,
                        jpegQuality = q.jpegQuality
                    ) { jpegBytes, _ ->
                        if (jpegBytes != null) {
                            val frame = WireProtocol.packFrame(WireProtocol.FRAME_VIDEO_JPEG, jpegBytes)
                            LinkConnectionService.instance?.sendRawFrame(frame)
                        }
                    }
                }
            }
            "NONE" -> {
                stopAllStreams()
                pushStreamStatus()
            }
            else -> {
                // Do NOT call stopAllStreams() for unknown or action commands!
            }
        }
    }

    private fun pushStreamStatus() {
        LinkConnectionService.instance?.sendRawFrame(
            WireProtocol.packJson(
                type = "STATUS_UPDATE",
                payloadMap = mapOf("streamMode" to activeStreamMode)
            )
        )
    }

    private fun failStream(status: String) {
        LinkConnectionService.statusMessage = status
        stopAllStreams()
        pushStreamStatus()
    }

    /**
     * Input commands arrive over the wire even when the accessibility service is
     * unbound — Android DISABLES it on every app update. Instead of swallowing
     * the gesture silently, tell the user exactly what to re-enable (throttled
     * so a drag doesn't spam the status line).
     */
    private var lastAccessibilityHintMs = 0L
    private fun requireAccessibility(): Boolean {
        if (LinkTouchAccessibilityService.instance != null) return true
        val now = SystemClock.elapsedRealtime()
        if (now - lastAccessibilityHintMs > 10_000L) {
            lastAccessibilityHintMs = now
            LinkConnectionService.statusMessage =
                StatusCatalog.S.PERMISSION_ACCESSIBILITY
        }
        return false
    }

    @SuppressLint("MissingPermission")
    private fun startCameraStream(context: Context, lensFacing: Int) {
        if (context.checkSelfPermission(Manifest.permission.CAMERA)
            != PackageManager.PERMISSION_GRANTED
        ) {
            Log.w(TAG, "Webcam stream requested without CAMERA permission")
            failStream(StatusCatalog.S.PERMISSION_CAMERA)
            return
        }

        val myGen = streamGeneration
        val cm = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val cameraId: String
        val characteristics: CameraCharacteristics
        try {
            cameraId = cm.cameraIdList.firstOrNull { id ->
                cm.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) == lensFacing
            } ?: cm.cameraIdList.firstOrNull() ?: run {
                Log.w(TAG, "No cameras available on device")
                failStream(StatusCatalog.S.WEBCAM_START_FAILED)
                return
            }
            characteristics = cm.getCameraCharacteristics(cameraId)
        } catch (e: Exception) {
            Log.w(TAG, "Webcam lookup failed: ${e.message}")
            failStream(StatusCatalog.S.WEBCAM_START_FAILED)
            return
        }

        val chosenSize = pickCameraSize(characteristics)
        val sensorOrientation = characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 0
        val actualLensFacing = characteristics.get(CameraCharacteristics.LENS_FACING) ?: lensFacing

        val ht = HandlerThread("LinkToMacCam").apply { start() }
        workerThread = ht
        val handler = Handler(ht.looper)

        val reader = ImageReader.newInstance(chosenSize.width, chosenSize.height, ImageFormat.YUV_420_888, 2)
        imageReader = reader
        var lastSent = 0L

        reader.setOnImageAvailableListener({ ir ->
            val img = ir.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                if (streamGeneration != myGen) return@setOnImageAvailableListener
                val now = System.currentTimeMillis()
                if (now - lastSent >= 65) { // ~15 fps over universal socket
                    lastSent = now
                    val rotationDeg = computeCameraRotationDegrees(
                        context = context,
                        sensorOrientation = sensorOrientation,
                        lensFacing = actualLensFacing
                    )
                    val jpeg = yuv420ToJpeg(img, rotationDeg)
                    if (jpeg != null) {
                        val frame = WireProtocol.packFrame(WireProtocol.FRAME_VIDEO_JPEG, jpeg)
                        LinkConnectionService.instance?.sendRawFrame(frame)
                    }
                }
            } finally {
                img.close()
            }
        }, handler)

        try {
            cm.openCamera(cameraId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    if (streamGeneration != myGen) {
                        try { camera.close() } catch (_: Exception) {}
                        return
                    }
                    cameraDevice = camera
                    try {
                        val req = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                            addTarget(reader.surface)
                        }
                        camera.createCaptureSession(
                            listOf(reader.surface),
                            object : CameraCaptureSession.StateCallback() {
                                override fun onConfigured(session: CameraCaptureSession) {
                                    if (streamGeneration != myGen || cameraDevice !== camera) {
                                        try { session.close() } catch (_: Exception) {}
                                        return
                                    }
                                    cameraCaptureSession = session
                                    try {
                                        session.setRepeatingRequest(req.build(), null, handler)
                                    } catch (e: Exception) {
                                        Log.w(TAG, "Webcam repeating request failed: ${e.message}")
                                        if (streamGeneration == myGen) {
                                            failStream(StatusCatalog.S.WEBCAM_START_FAILED)
                                        }
                                    }
                                }
                                override fun onConfigureFailed(session: CameraCaptureSession) {
                                    Log.w(TAG, "Webcam capture session configuration failed")
                                    try { session.close() } catch (_: Exception) {}
                                    if (streamGeneration == myGen) {
                                        failStream(StatusCatalog.S.WEBCAM_START_FAILED)
                                    }
                                }
                            },
                            handler
                        )
                    } catch (e: Exception) {
                        Log.w(TAG, "Webcam session setup failed: ${e.message}")
                        if (streamGeneration == myGen) {
                            failStream(StatusCatalog.S.WEBCAM_START_FAILED)
                        }
                    }
                }
                override fun onDisconnected(camera: CameraDevice) {
                    if (streamGeneration == myGen) {
                        failStream(StatusCatalog.S.WEBCAM_START_FAILED)
                    }
                    try { camera.close() } catch (_: Exception) {}
                }
                override fun onError(camera: CameraDevice, error: Int) {
                    Log.w(TAG, "Webcam camera error code $error")
                    if (streamGeneration == myGen) {
                        failStream(StatusCatalog.S.WEBCAM_START_FAILED)
                    }
                    try { camera.close() } catch (_: Exception) {}
                }
            }, handler)
        } catch (e: SecurityException) {
            Log.w(TAG, "Webcam open denied: ${e.message}")
            failStream(StatusCatalog.S.PERMISSION_CAMERA)
        } catch (e: Exception) {
            // Missing CAMERA permission or a busy camera must never fail
            // silently — the Mac user would stare at a frozen video tile.
            Log.w(TAG, "Webcam open failed: ${e.message}")
            failStream(StatusCatalog.S.WEBCAM_START_FAILED)
        }
    }

    private fun pickCameraSize(characteristics: CameraCharacteristics): Size {
        val map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
        val sizes = map?.getOutputSizes(ImageFormat.YUV_420_888)
        if (sizes.isNullOrEmpty()) return Size(640, 480)
        val usable = sizes.filter { min(it.width, it.height) >= 360 }.ifEmpty { sizes.toList() }
        val compact = usable.filter { it.width * it.height <= 640 * 480 * 2 }
        val pool = compact.ifEmpty {
            usable.filter { it.width * it.height <= 1280 * 720 }.ifEmpty { usable }
        }
        return pool.minByOrNull { s ->
            abs(s.width * s.height - 640 * 480)
        } ?: Size(640, 480)
    }

    private fun computeCameraRotationDegrees(
        context: Context,
        sensorOrientation: Int,
        lensFacing: Int
    ): Int {
        val displayRotation = try {
            val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            @Suppress("DEPRECATION")
            when (wm.defaultDisplay?.rotation) {
                Surface.ROTATION_90 -> 90
                Surface.ROTATION_180 -> 180
                Surface.ROTATION_270 -> 270
                else -> 0
            }
        } catch (_: Exception) {
            0
        }
        return if (lensFacing == CameraCharacteristics.LENS_FACING_FRONT) {
            (sensorOrientation + displayRotation) % 360
        } else {
            (sensorOrientation - displayRotation + 360) % 360
        }
    }

    @SuppressLint("MissingPermission")
    private fun startMicrophoneStream(context: Context) {
        if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO)
            != PackageManager.PERMISSION_GRANTED
        ) {
            Log.w(TAG, "Mic stream requested without RECORD_AUDIO permission")
            failStream(StatusCatalog.S.PERMISSION_MIC)
            return
        }
        val myGen = streamGeneration
        // Own exception handler: an AudioRecord failure must never propagate
        // as an unhandled coroutine exception (that crashed the whole app).
        streamJob = CoroutineScope(Dispatchers.IO + CoroutineExceptionHandler { _, e ->
            Log.e(TAG, "Mic stream crashed", e)
            if (streamGeneration == myGen) {
                failStream(StatusCatalog.S.MIC_UNAVAILABLE)
            }
        }).launch {
            var recorder: AudioRecord? = null
            try {
                val sampleRate = 16000
                val minBuf = AudioRecord.getMinBufferSize(
                    sampleRate,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT
                )
                if (minBuf <= 0) {
                    Log.w(TAG, "AudioRecord.getMinBufferSize failed: $minBuf")
                    if (streamGeneration == myGen) {
                        failStream(StatusCatalog.S.MIC_UNAVAILABLE)
                    }
                    return@launch
                }
                recorder = AudioRecord(
                    MediaRecorder.AudioSource.MIC,
                    sampleRate,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    minBuf * 2
                )
                if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                    Log.w(TAG, "AudioRecord init failed (state ${recorder.state})")
                    if (streamGeneration == myGen) {
                        failStream(StatusCatalog.S.MIC_UNAVAILABLE)
                    }
                    return@launch
                }
                recorder.startRecording()
                val buf = ByteArray(2048)
                while (isActive && streamGeneration == myGen) {
                    val read = recorder.read(buf, 0, buf.size)
                    if (read > 0) {
                        val chunk = buf.copyOf(read)
                        val frame = WireProtocol.packFrame(WireProtocol.FRAME_AUDIO_PCM, chunk)
                        LinkConnectionService.instance?.sendRawFrame(frame)
                    } else {
                        // Never busy-spin on transient read errors — that
                        // pinned a CPU core for the whole stream lifetime.
                        delay(10)
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "Mic stream ended: ${e.message}")
                if (streamGeneration == myGen) {
                    failStream(StatusCatalog.S.MIC_UNAVAILABLE)
                }
            } finally {
                // stop() throws IllegalStateException when never started.
                try { recorder?.stop() } catch (_: Exception) {}
                try { recorder?.release() } catch (_: Exception) {}
            }
        }
    }

    private fun computeMirrorDimensions(realW: Int, realH: Int, shortEdgeTarget: Int = 360): Pair<Int, Int> {
        val safeW = realW.coerceAtLeast(1)
        val safeH = realH.coerceAtLeast(1)
        val shortEdge = min(safeW, safeH)
        val clampedTarget = shortEdgeTarget.coerceIn(360, 720)
        val scale = if (shortEdge > clampedTarget) clampedTarget.toFloat() / shortEdge.toFloat() else 1f
        val targetW = (((safeW * scale).toInt()).coerceAtLeast(2) / 2) * 2
        val targetH = (((safeH * scale).toInt()).coerceAtLeast(2) / 2) * 2
        return Pair(targetW, targetH)
    }

    fun startMirrorStatusPreview(context: Context) {
        val proj = activeMediaProjection
        if (proj != null) {
            startMediaProjectionMirror(context, proj)
            return
        }

        val (realW, realH) = LinkTouchAccessibilityService.getRealScreenSize(context)
        val (targetW, targetH) = computeMirrorDimensions(realW, realH, shortEdgeTarget = currentQuality.shortEdge)

        var inFlight = false
        var screenshotIntervalMs = 110L
        streamJob = CoroutineScope(Dispatchers.IO).launch {
            while (isActive) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && LinkTouchAccessibilityService.instance != null) {
                    if (!inFlight) {
                        inFlight = true
                        val q = currentQuality
                        LinkTouchAccessibilityService.instance?.captureScreenJpeg(
                            shortEdgeTarget = q.shortEdge,
                            jpegQuality = q.jpegQuality
                        ) { jpegBytes, errorCode ->
                            try {
                                if (jpegBytes != null) {
                                    val frame = WireProtocol.packFrame(WireProtocol.FRAME_VIDEO_JPEG, jpegBytes)
                                    LinkConnectionService.instance?.sendRawFrame(frame)
                                    // Gently probe faster only if we had previously backed off.
                                    if (screenshotIntervalMs > 110L) {
                                        screenshotIntervalMs = (screenshotIntervalMs - 15L).coerceAtLeast(110L)
                                    }
                                } else if (errorCode == AccessibilityService.ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT) {
                                    // Adapt to the device's real rate limit instead of spamming failures.
                                    screenshotIntervalMs = (screenshotIntervalMs + 60L).coerceAtMost(420L)
                                }
                            } finally {
                                inFlight = false
                            }
                        }
                    }
                    delay(screenshotIntervalMs)
                } else {
                    // Fall back to drawing status canvas if LinkTouchAccessibilityService.instance == null
                    val bmp = Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888)
                    val canvas = Canvas(bmp)
                    canvas.drawColor(Color.rgb(18, 22, 28))
                    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                        color = Color.rgb(74, 222, 128)
                        textSize = 28f
                    }
                    canvas.drawText("LinkToMac Screen Mirroring", 50f, (targetH / 2 - 40).toFloat(), paint)
                    paint.color = Color.WHITE
                    paint.textSize = 20f
                    if (BuildConfig.IS_FULL_FLAVOR) {
                        canvas.drawText("Enable LinkToMac Accessibility Service", 50f, (targetH / 2 + 10).toFloat(), paint)
                        canvas.drawText("on phone for Live Wireless Mirror", 50f, (targetH / 2 + 45).toFloat(), paint)
                    } else {
                        canvas.drawText("Approve screen capture on your phone", 50f, (targetH / 2 + 10).toFloat(), paint)
                        canvas.drawText("to start Live Wireless Mirror", 50f, (targetH / 2 + 45).toFloat(), paint)
                    }

                    val baos = ByteArrayOutputStream()
                    bmp.compress(Bitmap.CompressFormat.JPEG, 70, baos)
                    bmp.recycle()
                    val frame = WireProtocol.packFrame(WireProtocol.FRAME_VIDEO_JPEG, baos.toByteArray())
                    LinkConnectionService.instance?.sendRawFrame(frame)
                    delay(600)
                }
            }
        }
    }

    private fun startMediaProjectionMirror(context: Context, projection: MediaProjection) {
        val myGen = streamGeneration
        val q = currentQuality
        val (realW, realH) = LinkTouchAccessibilityService.getRealScreenSize(context)
        val (targetW, targetH) = computeMirrorDimensions(realW, realH, shortEdgeTarget = q.shortEdge)

        val ht = HandlerThread("LinkToMacProj").apply { start() }
        workerThread = ht
        val handler = Handler(ht.looper)

        val reader = ImageReader.newInstance(targetW, targetH, PixelFormat.RGBA_8888, 2)
        imageReader = reader

        val metrics = context.resources.displayMetrics
        val cb = object : MediaProjection.Callback() {
            override fun onStop() {
                if (activeMediaProjection === projection) {
                    activeMediaProjection = null
                }
                if (streamGeneration == myGen) {
                    failStream(StatusCatalog.S.SCREEN_APPROVAL_NEEDED)
                }
            }
        }
        val vd = try {
            projection.registerCallback(cb, handler)
            projectionCallback = cb
            projectionCallbackOwner = projection
            projection.createVirtualDisplay(
                "LinkToMacMirror",
                targetW, targetH, metrics.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface, null, handler
            )
        } catch (e: Exception) {
            Log.w(TAG, "MediaProjection virtual display failed: ${e.message}")
            try { projection.stop() } catch (_: Exception) {}
            if (activeMediaProjection === projection) {
                activeMediaProjection = null
            }
            failStream(StatusCatalog.S.SCREEN_APPROVAL_NEEDED)
            return
        }
        virtualDisplay = vd

        var lastSent = 0L
        reader.setOnImageAvailableListener({ ir ->
            val img = ir.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                if (streamGeneration != myGen) return@setOnImageAvailableListener
                val now = System.currentTimeMillis()
                if (now - lastSent >= q.frameIntervalMs) {
                    lastSent = now
                    val planes = img.planes
                    if (planes.isEmpty()) return@setOnImageAvailableListener
                    val buffer = planes[0].buffer
                    buffer.rewind()
                    val pixelStride = planes[0].pixelStride
                    val rowStride = planes[0].rowStride
                    val rowPadding = (rowStride - pixelStride * targetW).coerceAtLeast(0)
                    val paddedWidth = targetW + if (pixelStride > 0) rowPadding / pixelStride else 0

                    val bmp = Bitmap.createBitmap(paddedWidth, targetH, Bitmap.Config.ARGB_8888)
                    var finalBmp: Bitmap = bmp
                    try {
                        bmp.copyPixelsFromBuffer(buffer)
                        finalBmp = if (rowPadding > 0 && paddedWidth > targetW) {
                            Bitmap.createBitmap(bmp, 0, 0, targetW, targetH)
                        } else {
                            bmp
                        }

                        val baos = ByteArrayOutputStream()
                        finalBmp.compress(Bitmap.CompressFormat.JPEG, q.jpegQuality, baos)
                        val frame = WireProtocol.packFrame(WireProtocol.FRAME_VIDEO_JPEG, baos.toByteArray())
                        LinkConnectionService.instance?.sendRawFrame(frame)
                    } finally {
                        if (finalBmp !== bmp) finalBmp.recycle()
                        bmp.recycle()
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "MediaProjection frame copy failed: ${e.message}")
            } finally {
                img.close()
            }
        }, handler)
    }

    private const val HANDSHAKE_MAGIC = 0x4C494E4B.toInt()   // "LINK"
    private const val HANDSHAKE_SIZE = 20
    private const val EVENT_TYPE_SYNC_REQUEST: Byte = 0x05

    private var remoteClientSocket: java.net.Socket? = null
    private var remoteClientOutput: java.io.OutputStream? = null
    private var remoteClientThread: kotlinx.coroutines.Job? = null

    // Socket.isConnected stays true after close(), so the encoder drain loop
    // cannot use it as a stop signal — it needs an explicit flag or it would
    // idle forever holding the MediaCodec and VirtualDisplay.
    @Volatile private var remoteClientActive = false

    /**
     * Dials out to a Pinggy relay endpoint and streams H.264 video into it,
     * speaking the binary handshake required by the Mac mirror_client server mode.
     *
     * @param host Relay hostname or IP.
     * @param port Relay TCP port.
     * @param token 36-byte shared-secret authentication token.
     */
    fun startRemoteClient(host: String, port: Int, token: String) {
        stopAllStreams()
        val myGen = streamGeneration
        remoteClientActive = true
        activeStreamMode = "MIRROR"
        remoteClientThread = CoroutineScope(Dispatchers.IO + CoroutineExceptionHandler { _, e ->
            Log.e(TAG, "Remote video client crashed", e)
            if (streamGeneration == myGen) {
                failStream(StatusCatalog.S.REMOTE_VIDEO_FAILED)
            }
        }).launch {
            try {
                val s = java.net.Socket()
                s.tcpNoDelay = true
                s.keepAlive = true
                s.connect(java.net.InetSocketAddress(host, port), 8000)

                if (!remoteClientActive || streamGeneration != myGen) {
                    try { s.close() } catch (_: Exception) {}
                    return@launch
                }

                // 1. Send token (36 bytes ASCII, null-padded and truncated)
                val tokenBytes = token.take(36).padEnd(36, 0.toChar()).toByteArray(Charsets.US_ASCII)
                s.getOutputStream().write(tokenBytes)
                s.getOutputStream().flush()

                // 2. Send 20-byte handshake to Mac mirror_client
                // [HANDSHAKE_MAGIC (4B)][version (4B)][width (4B)][height (4B)][flags (4B)]
                val q = currentQuality
                val targetW = q.h264Width
                val targetH = q.h264Height
                val handshakeBuf = java.nio.ByteBuffer.allocate(HANDSHAKE_SIZE)
                handshakeBuf.putInt(HANDSHAKE_MAGIC)
                handshakeBuf.putInt(2)   // version 2
                handshakeBuf.putInt(targetW)
                handshakeBuf.putInt(targetH)
                handshakeBuf.putInt(1)   // flags (1 = H.264)
                s.getOutputStream().write(handshakeBuf.array())
                s.getOutputStream().flush()

                Log.i(TAG, "Remote video client connected & handshake sent to $host:$port")
                remoteClientSocket = s
                remoteClientOutput = s.getOutputStream()
                pushStreamStatus()

                // 3. Start MediaProjection-based H.264 encoder streaming into output stream
                startMediaProjectionEncoder(s.getOutputStream(), targetW, targetH, myGen)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.e(TAG, "Remote client connect failed", e)
                if (streamGeneration == myGen) {
                    // No "relay" jargon and no raw exception text on the status
                    // line — map the failure shape to one honest, friendly line.
                    failStream(StatusCatalog.remoteVideoFailure(e.message ?: e.javaClass.simpleName))
                }
            }
        }
    }

    /**
     * H.264 hardware encoder that writes NAL units directly to the wire,
     * prefixed with a 4-byte big-endian length matching native mirror_client expectation.
     */
    private fun startMediaProjectionEncoder(
        out: java.io.OutputStream,
        width: Int,
        height: Int,
        myGen: Long
    ) {
        val proj = activeMediaProjection ?: run {
            Log.w(TAG, "No MediaProjection — request from Activity first")
            if (streamGeneration == myGen) {
                failStream(StatusCatalog.S.SCREEN_APPROVAL_NEEDED)
            }
            return
        }

        val targetW = (width + 15) and 15.inv()
        val targetH = (height + 15) and 15.inv()
        var encoder: MediaCodec? = null
        var inputSurface: Surface? = null
        var encCallback: MediaProjection.Callback? = null
        val encHt = HandlerThread("LinkToMacRemoteProj").apply { start() }
        val encHandler = Handler(encHt.looper)
        val encoderVd: VirtualDisplay
        try {
            val q = currentQuality
            val format = MediaFormat.createVideoFormat("video/avc", targetW, targetH).apply {
                setInteger(MediaFormat.KEY_BIT_RATE, q.h264Bitrate)
                setInteger(MediaFormat.KEY_FRAME_RATE, q.h264Fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
                setInteger(
                    MediaFormat.KEY_COLOR_FORMAT,
                    MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface
                )
            }

            // API 34+ requires registering a MediaProjection.Callback before createVirtualDisplay().
            val cb = object : MediaProjection.Callback() {
                override fun onStop() {
                    if (activeMediaProjection === proj) {
                        activeMediaProjection = null
                    }
                    if (streamGeneration == myGen) {
                        failStream(StatusCatalog.S.SCREEN_APPROVAL_NEEDED)
                    }
                }
            }
            proj.registerCallback(cb, encHandler)
            encCallback = cb
            synchronized(stateLock) {
                projectionCallback = cb
                projectionCallbackOwner = proj
            }

            encoder = MediaCodec.createEncoderByType("video/avc")
            encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            inputSurface = encoder.createInputSurface()
            encoder.start()

            encoderVd = proj.createVirtualDisplay(
                "LinkToMacRemote", targetW, targetH, 320,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                inputSurface, null, encHandler
            ) ?: throw IllegalStateException("Virtual display unavailable")
            synchronized(stateLock) {
                remoteEncoder = encoder
                remoteEncoderVd = encoderVd
                remoteInputSurface = inputSurface
            }
        } catch (e: Exception) {
            encCallback?.let { try { proj.unregisterCallback(it) } catch (_: Exception) {} }
            try { encHt.quitSafely() } catch (_: Exception) {}
            try { encoder?.stop() } catch (_: Exception) {}
            try { encoder?.release() } catch (_: Exception) {}
            try { inputSurface?.release() } catch (_: Exception) {}
            Log.w(TAG, "Remote encoder setup failed: ${e.message}")
            if (streamGeneration == myGen) {
                failStream(StatusCatalog.S.REMOTE_VIDEO_FAILED)
            }
            return
        }

        val activeEncoder = encoder
        val activeInputSurface = inputSurface
        val bufferInfo = MediaCodec.BufferInfo()
        val headerBuf = java.nio.ByteBuffer.allocate(4)
        val headerArr = ByteArray(4)

        kotlin.concurrent.thread(name = "remote-encoder-drain", start = true) {
            var cachedCodecConfig: ByteArray? = null
            try {
                while (remoteClientActive && streamGeneration == myGen && !Thread.interrupted()) {
                    val outBufIndex = activeEncoder.dequeueOutputBuffer(bufferInfo, 10_000)
                    if (outBufIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val fmt = activeEncoder.outputFormat
                        val csd0 = fmt.getByteBuffer("csd-0")?.duplicate()
                        val csd1 = fmt.getByteBuffer("csd-1")?.duplicate()
                        val b0 = csd0?.let { b -> ByteArray(b.remaining()).also { b.get(it) } } ?: ByteArray(0)
                        val b1 = csd1?.let { b -> ByteArray(b.remaining()).also { b.get(it) } } ?: ByteArray(0)
                        if (b0.isNotEmpty() || b1.isNotEmpty()) {
                            val combined = b0 + b1
                            cachedCodecConfig = combined
                            writeLengthPrefixed(out, headerBuf, headerArr, combined)
                        }
                        continue
                    }
                    if (outBufIndex < 0) {
                        continue
                    }
                    try {
                        val outBuf = activeEncoder.getOutputBuffer(outBufIndex) ?: continue
                        val len = bufferInfo.size
                        val offset = bufferInfo.offset
                        if (offset >= 0 && len > 0 && offset + len <= outBuf.capacity()) {
                            outBuf.position(offset)
                            outBuf.limit(offset + len)
                            val bytes = ByteArray(len)
                            outBuf.get(bytes)

                            val flags = bufferInfo.flags
                            val isConfig = (flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                            val isKeyFrame = (flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                            if (isConfig) {
                                cachedCodecConfig = bytes.copyOf()
                                writeLengthPrefixed(out, headerBuf, headerArr, bytes)
                            } else if (isKeyFrame) {
                                val spsPps = cachedCodecConfig
                                if (spsPps != null && !startsWithPrefix(bytes, spsPps)) {
                                    val combined = ByteArray(spsPps.size + bytes.size)
                                    System.arraycopy(spsPps, 0, combined, 0, spsPps.size)
                                    System.arraycopy(bytes, 0, combined, spsPps.size, bytes.size)
                                    writeLengthPrefixed(out, headerBuf, headerArr, combined)
                                } else {
                                    writeLengthPrefixed(out, headerBuf, headerArr, bytes)
                                }
                            } else {
                                writeLengthPrefixed(out, headerBuf, headerArr, bytes)
                            }
                        }
                    } finally {
                        activeEncoder.releaseOutputBuffer(outBufIndex, false)
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "Encoder drain ended", e)
            } finally {
                try { activeEncoder.stop() } catch (_: Exception) {}
                try { activeEncoder.release() } catch (_: Exception) {}
                try { encoderVd.release() } catch (_: Exception) {}
                try { activeInputSurface.release() } catch (_: Exception) {}
                try { encCallback?.let { proj.unregisterCallback(it) } } catch (_: Exception) {}
                try { encHt.quitSafely() } catch (_: Exception) {}
                synchronized(stateLock) {
                    if (remoteEncoder === activeEncoder) remoteEncoder = null
                    if (remoteEncoderVd === encoderVd) remoteEncoderVd = null
                    if (remoteInputSurface === activeInputSurface) remoteInputSurface = null
                }
                if (streamGeneration == myGen) {
                    remoteClientActive = false
                    if (activeStreamMode == "MIRROR") {
                        activeStreamMode = "NONE"
                        pushStreamStatus()
                    }
                }
            }
        }
    }

    private fun writeLengthPrefixed(
        out: java.io.OutputStream,
        headerBuf: java.nio.ByteBuffer,
        headerArr: ByteArray,
        payload: ByteArray
    ) {
        headerBuf.clear()
        headerBuf.putInt(payload.size).flip()
        headerBuf.get(headerArr)
        out.write(headerArr)
        out.write(payload)
        out.flush()
    }

    private fun startsWithPrefix(data: ByteArray, prefix: ByteArray): Boolean {
        if (prefix.isEmpty() || data.size < prefix.size) return false
        for (i in prefix.indices) {
            if (data[i] != prefix[i]) return false
        }
        return true
    }

    /**
     * Terminates all ongoing screen/camera streams and closes remote client connections.
     */
    fun stopAllStreams(releaseProjection: Boolean = false) {
        val cb: MediaProjection.Callback?
        val owner: MediaProjection?
        val vd: VirtualDisplay?
        val rVd: VirtualDisplay?
        val rEnc: MediaCodec?
        val rSurf: Surface?
        val camSession: CameraCaptureSession?
        val camDev: CameraDevice?
        val reader: ImageReader?
        val ht: HandlerThread?
        val sock: java.net.Socket?
        val job: Job?
        val rJob: Job?
        synchronized(stateLock) {
            streamGeneration++
            activeStreamMode = "NONE"
            job = streamJob; streamJob = null
            remoteClientActive = false
            sock = remoteClientSocket; remoteClientSocket = null; remoteClientOutput = null
            rJob = remoteClientThread; remoteClientThread = null
            cb = projectionCallback; projectionCallback = null
            owner = projectionCallbackOwner; projectionCallbackOwner = null
            vd = virtualDisplay; virtualDisplay = null
            rVd = remoteEncoderVd; remoteEncoderVd = null
            rEnc = remoteEncoder; remoteEncoder = null
            rSurf = remoteInputSurface; remoteInputSurface = null
            camSession = cameraCaptureSession; cameraCaptureSession = null
            camDev = cameraDevice; cameraDevice = null
            reader = imageReader; imageReader = null
            ht = workerThread; workerThread = null
        }
        job?.cancel()
        try { sock?.close() } catch (_: Exception) {}
        rJob?.cancel()
        try { cb?.let { owner?.unregisterCallback(it) } } catch (_: Exception) {}
        try { vd?.release() } catch (_: Exception) {}
        try { rVd?.release() } catch (_: Exception) {}
        try { rEnc?.stop() } catch (_: Exception) {}
        try { rEnc?.release() } catch (_: Exception) {}
        try { rSurf?.release() } catch (_: Exception) {}
        try { camSession?.close() } catch (_: Exception) {}
        try { camDev?.close() } catch (_: Exception) {}
        try { reader?.close() } catch (_: Exception) {}
        try { ht?.quitSafely() } catch (_: Exception) {}
        if (releaseProjection) {
            val proj = activeMediaProjection
            activeMediaProjection = null
            try { proj?.stop() } catch (_: Exception) {}
        }
        LinkConnectionService.instance?.downgradeForegroundTypes()
    }

    /**
     * YUV_420_888 -> JPEG via a correctly assembled NV21 buffer.
     *
     * The previous version blindly concatenated the three plane buffers, which
     * only worked by accident on semi-planar sensors (pixelStride 2) and
     * produced green/purple garbage on planar sensors (pixelStride 1); it also
     * ignored rowStride padding, shifting rows on aligned allocators. This
     * handles both layouts and strips stride padding row by row.
     */
    private fun yuv420ToJpeg(image: android.media.Image, rotationDegrees: Int = 0): ByteArray? {
        return try {
            val width = image.width
            val height = image.height
            val yPlane = image.planes[0]
            val uPlane = image.planes[1]
            val vPlane = image.planes[2]
            val yBuffer = yPlane.buffer
            val uBuffer = uPlane.buffer
            val vBuffer = vPlane.buffer

            val nv21 = ByteArray(width * height * 3 / 2)

            // Luma: copy row by row when the plane carries stride padding.
            var pos = 0
            if (yPlane.pixelStride == 1 && yPlane.rowStride == width) {
                yBuffer.position(0)
                yBuffer.get(nv21, 0, width * height)
                pos = width * height
            } else if (yPlane.pixelStride == 1) {
                val yRow = ByteArray(width)
                for (row in 0 until height) {
                    yBuffer.position(row * yPlane.rowStride)
                    val n = minOf(width, yBuffer.remaining())
                    yBuffer.get(yRow, 0, n)
                    System.arraycopy(yRow, 0, nv21, pos, n)
                    pos += width
                }
            } else {
                for (row in 0 until height) {
                    val rowStart = row * yPlane.rowStride
                    for (col in 0 until width) {
                        val idx = rowStart + col * yPlane.pixelStride
                        nv21[pos++] = if (idx < yBuffer.limit()) yBuffer.get(idx) else 0
                    }
                }
            }

            // Chroma: 4:2:0, NV21 wants interleaved V,U pairs (always interleave V then U explicitly
            // so NV12/NV21/planar layouts all produce accurate color and never underflow).
            val chromaWidth = width / 2
            val chromaHeight = height / 2
            val vLimit = vBuffer.limit()
            val uLimit = uBuffer.limit()
            for (row in 0 until chromaHeight) {
                val vRowStart = row * vPlane.rowStride
                val uRowStart = row * uPlane.rowStride
                for (col in 0 until chromaWidth) {
                    val vIdx = vRowStart + col * vPlane.pixelStride
                    val uIdx = uRowStart + col * uPlane.pixelStride
                    nv21[pos++] = if (vIdx < vLimit) vBuffer.get(vIdx) else 128.toByte()
                    nv21[pos++] = if (uIdx < uLimit) uBuffer.get(uIdx) else 128.toByte()
                }
            }

            val yuvImage = YuvImage(nv21, ImageFormat.NV21, width, height, null)
            val out = ByteArrayOutputStream()
            yuvImage.compressToJpeg(Rect(0, 0, width, height), 65, out)
            val jpegBytes = out.toByteArray()
            val normalizedRotation = ((rotationDegrees % 360) + 360) % 360
            if (normalizedRotation == 0) return jpegBytes

            val src = BitmapFactory.decodeByteArray(jpegBytes, 0, jpegBytes.size) ?: return jpegBytes
            val matrix = Matrix().apply { postRotate(normalizedRotation.toFloat()) }
            val rotated = Bitmap.createBitmap(src, 0, 0, src.width, src.height, matrix, true)
            return try {
                val rotatedOut = ByteArrayOutputStream()
                rotated.compress(Bitmap.CompressFormat.JPEG, 65, rotatedOut)
                rotatedOut.toByteArray()
            } finally {
                if (rotated !== src) rotated.recycle()
                src.recycle()
            }
        } catch (e: Exception) {
            Log.w(TAG, "YUV to JPEG conversion failed: ${e.message}")
            null
        }
    }
}
