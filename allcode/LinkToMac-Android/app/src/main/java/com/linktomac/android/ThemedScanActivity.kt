package com.linktomac.android

import android.view.View
import android.view.ViewGroup
import android.widget.ImageButton
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.journeyapps.barcodescanner.CaptureActivity
import com.journeyapps.barcodescanner.DecoratedBarcodeView

/**
 * Quiet-premium QR scanner: full-bleed camera with the brand-accent viewfinder,
 * a readable prompt chip, and a flashlight toggle — replacing the stock
 * library screen (red laser, bare floating hint, no torch).
 */
class ThemedScanActivity : CaptureActivity() {

    private var torchOn = false

    override fun initializeContent(): DecoratedBarcodeView {
        setContentView(R.layout.activity_themed_scanner)
        val barcodeView = findViewById<DecoratedBarcodeView>(R.id.zxing_barcode_scanner)

        // The library renders its own status text on the camera feed; hide it —
        // the themed prompt chip below carries the instruction.
        barcodeView.statusView?.visibility = View.GONE

        // Kill the library's full-width laser sweep (neon). The reticle and
        // mask are drawn by ScanReticleView in the layout — with a full-bleed
        // centerCrop preview the library's framing rect equals the whole view,
        // so its own mask covers nothing and its frame color isn't settable in
        // this version (4.3.0 has no setFrameColor / corner-bracket API).
        barcodeView.viewFinder?.setLaserVisibility(false)

        val closeBtn = findViewById<ImageButton>(R.id.close_button)
        closeBtn.setOnClickListener { finish() }

        val torch = findViewById<ImageButton>(R.id.torch_button)
        val prompt = findViewById<View>(R.id.prompt_text)
        val closeBaseTop = (closeBtn.layoutParams as? ViewGroup.MarginLayoutParams)?.topMargin ?: 0
        val closeBaseLeft = (closeBtn.layoutParams as? ViewGroup.MarginLayoutParams)?.leftMargin ?: 0
        val torchBaseTop = (torch.layoutParams as? ViewGroup.MarginLayoutParams)?.topMargin ?: 0
        val torchBaseRight = (torch.layoutParams as? ViewGroup.MarginLayoutParams)?.rightMargin ?: 0
        val promptBaseBottom = (prompt?.layoutParams as? ViewGroup.MarginLayoutParams)?.bottomMargin ?: 0
        ViewCompat.setOnApplyWindowInsetsListener(barcodeView.rootView) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            (closeBtn.layoutParams as? ViewGroup.MarginLayoutParams)?.let {
                it.topMargin = closeBaseTop + bars.top
                it.leftMargin = closeBaseLeft + bars.left
                closeBtn.layoutParams = it
            }
            (torch.layoutParams as? ViewGroup.MarginLayoutParams)?.let {
                it.topMargin = torchBaseTop + bars.top
                it.rightMargin = torchBaseRight + bars.right
                torch.layoutParams = it
            }
            (prompt?.layoutParams as? ViewGroup.MarginLayoutParams)?.let {
                it.bottomMargin = promptBaseBottom + bars.bottom
                prompt.layoutParams = it
            }
            insets
        }
        torch.setOnClickListener {
            torchOn = !torchOn
            if (torchOn) {
                barcodeView.setTorchOn()
                torch.setImageResource(R.drawable.ic_torch_on)
            } else {
                barcodeView.setTorchOff()
                torch.setImageResource(R.drawable.ic_torch_off)
            }
        }
        return barcodeView
    }
}
