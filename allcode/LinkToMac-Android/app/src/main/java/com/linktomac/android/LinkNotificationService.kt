package com.linktomac.android

import android.app.ActivityOptions
import android.app.Notification
import android.app.PendingIntent
import android.app.Person
import android.app.RemoteInput
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Parcelable
import android.os.SystemClock
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Base64
import android.util.LruCache
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap

class LinkNotificationService : NotificationListenerService() {

    private data class ReplyActionHolder(
        val pendingIntent: PendingIntent,
        val remoteInputs: Array<RemoteInput>,
        val timestampMs: Long,
    )

    companion object {
        private const val TAG = "LinkNotif"
        private const val REPLY_ACTION_TTL_MS = 24L * 60L * 60L * 1000L
        private const val APP_ICON_SIZE_PX = 48
        private const val APP_ICON_CACHE_MAX_SIZE = 40
        private const val ALBUM_ART_MAX_SIZE_PX = 128
        private const val ALBUM_ART_JPEG_QUALITY = 70
        private const val MEDIA_PUSH_THROTTLE_MS = 400L

        private val OTP_KEYWORD_REGEX = Regex(
            "\\b(code|otp|verification|verify|pin|passcode|token|security|2fa|one[-\\s]?time)\\b",
            RegexOption.IGNORE_CASE,
        )
        private val OTP_DIGITS_REGEX = Regex("(?<![$€£¥.,\\d])\\b(\\d{4,8})\\b(?![.,]\\d)")

        @Volatile
        private var instance: LinkNotificationService? = null

        @Volatile
        var isListenerBound: Boolean = false
            private set

        @Volatile
        var mutedPackages: Set<String> = emptySet()

        private val replyActions = ConcurrentHashMap<String, ReplyActionHolder>()
        private val appIconCache = LruCache<String, String>(APP_ICON_CACHE_MAX_SIZE)

        @Volatile
        private var activeMediaController: MediaController? = null

        @Volatile
        var currentMediaTitle: String = StatusCatalog.S.MEDIA_NOTHING_PLAYING
        @Volatile
        var currentMediaArtist: String = StatusCatalog.S.MEDIA_UNKNOWN_ARTIST
        @Volatile
        var currentMediaIsPlaying: Boolean = false
        @Volatile
        var currentMediaDurationMs: Long = 0L
        @Volatile
        var currentMediaPositionMs: Long = 0L
        @Volatile
        var currentMediaAlbumArtBase64: String = ""

        private var lastArtTrackKey: String = ""

        /// Dispatches a media transport command through the active MediaController.
        /// Returns false when no active session can handle the action so the caller
        /// can fall back to AudioManager media keys.
        fun dispatchTransportAction(action: String): Boolean {
            val controller = activeMediaController ?: return false
            return try {
                val controls = controller.transportControls
                when (action) {
                    "PLAY" -> {
                        controls.play()
                        true
                    }
                    "PAUSE" -> {
                        controls.pause()
                        true
                    }
                    "PLAY_PAUSE" -> {
                        val state = controller.playbackState?.state ?: return false
                        if (state == PlaybackState.STATE_PLAYING || state == PlaybackState.STATE_BUFFERING) {
                            controls.pause()
                        } else {
                            controls.play()
                        }
                        true
                    }
                    "NEXT" -> {
                        controls.skipToNext()
                        true
                    }
                    "PREV" -> {
                        controls.skipToPrevious()
                        true
                    }
                    else -> false
                }
            } catch (e: Exception) {
                android.util.Log.w(TAG, "Media transport action '$action' failed: ${e.message}")
                false
            }
        }

        /// Seeks the active MediaController to [positionMs], clamped to track bounds.
        fun seekTo(positionMs: Long): Boolean {
            val controller = activeMediaController ?: return false
            return try {
                val duration = currentMediaDurationMs
                val clamped = positionMs.coerceAtLeast(0L).let { pos ->
                    if (duration > 0L) pos.coerceAtMost(duration) else pos
                }
                controller.transportControls.seekTo(clamped)
                currentMediaPositionMs = clamped
                true
            } catch (e: Exception) {
                android.util.Log.w(TAG, "Media seekTo($positionMs) failed: ${e.message}")
                false
            }
        }

        private fun pruneExpiredReplyActions(nowMs: Long = System.currentTimeMillis()) {
            replyActions.entries.removeIf { nowMs - it.value.timestampMs > REPLY_ACTION_TTL_MS }
        }

        /// Re-sends currently active, non-ongoing, non-summary notifications
        /// to the Mac (called on listener bind and after Mac authentication).
        fun syncActiveNotifications() {
            val service = instance ?: return
            if (!isListenerBound) return
            val active = try {
                service.activeNotifications
            } catch (e: Exception) {
                android.util.Log.w(TAG, "Failed to read active notifications: ${e.message}")
                return
            } ?: return

            service.updateActiveMediaSession()
            // Send oldest first so Mac inserts newest at index 0.
            active.sortedBy { it.postTime }.forEach { sbn ->
                service.forwardNotification(sbn, updateMedia = false)
            }
        }

        /// Returns whether the reply was actually handed to the system — the
        /// service relays this as NOTIFICATION_REPLY_ACK so the Mac can tell
        /// "sent" from "failed" (T20, Mac fixlist).
        fun performInlineReply(context: Context, key: String, replyText: String): Boolean {
            val nowMs = System.currentTimeMillis()
            pruneExpiredReplyActions(nowMs)
            val holder = replyActions[key] ?: run {
                android.util.Log.w(TAG, "Quick reply for unknown/expired notification key=$key")
                return false
            }
            val intent = Intent()
            val bundle = Bundle()
            for (remoteInput in holder.remoteInputs) {
                bundle.putCharSequence(remoteInput.resultKey, replyText)
            }
            RemoteInput.addResultsToIntent(holder.remoteInputs, intent, bundle)
            val options = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                ActivityOptions.makeBasic()
                    .setPendingIntentBackgroundActivityStartMode(
                        ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                    )
                    .toBundle()
            } else {
                null
            }
            return try {
                holder.pendingIntent.send(context, 0, intent, null, null, null, options)
                // Remove only the exact holder that succeeded so a concurrent
                // notification update keeps its newer PendingIntent.
                replyActions.remove(key, holder)
                true
            } catch (e: PendingIntent.CanceledException) {
                replyActions.remove(key, holder)
                android.util.Log.w(TAG, "Quick reply PendingIntent canceled for key=$key: ${e.message}")
                false
            } catch (e: Exception) {
                // Transient error: keep holder so the user can retry.
                android.util.Log.w(TAG, "Quick reply PendingIntent send failed: ${e.message}")
                false
            }
        }

