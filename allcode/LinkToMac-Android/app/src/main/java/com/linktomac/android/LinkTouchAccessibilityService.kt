package com.linktomac.android

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.accessibilityservice.GestureDescription
import android.graphics.Bitmap
import android.graphics.Path
import android.os.Build
import android.util.Log
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import java.io.ByteArrayOutputStream

class LinkTouchAccessibilityService : AccessibilityService() {

    companion object {
        private const val TAG = "LinkTouchA11y"

        @Volatile
        var instance: LinkTouchAccessibilityService? = null

        /**
         * Resolves the physical device screen dimensions in pixels.
         *
         * @param context Application context.
         * @return Pair of width and height in pixels.
         */
        fun getRealScreenSize(context: android.content.Context): Pair<Int, Int> {
            val metrics = context.resources.displayMetrics
            return Pair(metrics.widthPixels, metrics.heightPixels)
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        try {
            val info = serviceInfo ?: AccessibilityServiceInfo()
            info.flags = info.flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
            serviceInfo = info
        } catch (_: Exception) {}
        Log.i(TAG, "LinkTouchAccessibilityService connected")
    }

    /**
     * Injects a gesture click tap at normalized coordinates (0.0 to 1.0)
     * using the Android AccessibilityService dispatchGesture API.
     *
     * @param normX Normalized X coordinate between 0.0 and 1.0.
     * @param normY Normalized Y coordinate between 0.0 and 1.0.
     * @return True if gesture dispatch was successfully scheduled.
     */
    fun performNormalizedTap(normX: Float, normY: Float): Boolean {
        val width = resources.displayMetrics.widthPixels
        val height = resources.displayMetrics.heightPixels
        val px = (normX * width).coerceIn(0f, width.toFloat())
        val py = (normY * height).coerceIn(0f, height.toFloat())

        val path = Path().apply {
            moveTo(px, py)
        }
        val stroke = GestureDescription.StrokeDescription(path, 0L, 50L)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        return dispatchGesture(gesture, null, null)
    }

    // ---------------------------------------------------------------
    // Continuous remote drag (Mac mouse drag / swipe)
    //
    // The Mac streams REMOTE_TOUCH began/moved/ended with normalized
    // coordinates. Points accumulate here and dispatch as ONE stroke
    // through the whole path on release — the system interpolates the
    // motion, so drags and swipes feel native instead of teleporting.
    // ---------------------------------------------------------------

    private val dragPoints = java.util.Collections.synchronizedList(mutableListOf<Pair<Float, Float>>())

    private fun denorm(normX: Float, normY: Float): Pair<Float, Float> {
        val width = resources.displayMetrics.widthPixels
        val height = resources.displayMetrics.heightPixels
        return Pair(
            (normX * width).coerceIn(0f, width.toFloat()),
            (normY * height).coerceIn(0f, height.toFloat())
        )
    }

    fun beginRemoteDrag(normX: Float, normY: Float): Boolean {
        synchronized(dragPoints) { dragPoints.clear() }
        dragPoints.add(denorm(normX, normY))
        return true
    }

    fun continueRemoteDrag(normX: Float, normY: Float): Boolean {
        val p = denorm(normX, normY)
        val last = synchronized(dragPoints) { dragPoints.lastOrNull() }
        // Drop sub-pixel jitter so the stroke stays clean.
        if (last == null) {
            dragPoints.add(p)
        } else if (Math.abs(p.first - last.first) + Math.abs(p.second - last.second) > 3f) {
            dragPoints.add(p)
        }
        return true
    }

    fun endRemoteDrag(): Boolean {
        val pts = synchronized(dragPoints) { dragPoints.toList() }
        synchronized(dragPoints) { dragPoints.clear() }
        if (pts.isEmpty()) return false
        if (pts.size == 1) {
            // Press + release without movement is a tap.
            val (x, y) = pts[0]
            val width = resources.displayMetrics.widthPixels.toFloat()
            val height = resources.displayMetrics.heightPixels.toFloat()
            return performNormalizedTap(x / width, y / height)
        }
        val path = Path().apply {
            moveTo(pts.first().first, pts.first().second)
            for (i in 1 until pts.size) {
                lineTo(pts[i].first, pts[i].second)
            }
        }
        val duration = (pts.size * 16L).coerceIn(80L, 3000L)
        val stroke = GestureDescription.StrokeDescription(path, 0L, duration)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        return dispatchGesture(gesture, null, null)
    }

    fun cancelRemoteDrag() {
        synchronized(dragPoints) { dragPoints.clear() }
    }

    /**
     * Trackpad-style scroll: a short vertical swipe through (normX, normY).
     * deltaNormY is in screen-height fractions; positive = content scrolls
     * down (finger moves down), negative = content scrolls up (finger up).
     */
    fun performNormalizedScroll(normX: Float, normY: Float, deltaNormY: Float): Boolean {
        if (Math.abs(deltaNormY) < 0.005f) return false
        val (x, y) = denorm(normX, normY)
        val distance = deltaNormY * resources.displayMetrics.heightPixels
        // Clamp a single scroll tick to a finger-plausible swipe length.
        val clamped = distance.coerceIn(-resources.displayMetrics.heightPixels * 0.4f,
                                        resources.displayMetrics.heightPixels * 0.4f)
        val path = Path().apply {
            moveTo(x, y)
            lineTo(x, y + clamped)
        }
        val duration = 220L
        val stroke = GestureDescription.StrokeDescription(path, 0L, duration)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        return dispatchGesture(gesture, null, null)
    }

    /**
     * Performs a global accessibility navigation action (Home, Back, Recents, Notifications).
     *
     * @param keyCode Android keycode (3=Home, 4=Back, 187=Recents, 83=Notifications).
     * @return True if global action was performed.
     */
    fun performRemoteKey(keyCode: Int): Boolean {
        return when (keyCode) {
            3 -> performGlobalAction(GLOBAL_ACTION_HOME)
            4 -> performGlobalAction(GLOBAL_ACTION_BACK)
            187 -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            26 -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
                } else false
            }
            83 -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
            else -> false
        }
    }

    /**
     * Captures a high-performance JPEG screenshot buffer for basic mirror preview.
     *
     * @param callback Callback receiving the compressed JPEG byte array.
     */
    fun captureScreenJpeg(callback: (ByteArray?) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            callback(null)
            return
        }
        try {
            takeScreenshot(Display.DEFAULT_DISPLAY, mainExecutor, object : TakeScreenshotCallback {
                override fun onSuccess(result: ScreenshotResult) {
                    val hwBuffer = result.hardwareBuffer
                    val colorSpace = result.colorSpace
                    try {
                        val hwBmp = Bitmap.wrapHardwareBuffer(hwBuffer, colorSpace)
                        if (hwBmp == null) {
                            callback(null)
                            return
                        }
                        val origW = hwBmp.width
                        val origH = hwBmp.height
                        val targetW = 540
                        val targetH = ((origH.toFloat() / origW.toFloat()) * targetW).toInt().coerceAtLeast(1)

                        val scaled = Bitmap.createScaledBitmap(hwBmp, targetW, targetH, true)
                        val baos = ByteArrayOutputStream()
                        scaled.compress(Bitmap.CompressFormat.JPEG, 70, baos)
                        scaled.recycle()
                        hwBmp.recycle()
                        callback(baos.toByteArray())
                    } catch (e: Exception) {
                        Log.w(TAG, "captureScreenJpeg processing failed: ${e.message}")
                        callback(null)
                    } finally {
                        hwBuffer.close()
                    }
                }

                override fun onFailure(errorCode: Int) {
                    Log.w(TAG, "takeScreenshot failed with code: $errorCode")
                    callback(null)
                }
            })
        } catch (e: Exception) {
            Log.w(TAG, "captureScreenJpeg invocation failed: ${e.message}")
            callback(null)
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        when (event.eventType) {
            AccessibilityEvent.TYPE_VIEW_CLICKED,
            AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED,
            AccessibilityEvent.TYPE_VIEW_TEXT_SELECTION_CHANGED,
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> {
                ClipboardManagerBridge.syncFromAccessibilityService(this)
            }
        }
    }

    override fun onInterrupt() {
        Log.w(TAG, "LinkTouchAccessibilityService interrupted")
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        super.onDestroy()
        if (instance == this) {
            instance = null
        }
        Log.i(TAG, "LinkTouchAccessibilityService destroyed")
    }
}
