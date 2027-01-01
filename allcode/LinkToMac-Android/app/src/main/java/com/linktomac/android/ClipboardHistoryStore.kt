package com.linktomac.android

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import android.util.Base64
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

data class AndroidClipboardItem(
    val id: String = UUID.randomUUID().toString(),
    val content: String,
    val isUrl: Boolean,
    val kind: String = "text", // "text" | "url" | "image" | "file"
    val source: String,        // "Android" or "Mac"
    val timestamp: Long = System.currentTimeMillis(),
    val imagePath: String? = null
)

/**
 * Thread-safe clipboard history store (last 30 items) backed by SharedPreferences
 * for metadata and `filesDir/clipboard_images` for image payloads.
 */
object ClipboardHistoryStore {
    private const val TAG = "ClipboardHistoryStore"
    private const val PREFS_NAME = "linktomac_clipboard_history"
    private const val KEY_ITEMS_JSON = "items_json"
    private const val MAX_ITEMS = 30
    private const val IMAGE_DIR_NAME = "clipboard_images"
    private const val MAX_IMAGE_BYTES = 1_500_000
    private const val MAX_IMAGE_BASE64_CHARS = 2_100_000
    private const val MAX_PERSISTED_CONTENT_CHARS = 65_536

    private val lock = Any()
    private var loaded = false
    private val items = mutableListOf<AndroidClipboardItem>()

    fun isValidWebUrl(text: String): Boolean {
        val trimmed = text.trim()
        val uri = try {
            Uri.parse(trimmed)
        } catch (_: Exception) {
            return false
        }
        val scheme = uri.scheme?.lowercase() ?: return false
        if (scheme != "http" && scheme != "https") return false
        return !uri.host.isNullOrBlank()
    }

    fun getItems(context: Context): List<AndroidClipboardItem> = synchronized(lock) {
        ensureLoadedLocked(context.applicationContext)
        items.toList()
    }

    fun record(
        context: Context,
        content: String,
        isUrl: Boolean,
        kind: String = if (isUrl) "url" else "text",
        source: String,
        imageBase64: String? = null,
        imageBytes: ByteArray? = null
    ): AndroidClipboardItem = synchronized(lock) {
        val appCtx = context.applicationContext
        ensureLoadedLocked(appCtx)

        val id = UUID.randomUUID().toString()
        val resolvedBytes = imageBytes ?: imageBase64?.takeIf { it.length <= MAX_IMAGE_BASE64_CHARS }?.let { decodeBase64Safe(it) }
        val savedImagePath = if (kind == "image" && resolvedBytes != null && resolvedBytes.isNotEmpty() && resolvedBytes.size <= MAX_IMAGE_BYTES) {
            writeImageToCache(appCtx, id, resolvedBytes)
        } else {
            null
        }
        if (kind == "image" && savedImagePath == null) {
            return AndroidClipboardItem(
                id = id,
                content = content.take(MAX_PERSISTED_CONTENT_CHARS),
                isUrl = isUrl,
                kind = kind,
                source = source,
                timestamp = System.currentTimeMillis(),
                imagePath = null
            )
        }

        val entry = AndroidClipboardItem(
            id = id,
            content = content.take(MAX_PERSISTED_CONTENT_CHARS),
            isUrl = isUrl,
            kind = kind,
            source = source,
            timestamp = System.currentTimeMillis(),
            imagePath = savedImagePath
        )

        // Move identical non-image entries to the top rather than duplicating them.
        if (kind != "image") {
            items.removeAll { it.kind == kind && it.content == content }
        }
        items.add(0, entry)

        while (items.size > MAX_ITEMS) {
            val evicted = items.removeAt(items.lastIndex)
            deleteImageFile(evicted.imagePath)
        }

        persistLocked(appCtx)
        entry
    }

    fun remove(context: Context, id: String) = synchronized(lock) {
        val appCtx = context.applicationContext
        ensureLoadedLocked(appCtx)
        val removed = items.filter { it.id == id }
        if (removed.isNotEmpty()) {
            items.removeAll { it.id == id }
            removed.forEach { deleteImageFile(it.imagePath) }
            persistLocked(appCtx)
        }
    }

    fun clear(context: Context) = synchronized(lock) {
        val appCtx = context.applicationContext
        ensureLoadedLocked(appCtx)
        items.forEach { deleteImageFile(it.imagePath) }
        items.clear()
        val dir = File(appCtx.filesDir, IMAGE_DIR_NAME)
        if (dir.exists()) {
            dir.listFiles()?.forEach { runCatching { it.delete() } }
        }
        persistLocked(appCtx)
    }

    fun readImageBytes(item: AndroidClipboardItem): ByteArray? {
        val path = item.imagePath ?: return null
        val file = File(path)
        return if (file.exists()) runCatching { file.readBytes() }.getOrNull() else null
    }

    fun readImageBase64(item: AndroidClipboardItem): String? {
        val bytes = readImageBytes(item) ?: return null
        return Base64.encodeToString(bytes, Base64.NO_WRAP)
    }