        fun dismissNotification(key: String) {
            try {
                instance?.cancelNotification(key)
            } catch (e: Exception) {
                android.util.Log.w(TAG, "Remote dismissal failed for $key: ${e.message}")
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val mediaLock = Any()
    private var mediaSessionManager: MediaSessionManager? = null
    private var activeSessionsListener: MediaSessionManager.OnActiveSessionsChangedListener? = null
    private var attachedController: MediaController? = null
    private var attachedCallback: MediaController.Callback? = null
    private var lastMediaPushMs: Long = 0L
    private var pendingMediaPush: Boolean = false
    private val mediaPushRunnable = Runnable {
        synchronized(mediaLock) {
            pendingMediaPush = false
            lastMediaPushMs = SystemClock.elapsedRealtime()
        }
        if (!isListenerBound) return@Runnable
        sendMediaStatusUpdate()
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        instance = this
        isListenerBound = true
        registerMediaObservers()
        updateActiveMediaSession()
        syncActiveNotifications()
    }

    override fun onListenerDisconnected() {
        isListenerBound = false
        unregisterMediaObservers()
        if (instance === this) {
            instance = null
        }
        super.onListenerDisconnected()
    }

    override fun onDestroy() {
        isListenerBound = false
        unregisterMediaObservers()
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        forwardNotification(sbn, updateMedia = true)
    }

    private fun forwardNotification(sbn: StatusBarNotification, updateMedia: Boolean) {
        if (updateMedia) {
            updateActiveMediaSession()
        }

        val notif = sbn.notification ?: return
        if ((notif.flags and Notification.FLAG_ONGOING_EVENT) != 0) return
        if ((notif.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return
        if (sbn.packageName == packageName || sbn.packageName == "com.android.systemui") return
        if (sbn.packageName in mutedPackages) return

        val extras = notif.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: extras.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE)?.toString()?.trim()
            ?: ""
        val body = extractBodyText(extras, title)
        if (title.isEmpty() && body.isEmpty()) return

        val nowMs = System.currentTimeMillis()
        pruneExpiredReplyActions(nowMs)

        // Prefer SEMANTIC_ACTION_REPLY and require at least one free-form RemoteInput.
        val replyAction = notif.actions.orEmpty()
            .filter { action ->
                action.actionIntent != null &&
                    !action.remoteInputs.isNullOrEmpty() &&
                    action.remoteInputs.any { it.allowFreeFormInput }
            }
            .let { candidates ->
                candidates.firstOrNull {
                    it.semanticAction == Notification.Action.SEMANTIC_ACTION_REPLY
                } ?: candidates.firstOrNull()
            }

        val canReply = if (replyAction != null) {
            val freeFormInputs = replyAction.remoteInputs.filter { it.allowFreeFormInput }.toTypedArray()
            replyActions[sbn.key] = ReplyActionHolder(replyAction.actionIntent, freeFormInputs, nowMs)
            true
        } else {
            replyActions.remove(sbn.key)
            false
        }

        val otpMatch = extractOtpCode(title, body)

        val pm = applicationContext.packageManager
        val appName = try {
            pm.getApplicationLabel(pm.getApplicationInfo(sbn.packageName, 0)).toString()
        } catch (_: Exception) {
            sbn.packageName
        }
        val appIconBase64 = getAppIconBase64(pm, sbn.packageName)

        val itemJson = JSONObject().apply {
            put("id", sbn.key)
            put("packageName", sbn.packageName)
            put("appName", appName)
            put("title", title)
            put("body", body)
            put("timestamp", sbn.postTime)
            put("canReply", canReply)
            if (otpMatch != null) {
                put("otpCode", otpMatch)
            }
            if (!appIconBase64.isNullOrEmpty()) {
                put("appIconBase64", appIconBase64)
            }
        }

        val arr = JSONArray().apply { put(itemJson) }
        val bytes = WireProtocol.packJson("NOTIFICATION_POSTED") {
            put("notifications", arr)
        }
        LinkConnectionService.instance?.sendRawFrame(bytes)
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        val key = sbn?.key ?: return
        replyActions.remove(key)
        val bytes = WireProtocol.packJson(
            type = "NOTIFICATION_REMOVED",
            payloadMap = mapOf("id" to key)
        )
        LinkConnectionService.instance?.sendRawFrame(bytes)
        updateActiveMediaSession()
    }

    private fun extractBodyText(extras: Bundle, title: String): String {
        extractLatestMessagingText(extras, title)?.let { return it }
        extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim()
            ?.takeIf { it.isNotEmpty() }?.let { return it }
        extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim()
            ?.takeIf { it.isNotEmpty() }?.let { return it }
        extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()?.trim()
            ?.takeIf { it.isNotEmpty() }?.let { return it }
        return ""
    }

    private fun extractLatestMessagingText(extras: Bundle, title: String): String? {
        return try {
            val rawMessages: Array<out Parcelable>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                extras.getParcelableArray(Notification.EXTRA_MESSAGES, Parcelable::class.java)
            } else {
                @Suppress("DEPRECATION")
                extras.getParcelableArray(Notification.EXTRA_MESSAGES)
            }
            if (rawMessages.isNullOrEmpty()) return null

            val latest = rawMessages.mapNotNull { it as? Bundle }
                .lastOrNull { !it.getCharSequence("text")?.toString().isNullOrBlank() }
                ?: return null

            val messageText = latest.getCharSequence("text")?.toString()?.trim()
                ?.takeIf { it.isNotEmpty() } ?: return null
            val senderPerson = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                latest.getParcelable("sender_person", Person::class.java)
            } else {
                @Suppress("DEPRECATION")
                latest.getParcelable("sender_person") as? Person
            }
            val sender = senderPerson?.name?.toString()?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?: latest.getCharSequence("sender")?.toString()?.trim()
                    ?.takeIf { it.isNotEmpty() }

            if (sender != null && !sender.equals(title, ignoreCase = true)) {
                "$sender: $messageText"
            } else {
                messageText
            }
        } catch (e: Exception) {
            android.util.Log.w(TAG, "Malformed messaging notification extras: ${e.message}")
            null
        }
    }

    private fun extractOtpCode(title: String, body: String): String? {
        val combined = "$title\n$body"
        val keywordMatches = OTP_KEYWORD_REGEX.findAll(combined).toList()
        if (keywordMatches.isEmpty()) return null
        val digitMatches = OTP_DIGITS_REGEX.findAll(combined).toList()
        if (digitMatches.isEmpty()) return null
        if (digitMatches.size == 1) return digitMatches[0].groupValues[1]
        // Prefer the code closest after (or nearest to) an OTP keyword.
        return digitMatches.minByOrNull { digit ->
            keywordMatches.minOf { kw ->
                val delta = digit.range.first - kw.range.last
                if (delta >= 0) delta else (kw.range.first - digit.range.last) + 100
            }
        }?.groupValues?.get(1)
    }

    private fun getAppIconBase64(pm: PackageManager, pkg: String): String? {
        appIconCache.get(pkg)?.let { cached ->
            return cached.ifEmpty { null }
        }
        val encoded = try {
            val drawable = pm.getApplicationIcon(pkg)
            val bitmap = Bitmap.createBitmap(APP_ICON_SIZE_PX, APP_ICON_SIZE_PX, Bitmap.Config.ARGB_8888)
            try {
                val canvas = Canvas(bitmap)
                drawable.setBounds(0, 0, APP_ICON_SIZE_PX, APP_ICON_SIZE_PX)
                drawable.draw(canvas)
                val out = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
            } finally {
                bitmap.recycle()
            }
        } catch (e: Exception) {
            android.util.Log.w(TAG, "App icon encode failed for $pkg: ${e.message}")
            ""
        }
        appIconCache.put(pkg, encoded)
        return encoded.ifEmpty { null }
    }

    private fun registerMediaObservers() {
        unregisterMediaObservers()
        try {
            val msm = getSystemService(Context.MEDIA_SESSION_SERVICE) as MediaSessionManager
            val listener = MediaSessionManager.OnActiveSessionsChangedListener { controllers ->
                handleActiveSessions(controllers.orEmpty())
            }
            val component = ComponentName(this, LinkNotificationService::class.java)
            msm.addOnActiveSessionsChangedListener(listener, component, mainHandler)
            synchronized(mediaLock) {
                mediaSessionManager = msm
                activeSessionsListener = listener
            }
        } catch (e: Exception) {
            android.util.Log.w(TAG, "Media session listener registration failed: ${e.message}")
        }
    }

    private fun unregisterMediaObservers() {
        val msm: MediaSessionManager?
        val listener: MediaSessionManager.OnActiveSessionsChangedListener?
        val oldController: MediaController?
        val oldCallback: MediaController.Callback?
        synchronized(mediaLock) {
            mainHandler.removeCallbacks(mediaPushRunnable)
            pendingMediaPush = false
            msm = mediaSessionManager
            listener = activeSessionsListener
            mediaSessionManager = null
            activeSessionsListener = null
            oldController = attachedController
            oldCallback = attachedCallback
            attachedController = null
            attachedCallback = null
            if (activeMediaController === oldController) {
                activeMediaController = null
            }
        }
        if (msm != null && listener != null) {
            try {
                msm.removeOnActiveSessionsChangedListener(listener)
            } catch (e: Exception) {
                android.util.Log.w(TAG, "Media session listener removal failed: ${e.message}")
            }
        }
        if (oldController != null && oldCallback != null) {
            try {
                oldController.unregisterCallback(oldCallback)
            } catch (e: Exception) {
                android.util.Log.w(TAG, "Media controller callback removal failed: ${e.message}")
            }
        }
    }

    private fun selectBestController(controllers: List<MediaController>): MediaController? {
        if (controllers.isEmpty()) return null
        return controllers.firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING }
            ?: controllers.firstOrNull {
                val state = it.playbackState?.state
                state == PlaybackState.STATE_PAUSED || state == PlaybackState.STATE_BUFFERING
            }
            ?: controllers.firstOrNull()
    }

