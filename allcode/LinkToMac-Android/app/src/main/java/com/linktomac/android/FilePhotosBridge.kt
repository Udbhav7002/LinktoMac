package com.linktomac.android

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Base64
import android.util.Log
import android.util.Size
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.Executors

object FilePhotosBridge {

    private const val TAG = "FilePhotosBridge"
    private const val CHUNK_SIZE_BYTES = 65536
    private const val MAX_DIRECTORY_ENTRIES = 2_000
    private const val MAX_FILENAME_LENGTH = 200
    private const val THUMB_SIZE_PX = 160
    private const val THUMB_JPEG_QUALITY = 55
    private const val THUMB_THREADS = 4

    private val RESERVED_FILENAME_CHARS = Regex("[:*?\"<>|/\\\\]")
    private val CONTROL_CHARS = Regex("[\\u0000-\\u001F\\u007F]")

    private data class MediaRow(
        val id: Long,
        val name: String,
        val path: String,
        val dateModifiedSec: Long,
        val dateTakenMs: Long,
        val sizeBytes: Long,
        val isVideo: Boolean,
        val durationMs: Long,
        val contentUri: Uri
    )

    fun sanitizeFileName(raw: String, fallback: String): String {
        val cleaned = cleanSingleFileNameComponent(raw)
        if (cleaned.isNotEmpty()) return cleaned
        val cleanedFallback = cleanSingleFileNameComponent(fallback)
        return cleanedFallback.ifEmpty { "file" }
    }

    private fun cleanSingleFileNameComponent(value: String): String {
        if (value.isBlank()) return ""
        val leaf = value.substringAfterLast('/').substringAfterLast('\\')
        var cleaned = leaf
            .replace(CONTROL_CHARS, "")
            .replace(RESERVED_FILENAME_CHARS, "_")
            .trim()
            .trimEnd('.', ' ')
        if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") return ""
        if (cleaned.length > MAX_FILENAME_LENGTH) {
            val dotIndex = cleaned.lastIndexOf('.')
            if (dotIndex > 0 && cleaned.length - dotIndex <= 20) {
                val ext = cleaned.substring(dotIndex)
                val maxStem = (MAX_FILENAME_LENGTH - ext.length).coerceAtLeast(1)
                var stem = cleaned.substring(0, maxStem)
                if (stem.isNotEmpty() && Character.isHighSurrogate(stem[stem.lastIndex])) {
                    stem = stem.dropLast(1)
                }
                cleaned = stem.trimEnd('.', ' ') + ext
            } else {
                var cut = MAX_FILENAME_LENGTH
                if (Character.isHighSurrogate(cleaned[cut - 1])) cut--
                cleaned = cleaned.substring(0, cut).trimEnd('.', ' ')
            }
        }
        return if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") "" else cleaned
    }

    fun resolveUniqueFile(dir: File, name: String): File {
        val safeName = sanitizeFileName(name, "incoming-${System.currentTimeMillis()}.bin")
        val initial = File(dir, safeName)
        if (!initial.exists()) return initial

        val dotIndex = safeName.lastIndexOf('.')
        val stem = if (dotIndex > 0) safeName.substring(0, dotIndex) else safeName
        val ext = if (dotIndex > 0) safeName.substring(dotIndex) else ""

        for (index in 1..10_000) {
            val suffix = " ($index)"
            val candidateStem = if (stem.length + suffix.length + ext.length > 240) {
                stem.take((240 - suffix.length - ext.length).coerceAtLeast(1))
            } else {
                stem
            }
            val candidate = File(dir, "$candidateStem$suffix$ext")
            if (!candidate.exists()) return candidate
        }
        return File(dir, "${stem}_${System.currentTimeMillis()}$ext")
    }

    fun scanMediaFile(context: Context, file: File) {
        try {
            MediaScannerConnection.scanFile(
                context.applicationContext,
                arrayOf(file.absolutePath),
                null,
                null
            )
        } catch (e: Exception) {
            Log.w(TAG, "Media scan failed for ${file.absolutePath}: ${e.message}")
        }
    }

