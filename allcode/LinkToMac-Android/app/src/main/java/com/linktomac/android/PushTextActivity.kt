package com.linktomac.android

import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity

/**
 * Lightweight transparent trampoline handling Android's text selection menu
 * ("Send to Mac") via [Intent.ACTION_PROCESS_TEXT].
 */
class PushTextActivity : ComponentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val text = intent?.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
        if (!text.isNullOrBlank()) {
            val isUrl = ClipboardHistoryStore.isValidWebUrl(text)
            val kind = if (isUrl) "url" else "text"
            val appCtx = applicationContext
            val isReady = LinkConnectionService.instance != null && LinkConnectionService.isConnectedState

            ClipboardHistoryStore.record(
                context = appCtx,
                content = text,
                isUrl = isUrl,
                kind = kind,
                source = "Android"
            )

            LinkConnectionService.runWhenAuthenticated { svc ->
                val frame = WireProtocol.packJson(
                    type = "CLIPBOARD_SYNC",
                    payloadMap = mapOf(
                        "content" to text,
                        "isUrl" to isUrl.toString(),
                        "kind" to kind
                    )
                )
                svc.sendRawFrame(frame)
            }

            Toast.makeText(
                appCtx,
                if (isReady) "Sent to Mac" else "Queued for Mac",
                Toast.LENGTH_SHORT
            ).show()
        }

        finish()
    }
}
