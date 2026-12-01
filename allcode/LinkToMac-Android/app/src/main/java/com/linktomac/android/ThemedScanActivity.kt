package com.linktomac.android

import android.view.View
import android.widget.ImageButton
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

        findViewById<ImageButton>(R.id.close_button).setOnClickListener { finish() }

        val torch = findViewById<ImageButton>(R.id.torch_button)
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
