package com.linktomac.android

import android.accessibilityservice.AccessibilityService
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.*
import android.hardware.camera2.*
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.ImageReader
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.view.Display
import kotlinx.coroutines.*
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

object ScreenCameraStreamer {
    private const val TAG = "ScreenCamStreamer"

    private var streamJob: Job? = null
    private var cameraDevice: CameraDevice? = null
    private var imageReader: ImageReader? = null
    private var workerThread: HandlerThread? = null
    private var virtualDisplay: VirtualDisplay? = null

    @Volatile
    var activeMediaProjection: MediaProjection? = null

    /**
     * The stream mode actually in flight (one of MIRROR, WEBCAM_BACK,
     * WEBCAM_FRONT, MIC_STREAM, or NONE). Reported to the Mac in every
     * STATUS_UPDATE (`streamMode`) so its checkmarks follow the phone's REAL
     * state instead of its optimistic request (Mac fixlist T19).
     */
    @Volatile
    var activeStreamMode: String = "NONE"

    fun handleStreamControl(context: Context, mode: String) {
        handleStreamControl(context, org.json.JSONObject().put("mode", mode))
    }

    fun handleStreamControl(context: Context, payload: org.json.JSONObject) {
        val mode = payload.optString("mode")
        when (mode) {
            "REMOTE_TAP" -> {
                val normX = payload.optString("x").toFloatOrNull() ?: return
                val normY = payload.optString("y").toFloatOrNull() ?: return
                if (!requireAccessibility()) return
                LinkTouchAccessibilityService.instance?.performNormalizedTap(normX, normY)
            }
            "REMOTE_TOUCH" -> {
                // Continuous mouse drag / swipe from the Mac.
                val normX = payload.optString("x").toFloatOrNull() ?: return
                val normY = payload.optString("y").toFloatOrNull() ?: return
                if (!requireAccessibility()) return
                when (payload.optString("phase")) {
                    "began" -> LinkTouchAccessibilityService.instance?.beginRemoteDrag(normX, normY)
                    "moved" -> LinkTouchAccessibilityService.instance?.continueRemoteDrag(normX, normY)
                    "ended" -> LinkTouchAccessibilityService.instance?.endRemoteDrag()
                    "cancelled" -> LinkTouchAccessibilityService.instance?.cancelRemoteDrag()
                }
            }
            "REMOTE_SCROLL" -> {
                val normX = payload.optString("x").toFloatOrNull() ?: 0.5f
                val normY = payload.optString("y").toFloatOrNull() ?: 0.5f
                val dy = payload.optString("dy").toFloatOrNull() ?: return
                if (!requireAccessibility()) return
                LinkTouchAccessibilityService.instance?.performNormalizedScroll(normX, normY, dy)
            }
            "REMOTE_KEY" -> {
                val keyCode = payload.optString("keyCode").toIntOrNull() ?: return
                if (!requireAccessibility()) return
                LinkTouchAccessibilityService.instance?.performRemoteKey(keyCode)
            }
            "WEBCAM_BACK" -> {
                stopAllStreams()
                activeStreamMode = "WEBCAM_BACK"
                LinkConnectionService.instance?.upgradeForegroundTypes(camera = true, microphone = false)
                startCameraStream(context, CameraCharacteristics.LENS_FACING_BACK)
            }
            "WEBCAM_FRONT" -> {
                stopAllStreams()
                activeStreamMode = "WEBCAM_FRONT"
                LinkConnectionService.instance?.upgradeForegroundTypes(camera = true, microphone = false)
                startCameraStream(context, CameraCharacteristics.LENS_FACING_FRONT)
            }
            "MIC_STREAM" -> {
                stopAllStreams()
                activeStreamMode = "MIC_STREAM"
                LinkConnectionService.instance?.upgradeForegroundTypes(camera = false, microphone = true)
                startMicrophoneStream(context)
            }
            "MIRROR" -> {
                stopAllStreams()
                activeStreamMode = "MIRROR"
                startMirrorStatusPreview(context)
            }
            "NONE" -> {
                stopAllStreams()
            }
            else -> {
                // Do NOT call stopAllStreams() for unknown or action commands!
            }
        }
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
        val cm = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val cameraId = cm.cameraIdList.firstOrNull { id ->
            cm.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) == lensFacing
        } ?: cm.cameraIdList.firstOrNull() ?: return

        val ht = HandlerThread("LinkToMacCam").apply { start() }
        workerThread = ht
        val handler = Handler(ht.looper)

        val reader = ImageReader.newInstance(640, 480, ImageFormat.YUV_420_888, 2)
        imageReader = reader
        var lastSent = 0L

