package com.linktomac.android

import android.content.Context
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import android.util.Log
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Debounced [ContentObserver] on [Telephony.Sms.CONTENT_URI] that pushes fresh
 * SMS/contacts snapshots to the Mac shortly after database changes arrive.
 */
object SmsLiveObserver {

    private const val TAG = "SmsLiveObserver"
    private const val DEBOUNCE_MS = 1200L

    private val mainHandler = Handler(Looper.getMainLooper())
    private var executor: ExecutorService? = null
    private var observer: ContentObserver? = null
    private var appContext: Context? = null
    private var pendingSync: Runnable? = null

    @Synchronized
    fun start(context: Context) {
        if (observer != null) return
        val ctx = context.applicationContext
        val exec = getOrCreateExecutor()
        val obs = object : ContentObserver(mainHandler) {
            override fun onChange(selfChange: Boolean) {
                scheduleDebouncedSync(exec)
            }
        }

        try {
            ctx.contentResolver.registerContentObserver(
                Telephony.Sms.CONTENT_URI,
                true,
                obs
            )
            appContext = ctx
            observer = obs
        } catch (e: SecurityException) {
            Log.w(TAG, "SMS observer permission denied: ${e.message}")
            cleanupExecutorLocked()
        } catch (e: Exception) {
            Log.w(TAG, "SMS observer registration failed: ${e.message}")
            cleanupExecutorLocked()
        }
    }

    @Synchronized
    fun stop(context: Context) {
        pendingSync?.let { mainHandler.removeCallbacks(it) }
        pendingSync = null

        val obs = observer
        val ctx = appContext ?: context.applicationContext
        observer = null
        appContext = null
        if (obs != null) {
            try {
                ctx.contentResolver.unregisterContentObserver(obs)
            } catch (e: Exception) {
                Log.w(TAG, "SMS observer unregister failed: ${e.message}")
            }
        }
        cleanupExecutorLocked()
    }

    @Synchronized
    private fun scheduleDebouncedSync(exec: ExecutorService) {
        pendingSync?.let { mainHandler.removeCallbacks(it) }
        val task = Runnable {
            val ctx: Context
            val targetExec: ExecutorService
            synchronized(this@SmsLiveObserver) {
                pendingSync = null
                if (observer == null) return@Runnable
                ctx = appContext ?: return@Runnable
                targetExec = exec
            }
            if (targetExec.isShutdown) return@Runnable
            targetExec.execute {
                if (LinkConnectionService.instance == null || !LinkConnectionService.isConnectedState) {
                    return@execute
                }
                LinkConnectionService.runWhenAuthenticated {
                    if (!LinkConnectionService.isConnectedState) return@runWhenAuthenticated
                    try {
                        SmsContactsCallBridge.syncSmsAndContactsToMac(ctx)
                    } catch (e: Exception) {
                        Log.w(TAG, "Live SMS sync failed: ${e.message}")
                    }
                }
            }
        }
        pendingSync = task
        mainHandler.postDelayed(task, DEBOUNCE_MS)
    }

    private fun getOrCreateExecutor(): ExecutorService {
        val existing = executor
        if (existing != null && !existing.isShutdown) return existing
        return Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "LinkToMacSmsObserver").apply { isDaemon = true }
        }.also { executor = it }
    }

    private fun cleanupExecutorLocked() {
        executor?.shutdownNow()
        executor = null
    }
}