    /**
     * Saves an image (base64 encoded JPEG/PNG) into `Pictures/LinkToMac` via MediaStore.
     * Requires no runtime storage permission on API 29+.
     */
    fun saveImageToGallery(
        context: Context,
        base64: String,
        fileName: String? = null
    ): Uri? {
        val bytes = decodeBase64Safe(base64) ?: return null
        if (bytes.isEmpty()) return null
        return saveImageToGallery(context, bytes, fileName, detectImageMimeType(bytes))
    }

    /**
     * Saves raw image bytes into `Pictures/LinkToMac` via MediaStore.
     * Requires no runtime storage permission on API 29+.
     */
    fun saveImageToGallery(
        context: Context,
        bytes: ByteArray,
        fileName: String? = null,
        mimeType: String = detectImageMimeType(bytes)
    ): Uri? {
        if (bytes.isEmpty()) return null
        val appCtx = context.applicationContext
        val resolver = appCtx.contentResolver
        val ext = if (mimeType == "image/png") "png" else "jpg"
        val cleanName = sanitizeDisplayName(fileName, ext)

        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, cleanName)
            put(MediaStore.Images.Media.MIME_TYPE, mimeType)
            put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/LinkToMac")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }

        return try {
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return null
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    out.write(bytes)
                    out.flush()
                } ?: throw IllegalStateException("Could not open MediaStore output stream")

                val publishValues = ContentValues().apply {
                    put(MediaStore.Images.Media.IS_PENDING, 0)
                }
                resolver.update(uri, publishValues, null, null)
                uri
            } catch (e: Exception) {
                Log.w(TAG, "Failed saving image to gallery: ${e.message}")
                runCatching { resolver.delete(uri, null, null) }
                null
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed inserting image into MediaStore: ${e.message}")
            null
        }
    }

    private fun ensureLoadedLocked(appCtx: Context) {
        if (loaded) return
        loaded = true
        val raw = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_ITEMS_JSON, null) ?: return
        try {
            val array = JSONArray(raw)
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                val content = obj.optString("content")
                val id = obj.optString("id").ifEmpty { UUID.randomUUID().toString() }
                val isUrl = obj.optBoolean("isUrl", false)
                val kind = obj.optString("kind").ifEmpty { if (isUrl) "url" else "text" }
                val source = obj.optString("source").ifEmpty { "Mac" }
                val timestamp = obj.optLong("timestamp", System.currentTimeMillis())
                val imagePath = obj.optString("imagePath").takeIf { it.isNotEmpty() }
                items.add(
                    AndroidClipboardItem(
                        id = id,
                        content = content,
                        isUrl = isUrl,
                        kind = kind,
                        source = source,
                        timestamp = timestamp,
                        imagePath = imagePath
                    )
                )
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed loading clipboard history: ${e.message}")
        }
    }

    private fun persistLocked(appCtx: Context) {
        val array = JSONArray()
        for (item in items) {
            val obj = JSONObject().apply {
                put("id", item.id)
                put("content", item.content)
                put("isUrl", item.isUrl)
                put("kind", item.kind)
                put("source", item.source)
                put("timestamp", item.timestamp)
                if (!item.imagePath.isNullOrEmpty()) {
                    put("imagePath", item.imagePath)
                }
            }
            array.put(obj)
        }
        appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_ITEMS_JSON, array.toString())
            .apply()
    }

    private fun writeImageToCache(appCtx: Context, id: String, bytes: ByteArray): String? {
        return try {
            val dir = File(appCtx.filesDir, IMAGE_DIR_NAME)
            if (!dir.exists()) dir.mkdirs()
            val ext = if (detectImageMimeType(bytes) == "image/png") "png" else "jpg"
            val file = File(dir, "$id.$ext")
            file.writeBytes(bytes)
            file.absolutePath
        } catch (e: Exception) {
            Log.w(TAG, "Failed caching clipboard image: ${e.message}")
            null
        }
    }

    private fun deleteImageFile(path: String?) {
        if (path.isNullOrEmpty()) return
        runCatching { File(path).delete() }
    }

    private fun decodeBase64Safe(raw: String): ByteArray? {
        val trimmed = raw.trim()
        val payload = trimmed.substringAfter("base64,", trimmed)
        return runCatching { Base64.decode(payload, Base64.DEFAULT) }.getOrNull()
    }

    private fun detectImageMimeType(bytes: ByteArray): String {
        if (bytes.size >= 8 &&
            bytes[0] == 0x89.toByte() &&
            bytes[1] == 0x50.toByte() &&
            bytes[2] == 0x4E.toByte() &&
            bytes[3] == 0x47.toByte()
        ) {
            return "image/png"
        }
        return "image/jpeg"
    }

    private fun sanitizeDisplayName(rawName: String?, ext: String): String {
        val fallback = "LinkToMac_${System.currentTimeMillis()}.$ext"
        if (rawName.isNullOrBlank()) return fallback
        val base = rawName.substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("[^A-Za-z0-9._-]"), "_")
            .trim('_')
        if (base.isEmpty()) return fallback
        val lower = base.lowercase()
        return if (lower.endsWith(".jpg") || lower.endsWith(".jpeg") || lower.endsWith(".png")) {
            base
        } else {
            "$base.$ext"
        }
    }
}