    @Suppress("DEPRECATION")
    private fun allowedRoots(): Set<File> {
        val roots = linkedSetOf<File>()
        runCatching { Environment.getExternalStorageDirectory().canonicalFile }.getOrNull()?.let { roots.add(it) }
        runCatching { File("/sdcard").canonicalFile }.getOrNull()?.let { roots.add(it) }
        return roots
    }

    fun isAllowedPath(path: String): Boolean {
        if (path.isBlank() || path.contains('\u0000')) return false
        val target = try {
            File(path).canonicalFile
        } catch (_: Exception) {
            return false
        }
        val targetPath = target.path
        return allowedRoots().any { root ->
            val rootPath = root.path
            targetPath == rootPath || targetPath.startsWith(rootPath + File.separator)
        }
    }

    private fun isStorageRoot(file: File): Boolean {
        val canonical = try {
            file.canonicalFile
        } catch (_: Exception) {
            return true
        }
        return allowedRoots().any { it.path == canonical.path }
    }

    fun hasAllFilesAccess(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.R || Environment.isExternalStorageManager()

    fun openAllFilesAccessSettings(context: Context): Boolean {
        val pkgUri = Uri.parse("package:${context.packageName}")
        val intents = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                add(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, pkgUri))
                add(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            }
            add(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkgUri))
        }
        for (intent in intents) {
            try {
                if (context !is Activity) {
                    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(intent)
                return true
            } catch (_: Exception) {
                continue
            }
        }
        return false
    }

    private fun relativeStoragePath(dir: File): String? {
        val canonical = runCatching { dir.canonicalFile }.getOrNull() ?: return null
        val targetPath = canonical.path
        for (root in allowedRoots()) {
            val rootPath = root.path
            if (targetPath == rootPath) return ""
            if (targetPath.startsWith(rootPath + File.separator)) {
                return targetPath.removePrefix(rootPath + File.separator)
                    .trim('/')
                    .let { if (it.isEmpty()) "" else "$it/" }
            }
        }
        return null
    }

    private fun queryMediaStoreDirectory(
        context: Context,
        dir: File,
        includeHidden: Boolean
    ): List<JSONObject> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return emptyList()
        val targetRel = relativeStoragePath(dir) ?: return emptyList()
        val entries = linkedMapOf<String, JSONObject>()
        try {
            val projection = arrayOf(
                MediaStore.Files.FileColumns._ID,
                MediaStore.Files.FileColumns.DATA,
                MediaStore.Files.FileColumns.DISPLAY_NAME,
                MediaStore.Files.FileColumns.SIZE,
                MediaStore.Files.FileColumns.DATE_MODIFIED,
                MediaStore.Files.FileColumns.RELATIVE_PATH
            )
            val selection: String
            val selectionArgs: Array<String>
            if (targetRel.isEmpty()) {
                selection = "${MediaStore.Files.FileColumns.RELATIVE_PATH} IS NOT NULL"
                selectionArgs = emptyArray()
            } else {
                selection = "${MediaStore.Files.FileColumns.RELATIVE_PATH} = ? OR ${MediaStore.Files.FileColumns.RELATIVE_PATH} LIKE ?"
                selectionArgs = arrayOf(targetRel, "$targetRel%")
            }
            context.contentResolver.query(
                MediaStore.Files.getContentUri("external"),
                projection,
                selection,
                if (selectionArgs.isEmpty()) null else selectionArgs,
                null
            )?.use { cursor ->
                val idIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns._ID)
                val dataIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.DATA)
                val nameIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.DISPLAY_NAME)
                val sizeIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.SIZE)
                val modIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.DATE_MODIFIED)
                val relIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.RELATIVE_PATH)
                while (cursor.moveToNext()) {
                    val rel = if (relIdx >= 0) (cursor.getString(relIdx) ?: "") else ""
                    if (!rel.startsWith(targetRel)) continue
                    val suffix = rel.removePrefix(targetRel).trimStart('/')
                    if (suffix.isNotEmpty()) {
                        val childDir = suffix.substringBefore('/')
                        if (childDir.isEmpty()) continue
                        if (!includeHidden && childDir.startsWith(".")) continue
                        val key = childDir.lowercase()
                        if (!entries.containsKey(key)) {
                            val childFile = File(dir, childDir)
                            entries[key] = JSONObject().apply {
                                put("name", childDir)
                                put("path", childFile.absolutePath)
                                put("sizeBytes", 0L)
                                put("isDirectory", true)
                                put("lastModified", childFile.lastModified())
                            }
                        }
                    } else {
                        val rawPath = if (dataIdx >= 0) (cursor.getString(dataIdx) ?: "") else ""
                        val displayName = if (nameIdx >= 0) (cursor.getString(nameIdx) ?: "") else ""
                        val name = displayName.ifEmpty { rawPath.substringAfterLast('/') }
                        if (name.isEmpty()) continue
                        if (!includeHidden && name.startsWith(".")) continue
                        val key = name.lowercase()
                        if (!entries.containsKey(key)) {
                            val size = if (sizeIdx >= 0) cursor.getLong(sizeIdx).coerceAtLeast(0L) else 0L
                            val modSec = if (modIdx >= 0) cursor.getLong(modIdx).coerceAtLeast(0L) else 0L
                            val rowId = if (idIdx >= 0) cursor.getLong(idIdx) else -1L
                            val contentUri = if (rowId >= 0L) {
                                android.content.ContentUris.withAppendedId(MediaStore.Files.getContentUri("external"), rowId).toString()
                            } else ""
                            entries[key] = JSONObject().apply {
                                put("name", name)
                                put("path", rawPath.ifEmpty { File(dir, name).absolutePath })
                                if (contentUri.isNotEmpty()) put("contentUri", contentUri)
                                put("sizeBytes", size)
                                put("isDirectory", false)
                                put("lastModified", modSec * 1000L)
                            }
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "MediaStore directory fallback failed for ${dir.absolutePath}: ${e.message}")
        }
        return entries.values.toList()
    }

    fun sendDirectoryListing(path: String, includeHidden: Boolean = false) {
        val accessRestricted = !hasAllFilesAccess()
        if (!isAllowedPath(path)) {
            sendDirectoryError(path, "Access denied", accessRestricted)
            return
        }
        val dir = File(path)
        val rawEntries = if (dir.exists() && dir.isDirectory) {
            try {
                dir.listFiles()
            } catch (e: SecurityException) {
                Log.w(TAG, "Directory listing denied for $path: ${e.message}")
                null
            }
        } else {
            null
        }

        val combined = linkedMapOf<String, JSONObject>()
        if (rawEntries != null) {
            for (f in rawEntries) {
                if (!includeHidden && f.name.startsWith(".")) continue
                combined[f.name.lowercase()] = JSONObject().apply {
                    put("name", f.name)
                    put("path", f.absolutePath)
                    put("sizeBytes", if (f.isDirectory) 0L else f.length())
                    put("isDirectory", f.isDirectory)
                    put("lastModified", f.lastModified())
                }
            }
        }

        if (accessRestricted && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            LinkConnectionService.instance?.let { ctx ->
                for (item in queryMediaStoreDirectory(ctx, dir, includeHidden)) {
                    val key = item.optString("name").lowercase()
                    if (key.isNotEmpty() && !combined.containsKey(key)) {
                        combined[key] = item
                    }
                }
            }
        }

        if (rawEntries == null && combined.isEmpty()) {
            val msg = if (accessRestricted) {
                "All files access is needed on your phone to browse this folder."
            } else {
                "Access denied or folder not found"
            }
            sendDirectoryError(path, msg, accessRestricted)
            return
        }

        val sorted = combined.values.sortedWith(
            compareBy<JSONObject>(
                { !it.optBoolean("isDirectory", false) },
                { it.optString("name").lowercase() }
            )
        )

        val totalCount = sorted.size
        val truncated = totalCount > MAX_DIRECTORY_ENTRIES
        val arr = JSONArray()
        for (item in sorted.take(MAX_DIRECTORY_ENTRIES)) {
            arr.put(item)
        }
        val frame = WireProtocol.packJson(
            type = "FILE_LIST_RES",
            payloadMap = mapOf(
                "path" to path,
                "totalCount" to totalCount.toString(),
                "truncated" to truncated.toString(),
                "accessRestricted" to accessRestricted.toString()
            )
        ) {
            put("files", arr)
        }
        LinkConnectionService.instance?.sendRawFrame(frame)
    }

    private fun sendDirectoryError(path: String, error: String, accessRestricted: Boolean = false) {
        val frame = WireProtocol.packJson(
            type = "FILE_LIST_RES",
            payloadMap = mapOf(
                "path" to path,
                "error" to error,
                "totalCount" to "0",
                "truncated" to "false",
                "accessRestricted" to accessRestricted.toString()
            )
        ) {
            put("files", JSONArray())
        }
        LinkConnectionService.instance?.sendRawFrame(frame)
    }

    fun createFolder(parentPath: String, name: String): Pair<Boolean, String> {
        if (!isAllowedPath(parentPath)) return false to "Access denied"
        val parent = File(parentPath)
        if (!parent.exists() || !parent.isDirectory) return false to "Folder not found"
        val safeName = cleanSingleFileNameComponent(name)
        if (safeName.isEmpty()) return false to "Invalid folder name"
        val target = File(parent, safeName)
        if (!isAllowedPath(target.absolutePath)) return false to "Access denied"
        if (target.exists()) return false to "A file or folder with that name already exists"
        return try {
            if (target.mkdir()) {
                sendDirectoryListing(parent.absolutePath)
                true to target.absolutePath
            } else {
                false to "Could not create folder"
            }
        } catch (e: Exception) {
            Log.w(TAG, "createFolder failed for ${target.absolutePath}: ${e.message}")
            false to (e.message ?: "Could not create folder")
        }
    }

    fun renameEntry(path: String, newName: String): Pair<Boolean, String> {
        if (!isAllowedPath(path)) return false to "Access denied"
        val src = File(path)
        if (!src.exists()) return false to "Item not found"
        if (isStorageRoot(src)) return false to "Cannot rename storage root"
        val parent = src.parentFile ?: return false to "Access denied"
        if (!isAllowedPath(parent.absolutePath)) return false to "Access denied"
        val safeName = cleanSingleFileNameComponent(newName)
        if (safeName.isEmpty()) return false to "Invalid name"
        val dst = File(parent, safeName)
        if (!isAllowedPath(dst.absolutePath)) return false to "Access denied"
        if (dst.name == src.name) return true to dst.absolutePath
        if (dst.exists() && !dst.name.equals(src.name, ignoreCase = true)) {
            return false to "A file or folder with that name already exists"
        }
        return try {
            if (src.renameTo(dst)) {
                sendDirectoryListing(parent.absolutePath)
                true to dst.absolutePath
            } else {
                false to "Could not rename item"
            }
        } catch (e: Exception) {
            Log.w(TAG, "renameEntry failed for $path -> $safeName: ${e.message}")
            false to (e.message ?: "Could not rename item")
        }
    }

    fun deleteEntry(path: String): Pair<Boolean, String> {
        if (!isAllowedPath(path)) return false to "Access denied"
        val src = File(path)
        if (!src.exists()) return false to "Item not found"
        if (isStorageRoot(src)) return false to "Cannot delete storage root"
        val parent = src.parentFile ?: return false to "Access denied"
        if (!isAllowedPath(parent.absolutePath)) return false to "Access denied"
        return try {
            val deleted = if (src.isDirectory) src.deleteRecursively() else src.delete()
            if (deleted) {
                sendDirectoryListing(parent.absolutePath)
                true to path
            } else {
                false to "Could not delete item"
            }
        } catch (e: Exception) {
            Log.w(TAG, "deleteEntry failed for $path: ${e.message}")
            false to (e.message ?: "Could not delete item")
        }
    }

    private fun hasPermission(context: Context, permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    fun sendPhotosList(
        context: Context,
        offset: Int = 0,
        limit: Int = 40,
        mediaFilter: String = "all"
    ) {
        val safeOffset = offset.coerceAtLeast(0)
        val safeLimit = limit.coerceIn(1, 200)
        val filter = when (mediaFilter.lowercase().trim()) {
            "photos", "images" -> "photos"
            "videos" -> "videos"
            else -> "all"
        }

        val hasImages: Boolean
        val hasVideos: Boolean
        when {
            Build.VERSION.SDK_INT >= 34 -> {
                val selected = hasPermission(context, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
                hasImages = hasPermission(context, Manifest.permission.READ_MEDIA_IMAGES) || selected
                hasVideos = hasPermission(context, Manifest.permission.READ_MEDIA_VIDEO) || selected
            }
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> {
                hasImages = hasPermission(context, Manifest.permission.READ_MEDIA_IMAGES)
                hasVideos = hasPermission(context, Manifest.permission.READ_MEDIA_VIDEO)
            }
            else -> {
                val legacy = hasPermission(context, Manifest.permission.READ_EXTERNAL_STORAGE)
                hasImages = legacy
                hasVideos = legacy
            }
        }

        val wantImages = (filter == "all" || filter == "photos") && hasImages
        val wantVideos = (filter == "all" || filter == "videos") && hasVideos

        if (!wantImages && !wantVideos) {
            LinkConnectionService.statusMessage = StatusCatalog.S.PERMISSION_PHOTOS
            sendPhotosResponse(
                photos = JSONArray(),
                offset = safeOffset,
                limit = safeLimit,
                hasMore = false,
                totalCount = 0,
                mediaFilter = filter,
                error = StatusCatalog.S.PERMISSION_PHOTOS
            )
            return
        }

        val clampedOffset = safeOffset.coerceAtMost(5_000)
        val fetchCap = (clampedOffset.toLong() + safeLimit.toLong() + 1L).coerceAtMost(5_500L).toInt()
        val merged = mutableListOf<MediaRow>()
        var totalAvailable = 0
        var queryError: String? = null

        if (wantImages) {
            try {
                totalAvailable += queryMediaCollection(
                    context = context,
                    collectionUri = MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    isVideo = false,
                    fetchCap = fetchCap,
                    out = merged
                )
            } catch (e: Exception) {
                Log.w(TAG, "Images query failed: ${e.message}")
                if (e is SecurityException) {
                    LinkConnectionService.statusMessage = StatusCatalog.S.PERMISSION_PHOTOS
                    queryError = StatusCatalog.S.PERMISSION_PHOTOS
                } else {
                    queryError = "Could not load photos"
                }
            }
        }

        if (wantVideos) {
            try {
                totalAvailable += queryMediaCollection(
                    context = context,
                    collectionUri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                    isVideo = true,
                    fetchCap = fetchCap,
                    out = merged
                )
            } catch (e: Exception) {
                Log.w(TAG, "Videos query failed: ${e.message}")
                if (e is SecurityException) {
                    LinkConnectionService.statusMessage = StatusCatalog.S.PERMISSION_PHOTOS
                    queryError = StatusCatalog.S.PERMISSION_PHOTOS
                } else if (queryError == null) {
                    queryError = "Could not load videos"
                }
            }
        }

        merged.sortWith(
            compareByDescending<MediaRow> { it.dateModifiedSec }
                .thenByDescending { it.dateTakenMs }
                .thenByDescending { it.id }
        )

        val hasMore = merged.size > clampedOffset + safeLimit || totalAvailable > clampedOffset + safeLimit
        val page = merged.drop(clampedOffset).take(safeLimit)
        val arr = JSONArray()
        val tasks = page.map { row ->
            Callable<JSONObject> {
                var thumbB64 = ""
                try {
                    val bmp = context.contentResolver.loadThumbnail(
                        row.contentUri,
                        Size(THUMB_SIZE_PX, THUMB_SIZE_PX),
                        null
                    )
                    try {
                        val baos = ByteArrayOutputStream()
                        bmp.compress(Bitmap.CompressFormat.JPEG, THUMB_JPEG_QUALITY, baos)
                        thumbB64 = Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
                    } finally {
                        bmp.recycle()
                    }
                } catch (_: Exception) {}

                JSONObject().apply {
                    // Prefix with media table so image and video _IDs never collide.
                    put("id", "${if (row.isVideo) "v" else "i"}_${row.id}")
                    put("name", row.name)
                    put("path", row.path)
                    put("contentUri", row.contentUri.toString())
                    put("dateTaken", row.dateTakenMs)
                    put("dateModified", row.dateModifiedSec * 1000L)
                    put("sizeBytes", row.sizeBytes)
                    put("isVideo", row.isVideo)
                    put("durationMs", row.durationMs)
                    put("thumbnailBase64", thumbB64)
                }
            }
        }
        val items = sharedThumbExecutor.invokeAll(tasks).mapNotNull { runCatching { it.get() }.getOrNull() }
        for (obj in items) {
            arr.put(obj)
        }

        sendPhotosResponse(
            photos = arr,
            offset = clampedOffset,
            limit = safeLimit,
            hasMore = hasMore,
            totalCount = totalAvailable.coerceAtLeast(safeOffset + page.size),
            mediaFilter = filter,
            error = if (merged.isEmpty()) queryError else null
        )
    }

    @Suppress("DEPRECATION")
    private fun queryMediaCollection(
        context: Context,
        collectionUri: Uri,
        isVideo: Boolean,
        fetchCap: Int,
        out: MutableList<MediaRow>
    ): Int {
        val projection = if (isVideo) {
            arrayOf(
                MediaStore.MediaColumns._ID,
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.DATA,
                MediaStore.MediaColumns.DATE_MODIFIED,
                MediaStore.MediaColumns.DATE_TAKEN,
                MediaStore.MediaColumns.SIZE,
                MediaStore.Video.VideoColumns.DURATION
            )
        } else {
            arrayOf(
                MediaStore.MediaColumns._ID,
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.DATA,
                MediaStore.MediaColumns.DATE_MODIFIED,
                MediaStore.MediaColumns.DATE_TAKEN,
                MediaStore.MediaColumns.SIZE
            )
        }
        val fallbackName = if (isVideo) "video.mp4" else "photo.jpg"
        var totalInCollection = 0
        context.contentResolver.query(
            collectionUri,
            projection,
            null,
            null,
            "${MediaStore.MediaColumns.DATE_MODIFIED} DESC"
        )?.use { cursor ->
            totalInCollection = cursor.count
            var count = 0
            while (cursor.moveToNext() && count < fetchCap) {
                val id = cursor.getLong(0)
                val name = cursor.getString(1) ?: fallbackName
                val path = cursor.getString(2) ?: ""
                val dateModifiedSec = if (cursor.isNull(3)) 0L else cursor.getLong(3)
                val rawDateTaken = if (cursor.isNull(4)) 0L else cursor.getLong(4)
                val dateTakenMs = if (rawDateTaken > 0L) rawDateTaken else dateModifiedSec * 1000L
                val size = if (cursor.isNull(5)) 0L else cursor.getLong(5)
                val durationMs = if (isVideo && !cursor.isNull(6)) cursor.getLong(6) else 0L
                val contentUri = ContentUris.withAppendedId(collectionUri, id)
                out.add(
                    MediaRow(
                        id = id,
                        name = name,
                        path = path,
                        dateModifiedSec = dateModifiedSec,
                        dateTakenMs = dateTakenMs,
                        sizeBytes = size,
                        isVideo = isVideo,
                        durationMs = durationMs,
                        contentUri = contentUri
                    )
                )
                count++
            }
        }
        return totalInCollection
    }

    private fun sendPhotosResponse(
        photos: JSONArray,
        offset: Int,
        limit: Int,
        hasMore: Boolean,
        totalCount: Int,
        mediaFilter: String,
        error: String?
    ) {
        val payload = linkedMapOf(
            "offset" to offset.toString(),
            "limit" to limit.toString(),
            "hasMore" to hasMore.toString(),
            "totalCount" to totalCount.toString(),
            "mediaFilter" to mediaFilter
        )
        if (!error.isNullOrEmpty()) {
            payload["error"] = error
        }
        val frame = WireProtocol.packJson("PHOTOS_LIST_RES", payload) {
            put("photos", photos)
        }
        LinkConnectionService.instance?.sendRawFrame(frame)
    }

    private val sharedThumbExecutor = Executors.newFixedThreadPool(THUMB_THREADS) { r ->
        Thread(r, "LinkToMacThumb").apply { isDaemon = true }
    }

    fun streamFileToMac(
        path: String,
        fileName: String,
        revealInFinder: String = "true",
        allowInternalCache: Boolean = false
    ) {
        if (!allowInternalCache && !isAllowedPath(path)) {
            Log.w(TAG, "Rejected FILE_PULL_REQ outside allowed storage roots: $path")
            LinkConnectionService.statusMessage = StatusCatalog.S.FILE_NOT_FOUND
            return
        }
        val file = File(path)
        if (!file.exists() || !file.isFile) {
            // The Mac's transfer card would otherwise spin forever waiting for
            // a FILE_TRANSFER_START that never arrives.
            Log.w(TAG, "FILE_PULL_REQ for missing file: $path")
            LinkConnectionService.statusMessage = StatusCatalog.S.FILE_NOT_FOUND
            return
        }
        val safeName = sanitizeFileName(fileName, file.name.ifBlank { "file" })
        val fis = try {
            FileInputStream(file)
        } catch (e: Exception) {
            Log.w(TAG, "Could not open file for streaming ($path): ${e.message}")
            LinkConnectionService.statusMessage = StatusCatalog.S.FILE_NOT_FOUND
            return
        }
        streamInputStream(fis, file.length(), safeName, revealInFinder)
    }

    fun streamUriToMac(
        context: Context,
        uri: Uri,
        fileName: String = "",
        revealInFinder: String = "true"
    ) {
        val (queriedName, size) = resolveUriMetadata(context, uri)
        val safeName = sanitizeFileName(
            fileName.ifBlank { queriedName.ifBlank { uri.lastPathSegment.orEmpty() } },
            "shared_${System.currentTimeMillis()}"
        )
        val inputStream = try {
            context.contentResolver.openInputStream(uri)
        } catch (e: Exception) {
            Log.w(TAG, "Could not open content URI ($uri): ${e.message}")
            LinkConnectionService.statusMessage = StatusCatalog.S.CONTENT_READ_FAILED
            return
        }
        if (inputStream == null) {
            Log.w(TAG, "openInputStream returned null for URI: $uri")
            LinkConnectionService.statusMessage = StatusCatalog.S.CONTENT_READ_FAILED
            return
        }
        streamInputStream(inputStream, size, safeName, revealInFinder)
    }

    fun streamMediaItemToMac(
        context: Context,
        contentUriStr: String,
        path: String,
        fileName: String,
        reveal: String = "true"
    ) {
        if (contentUriStr.isNotBlank()) {
            val uri = runCatching { Uri.parse(contentUriStr) }.getOrNull()
            if (uri != null && uri.scheme == "content" && uri.authority == MediaStore.AUTHORITY) {
                val inputStream = try {
                    context.contentResolver.openInputStream(uri)
                } catch (e: Exception) {
                    Log.w(TAG, "Could not open media content URI ($contentUriStr): ${e.message}")
                    null
                }
                if (inputStream != null) {
                    val (queriedName, size) = resolveUriMetadata(context, uri)
                    val safeName = sanitizeFileName(
                        fileName.ifBlank { queriedName.ifBlank { File(path).name } },
                        "media_${System.currentTimeMillis()}"
                    )
                    streamInputStream(inputStream, size, safeName, reveal)
                    return
                }
            }
        }
        if (path.isNotBlank()) {
            streamFileToMac(path, fileName, reveal)
        } else {
            LinkConnectionService.statusMessage = StatusCatalog.S.CONTENT_READ_FAILED
        }
    }

    private fun resolveUriMetadata(context: Context, uri: Uri): Pair<String, Long> {
        var displayName = ""
        var size = -1L
        try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex != -1 && !cursor.isNull(nameIndex)) {
                        displayName = cursor.getString(nameIndex).orEmpty()
                    }
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIndex != -1 && !cursor.isNull(sizeIndex)) {
                        size = cursor.getLong(sizeIndex)
                    }
                }
            }
        } catch (_: Exception) {}
        if (size <= 0L) {
            try {
                context.contentResolver.openFileDescriptor(uri, "r")?.use { pfd ->
                    size = pfd.statSize
                }
            } catch (_: Exception) {}
        }
        return displayName to if (size > 0L) size else -1L
    }

    private fun streamInputStream(
        input: InputStream,
        totalBytes: Long,
        fileName: String,
        revealInFinder: String
    ) {
        val tid = UUID.randomUUID().toString()
        val tidBytes = tid.padEnd(36, ' ').toByteArray(Charsets.UTF_8)
        var started = false
        var disconnected = false
        var failureReason: String? = null

        try {
            val initialService = LinkConnectionService.instance
            if (initialService == null || !LinkConnectionService.isConnectedState) {
                disconnected = true
                return
            }

            val startFrame = WireProtocol.packJson(
                type = "FILE_TRANSFER_START",
                payloadMap = mapOf(
                    "transferId" to tid,
                    "fileName" to fileName,
                    "totalBytes" to (if (totalBytes >= 0L) totalBytes else -1L).toString()
                )
            )
            initialService.sendRawFrameBlocking(startFrame)
            started = true

            val buf = ByteArray(CHUNK_SIZE_BYTES)
            while (true) {
                val activeService = LinkConnectionService.instance
                if (activeService == null || !LinkConnectionService.isConnectedState) {
                    disconnected = true
                    break
                }
                val read = input.read(buf)
                if (read <= 0) break
                val chunkPayload = ByteArray(36 + read)
                System.arraycopy(tidBytes, 0, chunkPayload, 0, 36)
                System.arraycopy(buf, 0, chunkPayload, 36, read)
                val packed = WireProtocol.packFrame(WireProtocol.FRAME_FILE_CHUNK, chunkPayload)
                activeService.sendRawFrameBlocking(packed)
            }
            if (LinkConnectionService.instance == null || !LinkConnectionService.isConnectedState) {
                disconnected = true
            }
        } catch (e: Exception) {
            Log.w(TAG, "Streaming '$fileName' failed: ${e.message}")
            LinkConnectionService.statusMessage = StatusCatalog.S.CONTENT_READ_FAILED
            failureReason = (e.message ?: e.javaClass.simpleName).take(200)
        } finally {
            runCatching { input.close() }
        }

        if (!started) return
        val service = LinkConnectionService.instance ?: return
        if (!LinkConnectionService.isConnectedState || disconnected) return

        if (failureReason != null) {
            sendTransferFailed(service, tid, fileName, failureReason)
        } else {
            val endFrame = WireProtocol.packJson(
                type = "FILE_TRANSFER_END",
                payloadMap = mapOf(
                    "transferId" to tid,
                    "fileName" to fileName,
                    "revealInFinder" to revealInFinder
                )
            )
            service.sendRawFrameBlocking(endFrame)
        }
    }

    private fun sendTransferFailed(
        service: LinkConnectionService,
        transferId: String,
        fileName: String,
        reason: String
    ) {
        val failFrame = WireProtocol.packJson(
            type = "FILE_TRANSFER_FAILED",
            payloadMap = mapOf(
                "transferId" to transferId,
                "fileName" to fileName,
                "reason" to reason
            )
        )
        service.sendRawFrameBlocking(failFrame)
    }
}
