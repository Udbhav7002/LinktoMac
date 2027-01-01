package com.linktomac.android

import android.annotation.SuppressLint
import android.app.Activity
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.ContactsContract
import android.provider.Telephony
import android.telecom.TelecomManager
import android.telephony.SmsManager
import android.util.Base64
import android.util.Log
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

object SmsContactsCallBridge {

    private const val TAG = "SmsContactsCallBridge"
    private const val MAX_CONTACTS = 1000
    private const val MAX_SMS_THREADS = 40
    private const val MAX_MESSAGES_PER_THREAD = 20
    private const val MAX_SMS_SCAN_ROWS = 600
    private const val MAX_MMS_SCAN_ROWS = 20
    private const val MAX_MMS_IMAGE_BASE64_BYTES = 60 * 1024
    private const val MAX_MMS_THUMB_DIM_PX = 320
    private const val MAX_MMS_TEXT_BYTES = 4096
    private const val SMS_SEND_TIMEOUT_MS = 30_000L
    private const val MMS_ADDR_TYPE_FROM = 137
    private const val MMS_ADDR_TYPE_TO = 151

    private val nextRequestCode = AtomicInteger(1000)

    /**
     * Strips spaces, hyphens, parentheses, and dots while preserving an optional
     * leading `+` and ASCII digits. Returns empty string if no digits remain.
     */
    fun normalizePhone(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return ""
        val hasPlus = trimmed.startsWith("+")
        val digits = buildString(trimmed.length) {
            for (ch in trimmed) {
                if (ch in '0'..'9') append(ch)
            }
        }
        if (digits.isEmpty()) return ""
        return if (hasPlus) "+$digits" else digits
    }

    private fun last10Digits(normalized: String): String? {
        val digits = if (normalized.startsWith("+")) normalized.substring(1) else normalized
        return if (digits.length >= 10) digits.takeLast(10) else null
    }

    private fun threadGroupKey(address: String): String {
        val normalized = normalizePhone(address)
        if (normalized.isEmpty()) return address
        return last10Digits(normalized) ?: normalized
    }

