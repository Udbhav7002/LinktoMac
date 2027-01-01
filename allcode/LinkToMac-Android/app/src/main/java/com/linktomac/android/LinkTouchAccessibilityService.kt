package com.linktomac.android

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Path
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

class LinkTouchAccessibilityService : AccessibilityService() {

    companion object {
        private const val TAG = "LinkTouchA11y"
        private const val DRAG_SEGMENT_MIN_MS = 40L
        private const val DRAG_SEGMENT_MAX_MS = 90L
        private const val SCROLL_WATCHDOG_MS = 260L

        @Volatile
        var instance: LinkTouchAccessibilityService? = null

        /**
         * Resolves the real physical display dimensions in pixels (including
         * system bars and cutouts, matching takeScreenshot and MediaProjection).
         */
        fun getRealScreenSize(context: Context): Pair<Int, Int> {
            return try {
                val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val bounds = wm.maximumWindowMetrics.bounds
                    Pair(bounds.width().coerceAtLeast(1), bounds.height().coerceAtLeast(1))
                } else {
                    val dm = DisplayMetrics()
                    @Suppress("DEPRECATION")
                    wm.defaultDisplay.getRealMetrics(dm)
                    Pair(dm.widthPixels.coerceAtLeast(1), dm.heightPixels.coerceAtLeast(1))
                }
            } catch (_: Exception) {
                val metrics = context.resources.displayMetrics
                Pair(metrics.widthPixels.coerceAtLeast(1), metrics.heightPixels.coerceAtLeast(1))
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val screenshotExecutor = Executors.newSingleThreadExecutor()

    // Continuous drag state (accessed only on mainHandler)
    private var isDragActive = false
    private var dragInFlight = false
    private var dragEndPending = false
    private var dragGeneration = 0L
    private var activeDragStroke: GestureDescription.StrokeDescription? = null
    private var dragLastPoint: Pair<Float, Float>? = null
    private val pendingDragPoints = ArrayDeque<Pair<Float, Float>>()

    // Coalesced smooth scroll state (accessed only on mainHandler)
    private var scrollInFlight = false
    private var scrollGeneration = 0L
    private var activeScrollStroke: GestureDescription.StrokeDescription? = null
    private var scrollFingerPos: Pair<Float, Float>? = null
    private var scrollAnchorNormX = 0.5f
    private var scrollAnchorNormY = 0.5f
    private var pendingScrollDx = 0f
    private var pendingScrollDy = 0f
    private var scrollEndPending = false
    private val scrollWatchdog = Runnable {
        if (activeScrollStroke != null || scrollEndPending || abs(pendingScrollDx) > 0.5f || abs(pendingScrollDy) > 0.5f) {
            finishScrollStroke()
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
        val (w, h) = getRealScreenSize(this)
        Log.i(TAG, "LinkTouchAccessibilityService connected (screen=${w}x${h})")
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    private fun realSize(): Pair<Int, Int> = getRealScreenSize(this)

    private fun denorm(normX: Float, normY: Float, insetEdge: Boolean = false): Pair<Float, Float> {
        val (width, height) = realSize()
        val maxX = (width - 1).coerceAtLeast(1).toFloat()
        val maxY = (height - 1).coerceAtLeast(1).toFloat()
        val minCoord = if (insetEdge) 1f else 0f
        return Pair(
            (normX * maxX).coerceIn(minCoord, maxX),
            (normY * maxY).coerceIn(minCoord, maxY)
        )
    }

    /**
     * Injects a single tap at normalized coordinates (0.0 to 1.0).
     */
    fun performNormalizedTap(normX: Float, normY: Float): Boolean {
        runOnMain {
            resetDragState()
            resetScrollState()
            val (px, py) = denorm(normX, normY, insetEdge = true)
            val path = Path().apply {
                moveTo(px, py)
                lineTo((px + 0.5f).coerceAtMost(realSize().first - 1f), py)
            }
            val stroke = GestureDescription.StrokeDescription(path, 0L, 60L)
            val gesture = GestureDescription.Builder().addStroke(stroke).build()
            val scheduled = dispatchGesture(gesture, object : GestureResultCallback() {
                override fun onCancelled(gestureDescription: GestureDescription?) {
                    Log.w(TAG, "Tap gesture cancelled at ($px, $py)")
                }
            }, mainHandler)
            if (!scheduled) {
                Log.w(TAG, "dispatchGesture returned false for tap at ($px, $py)")
            }
        }
        return true
    }

    /**
     * Injects a stationary long press (context menus, icon dragging, text selection).
     */
    fun performNormalizedLongPress(normX: Float, normY: Float, durationMs: Long = 650L): Boolean {
        runOnMain {
            resetDragState()
            resetScrollState()
            val (px, py) = denorm(normX, normY, insetEdge = true)
            val clampedDuration = durationMs.coerceIn(450L, 2000L)
            val path = Path().apply {
                moveTo(px, py)
                lineTo((px + 0.5f).coerceAtMost(realSize().first - 1f), py)
            }
            val stroke = GestureDescription.StrokeDescription(path, 0L, clampedDuration)
            val gesture = GestureDescription.Builder().addStroke(stroke).build()
            val scheduled = dispatchGesture(gesture, object : GestureResultCallback() {
                override fun onCancelled(gestureDescription: GestureDescription?) {
                    Log.w(TAG, "Long press cancelled at ($px, $py)")
                }
            }, mainHandler)
            if (!scheduled) {
                Log.w(TAG, "dispatchGesture returned false for long press at ($px, $py)")
            }
        }
        return true
    }

    // ---------------------------------------------------------------
    // Continuous live remote drag (Mac mouse drag / swipe)
    // Uses StrokeDescription(..., willContinue = true) + continueStroke
    // so sliders, notification shade pulls, and drags move live.
    // ---------------------------------------------------------------

    private fun resetDragState() {
        isDragActive = false
        dragInFlight = false
        dragEndPending = false
        activeDragStroke = null
        dragLastPoint = null
        pendingDragPoints.clear()
    }

    fun beginRemoteDrag(normX: Float, normY: Float): Boolean {
        runOnMain {
            resetScrollState()
            resetDragState()
            dragLastPoint = denorm(normX, normY)
            isDragActive = true
        }
        return true
    }

    fun continueRemoteDrag(normX: Float, normY: Float): Boolean {
        runOnMain {
            val p = denorm(normX, normY)
            if (!isDragActive) {
                resetScrollState()
                dragLastPoint = p
                isDragActive = true
                return@runOnMain
            }
            val ref = pendingDragPoints.lastOrNull() ?: dragLastPoint
            if (ref == null || abs(p.first - ref.first) + abs(p.second - ref.second) >= 2f) {
                pendingDragPoints.addLast(p)
            }
            pumpDragGesture()
        }
        return true
    }

    fun endRemoteDrag(): Boolean {
        runOnMain {
            if (!isDragActive) return@runOnMain
            dragEndPending = true
            if (activeDragStroke == null && !dragInFlight && pendingDragPoints.isEmpty()) {
                val pt = dragLastPoint
                resetDragState()
                if (pt != null) {
                    val (w, h) = realSize()
                    performNormalizedTap(pt.first / w.toFloat(), pt.second / h.toFloat())
                }
                return@runOnMain
            }
            pumpDragGesture()
        }
        return true
    }

    fun cancelRemoteDrag() {
        runOnMain {
            val stroke = activeDragStroke
            val last = dragLastPoint
            if (stroke != null && !dragInFlight && last != null) {
                val path = Path().apply {
                    moveTo(last.first, last.second)
                    lineTo(last.first, last.second)
                }
                val endStroke = try {
                    stroke.continueStroke(path, 0L, 12L, false)
                } catch (_: Exception) {
                    null
                }
                resetDragState()
                if (endStroke != null) {
                    dispatchGesture(GestureDescription.Builder().addStroke(endStroke).build(), null, mainHandler)
                }
            } else {
                resetDragState()
            }
        }
    }

    private fun pumpDragGesture() {
        if (dragInFlight || !isDragActive) return
        val start = dragLastPoint ?: return
        val pts = ArrayList<Pair<Float, Float>>(pendingDragPoints.size)
        while (pendingDragPoints.isNotEmpty()) {
            pts.add(pendingDragPoints.removeFirst())
        }
        val finishing = dragEndPending
        if (pts.isEmpty() && !finishing) return

        val path = Path().apply { moveTo(start.first, start.second) }
        var totalDist = 0f
        var prev = start
        if (pts.isEmpty()) {
            path.lineTo(start.first, start.second)
        } else {
            for (pt in pts) {
                path.lineTo(pt.first, pt.second)
                totalDist += hypot(pt.first - prev.first, pt.second - prev.second)
                prev = pt
            }
        }
        dragLastPoint = prev
        val duration = if (pts.isEmpty()) {
            16L
        } else {
            (totalDist / 6f).toLong().coerceIn(DRAG_SEGMENT_MIN_MS, DRAG_SEGMENT_MAX_MS)
        }
        val willContinue = !finishing

        val stroke = try {
            val prevStroke = activeDragStroke
            if (prevStroke == null) {
                GestureDescription.StrokeDescription(path, 0L, duration, willContinue)
            } else {
                prevStroke.continueStroke(path, 0L, duration, willContinue)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Drag stroke build failed: ${e.message}")
            resetDragState()
            return
        }

        dragInFlight = true
        val myDragGen = ++dragGeneration
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        val scheduled = dispatchGesture(gesture, object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) {
                if (myDragGen != dragGeneration) return
                dragInFlight = false
                if (willContinue && isDragActive) {
                    activeDragStroke = stroke
                    if (pendingDragPoints.isNotEmpty() || dragEndPending) {
                        pumpDragGesture()
                    }
                } else {
                    resetDragState()
                }
            }

            override fun onCancelled(gestureDescription: GestureDescription?) {
                if (myDragGen != dragGeneration) return
                Log.w(TAG, "Drag gesture cancelled")
                resetDragState()
            }
        }, mainHandler)
        if (!scheduled) {
            Log.w(TAG, "dispatchGesture returned false for drag")
            resetDragState()
        }
    }

    // ---------------------------------------------------------------
    // Smooth vertical + horizontal scroll (mouse wheel & trackpad 2-finger)
    //
    // Coalesces high-frequency trackpad events while a stroke is in flight
    // instead of cancelling the running gesture on every event.
    // deltaNormX / deltaNormY are in screen fractions with finger-movement
    // sign: negative Y = scroll down (finger swipes up); positive Y = scroll
    // up (finger swipes down); negative X = scroll right (finger left).
    // ---------------------------------------------------------------

    private fun resetScrollState() {
        mainHandler.removeCallbacks(scrollWatchdog)
        scrollInFlight = false
        activeScrollStroke = null
        scrollFingerPos = null
        pendingScrollDx = 0f
        pendingScrollDy = 0f
        scrollEndPending = false
    }

    fun performNormalizedScroll(
        normX: Float,
        normY: Float,
        deltaNormX: Float,
        deltaNormY: Float,
        phase: String = "wheel"
    ): Boolean {
        runOnMain {
            if (isDragActive) return@runOnMain
            val (width, height) = realSize()
            scrollAnchorNormX = normX.coerceIn(0.05f, 0.95f)
            scrollAnchorNormY = normY.coerceIn(0.05f, 0.95f)

            when (phase) {
                "cancelled" -> {
                    finishScrollStroke()
                    return@runOnMain
                }
                "began" -> {
                    mainHandler.removeCallbacks(scrollWatchdog)
                    scrollEndPending = false
                    pendingScrollDx += deltaNormX * width
                    pendingScrollDy += deltaNormY * height
                    mainHandler.postDelayed(scrollWatchdog, SCROLL_WATCHDOG_MS)
                    pumpScrollGesture(continuous = true)
                    return@runOnMain
                }
                "changed" -> {
                    mainHandler.removeCallbacks(scrollWatchdog)
                    scrollEndPending = false
                    pendingScrollDx += deltaNormX * width
                    pendingScrollDy += deltaNormY * height
                    mainHandler.postDelayed(scrollWatchdog, SCROLL_WATCHDOG_MS)
                    pumpScrollGesture(continuous = true)
                    return@runOnMain
                }
                "ended" -> {
                    mainHandler.removeCallbacks(scrollWatchdog)
                    pendingScrollDx += deltaNormX * width
                    pendingScrollDy += deltaNormY * height
                    finishScrollStroke()
                    return@runOnMain
                }
                else -> {
                    // Discrete mouse wheel tick: crisp self-contained swipe with coalescing.
                    pendingScrollDx += deltaNormX * width
                    pendingScrollDy += deltaNormY * height
                    scrollEndPending = true
                    pumpScrollGesture(continuous = false)
                }
            }
        }
        return true
    }

    private fun finishScrollStroke() {
        mainHandler.removeCallbacks(scrollWatchdog)
        scrollEndPending = true
        if (scrollInFlight) return
        val mag = hypot(pendingScrollDx, pendingScrollDy)
        if (mag >= 4f) {
            pumpScrollGesture(continuous = false)
        } else if (activeScrollStroke != null && scrollFingerPos != null) {
            val stroke = activeScrollStroke!!
            val pos = scrollFingerPos!!
            val path = Path().apply {
                moveTo(pos.first, pos.second)
                lineTo(pos.first, pos.second)
            }
            val endStroke = try {
                stroke.continueStroke(path, 0L, 12L, false)
            } catch (_: Exception) {
                null
            }
            resetScrollState()
            if (endStroke != null) {
                dispatchGesture(GestureDescription.Builder().addStroke(endStroke).build(), null, mainHandler)
            }
        } else {
            resetScrollState()
        }
    }

    private fun pumpScrollGesture(continuous: Boolean) {
        if (scrollInFlight) return
        val (width, height) = realSize()
        val mag = hypot(pendingScrollDx, pendingScrollDy)
        val minDist = if (continuous) 6f else 4f
        if (mag < minDist) {
            if (!continuous && scrollEndPending) {
                finishScrollStroke()
            }
            return
        }

        val minX = width * 0.06f
        val maxX = width * 0.94f
        val minY = height * 0.08f
        val maxY = height * 0.92f

        val maxStepX = width * 0.55f
        val maxStepY = height * 0.45f

        val stepDx = pendingScrollDx.coerceIn(-maxStepX, maxStepX)
        val stepDy = pendingScrollDy.coerceIn(-maxStepY, maxStepY)
        pendingScrollDx -= stepDx
        pendingScrollDy -= stepDy

        val prevStroke = activeScrollStroke
        val prevPos = scrollFingerPos

        // If continuing near a screen edge so the next delta would clamp hard,
        // lift cleanly first so the next gesture re-anchors in the middle.
        var startX: Float
        var startY: Float
        var endX: Float
        var endY: Float
        var useContinuation = prevStroke != null && prevPos != null && continuous

        if (useContinuation) {
            startX = prevPos!!.first
            startY = prevPos.second
            endX = startX + stepDx
            endY = startY + stepDy
            val hitEdge = endX < minX || endX > maxX || endY < minY || endY > maxY
            if (hitEdge) {
                // Close out current stroke at edge, then re-queue delta for fresh anchor.
                val clampedEndX = endX.coerceIn(minX, maxX)
                val clampedEndY = endY.coerceIn(minY, maxY)
                val usedDx = clampedEndX - startX
                val usedDy = clampedEndY - startY
                pendingScrollDx += (stepDx - usedDx)
                pendingScrollDy += (stepDy - usedDy)
                endX = clampedEndX
                endY = clampedEndY
                val path = Path().apply {
                    moveTo(startX, startY)
                    lineTo(endX, endY)
                }
                val duration = (hypot(usedDx, usedDy) / 4f).toLong().coerceIn(30L, 100L)
                val liftStroke = try {
                    prevStroke!!.continueStroke(path, 0L, duration, false)
                } catch (_: Exception) {
                    null
                }
                activeScrollStroke = null
                scrollFingerPos = null
                if (liftStroke != null) {
                    scrollInFlight = true
                    val ok = dispatchGesture(GestureDescription.Builder().addStroke(liftStroke).build(), object : GestureResultCallback() {
                        override fun onCompleted(gestureDescription: GestureDescription?) {
                            scrollInFlight = false
                            pumpScrollGesture(continuous = !scrollEndPending)
                        }
                        override fun onCancelled(gestureDescription: GestureDescription?) {
                            resetScrollState()
                        }
                    }, mainHandler)
                    if (!ok) resetScrollState()
                }
                return
            }
        } else {
            // Fresh stroke: anchor away from screen edges so the full swipe fits.
            useContinuation = false
            startX = (scrollAnchorNormX * width).coerceIn(minX, maxX)
            startY = (scrollAnchorNormY * height).coerceIn(minY, maxY)
            // Shift start if needed so we don't truncate a scroll near the edge.
            if (startX + stepDx < minX) startX = (minX - stepDx).coerceAtMost(maxX)
            if (startX + stepDx > maxX) startX = (maxX - stepDx).coerceAtLeast(minX)
            if (startY + stepDy < minY) startY = (minY - stepDy).coerceAtMost(maxY)
            if (startY + stepDy > maxY) startY = (maxY - stepDy).coerceAtLeast(minY)
            endX = (startX + stepDx).coerceIn(minX, maxX)
            endY = (startY + stepDy).coerceIn(minY, maxY)
        }

        val movedDist = hypot(endX - startX, endY - startY)
        if (movedDist < 2f) {
            if (!continuous && scrollEndPending) {
                resetScrollState()
            }
            return
        }

        val path = Path().apply {
            moveTo(startX, startY)
            lineTo(endX, endY)
        }
        val willContinue = continuous && !scrollEndPending
        val duration = if (continuous) {
            (movedDist / 5f).toLong().coerceIn(32L, 85L)
        } else {
            (movedDist / 3.5f).toLong().coerceIn(90L, 180L)
        }

        val stroke = try {
            if (useContinuation && prevStroke != null) {
                prevStroke.continueStroke(path, 0L, duration, willContinue)
            } else {
                GestureDescription.StrokeDescription(path, 0L, duration, willContinue)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Scroll stroke build failed: ${e.message}")
            resetScrollState()
            return
        }

        scrollInFlight = true
        val myScrollGen = ++scrollGeneration
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        val scheduled = dispatchGesture(gesture, object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) {
                if (myScrollGen != scrollGeneration) return
                scrollInFlight = false
                if (willContinue) {
                    activeScrollStroke = stroke
                    scrollFingerPos = Pair(endX, endY)
                    if (hypot(pendingScrollDx, pendingScrollDy) >= 6f) {
                        pumpScrollGesture(continuous = true)
                    } else if (scrollEndPending) {
                        finishScrollStroke()
                    }
                } else {
                    activeScrollStroke = null
                    scrollFingerPos = null
                    if (hypot(pendingScrollDx, pendingScrollDy) >= 6f) {
                        pumpScrollGesture(continuous = !scrollEndPending)
                    } else {
                        resetScrollState()
                    }
                }
            }

            override fun onCancelled(gestureDescription: GestureDescription?) {
                if (myScrollGen != scrollGeneration) return
                Log.w(TAG, "Scroll gesture cancelled")
                resetScrollState()
            }
        }, mainHandler)
        if (!scheduled) {
            Log.w(TAG, "dispatchGesture returned false for scroll")
            resetScrollState()
        }
    }

    /**
     * Two-finger pinch-to-zoom centered at normalized (normX, normY).
     * scale > 1.0 zooms in (fingers spread apart); scale < 1.0 zooms out.
     */
    fun performNormalizedPinch(normX: Float, normY: Float, scale: Float): Boolean {
        runOnMain {
            if (!scale.isFinite() || scale <= 0.1f || abs(scale - 1f) < 0.02f) return@runOnMain
            resetDragState()
            resetScrollState()
            val (width, height) = realSize()
            val cx = (normX * width).coerceIn(width * 0.15f, width * 0.85f)
            val cy = (normY * height).coerceIn(height * 0.15f, height * 0.85f)
            val baseSpan = min(width, height) * 0.22f
            val clampedScale = scale.coerceIn(0.4f, 2.5f)
            val rStart = if (clampedScale > 1f) baseSpan * 0.45f else baseSpan * 1.15f
            val rEnd = (rStart * clampedScale).coerceIn(width * 0.04f, min(width, height) * 0.44f)

            val pad = 16f
            val maxW = (width - pad).coerceAtLeast(pad + 1f)
            val maxH = (height - pad).coerceAtLeast(pad + 1f)

            // Diagonal two-finger gesture avoids colliding with horizontal/vertical edge bars.
            val diag = 0.7071f
            val p1StartX = (cx - rStart * diag).coerceIn(pad, maxW)
            val p1StartY = (cy - rStart * diag).coerceIn(pad, maxH)
            val p1EndX = (cx - rEnd * diag).coerceIn(pad, maxW)
            val p1EndY = (cy - rEnd * diag).coerceIn(pad, maxH)

            val p2StartX = (cx + rStart * diag).coerceIn(pad, maxW)
            val p2StartY = (cy + rStart * diag).coerceIn(pad, maxH)
            val p2EndX = (cx + rEnd * diag).coerceIn(pad, maxW)
            val p2EndY = (cy + rEnd * diag).coerceIn(pad, maxH)

            val path1 = Path().apply {
                moveTo(p1StartX, p1StartY)
                lineTo(p1EndX, p1EndY)
            }
            val path2 = Path().apply {
                moveTo(p2StartX, p2StartY)
                lineTo(p2EndX, p2EndY)
            }
            val gesture = GestureDescription.Builder()
                .addStroke(GestureDescription.StrokeDescription(path1, 0L, 170L))
                .addStroke(GestureDescription.StrokeDescription(path2, 0L, 170L))
                .build()
            dispatchGesture(gesture, object : GestureResultCallback() {
                override fun onCancelled(gestureDescription: GestureDescription?) {
                    Log.w(TAG, "Pinch gesture cancelled")
                }
            }, mainHandler)
        }
        return true
    }

    // ---------------------------------------------------------------
    // Direct keyboard text input, clipboard editing, and global actions
    // ---------------------------------------------------------------

    private fun findFocusedInputNode(): AccessibilityNodeInfo? {
        try {
            rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.let { return it }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                for (window in windows) {
                    window.root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.let { return it }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "findFocusedInputNode failed: ${e.message}")
        }
        return null
    }

    private fun currentEditableText(node: AccessibilityNodeInfo): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && node.isShowingHintText) {
            return ""
        }
        return node.text?.toString() ?: ""
    }

