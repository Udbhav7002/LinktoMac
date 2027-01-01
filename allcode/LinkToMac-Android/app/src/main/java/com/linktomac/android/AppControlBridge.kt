package com.linktomac.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.os.Build
import android.util.Base64
import android.util.Log
import android.util.LruCache
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream

object AppControlBridge {

    private const val TAG = "AppControlBridge"
    private const val MAX_APPS = 150
    private const val ICON_SIZE_PX = 48
    private const val ICON_CACHE_MAX_SIZE = 160
    private const val FALLBACK_CHANNEL_ID = "linktomac_app_launch"
    private const val APP_LAUNCH_NOTIF_BASE = 2000

    private data class LauncherApp(
        val packageName: String,
        val name: String,
        val iconLoader: () -> Drawable?
    )

    private val iconCache = LruCache<String, String>(ICON_CACHE_MAX_SIZE)

    fun sendInstalledApps(context: Context) {
        val pm = context.packageManager
        val selfPkg = context.packageName
        val launcherIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)

        val resolveInfos = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.queryIntentActivities(launcherIntent, PackageManager.ResolveInfoFlags.of(0L))
            } else {
                @Suppress("DEPRECATION")
                pm.queryIntentActivities(launcherIntent, 0)
            }
        } catch (e: Exception) {
            Log.w(TAG, "queryIntentActivities failed: ${e.message}")
            sendAppListResponse(JSONArray(), error = "Could not query installed apps")
            return
        }

        val byPackage = LinkedHashMap<String, LauncherApp>()
        for (ri in resolveInfos) {
            val activityInfo = ri.activityInfo ?: continue
            val pkg = activityInfo.packageName ?: continue
            if (pkg.isBlank() || pkg == selfPkg || byPackage.containsKey(pkg)) continue

            val label = runCatching {
                ri.loadLabel(pm)?.toString()?.trim()
            }.getOrNull().orEmpty().ifBlank { getAppLabel(pm, pkg) }

            byPackage[pkg] = LauncherApp(
                packageName = pkg,
                name = label,
                iconLoader = {
                    runCatching { activityInfo.loadIcon(pm) }.getOrNull()
                        ?: runCatching { pm.getApplicationIcon(pkg) }.getOrNull()
                }
            )
        }

        val selected = byPackage.values
            .sortedWith(compareBy<LauncherApp, String>(String.CASE_INSENSITIVE_ORDER) { it.name }.thenBy { it.packageName })
            .take(MAX_APPS)

        val arr = JSONArray()
        for (app in selected) {
            val iconBase64 = getAppIconBase64(app.packageName, app.iconLoader)
            arr.put(JSONObject().apply {
                put("packageName", app.packageName)
                put("name", app.name)
                if (!iconBase64.isNullOrEmpty()) {
                    put("iconBase64", iconBase64)
                }
            })
        }

        sendAppListResponse(arr)
    }

    private fun sendAppListResponse(apps: JSONArray, error: String? = null) {
        val payload = linkedMapOf("count" to apps.length().toString())
        if (!error.isNullOrEmpty()) {
            payload["error"] = error
        }
        val frame = WireProtocol.packJson(
            type = "APP_LIST_RES",
            payloadMap = payload
        ) {
            put("apps", apps)
        }
        LinkConnectionService.instance?.sendRawFrame(frame)
    }

    fun launchApp(context: Context, packageName: String): Pair<Boolean, String> {
        val pkg = packageName.trim()
        if (pkg.isEmpty()) return false to "Missing package name"

        val pm = context.packageManager
        val launchIntent = pm.getLaunchIntentForPackage(pkg)
            ?: return false to "App not installed or has no launcher activity"

        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
        val appLabel = getAppLabel(pm, pkg)

        return try {
            // On Android 10–16, startActivity from a background Service is silently dropped by BAL
            // without throwing an exception; post the high-priority notification directly instead.
            if (context !is android.app.Activity) {
                if (postLaunchFallbackNotification(context, pkg, appLabel, launchIntent)) {
                    false to "Tap the notification on your phone to open $appLabel"
                } else {
                    false to "Could not launch $appLabel"
                }
            } else {
                context.startActivity(launchIntent)
                true to "Launched $appLabel"
            }
        } catch (e: Exception) {
            Log.w(TAG, "Background launch failed for $pkg — posting fallback notification: ${e.message}")
            if (postLaunchFallbackNotification(context, pkg, appLabel, launchIntent)) {
                false to "Tap the notification on your phone to open $appLabel"
            } else {
                false to "Could not launch $appLabel: ${e.message ?: "blocked"}"
            }
        }
    }

    private fun postLaunchFallbackNotification(
        context: Context,
        packageName: String,
        appLabel: String,
        launchIntent: Intent
    ): Boolean {
        return try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return false
            if (nm.getNotificationChannel(FALLBACK_CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    FALLBACK_CHANNEL_ID,
                    "App Launches",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "Notifications to open apps requested from your Mac"
                }
                nm.createNotificationChannel(channel)
            }

            val pendingIntent = PendingIntent.getActivity(
                context,
                packageName.hashCode(),
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val notification = Notification.Builder(context, FALLBACK_CHANNEL_ID)
                .setContentTitle("Open $appLabel")
                .setContentText("Tap to launch $appLabel on your phone")
                .setSmallIcon(android.R.drawable.sym_def_app_icon)
                .setCategory(Notification.CATEGORY_RECOMMENDATION)
                .setContentIntent(pendingIntent)
                .setAutoCancel(true)
                .build()
            nm.notify(packageName, APP_LAUNCH_NOTIF_BASE, notification)
            true
        } catch (e: Exception) {
            Log.w(TAG, "Fallback launch notification failed for $packageName: ${e.message}")
            false
        }
    }

    private fun getAppLabel(pm: PackageManager, pkg: String): String {
        return try {
            val appInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getApplicationInfo(pkg, PackageManager.ApplicationInfoFlags.of(0L))
            } else {
                @Suppress("DEPRECATION")
                pm.getApplicationInfo(pkg, 0)
            }
            pm.getApplicationLabel(appInfo).toString().trim().ifBlank { pkg }
        } catch (_: Exception) {
            pkg
        }
    }

    private fun getAppIconBase64(pkg: String, iconLoader: () -> Drawable?): String? {
        iconCache.get(pkg)?.let { cached ->
            return cached.ifEmpty { null }
        }

        val encoded = try {
            val drawable = iconLoader() ?: return null
            val bitmap = Bitmap.createBitmap(ICON_SIZE_PX, ICON_SIZE_PX, Bitmap.Config.ARGB_8888)
            try {
                val canvas = Canvas(bitmap)
                drawable.setBounds(0, 0, ICON_SIZE_PX, ICON_SIZE_PX)
                drawable.draw(canvas)
                val out = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
            } finally {
                bitmap.recycle()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Icon encode failed for $pkg: ${e.message}")
            ""
        }
        if (encoded.isNotEmpty()) {
            iconCache.put(pkg, encoded)
        }
        return encoded.ifEmpty { null }
    }
}