    /**
     * Resolves a display name for [number] via [ContactsContract.PhoneLookup],
     * falling back to [number] (or `"Unknown"` when blank) if unmatched or
     * if `READ_CONTACTS` is missing.
     */
    fun resolveCallerName(context: Context, number: String): String {
        val trimmed = number.trim()
        if (trimmed.isEmpty() || trimmed == "Cellular Call" || trimmed == "Unknown") {
            return trimmed.ifEmpty { "Unknown" }
        }
        return try {
            val lookupUri = Uri.withAppendedPath(
                ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
                Uri.encode(trimmed)
            )
            context.contentResolver.query(
                lookupUri,
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                null, null, null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val name = cursor.getString(0)?.trim()
                    if (!name.isNullOrEmpty()) return@use name
                }
                trimmed
            } ?: trimmed
        } catch (e: SecurityException) {
            Log.w(TAG, "Caller lookup permission denied: ${e.message}")
            trimmed
        } catch (e: Exception) {
            Log.w(TAG, "Caller lookup failed: ${e.message}")
            trimmed
        }
    }

    /** Returns the device's current microphone mute state (false if unavailable). */
    fun isMicrophoneMuted(context: Context): Boolean {
        return try {
            val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            audioManager?.isMicrophoneMute == true
        } catch (e: Exception) {
            Log.w(TAG, "Could not read microphone mute state: ${e.message}")
            false
        }
    }

    private fun resolveFromContactMaps(
        address: String,
        byNormalized: Map<String, String>,
        byLast10: Map<String, String>,
        byRaw: Map<String, String>
    ): String? {
        val normalized = normalizePhone(address)
        if (normalized.isNotEmpty()) {
            byNormalized[normalized]?.let { return it }
            last10Digits(normalized)?.let { suffix ->
                byLast10[suffix]?.let { return it }
            }
        }
        return byRaw[address]
    }

    @SuppressLint("Range")
    fun syncSmsAndContactsToMac(context: Context) {
        val contactsByNormalized = mutableMapOf<String, String>()
        val contactsByLast10 = mutableMapOf<String, String>()
        val contactsByRaw = mutableMapOf<String, String>()
        val seenNormalized = mutableSetOf<String>()
        val contactsArray = JSONArray()
        var contactsTruncated = false

        // 1. Load Contacts (capped at 1000, deduplicated by normalized number)
        try {
            context.contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                arrayOf(
                    ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
                    ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                    ContactsContract.CommonDataKinds.Phone.NUMBER
                ),
                null, null,
                ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME + " ASC"
            )?.use { cursor ->
                var count = 0
                while (cursor.moveToNext()) {
                    val id = cursor.getString(0) ?: ""
                    val rawNumber = cursor.getString(2)?.trim() ?: ""
                    if (rawNumber.isEmpty()) continue
                    val normalized = normalizePhone(rawNumber)
                    if (normalized.isEmpty()) continue
                    if (!seenNormalized.add(normalized)) continue
                    if (count >= MAX_CONTACTS) {
                        contactsTruncated = true
                        break
                    }
                    val name = cursor.getString(1)?.trim().orEmpty().ifEmpty { rawNumber }
                    contactsByNormalized.putIfAbsent(normalized, name)
                    last10Digits(normalized)?.let { suffix ->
                        contactsByLast10.putIfAbsent(suffix, name)
                    }
                    contactsByRaw.putIfAbsent(rawNumber, name)
                    contactsArray.put(JSONObject().apply {
                        put("id", "$id-$normalized")
                        put("name", name)
                        put("phoneNumber", rawNumber)
                    })
                    count++
                }
            }
        } catch (e: SecurityException) {
            // Permission-denied must degrade to an EMPTY-but-valid snapshot,
            // and tell the user why the Mac side looks empty.
            Log.w(TAG, "Contacts query permission denied: ${e.message}")
            LinkConnectionService.statusMessage = StatusCatalog.S.PERMISSION_CONTACTS
        } catch (e: Exception) {
            Log.w(TAG, "Contacts query failed: ${e.message}")
        }

        // 2. Load Recent SMS Messages & Group by Canonical Number (no SQL LIMIT in sortOrder)
        val threadsMap = linkedMapOf<String, MutableList<JSONObject>>()
        val threadAddresses = mutableMapOf<String, String>()
        val fullThreads = mutableSetOf<String>()
        try {
            context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                arrayOf(
                    Telephony.Sms._ID,
                    Telephony.Sms.ADDRESS,
                    Telephony.Sms.BODY,
                    Telephony.Sms.DATE,
                    Telephony.Sms.TYPE
                ),
                null, null,
                Telephony.Sms.DATE + " DESC"
            )?.use { cursor ->
                var scannedRows = 0
                while (cursor.moveToNext() && scannedRows < MAX_SMS_SCAN_ROWS) {
                    scannedRows++
                    val id = cursor.getString(0) ?: ""
                    val addr = cursor.getString(1)?.trim().orEmpty().ifEmpty { "Unknown" }
                    val body = cursor.getString(2) ?: ""
                    val date = cursor.getLong(3)
                    val type = cursor.getInt(4)
                    val isIncoming = (type == Telephony.Sms.MESSAGE_TYPE_INBOX)

                    val msgJson = JSONObject().apply {
                        put("id", id)
                        put("address", addr)
                        put("body", body)
                        put("date", date)
                        put("isIncoming", isIncoming)
                    }

                    val groupKey = threadGroupKey(addr)
                    val list = threadsMap[groupKey]
                    if (list == null) {
                        if (threadsMap.size >= MAX_SMS_THREADS) {
                            if (fullThreads.size >= MAX_SMS_THREADS) break
                            continue
                        }
                        val newList = mutableListOf(msgJson)
                        threadsMap[groupKey] = newList
                        threadAddresses[groupKey] = addr
                    } else {
                        if (list.size >= MAX_MESSAGES_PER_THREAD) {
                            fullThreads.add(groupKey)
                            if (threadsMap.size >= MAX_SMS_THREADS && fullThreads.size >= MAX_SMS_THREADS) break
                            continue
                        }
                        list.add(msgJson)
                        if (list.size >= MAX_MESSAGES_PER_THREAD) {
                            fullThreads.add(groupKey)
                        }
                    }
                }
            }
        } catch (e: SecurityException) {
            Log.w(TAG, "SMS query permission denied: ${e.message}")
            if (BuildConfig.ENABLE_RESTRICTED_SMS_CALL_LOG) {
                LinkConnectionService.statusMessage = StatusCatalog.S.PERMISSION_SMS
            }
        } catch (e: Exception) {
            Log.w(TAG, "SMS query failed: ${e.message}")
        }

        // 3. Optional MMS metadata + small image thumbnails (never fails SMS sync)
        loadRecentMmsIntoThreads(context, threadsMap, threadAddresses)

        // 4. Build sorted threads payload
        val threadEntries = mutableListOf<Pair<Long, JSONObject>>()
        for ((groupKey, messages) in threadsMap) {
            messages.sortBy { it.optLong("date") }
            val trimmedMessages = if (messages.size > MAX_MESSAGES_PER_THREAD) {
                messages.takeLast(MAX_MESSAGES_PER_THREAD)
            } else {
                messages
            }
            val lastMsg = trimmedMessages.lastOrNull()
            val addr = threadAddresses[groupKey] ?: lastMsg?.optString("address").orEmpty().ifEmpty { "Unknown" }
            val contactName = resolveFromContactMaps(
                addr, contactsByNormalized, contactsByLast10, contactsByRaw
            ) ?: if (contactsTruncated) resolveCallerName(context, addr) else addr

            val lastBody = lastMsg?.optString("body").orEmpty().ifEmpty {
                if (lastMsg?.optString("imageBase64").orEmpty().isNotEmpty()) "[Image]" else ""
            }
            val timestamp = lastMsg?.optLong("date") ?: System.currentTimeMillis()
            threadEntries.add(
                timestamp to JSONObject().apply {
                    put("id", addr)
                    put("contactName", contactName)
                    put("address", addr)
                    put("lastMessage", lastBody)
                    put("timestamp", timestamp)
                    put("messages", JSONArray(trimmedMessages))
                }
            )
        }
        threadEntries.sortByDescending { it.first }
        val threadsArray = JSONArray()
        for ((_, threadJson) in threadEntries) {
            threadsArray.put(threadJson)
        }

        val frame = WireProtocol.packJson("SMS_THREADS_SYNC") {
            put("smsThreads", threadsArray)
            put("contacts", contactsArray)
        }
        LinkConnectionService.instance?.sendRawFrame(frame)
    }

    private fun loadRecentMmsIntoThreads(
        context: Context,
        threadsMap: LinkedHashMap<String, MutableList<JSONObject>>,
        threadAddresses: MutableMap<String, String>
    ) {
        try {
            context.contentResolver.query(
                Telephony.Mms.CONTENT_URI,
                arrayOf(
                    Telephony.Mms._ID,
                    Telephony.Mms.DATE,
                    Telephony.Mms.MESSAGE_BOX
                ),
                null, null,
                Telephony.Mms.DATE + " DESC"
            )?.use { cursor ->
                var scanned = 0
                while (cursor.moveToNext() && scanned < MAX_MMS_SCAN_ROWS) {
                    scanned++
                    val mmsId = cursor.getString(0) ?: continue
                    val rawDate = cursor.getLong(1)
                    // Android stores MMS DATE in seconds; guard against OEMs storing ms.
                    val dateMs = if (rawDate in 1L..9_999_999_999L) rawDate * 1000L else rawDate
                    val msgBox = cursor.getInt(2)
                    val isIncoming = (msgBox == Telephony.Mms.MESSAGE_BOX_INBOX)

                    val addr = queryMmsAddress(context, mmsId, isIncoming) ?: continue
                    val (bodyText, imageBase64) = queryMmsParts(context, mmsId)
                    if (bodyText.isEmpty() && imageBase64.isNullOrEmpty()) continue

                    val displayBody = bodyText.ifEmpty { "[Image]" }
                    val msgJson = JSONObject().apply {
                        put("id", "mms-$mmsId")
                        put("address", addr)
                        put("body", displayBody)
                        put("date", dateMs)
                        put("isIncoming", isIncoming)
                        put("isMms", true)
                        if (!imageBase64.isNullOrEmpty()) {
                            put("imageBase64", imageBase64)
                        }
                    }

                    val groupKey = threadGroupKey(addr)
                    val existing = threadsMap[groupKey]
                    if (existing != null) {
                        existing.add(msgJson)
                    } else if (threadsMap.size < MAX_SMS_THREADS) {
                        threadsMap[groupKey] = mutableListOf(msgJson)
                        threadAddresses[groupKey] = addr
                    }
                }
            }
        } catch (e: SecurityException) {
            Log.d(TAG, "MMS query skipped (permission denied): ${e.message}")
        } catch (e: Exception) {
            Log.d(TAG, "MMS query skipped: ${e.message}")
        }
    }

    private fun queryMmsAddress(context: Context, mmsId: String, isIncoming: Boolean): String? {
        val preferredType = if (isIncoming) MMS_ADDR_TYPE_FROM else MMS_ADDR_TYPE_TO
        return try {
            val addrUri = Uri.parse("content://mms/$mmsId/addr")
            var fallback: String? = null
            context.contentResolver.query(
                addrUri,
                arrayOf("address", "type"),
                null, null, null
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    val raw = cursor.getString(0)?.trim().orEmpty()
                    val type = cursor.getInt(1)
                    if (raw.isEmpty() || raw.equals("insert-address-token", ignoreCase = true)) {
                        continue
                    }
                    if (type == preferredType) return@use raw
                    if (fallback == null) fallback = raw
                }
                fallback
            }
        } catch (e: Exception) {
            Log.d(TAG, "MMS addr lookup failed for $mmsId: ${e.message}")
            null
        }
    }

    private fun queryMmsParts(context: Context, mmsId: String): Pair<String, String?> {
        val textBuilder = StringBuilder()
        var imageBase64: String? = null
        try {
            val partUri = Uri.parse("content://mms/part")
            context.contentResolver.query(
                partUri,
                arrayOf("_id", "ct", "text"),
                "mid=?",
                arrayOf(mmsId),
                "_id ASC"
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    val partId = cursor.getString(0) ?: continue
                    val contentType = cursor.getString(1)?.lowercase()?.trim() ?: continue
                    if (contentType == "text/plain") {
                        val inlineText = cursor.getString(2)?.trim().orEmpty()
                        val partText = inlineText.ifEmpty { readMmsTextPart(context, partId) }
                        if (partText.isNotEmpty()) {
                            if (textBuilder.isNotEmpty()) textBuilder.append('\n')
                            textBuilder.append(partText)
                        }
                    } else if (imageBase64 == null && contentType.startsWith("image/")) {
                        val encoded = decodeMmsImageThumbnailBase64(
                            context,
                            Uri.parse("content://mms/part/$partId")
                        )
                        if (!encoded.isNullOrEmpty() && encoded.length <= MAX_MMS_IMAGE_BASE64_BYTES) {
                            imageBase64 = encoded
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.d(TAG, "MMS parts lookup failed for $mmsId: ${e.message}")
        }
        return textBuilder.toString().trim() to imageBase64
    }

    private fun readMmsTextPart(context: Context, partId: String): String {
        return try {
            context.contentResolver.openInputStream(Uri.parse("content://mms/part/$partId"))?.use { input ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(1024)
                var total = 0
                while (total < MAX_MMS_TEXT_BYTES) {
                    val read = input.read(buf, 0, minOf(buf.size, MAX_MMS_TEXT_BYTES - total))
                    if (read <= 0) break
                    out.write(buf, 0, read)
                    total += read
                }
                out.toString(Charsets.UTF_8.name()).trim()
            } ?: ""
        } catch (_: Exception) {
            ""
        }
    }

    private fun decodeMmsImageThumbnailBase64(context: Context, partUri: Uri): String? {
        var decoded: Bitmap? = null
        var scaled: Bitmap? = null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            context.contentResolver.openInputStream(partUri)?.use { input ->
                BitmapFactory.decodeStream(input, null, bounds)
            } ?: return null
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

            var sampleSize = 1
            while ((bounds.outWidth / sampleSize) > MAX_MMS_THUMB_DIM_PX * 2 ||
                (bounds.outHeight / sampleSize) > MAX_MMS_THUMB_DIM_PX * 2
            ) {
                sampleSize *= 2
            }

            val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
            val src = context.contentResolver.openInputStream(partUri)?.use { input ->
                BitmapFactory.decodeStream(input, null, decodeOpts)
            } ?: return null
            decoded = src

            val maxDim = maxOf(src.width, src.height)
            val target = if (maxDim > MAX_MMS_THUMB_DIM_PX) {
                val ratio = MAX_MMS_THUMB_DIM_PX.toFloat() / maxDim.toFloat()
                val w = maxOf(1, (src.width * ratio).toInt())
                val h = maxOf(1, (src.height * ratio).toInt())
                Bitmap.createScaledBitmap(src, w, h, true).also {
                    if (it !== src) scaled = it
                }
            } else {
                src
            }

            compressBitmapUnderLimit(target) ?: run {
                val smallerW = maxOf(1, (target.width * 0.6f).toInt())
                val smallerH = maxOf(1, (target.height * 0.6f).toInt())
                val tiny = Bitmap.createScaledBitmap(target, smallerW, smallerH, true)
                try {
                    compressBitmapUnderLimit(tiny, qualities = intArrayOf(35, 25))
                } finally {
                    if (tiny !== target) tiny.recycle()
                }
            }
        } catch (e: OutOfMemoryError) {
            Log.w(TAG, "MMS thumbnail decode OOM: ${e.message}")
            null
        } catch (e: Exception) {
            Log.d(TAG, "MMS thumbnail decode failed: ${e.message}")
            null
        } finally {
            scaled?.recycle()
            decoded?.recycle()
        }
    }

    private fun compressBitmapUnderLimit(
        bitmap: Bitmap,
        qualities: IntArray = intArrayOf(65, 50, 35, 25)
    ): String? {
        val out = ByteArrayOutputStream()
        for (quality in qualities) {
            out.reset()
            if (!bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)) continue
            val encoded = Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
            if (encoded.isNotEmpty() && encoded.length <= MAX_MMS_IMAGE_BASE64_BYTES) {
                return encoded
            }
        }
        return null
    }

    private fun getSmsManager(context: Context): SmsManager? {
        return if (Build.VERSION.SDK_INT >= 31) {
            context.getSystemService(SmsManager::class.java)
        } else {
            @Suppress("DEPRECATION")
            SmsManager.getDefault()
        }
    }

    private fun emitSmsVerdict(type: String, msgId: String) {
        if (msgId.isEmpty()) return
        LinkConnectionService.instance?.sendRawFrame(
            WireProtocol.packJson(
                type = type,
                payloadMap = mapOf("msgId" to msgId)
            )
        )
    }

    fun sendSms(context: Context, address: String, body: String, msgId: String = "") {
        val target = address.trim()
        if (target.isEmpty() || body.isEmpty()) {
            Log.w(TAG, "SMS send skipped: empty address or body")
            LinkConnectionService.statusMessage = StatusCatalog.S.SMS_SEND_FAILED
            emitSmsVerdict("SMS_FAILED", msgId)
            return
        }

        val smsManager = getSmsManager(context)
        if (smsManager == null) {
            Log.w(TAG, "SMS send failed: SmsManager unavailable")
            LinkConnectionService.statusMessage = StatusCatalog.S.SMS_RADIO_OFF
            emitSmsVerdict("SMS_FAILED", msgId)
            return
        }

        val appContext = context.applicationContext
        val action = "com.linktomac.android.SMS_SENT.${UUID.randomUUID()}"

        val divided = try {
            smsManager.divideMessage(body)
        } catch (e: Exception) {
            Log.w(TAG, "divideMessage failed, falling back to single part: ${e.message}")
            null
        }
        val totalParts = if (divided != null && divided.size > 1) divided.size else 1

        val remainingParts = AtomicInteger(totalParts)
        val finished = AtomicBoolean(false)
        val mainHandler = Handler(Looper.getMainLooper())
        var registered = false
        lateinit var receiver: BroadcastReceiver

        val timeoutRunnable = Runnable {
            if (finished.compareAndSet(false, true)) {
                if (registered) {
                    try { appContext.unregisterReceiver(receiver) } catch (_: Exception) {}
                }
                Log.w(TAG, "SMS send confirmation timed out for $target (msgId=$msgId)")
                LinkConnectionService.statusMessage = StatusCatalog.S.SMS_SEND_FAILED
                emitSmsVerdict("SMS_FAILED", msgId)
            }
        }

        receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (resultCode != Activity.RESULT_OK) {
                    if (finished.compareAndSet(false, true)) {
                        mainHandler.removeCallbacks(timeoutRunnable)
                        try { appContext.unregisterReceiver(this) } catch (_: Exception) {}
                        Log.w(TAG, "SMS send to $target failed with resultCode=$resultCode")
                        LinkConnectionService.statusMessage = when (resultCode) {
                            SmsManager.RESULT_ERROR_RADIO_OFF,
                            SmsManager.RESULT_ERROR_NO_SERVICE -> StatusCatalog.S.SMS_RADIO_OFF
                            else -> StatusCatalog.S.SMS_SEND_FAILED
                        }
                        emitSmsVerdict("SMS_FAILED", msgId)
                    }
                    return
                }
                if (remainingParts.decrementAndGet() <= 0 && finished.compareAndSet(false, true)) {
                    mainHandler.removeCallbacks(timeoutRunnable)
                    try { appContext.unregisterReceiver(this) } catch (_: Exception) {}
                    // T11 (Mac fixlist): emit SMS_SENT only after real carrier/radio confirmation.
                    emitSmsVerdict("SMS_SENT", msgId)
                }
            }
        }

        try {
            ContextCompat.registerReceiver(
                appContext,
                receiver,
                IntentFilter(action),
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
            registered = true
            mainHandler.postDelayed(timeoutRunnable, SMS_SEND_TIMEOUT_MS)

            val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            if (divided != null && divided.size > 1) {
                val sentIntents = ArrayList<PendingIntent>(divided.size)
                for (i in 0 until divided.size) {
                    val intent = Intent(action)
                        .setPackage(appContext.packageName)
                        .putExtra("partIndex", i)
                    sentIntents.add(
                        PendingIntent.getBroadcast(
                            appContext,
                            nextRequestCode.getAndIncrement(),
                            intent,
                            piFlags
                        )
                    )
                }
                smsManager.sendMultipartTextMessage(target, null, divided, sentIntents, null)
            } else {
                val intent = Intent(action).setPackage(appContext.packageName)
                val sentIntent = PendingIntent.getBroadcast(
                    appContext,
                    nextRequestCode.getAndIncrement(),
                    intent,
                    piFlags
                )
                smsManager.sendTextMessage(target, null, body, sentIntent, null)
            }
        } catch (e: Exception) {
            if (finished.compareAndSet(false, true)) {
                mainHandler.removeCallbacks(timeoutRunnable)
                if (registered) {
                    try { appContext.unregisterReceiver(receiver) } catch (_: Exception) {}
                }
            }
            Log.w(TAG, "SMS send to $target failed: ${e.message}")
            // Raw exception text (radio state, invalid numbers) must never
            // reach the status line — map to one honest, jargon-free line.
            LinkConnectionService.statusMessage =
                StatusCatalog.smsFailure(e.message ?: e.javaClass.simpleName)
            emitSmsVerdict("SMS_FAILED", msgId)
        }
    }

    // MARK: - Call Controls (Cellular Audio Remains on Phone)
    @SuppressLint("MissingPermission")
    fun handleCallAction(context: Context, action: String, number: String, smsReply: String) {
        val tm = context.getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
        if (tm == null) {
            Log.w(TAG, "Call action '$action' failed: TelecomManager unavailable")
            return
        }
        try {
            when (action) {
                "ANSWER" -> tm.acceptRingingCall()
                "DECLINE", "END" -> tm.endCall()
                "DECLINE_WITH_SMS" -> {
                    val ended = tm.endCall()
                    if (!ended) {
                        Log.w(TAG, "DECLINE_WITH_SMS: endCall returned false; skipping SMS reply")
                        return
                    }
                    val target = number.trim()
                    if (target.isEmpty() || target == "Cellular Call" || target == "Unknown") {
                        Log.w(TAG, "Skipping decline-with-SMS: no valid caller number ('$target')")
                    } else if (smsReply.isNotBlank()) {
                        sendSms(context, target, smsReply)
                    }
                }
                "DIAL" -> {
                    val target = number.trim()
                    if (target.isNotEmpty()) {
                        val callIntent = Intent(
                            Intent.ACTION_CALL,
                            Uri.fromParts("tel", target, null)
                        ).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        context.startActivity(callIntent)
                    }
                }
                "MUTE" -> toggleCallMute(context, number)
                else -> Log.i(TAG, "Ignoring unknown call action '$action'")
            }
        } catch (e: SecurityException) {
            Log.w(TAG, "Call action '$action' denied by permission: ${e.message}")
            LinkConnectionService.statusMessage = StatusCatalog.S.PERMISSION_PHONE
        } catch (e: ActivityNotFoundException) {
            Log.w(TAG, "Call action '$action' failed: no dialer activity found (${e.message})")
        } catch (e: IllegalStateException) {
            Log.w(TAG, "Call action '$action' failed due to call state: ${e.message}")
        } catch (e: Exception) {
            Log.w(TAG, "Call action '$action' failed (${e.javaClass.simpleName}): ${e.message}")
        }
    }

    /** Mac-side call HUD mute toggle. TelecomManager.setMuted was removed from
     *  recent SDKs and is system-only anyway, so toggle the microphone mute
     *  the dialer respects and emit the real resulting state back to the Mac. */
    private fun toggleCallMute(context: Context, number: String) {
        try {
            val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            if (audioManager == null) {
                Log.w(TAG, "Call mute failed: AudioManager unavailable")
            } else {
                audioManager.isMicrophoneMute = !audioManager.isMicrophoneMute
            }
        } catch (e: SecurityException) {
            Log.w(TAG, "Call mute denied by permission: ${e.message}")
        } catch (e: Exception) {
            Log.w(TAG, "Call mute failed (${e.javaClass.simpleName}): ${e.message}")
        }

        val muted = isMicrophoneMuted(context)
        val displayNumber = number.trim().ifEmpty { "Cellular Call" }
        val displayName = resolveCallerName(context, displayNumber)
        LinkConnectionService.instance?.sendRawFrame(
            WireProtocol.packJson(
                type = "CALL_STATE",
                payloadMap = mapOf(
                    "state" to "OFFHOOK",
                    "number" to displayNumber,
                    "contactName" to displayName,
                    "isMuted" to muted.toString()
                )
            )
        )
    }
}