    fun performRemoteText(inputText: String): Boolean {
        if (inputText.isEmpty()) return false
        runOnMain {
            val node = findFocusedInputNode() ?: run {
                Log.w(TAG, "performRemoteText: no focused input node")
                return@runOnMain
            }
            val current = currentEditableText(node)
            val selStart = node.textSelectionStart.let { if (it in 0..current.length) it else current.length }
            val selEnd = node.textSelectionEnd.let { if (it in selStart..current.length) it else selStart }
            val updated = current.substring(0, selStart) + inputText + current.substring(selEnd)
            val newCursor = selStart + inputText.length

            if (node.isPassword) return@runOnMain
            val setArgs = Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, updated)
            }
            val ok = node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, setArgs)
            if (ok) {
                val selArgs = Bundle().apply {
                    putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, newCursor)
                    putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, newCursor)
                }
                node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selArgs)
            }
        }
        return true
    }

    private fun deleteAdjacentChar(forward: Boolean) {
        val node = findFocusedInputNode() ?: return
        val current = currentEditableText(node)
        if (current.isEmpty()) return
        val rawStart = node.textSelectionStart
        val rawEnd = node.textSelectionEnd
        val selStart = if (rawStart in 0..current.length) rawStart else current.length
        val selEnd = if (rawEnd in selStart..current.length) rawEnd else selStart

        val (deleteFrom, deleteTo) = if (selStart != selEnd) {
            selStart to selEnd
        } else if (forward) {
            if (selStart >= current.length) return
            selStart to (selStart + 1)
        } else {
            if (selStart <= 0) return
            (selStart - 1) to selStart
        }

        val updated = current.substring(0, deleteFrom) + current.substring(deleteTo)
        val setArgs = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, updated)
        }
        if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, setArgs)) {
            val selArgs = Bundle().apply {
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, deleteFrom)
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, deleteFrom)
            }
            node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selArgs)
        }
    }

    private fun moveCursor(delta: Int) {
        val node = findFocusedInputNode() ?: return
        val current = currentEditableText(node)
        val pos = node.textSelectionEnd.let { if (it in 0..current.length) it else current.length }
        val target = (pos + delta).coerceIn(0, current.length)
        val selArgs = Bundle().apply {
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, target)
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, target)
        }
        node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selArgs)
    }

    private fun handleEnterKey() {
        val node = findFocusedInputNode() ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val hasImeAction = node.actionList.any {
                it.id == AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id
            }
            if (hasImeAction && node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)) {
                return
            }
        }
        performRemoteText("\n")
    }

    fun performRemoteAction(action: String): Boolean {
        runOnMain {
            when (action) {
                "QUICK_SETTINGS" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        performGlobalAction(GLOBAL_ACTION_QUICK_SETTINGS)
                    } else {
                        performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
                    }
                }
                "NOTIFICATIONS" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
                "SCREENSHOT" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        performGlobalAction(GLOBAL_ACTION_TAKE_SCREENSHOT)
                    }
                }
                "SELECT_ALL" -> {
                    val node = findFocusedInputNode() ?: return@runOnMain
                    val len = currentEditableText(node).length
                    val selArgs = Bundle().apply {
                        putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, 0)
                        putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, len)
                    }
                    node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selArgs)
                }
                "COPY" -> findFocusedInputNode()?.performAction(AccessibilityNodeInfo.ACTION_COPY)
                "CUT" -> findFocusedInputNode()?.performAction(AccessibilityNodeInfo.ACTION_CUT)
                "PASTE" -> findFocusedInputNode()?.performAction(AccessibilityNodeInfo.ACTION_PASTE)
                "ROTATE" -> {
                    if (Settings.System.canWrite(this)) {
                        try {
                            val current = Settings.System.getInt(
                                contentResolver, Settings.System.USER_ROTATION, 0
                            )
                            Settings.System.putInt(
                                contentResolver, Settings.System.ACCELEROMETER_ROTATION, 0
                            )
                            Settings.System.putInt(
                                contentResolver, Settings.System.USER_ROTATION, (current + 1) % 4
                            )
                        } catch (e: Exception) {
                            Log.w(TAG, "Rotate failed: ${e.message}")
                        }
                    }
                }
            }
        }
        return true
    }

    /**
     * Performs a global accessibility navigation or editing key action.
     */
    fun performRemoteKey(keyCode: Int): Boolean {
        runOnMain {
            when (keyCode) {
                3 -> performGlobalAction(GLOBAL_ACTION_HOME)
                4 -> performGlobalAction(GLOBAL_ACTION_BACK)
                187 -> performGlobalAction(GLOBAL_ACTION_RECENTS)
                26 -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
                    }
                }
                83 -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
                120 -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        performGlobalAction(GLOBAL_ACTION_TAKE_SCREENSHOT)
                    }
                }
                24 -> {
                    val am = getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
                    am.adjustVolume(android.media.AudioManager.ADJUST_RAISE, android.media.AudioManager.FLAG_SHOW_UI)
                }
                25 -> {
                    val am = getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
                    am.adjustVolume(android.media.AudioManager.ADJUST_LOWER, android.media.AudioManager.FLAG_SHOW_UI)
                }
                66 -> handleEnterKey()
                67 -> deleteAdjacentChar(forward = false)
                112 -> deleteAdjacentChar(forward = true)
                21 -> moveCursor(-1)
                22 -> moveCursor(1)
                19 -> performNormalizedScroll(0.5f, 0.5f, 0f, 0.14f, "wheel")
                20 -> performNormalizedScroll(0.5f, 0.5f, 0f, -0.14f, "wheel")
                92 -> performNormalizedScroll(0.5f, 0.5f, 0f, 0.42f, "wheel")   // PageUp
                93 -> performNormalizedScroll(0.5f, 0.5f, 0f, -0.42f, "wheel")  // PageDown
                122 -> performNormalizedScroll(0.5f, 0.5f, 0f, 0.80f, "wheel")  // Home
                123 -> performNormalizedScroll(0.5f, 0.5f, 0f, -0.80f, "wheel") // End
                61 -> {
                    val node = findFocusedInputNode()
                    val next = node?.focusSearch(android.view.View.FOCUS_FORWARD)
                    next?.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                }
            }
        }
        return true
    }

    /**
     * Captures a scaled JPEG screenshot buffer for the mirror preview.
     * Bitmap scaling/compression runs off the main executor so gesture
     * dispatch stays responsive.
     *
     * @param callback receives `(jpegBytes, errorCode)` where `errorCode == 0` on success.
     */
    fun captureScreenJpeg(
        shortEdgeTarget: Int = 540,
        jpegQuality: Int = 70,
        callback: (ByteArray?, Int) -> Unit
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            callback(null, -1)
            return
        }
        try {
            takeScreenshot(Display.DEFAULT_DISPLAY, screenshotExecutor, object : TakeScreenshotCallback {
                override fun onSuccess(result: ScreenshotResult) {
                    val hwBuffer = result.hardwareBuffer
                    val colorSpace = result.colorSpace
                    var hwBmp: Bitmap? = null
                    var swBmp: Bitmap? = null
                    var scaled: Bitmap? = null
                    try {
                        hwBmp = Bitmap.wrapHardwareBuffer(hwBuffer, colorSpace)
                        if (hwBmp == null) {
                            callback(null, -2)
                            return
                        }
                        swBmp = hwBmp.copy(Bitmap.Config.ARGB_8888, false)
                        if (swBmp == null) {
                            callback(null, -3)
                            return
                        }
                        val origW = swBmp.width
                        val origH = swBmp.height
                        val shortEdge = min(origW, origH).coerceAtLeast(1)
                        val targetShort = shortEdgeTarget.coerceIn(240, 1080).toFloat()
                        val scale = (targetShort / shortEdge.toFloat()).coerceAtMost(1f)
                        val targetW = (origW * scale).toInt().coerceAtLeast(1)
                        val targetH = (origH * scale).toInt().coerceAtLeast(1)

                        scaled = Bitmap.createScaledBitmap(swBmp, targetW, targetH, true)
                        val baos = ByteArrayOutputStream()
                        scaled.compress(Bitmap.CompressFormat.JPEG, jpegQuality.coerceIn(25, 95), baos)
                        callback(baos.toByteArray(), 0)
                    } catch (e: Exception) {
                        Log.w(TAG, "captureScreenJpeg processing failed: ${e.message}")
                        callback(null, -3)
                    } finally {
                        if (scaled != null && scaled !== swBmp && scaled !== hwBmp) scaled.recycle()
                        swBmp?.recycle()
                        hwBmp?.recycle()
                        hwBuffer.close()
                    }
                }

                override fun onFailure(errorCode: Int) {
                    // Error 3 = ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT (expected rate-limit signal).
                    if (errorCode != ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT) {
                        Log.w(TAG, "takeScreenshot failed with code: $errorCode")
                    }
                    callback(null, errorCode)
                }
            })
        } catch (e: Exception) {
            Log.w(TAG, "captureScreenJpeg invocation failed: ${e.message}")
            callback(null, -4)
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
        resetDragState()
        resetScrollState()
        instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        super.onDestroy()
        resetDragState()
        resetScrollState()
        screenshotExecutor.shutdownNow()
        if (instance == this) {
            instance = null
        }
        Log.i(TAG, "LinkTouchAccessibilityService destroyed")
    }
}