    private fun createControllerCallback(controller: MediaController): MediaController.Callback {
        return object : MediaController.Callback() {
            override fun onMetadataChanged(metadata: MediaMetadata?) {
                if (attachedController !== controller) return
                applyMediaState(metadata, controller.playbackState)
            }

            override fun onPlaybackStateChanged(state: PlaybackState?) {
                if (attachedController !== controller) return
                applyMediaState(controller.metadata, state)
            }

            override fun onSessionDestroyed() {
                if (attachedController !== controller) return
                updateActiveMediaSession()
            }
        }
    }

    private fun handleActiveSessions(controllers: List<MediaController>) {
        val selected = selectBestController(controllers)
        val oldController: MediaController?
        val oldCallback: MediaController.Callback?
        var swapped = false
        synchronized(mediaLock) {
            if (attachedController?.sessionToken == selected?.sessionToken) {
                oldController = null
                oldCallback = null
            } else {
                oldController = attachedController
                oldCallback = attachedCallback
                swapped = true
                if (selected != null) {
                    val newCallback = createControllerCallback(selected)
                    try {
                        selected.registerCallback(newCallback, mainHandler)
                        attachedController = selected
                        attachedCallback = newCallback
                        activeMediaController = selected
                    } catch (e: Exception) {
                        android.util.Log.w(TAG, "Media controller callback register failed: ${e.message}")
                        attachedController = null
                        attachedCallback = null
                        activeMediaController = null
                    }
                } else {
                    attachedController = null
                    attachedCallback = null
                    activeMediaController = null
                }
            }
        }
        if (swapped && oldController != null && oldCallback != null) {
            try {
                oldController.unregisterCallback(oldCallback)
            } catch (e: Exception) {
                android.util.Log.w(TAG, "Previous media callback unregister failed: ${e.message}")
            }
        }
        if (activeMediaController != null) {
            applyMediaState(activeMediaController?.metadata, activeMediaController?.playbackState)
        } else {
            applyMediaState(null, null)
        }
    }