        reader.setOnImageAvailableListener({ ir ->
            val img = ir.acquireLatestImage() ?: return@setOnImageAvailableListener
            val now = System.currentTimeMillis()
            if (now - lastSent >= 65) { // ~15 fps over universal socket
                lastSent = now
                val jpeg = yuv420ToJpeg(img)
                if (jpeg != null) {
                    val frame = WireProtocol.packFrame(WireProtocol.FRAME_VIDEO_JPEG, jpeg)
                    LinkConnectionService.instance?.sendRawFrame(frame)
                }
            }
            img.close()
        }, handler)

        try {
            cm.openCamera(cameraId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraDevice = camera
                    val req = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                        addTarget(reader.surface)
                    }
                    camera.createCaptureSession(
                        listOf(reader.surface),
                        object : CameraCaptureSession.StateCallback() {
                            override fun onConfigured(session: CameraCaptureSession) {
                                try {
                                    session.setRepeatingRequest(req.build(), null, handler)
                                } catch (e: Exception) {
                                    Log.w(TAG, "Webcam repeating request failed: ${e.message}")
                                }
                            }
                            override fun onConfigureFailed(session: CameraCaptureSession) {
                                Log.w(TAG, "Webcam capture session configuration failed")
                                LinkConnectionService.statusMessage =
                                    StatusCatalog.S.WEBCAM_START_FAILED
                            }
                        },
                        handler
                    )
                }
                override fun onDisconnected(camera: CameraDevice) { camera.close() }
                override fun onError(camera: CameraDevice, error: Int) {
                    Log.w(TAG, "Webcam camera error code $error")
                    camera.close()
                }
            }, handler)
        } catch (e: Exception) {
            // Missing CAMERA permission or a busy camera must never fail
            // silently — the Mac user would stare at a frozen video tile.
            Log.w(TAG, "Webcam open failed: ${e.message}")
            LinkConnectionService.statusMessage =
                StatusCatalog.S.PERMISSION_CAMERA
        }
    }

    @SuppressLint("MissingPermission")
    private fun startMicrophoneStream(context: Context) {
        if (context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO)
            != android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            Log.w(TAG, "Mic stream requested without RECORD_AUDIO permission")
            LinkConnectionService.statusMessage =
                StatusCatalog.S.PERMISSION_MIC
            return
        }
        // Own exception handler: an AudioRecord failure must never propagate
        // as an unhandled coroutine exception (that crashed the whole app).
        streamJob = CoroutineScope(Dispatchers.IO + CoroutineExceptionHandler { _, e ->
            Log.e(TAG, "Mic stream crashed", e)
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
                    LinkConnectionService.statusMessage = StatusCatalog.S.MIC_UNAVAILABLE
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
                    LinkConnectionService.statusMessage = StatusCatalog.S.MIC_UNAVAILABLE
                    return@launch
                }
                recorder.startRecording()
                val buf = ByteArray(2048)
                while (isActive) {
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
            } catch (e: Exception) {
                Log.w(TAG, "Mic stream ended: ${e.message}")
            } finally {
                // stop() throws IllegalStateException when never started.
                try { recorder?.stop() } catch (_: Exception) {}
                try { recorder?.release() } catch (_: Exception) {}
            }
        }
    }

    fun startMirrorStatusPreview(context: Context) {
        val proj = activeMediaProjection
        if (proj != null) {
            startMediaProjectionMirror(context, proj)
            return
        }

        val width = context.resources.displayMetrics.widthPixels
        val height = context.resources.displayMetrics.heightPixels
        val targetW = 540
        val targetH = ((height.toFloat() / width.toFloat()) * targetW).toInt().coerceAtLeast(960)

        var inFlight = false
        streamJob = CoroutineScope(Dispatchers.IO).launch {
            while (isActive) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && LinkTouchAccessibilityService.instance != null) {
                    if (!inFlight) {
                        inFlight = true
                        LinkTouchAccessibilityService.instance?.captureScreenJpeg { jpegBytes ->
                            try {
                                if (jpegBytes != null) {
                                    val frame = WireProtocol.packFrame(WireProtocol.FRAME_VIDEO_JPEG, jpegBytes)
                                    LinkConnectionService.instance?.sendRawFrame(frame)
                                }
                            } finally {
                                inFlight = false
                            }
                        }
                    }
                    delay(55) // ~18 fps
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
                    canvas.drawText("Enable LinkToMac Accessibility Service", 50f, (targetH / 2 + 10).toFloat(), paint)
                    canvas.drawText("on phone for Live Wireless Mirror", 50f, (targetH / 2 + 45).toFloat(), paint)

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
        val realW = context.resources.displayMetrics.widthPixels
        val realH = context.resources.displayMetrics.heightPixels
        val targetW = 540
        val targetH = ((realH.toFloat() / realW.toFloat()) * targetW).toInt().coerceAtLeast(960)

        val ht = HandlerThread("LinkToMacProj").apply { start() }
        workerThread = ht
        val handler = Handler(ht.looper)

        val reader = ImageReader.newInstance(targetW, targetH, PixelFormat.RGBA_8888, 2)
        imageReader = reader

        val metrics = context.resources.displayMetrics
        val vd = projection.createVirtualDisplay(
            "LinkToMacMirror",
            targetW, targetH, metrics.densityDpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            reader.surface, null, handler
        )
        virtualDisplay = vd

        var lastSent = 0L
        reader.setOnImageAvailableListener({ ir ->
            val img = ir.acquireLatestImage() ?: return@setOnImageAvailableListener
            val now = System.currentTimeMillis()
            if (now - lastSent >= 50) { // ~20 fps
                lastSent = now
                val planes = img.planes
                val buffer = planes[0].buffer
                val pixelStride = planes[0].pixelStride
                val rowStride = planes[0].rowStride
                val rowPadding = rowStride - pixelStride * targetW

                val bmp = Bitmap.createBitmap(targetW + rowPadding / pixelStride, targetH, Bitmap.Config.ARGB_8888)
                bmp.copyPixelsFromBuffer(buffer)
                val finalBmp = if (rowPadding > 0) Bitmap.createBitmap(bmp, 0, 0, targetW, targetH) else bmp

                val baos = ByteArrayOutputStream()
                finalBmp.compress(Bitmap.CompressFormat.JPEG, 65, baos)
                if (rowPadding > 0) finalBmp.recycle()
                bmp.recycle()

                val frame = WireProtocol.packFrame(WireProtocol.FRAME_VIDEO_JPEG, baos.toByteArray())
                LinkConnectionService.instance?.sendRawFrame(frame)
            }
            img.close()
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
        remoteClientActive = true
        remoteClientThread = CoroutineScope(Dispatchers.IO + CoroutineExceptionHandler { _, e ->
            Log.e(TAG, "Remote video client crashed", e)
        }).launch {
            try {
                val s = java.net.Socket()
                s.tcpNoDelay = true
                s.keepAlive = true
                s.connect(java.net.InetSocketAddress(host, port), 8000)

                // 1. Send token (36 bytes ASCII, null-padded)
                val tokenBytes = token.padEnd(36, 0.toChar()).toByteArray(Charsets.US_ASCII)
                s.getOutputStream().write(tokenBytes)
                s.getOutputStream().flush()

                // 2. Send 20-byte handshake to Mac mirror_client
                // [HANDSHAKE_MAGIC (4B)][version (4B)][width (4B)][height (4B)][flags (4B)]
                val targetW = 720
                val targetH = 1280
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

                // 3. Start MediaProjection-based H.264 encoder streaming into output stream
                startMediaProjectionEncoder(s.getOutputStream(), targetW, targetH)
            } catch (e: Exception) {
                remoteClientActive = false
                Log.e(TAG, "Remote client connect failed", e)
                // No "relay" jargon and no raw exception text on the status
                // line — map the failure shape to one honest, friendly line.
                LinkConnectionService.statusMessage =
                    StatusCatalog.remoteVideoFailure(e.message ?: e.javaClass.simpleName)
            }
        }
    }

    /**
     * H.264 hardware encoder that writes NAL units directly to the wire,
     * prefixed with a 4-byte big-endian length matching native mirror_client expectation.
     */
    private fun startMediaProjectionEncoder(out: java.io.OutputStream, width: Int, height: Int) {
        val proj = activeMediaProjection ?: run {
            remoteClientActive = false
            Log.w(TAG, "No MediaProjection — request from Activity first")
            LinkConnectionService.statusMessage =
                StatusCatalog.S.SCREEN_APPROVAL_NEEDED
            return
        }

        val targetW = width
        val targetH = height
        val format = android.media.MediaFormat.createVideoFormat("video/avc", targetW, targetH).apply {
            setInteger(android.media.MediaFormat.KEY_BIT_RATE, 2_000_000)   // 2 Mbps start for WAN
            setInteger(android.media.MediaFormat.KEY_FRAME_RATE, 30)
            setInteger(android.media.MediaFormat.KEY_I_FRAME_INTERVAL, 2)
            setInteger(android.media.MediaFormat.KEY_COLOR_FORMAT,
                android.media.MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
        }

        val encoder = android.media.MediaCodec.createEncoderByType("video/avc")
        encoder.configure(format, null, null, android.media.MediaCodec.CONFIGURE_FLAG_ENCODE)
        val inputSurface = encoder.createInputSurface()
        encoder.start()

        val virtualDisplay = proj.createVirtualDisplay(
            "LinkToMacRemote", targetW, targetH, 320,
            android.hardware.display.DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            inputSurface, null, null
        )

        val bufferInfo = android.media.MediaCodec.BufferInfo()
        val headerBuf = java.nio.ByteBuffer.allocate(4)

        kotlin.concurrent.thread(name = "remote-encoder-drain", start = true) {
            try {
                while (remoteClientActive && !Thread.interrupted()) {
                    val outBufIndex = encoder.dequeueOutputBuffer(bufferInfo, 10_000)
                    if (outBufIndex < 0) {
                        if (outBufIndex == android.media.MediaCodec.INFO_TRY_AGAIN_LATER) continue
                        continue
                    }
                    val outBuf = encoder.getOutputBuffer(outBufIndex) ?: continue
                    val len = bufferInfo.size
                    if (len > 0) {
                        headerBuf.rewind()
                        headerBuf.putInt(len).flip()
                        val headerArr = ByteArray(4)
                        headerBuf.get(headerArr)
                        out.write(headerArr)
                        val bytes = ByteArray(len)
                        outBuf.get(bytes)
                        out.write(bytes)
                        out.flush()
                    }
                    encoder.releaseOutputBuffer(outBufIndex, false)
                }
            } catch (e: Exception) {
                Log.w(TAG, "Encoder drain ended", e)
            } finally {
                try { encoder.stop() } catch (_: Exception) {}
                encoder.release()
                try { virtualDisplay.release() } catch (_: Exception) {}
                try { inputSurface.release() } catch (_: Exception) {}
            }
        }
    }

    /**
     * Terminates all ongoing screen/camera streams and closes remote client connections.
     */
    fun stopAllStreams() {
        activeStreamMode = "NONE"
        streamJob?.cancel()
        streamJob = null

        remoteClientActive = false
        try { remoteClientSocket?.close() } catch (_: Exception) {}
        remoteClientSocket = null
        remoteClientOutput = null
        remoteClientThread?.cancel()
        remoteClientThread = null

        try { virtualDisplay?.release() } catch (_: Exception) {}
        virtualDisplay = null

        try { cameraDevice?.close() } catch (_: Exception) {}
        cameraDevice = null

        try { imageReader?.close() } catch (_: Exception) {}
        imageReader = null

        try { workerThread?.quitSafely() } catch (_: Exception) {}
        workerThread = null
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
    private fun yuv420ToJpeg(image: android.media.Image): ByteArray? {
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
            } else {
                val yRow = ByteArray(width)
                for (row in 0 until height) {
                    yBuffer.position(row * yPlane.rowStride)
                    yBuffer.get(yRow, 0, width)
                    System.arraycopy(yRow, 0, nv21, pos, width)
                    pos += width
                }
            }

            // Chroma: 4:2:0, NV21 wants interleaved V,U pairs.
            val chromaWidth = width / 2
            val chromaHeight = height / 2
            val chromaRowBytes = chromaWidth * 2
            val chromaRow = ByteArray(chromaRowBytes)
            if (vPlane.pixelStride == 2 && uPlane.pixelStride == 2) {
                // Semi-planar: the V plane buffer already holds V,U,V,U...
                for (row in 0 until chromaHeight) {
                    vBuffer.position(row * vPlane.rowStride)
                    // Some allocators size the last row short — zero-pad the
                    // tail instead of underflowing the buffer.
                    val n = minOf(chromaRowBytes, vBuffer.remaining())
                    vBuffer.get(chromaRow, 0, n)
                    System.arraycopy(chromaRow, 0, nv21, pos, n)
                    if (n < chromaRowBytes) {
                        java.util.Arrays.fill(nv21, pos + n, pos + chromaRowBytes, 0.toByte())
                    }
                    pos += chromaRowBytes
                }
            } else {
                // Planar: interleave V and U per pixel (absolute gets, so the
                // differing U/V row strides and pixel strides are both safe).
                for (row in 0 until chromaHeight) {
                    val vRowStart = row * vPlane.rowStride
                    val uRowStart = row * uPlane.rowStride
                    for (col in 0 until chromaWidth) {
                        nv21[pos++] = vBuffer.get(vRowStart + col * vPlane.pixelStride)
                        nv21[pos++] = uBuffer.get(uRowStart + col * uPlane.pixelStride)
                    }
                }
            }

            val yuvImage = YuvImage(nv21, ImageFormat.NV21, width, height, null)
            val out = ByteArrayOutputStream()
            yuvImage.compressToJpeg(Rect(0, 0, width, height), 65, out)
            out.toByteArray()
        } catch (e: Exception) {
            Log.w(TAG, "YUV to JPEG conversion failed: ${e.message}")
            null
        }
    }
}
