package com.linktomac.android

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.util.AttributeSet
import android.view.View

/**
 * Matte viewfinder framing overlay for the QR scanner (round-2 audit fix).
 *
 * Why this exists: the zxing-android-embedded 4.3.0 ViewfinderView is
 * effectively invisible in this screen — with a full-bleed centerCrop preview
 * the library's framing rect equals the whole view, so its dimmed mask has
 * zero area to cover, and its only other graphic (a full-width laser line)
 * reads as a neon sweep. This overlay draws the standard framing instead:
 * a dimmed mask outside a centered rounded square, plus four matte white
 * corner brackets. Static by design — no laser, no pulse, no glow.
 */
class ScanReticleView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = 0,
) : View(context, attrs, defStyleAttr) {

    private val density = resources.displayMetrics.density
    private val edgeMarginPx = 28f * density
    private val cornerRadiusPx = 22f * density
    private val bracketLengthPx = 30f * density

    private val maskPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
        color = Color.argb(150, 0, 0, 0)
    }
    private val bracketPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 3.5f * density
        color = Color.argb(235, 255, 255, 255)
        strokeCap = Paint.Cap.ROUND
    }

    private val maskPath = Path()
    private val reticleRect = RectF()
    private val bracketPath = Path()

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (width == 0 || height == 0) return

        // Centered square, 72% of the short edge, with breathing room from the
        // screen edges so the brackets never kiss the display border.
        val side = (minOf(width, height) * 0.72f)
            .coerceAtMost(width - 2 * edgeMarginPx)
            .coerceAtLeast(1f)
        val left = (width - side) / 2f
        val top = (height - side) / 2f
        reticleRect.set(left, top, left + side, top + side)

        // Dimmed mask: everything outside the rounded reticle (even-odd fill).
        maskPath.reset()
        maskPath.addRect(0f, 0f, width.toFloat(), height.toFloat(), Path.Direction.CW)
        maskPath.addRoundRect(reticleRect, cornerRadiusPx, cornerRadiusPx, Path.Direction.CCW)
        canvas.drawPath(maskPath, maskPaint)

        drawBrackets(canvas)
    }

    /** Four L-shaped corner brackets with rounded elbow arcs (matte white). */
    private fun drawBrackets(canvas: Canvas) {
        val r = reticleRect
        val rad = cornerRadiusPx
        val L = bracketLengthPx
        val p = bracketPath
        p.reset()

        // Top-left: down the left edge, around the elbow, out the top edge.
        p.moveTo(r.left, r.top + rad + L)
        p.lineTo(r.left, r.top + rad)
        p.arcTo(RectF(r.left, r.top, r.left + 2 * rad, r.top + 2 * rad), 180f, 90f)
        p.lineTo(r.left + rad + L, r.top)
        // Top-right.
        p.moveTo(r.right - rad - L, r.top)
        p.lineTo(r.right - rad, r.top)
        p.arcTo(RectF(r.right - 2 * rad, r.top, r.right, r.top + 2 * rad), 270f, 90f)
        p.lineTo(r.right, r.top + rad + L)
        // Bottom-right.
        p.moveTo(r.right, r.bottom - rad - L)
        p.lineTo(r.right, r.bottom - rad)
        p.arcTo(RectF(r.right - 2 * rad, r.bottom - 2 * rad, r.right, r.bottom), 0f, 90f)
        p.lineTo(r.right - rad - L, r.bottom)
        // Bottom-left.
        p.moveTo(r.left + rad + L, r.bottom)
        p.lineTo(r.left + rad, r.bottom)
        p.arcTo(RectF(r.left, r.bottom - 2 * rad, r.left + 2 * rad, r.bottom), 90f, 90f)
        p.lineTo(r.left, r.bottom - rad - L)

        canvas.drawPath(p, bracketPaint)
    }
}