    private fun updateActiveMediaSession() {
        try {
            val msm = getSystemService(Context.MEDIA_SESSION_SERVICE) as MediaSessionManager
            val controllers = msm.getActiveSessions(
                ComponentName(this, LinkNotificationService::class.java)
            )
            handleActiveSessions(controllers)
        } catch (e: Exception) {
            // Media-session enumeration needs the listener binding + Notification
            // permission; keep the last known title rather than crashing.
            android.util.Log.w(TAG, "Media session read failed: ${e.message}")
        }
    }

    private fun applyMediaState(meta: MediaMetadata?, playbackState: PlaybackState?) {
        val changed: Boolean
        synchronized(mediaLock) {
            val prevTitle = currentMediaTitle
            val prevArtist = currentMediaArtist
            val prevIsPlaying = currentMediaIsPlaying
            val prevDurationMs = currentMediaDurationMs
            val prevAlbumArt = currentMediaAlbumArtBase64

            val newTitle: String
            val newArtist: String
            val newDurationMs: Long
            val newIsPlaying: Boolean
            val newPositionMs: Long
            val newAlbumArt: String

            if (meta != null) {
                newTitle = meta.getString(MediaMetadata.METADATA_KEY_TITLE)?.trim()?.takeIf { it.isNotEmpty() }
                    ?: meta.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE)?.trim()?.takeIf { it.isNotEmpty() }
                    ?: StatusCatalog.S.MEDIA_PLAYING_FALLBACK
                newArtist = meta.getString(MediaMetadata.METADATA_KEY_ARTIST)?.trim()?.takeIf { it.isNotEmpty() }
                    ?: meta.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST)?.trim()?.takeIf { it.isNotEmpty() }
                    ?: meta.getString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE)?.trim()?.takeIf { it.isNotEmpty() }
                    ?: ""
                newDurationMs = meta.getLong(MediaMetadata.METADATA_KEY_DURATION).coerceAtLeast(0L)
                newIsPlaying = playbackState?.state == PlaybackState.STATE_PLAYING
                val rawPos = playbackState?.position ?: 0L
                newPositionMs = when {
                    rawPos < 0L -> 0L
                    newDurationMs > 0L -> rawPos.coerceAtMost(newDurationMs)
                    else -> rawPos
                }
                val trackKey = "$newTitle\u0000$newArtist"
                newAlbumArt = if (trackKey != lastArtTrackKey) {
                    lastArtTrackKey = trackKey
                    extractAlbumArtBitmap(meta)?.let { encodeAlbumArtBase64(it) } ?: ""
                } else if (prevAlbumArt.isEmpty()) {
                    // Catch album art that arrives shortly after initial metadata.
                    extractAlbumArtBitmap(meta)?.let { encodeAlbumArtBase64(it) } ?: ""
                } else {
                    prevAlbumArt
                }
            } else {
                // No active session = playback stopped: report it instead of
                // pinning the stale last track as if it were still playing
                // (Mac fixlist T18 — the Mac resets its media remote on this).
                newTitle = StatusCatalog.S.MEDIA_NOTHING_PLAYING
                newArtist = StatusCatalog.S.MEDIA_UNKNOWN_ARTIST
                newDurationMs = 0L
                newIsPlaying = false
                newPositionMs = 0L
                lastArtTrackKey = ""
                newAlbumArt = ""
            }

            currentMediaTitle = newTitle
            currentMediaArtist = newArtist
            currentMediaIsPlaying = newIsPlaying
            currentMediaDurationMs = newDurationMs
            currentMediaPositionMs = newPositionMs
            currentMediaAlbumArtBase64 = newAlbumArt

            changed = newTitle != prevTitle ||
                newArtist != prevArtist ||
                newIsPlaying != prevIsPlaying ||
                newAlbumArt != prevAlbumArt ||
                (newDurationMs != prevDurationMs && newDurationMs > 0L)
        }
        if (changed) {
            scheduleMediaStatusPush()
        }
    }

    private fun extractAlbumArtBitmap(meta: MediaMetadata): Bitmap? {
        return try {
            meta.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
                ?: meta.getBitmap(MediaMetadata.METADATA_KEY_ART)
                ?: meta.getBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON)
        } catch (e: Exception) {
            android.util.Log.w(TAG, "Album art read failed: ${e.message}")
            null
        }
    }

    private fun encodeAlbumArtBase64(source: Bitmap): String {
        if (source.isRecycled || source.width <= 0 || source.height <= 0) return ""
        return try {
            val scale = minOf(
                ALBUM_ART_MAX_SIZE_PX.toFloat() / source.width.toFloat(),
                ALBUM_ART_MAX_SIZE_PX.toFloat() / source.height.toFloat(),
                1f,
            )
            val targetW = (source.width * scale).toInt().coerceAtLeast(1)
            val targetH = (source.height * scale).toInt().coerceAtLeast(1)
            val scaled = if (targetW != source.width || targetH != source.height) {
                Bitmap.createScaledBitmap(source, targetW, targetH, true)
            } else {
                source
            }
            try {
                val out = ByteArrayOutputStream()
                scaled.compress(Bitmap.CompressFormat.JPEG, ALBUM_ART_JPEG_QUALITY, out)
                Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
            } finally {
                if (scaled !== source && !scaled.isRecycled) {
                    scaled.recycle()
                }
            }
        } catch (e: Exception) {
            android.util.Log.w(TAG, "Album art encode failed: ${e.message}")
            ""
        }
    }

    private fun scheduleMediaStatusPush() {
        if (!isListenerBound || LinkConnectionService.instance == null) return
        synchronized(mediaLock) {
            if (pendingMediaPush) return
            val elapsed = SystemClock.elapsedRealtime() - lastMediaPushMs
            val delayMs = (MEDIA_PUSH_THROTTLE_MS - elapsed).coerceAtLeast(0L)
            pendingMediaPush = true
            if (delayMs == 0L) {
                mainHandler.post(mediaPushRunnable)
            } else {
                mainHandler.postDelayed(mediaPushRunnable, delayMs)
            }
        }
    }

    private fun sendMediaStatusUpdate() {
        val conn = LinkConnectionService.instance ?: return
        val bytes = WireProtocol.packJson(
            type = "STATUS_UPDATE",
            payloadMap = mapOf(
                "mediaTitle" to currentMediaTitle,
                "mediaArtist" to currentMediaArtist,
                "mediaIsPlaying" to currentMediaIsPlaying.toString(),
                "mediaDurationMs" to currentMediaDurationMs.toString(),
                "mediaPositionMs" to currentMediaPositionMs.toString(),
                "mediaAlbumArt" to currentMediaAlbumArtBase64,
            )
        )
        conn.sendRawFrame(bytes)
    }
}
