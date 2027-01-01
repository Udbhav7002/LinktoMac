/**
 * CloudSessionSync.kt
 * LinkToMac Android Companion
 *
 * Manages mandatory Firebase Auth session, Firestore user profile (`users/{uid}`),
 * linked device records (`users/{uid}/devices/{deviceId}`), lightweight app usage
 * stats (`users/{uid}/stats`), in-app reviews/feedback (`feedback`), owner-side
 * account deletion (Spark $0 compatible), and remote relay session discovery
 * (`users/{uid}/sessions/current`).
 */

package com.linktomac.android

import android.content.Context
import android.os.Build
import android.util.Log
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.auth.FirebaseUser
import com.google.firebase.auth.GoogleAuthProvider
import com.google.firebase.firestore.FieldValue
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.ListenerRegistration
import com.google.firebase.firestore.SetOptions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await
import java.util.UUID

data class RemoteSessionPayload(
    val active: Boolean,
    val videoHost: String,
    val videoPort: Int,
    val controlHost: String,
    val controlPort: Int,
    val token: String,
    val sessionId: String,
)

class CloudSessionSync private constructor(private val context: Context) {

    companion object {
        private const val TAG = "CloudSessionSync"
        private const val PREFS_NAME = "linktomac"
        @Volatile private var INSTANCE: CloudSessionSync? = null

        fun get(context: Context): CloudSessionSync =
            INSTANCE ?: synchronized(this) {
                INSTANCE ?: CloudSessionSync(context.applicationContext).also { INSTANCE = it }
            }

        /** Pure helper for JVM tests — builds the `users/{uid}` merge payload. */
        fun buildUserProfilePayload(
            uid: String,
            email: String?,
            displayName: String?,
            photoUrl: String?,
            languageCode: String,
            onboardingCompleted: Boolean,
            onboardingStep: String,
            onboardingVersion: Int,
            appVersion: String,
            isNewLogin: Boolean,
        ): Map<String, Any?> = buildMap {
            put("uid", uid)
            put("email", email?.trim()?.lowercase()?.ifBlank { null })
            put("displayName", displayName?.trim()?.ifBlank { null })
            put("photoUrl", photoUrl?.trim()?.ifBlank { null })
            put("authProvider", "google.com")
            put("status", "active")
            put("preferredLanguage", languageCode)
            put("onboardingCompleted", onboardingCompleted)
            put("onboardingStep", onboardingStep)
            put("onboardingVersion", onboardingVersion)
            put("lastPlatform", "android")
            put("appVersion", appVersion)
            if (isNewLogin) put("lastLoginAt", FieldValue.serverTimestamp())
            if (onboardingCompleted) put("onboardingCompletedAt", FieldValue.serverTimestamp())
        }

        /** Pure helper for JVM tests — validates feedback rating & message bounds. */
        fun validateFeedback(rating: Int, message: String): String? {
            if (rating !in 1..5) return "Please choose a rating between 1 and 5 stars."
            if (message.trim().length > 2000) return "Feedback must be 2,000 characters or fewer."
            return null
        }

        /** Pure helper for JVM tests — sanitizes device record payload. */
        fun buildDevicePayload(
            deviceId: String,
            displayName: String,
            model: String,
            osVersion: String,
            appVersion: String,
            flavor: String,
            onboardingCompleted: Boolean,
            onboardingStep: String,
            corePermissionsReady: Boolean,
        ): Map<String, Any> = mapOf(
            "deviceId" to deviceId,
            "platform" to "android",
            "displayName" to displayName,
            "model" to model,
            "osVersion" to osVersion,
            "appVersion" to appVersion,
            "flavor" to flavor,
            "onboardingCompleted" to onboardingCompleted,
            "onboardingStep" to onboardingStep,
            "corePermissionsReady" to corePermissionsReady,
            "lastSeenAt" to FieldValue.serverTimestamp(),
        )

        /** Pure helper for JVM tests — parses relay session map fields safely. */
        fun parseSessionFields(
            active: Boolean?,
            videoHost: String?,
            videoPort: Long?,
            controlHost: String?,
            controlPort: Long?,
            token: String?,
            sessionId: String?,
        ): RemoteSessionPayload = RemoteSessionPayload(
            active = active ?: false,
            videoHost = videoHost.orEmpty(),
            videoPort = videoPort?.toInt() ?: 27189,
            controlHost = controlHost.orEmpty(),
            controlPort = controlPort?.toInt() ?: 54921,
            token = token.orEmpty(),
            sessionId = sessionId.orEmpty(),
        )
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var auth: FirebaseAuth? = null
    private var firestore: FirebaseFirestore? = null
    private var sessionListener: ListenerRegistration? = null
    private var authListenerAttached = false
    private var activeSubscribedUid: String? = null

    @Volatile private var lastSessionId: String? = null
    @Volatile private var lastActiveControlKey: String = ""
    @Volatile private var lastDisconnectTime: Long = -1L

    @Volatile
    var lastVideoHost: String = ""
        private set
    @Volatile
    var lastVideoPort: Int = 27189
        private set
    @Volatile
    var lastVideoToken: String = ""
        private set

    @Volatile
    var pendingRemoteVideo: Boolean = false

    fun isSignedIn(): Boolean = auth?.currentUser != null
    fun currentUserUid(): String? = auth?.currentUser?.uid
    fun currentUserEmail(): String? = auth?.currentUser?.email
    fun currentDisplayName(): String? = auth?.currentUser?.displayName

    fun getOrCreateDeviceId(): String {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val existing = prefs.getString("device_id", null)
        if (!existing.isNullOrBlank()) return existing
        val fresh = UUID.randomUUID().toString()
        prefs.edit().putString("device_id", fresh).apply()
        return fresh
    }

    fun initialize() {
        try {
            if (auth == null) auth = FirebaseAuth.getInstance()
            if (firestore == null) firestore = FirebaseFirestore.getInstance()
            if (!authListenerAttached) {
                authListenerAttached = true
                auth?.addAuthStateListener { firebaseAuth ->
                    val user = firebaseAuth.currentUser
                    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    val prevUid = prefs.getString("last_synced_uid", null)
                    if (user != null) {
                        if (OnboardingStateMachine.shouldFlushAccountState(prevUid, user.uid)) {
                            clearPairedAccountData()
                        }
                        prefs.edit()
                            .putString("last_synced_uid", user.uid)
                            .putString("login_status", LoginStatus.SIGNED_IN.id)
                            .apply()
                        if (activeSubscribedUid != user.uid) {
                            subscribeToSession(user.uid)
                            syncCurrentState(isNewLogin = false)
                        }
                    } else {
                        clearRelayState()
                        activeSubscribedUid = null
                        prefs.edit()
                            .putString("login_status", LoginStatus.SIGNED_OUT.id)
                            .apply()
                    }
                }
            }
            Log.i(TAG, "CloudSessionSync initialized")
        } catch (e: Exception) {
            Log.w(TAG, "Firebase unavailable: ${e.message}")
        }
    }

    private fun clearRelayState() {
        sessionListener?.remove()
        sessionListener = null
        activeSubscribedUid = null
        lastSessionId = null
        lastActiveControlKey = ""
        lastVideoHost = ""
        lastVideoToken = ""
        pendingRemoteVideo = false
    }

    private fun clearPairedAccountData() {
        clearRelayState()
        context.getSharedPreferences("linktomac", Context.MODE_PRIVATE).edit()
            .remove("lastHost")
            .remove("lastPort")
            .remove("lastToken")
            .remove("lastMacName")
            .remove("lastWifiHost")
            .remove("lastMode")
            .remove("lastTransport")
            .apply()
        ClipboardHistoryStore.clear(context)
        LinkConnectionService.instance?.disconnect()
    }

    fun signInWithGoogle(idToken: String, onSuccess: () -> Unit, onError: (String) -> Unit) {
        val firebaseAuth = auth ?: run {
            initialize()
            auth
        }
        if (firebaseAuth == null) {
            onError("Google services are unavailable on this device.")
            return
        }
        if (idToken.isBlank()) {
            onError("Sign-in was cancelled or returned no token.")
            return
        }
        val credential = GoogleAuthProvider.getCredential(idToken, null)
        firebaseAuth.signInWithCredential(credential)
            .addOnSuccessListener { result ->
                val user = result.user
                if (user != null) {
                    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    val prevUid = prefs.getString("last_synced_uid", null)
                    if (OnboardingStateMachine.shouldFlushAccountState(prevUid, user.uid)) {
                        clearPairedAccountData()
                    }
                    prefs.edit()
                        .putString("last_synced_uid", user.uid)
                        .putString("login_status", LoginStatus.SIGNED_IN.id)
                        .apply()
                    upsertUserAndDevice(user, isNewLogin = true)
                    logEvent("login", mapOf("provider" to "google.com"))
                    if (activeSubscribedUid != user.uid) {
                        subscribeToSession(user.uid)
                    }
                    onSuccess()
                } else {
                    onError("Sign-in succeeded but no user profile was returned.")
                }
            }
            .addOnFailureListener { e ->
                onError(e.localizedMessage ?: "Sign-in failed. Please try again.")
            }
    }

    fun signOut() {
        logEvent("logout")
        clearPairedAccountData()
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit()
            .putString("login_status", LoginStatus.SIGNED_OUT.id)
            .remove("last_synced_uid")
            .apply()
        try {
            auth?.signOut()
        } catch (e: Exception) {
            Log.w(TAG, "Sign-out failed: ${e.message}")
        }
    }

    /** Writes the latest profile + onboarding + device record for the signed-in user. */
    fun syncCurrentState(isNewLogin: Boolean = false) {
        val user = auth?.currentUser ?: return
        upsertUserAndDevice(user, isNewLogin = isNewLogin)
    }

    private fun upsertUserAndDevice(user: FirebaseUser, isNewLogin: Boolean) {
        val db = firestore ?: return
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val completed = prefs.getBoolean("has_completed_onboarding", false)
        val step = prefs.getString("onboarding_step", OnboardingStep.WELCOME.id) ?: OnboardingStep.WELCOME.id
        val version = prefs.getInt("onboarding_version", OnboardingStep.CURRENT_VERSION)
        val lang = LanguageManager.getSelectedCode(context)
        val model = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        val displayName = OnboardingStateMachine.sanitizeDeviceName(
            prefs.getString("device_display_name", null),
            model,
        )
        val perms = SettingsIntents.permissionStates(context)
        val coreKeys = OnboardingStateMachine.permissionOrderForFlavor(BuildConfig.IS_FULL_FLAVOR)
            .filterNot { it in SettingsIntents.OPTIONAL_KEYS }
        val coreReady = coreKeys.all { perms[it] == true }

        val userRef = db.collection("users").document(user.uid)
        val payload = buildUserProfilePayload(
            uid = user.uid,
            email = user.email,
            displayName = user.displayName,
            photoUrl = user.photoUrl?.toString(),
            languageCode = lang,
            onboardingCompleted = completed,
            onboardingStep = if (completed) OnboardingStep.COMPLETED.id else step,
            onboardingVersion = version,
            appVersion = BuildConfig.VERSION_NAME,
            isNewLogin = isNewLogin,
        ).toMutableMap()

        if (isNewLogin) {
            payload["loginCount"] = FieldValue.increment(1)
        }
        // Only write createdAt once if doc doesn't exist yet.
        userRef.get().addOnSuccessListener { snap ->
            if (!snap.exists()) {
                payload["createdAt"] = FieldValue.serverTimestamp()
            }
            userRef.set(payload, SetOptions.merge())
                .addOnFailureListener { e ->
                    Log.w(TAG, "User profile sync failed: ${e.message}")
                }
        }.addOnFailureListener {
            userRef.set(payload, SetOptions.merge())
        }

        val deviceId = getOrCreateDeviceId()
        val devicePayload = buildDevicePayload(
            deviceId = deviceId,
            displayName = displayName,
            model = model,
            osVersion = "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
            appVersion = BuildConfig.VERSION_NAME,
            flavor = BuildConfig.FLAVOR_LABEL,
            onboardingCompleted = completed,
            onboardingStep = if (completed) OnboardingStep.COMPLETED.id else step,
            corePermissionsReady = coreReady,
        )
        val deviceRef = userRef.collection("devices").document(deviceId)
        deviceRef.get().addOnSuccessListener { snap ->
            val map = devicePayload.toMutableMap()
            if (!snap.exists()) map["createdAt"] = FieldValue.serverTimestamp()
            deviceRef.set(map, SetOptions.merge())
        }.addOnFailureListener {
            deviceRef.set(devicePayload, SetOptions.merge())
        }
    }

    /** Lightweight usage/health stat event (`users/{uid}/stats`). No personal content. */
    fun logEvent(event: String, metadata: Map<String, Any> = emptyMap()) {
        val user = auth?.currentUser ?: return
        val db = firestore ?: return
        val payload = hashMapOf<String, Any>(
            "uid" to user.uid,
            "deviceId" to getOrCreateDeviceId(),
            "platform" to "android",
            "flavor" to BuildConfig.FLAVOR_LABEL,
            "appVersion" to BuildConfig.VERSION_NAME,
            "event" to event.take(64),
            "metadata" to metadata,
            "createdAt" to FieldValue.serverTimestamp(),
        )
        db.collection("users").document(user.uid)
            .collection("stats")
            .add(payload)
            .addOnFailureListener { e ->
                Log.w(TAG, "Stat event '$event' failed: ${e.message}")
            }
    }

    /** Submits an in-app review / star rating / bug report to `feedback`. */
    fun submitFeedback(
        rating: Int,
        category: String,
        message: String,
        onSuccess: () -> Unit,
        onError: (String) -> Unit,
    ) {
        val validationError = validateFeedback(rating, message)
        if (validationError != null) {
            onError(validationError)
            return
        }
        val user = auth?.currentUser ?: run {
            onError("Please sign in before submitting feedback.")
            return
        }
        val db = firestore ?: run {
            onError("Cloud database is unavailable right now.")
            return
        }
        val model = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        val payload = hashMapOf<String, Any?>(
            "uid" to user.uid,
            "email" to user.email,
            "displayName" to user.displayName,
            "platform" to "android",
            "flavor" to BuildConfig.FLAVOR_LABEL,
            "appVersion" to BuildConfig.VERSION_NAME,
            "deviceModel" to model,
            "rating" to rating,
            "category" to category,
            "message" to message.trim(),
            "createdAt" to FieldValue.serverTimestamp(),
        )
        db.collection("feedback")
            .add(payload)
            .addOnSuccessListener { onSuccess() }
            .addOnFailureListener { e -> onError(e.localizedMessage ?: "Couldn't send feedback.") }
    }

    /**
     * Spark-$0-compatible account deletion: deletes user's Firestore documents
     * and subcollections first, then deletes the Firebase Auth account.
     * Note: Firebase Auth may require recent sign-in (`requires-recent-login`).
     */
    fun deleteAccount(onSuccess: () -> Unit, onError: (String) -> Unit) {
        val user = auth?.currentUser ?: run {
            onError("No signed-in account.")
            return
        }
        val db = firestore ?: run {
            onError("Database unavailable.")
            return
        }
        val uid = user.uid
        scope.launch {
            try {
                // Force a fresh token check so we fail early on stale sessions before wiping Firestore.
                val lastSignIn = user.metadata?.lastSignInTimestamp ?: 0L
                val ageMs = System.currentTimeMillis() - lastSignIn
                if (lastSignIn > 0L && ageMs > 4 * 60 * 1000L) {
                    launch(Dispatchers.Main) {
                        onError("For security, please sign out, sign back in, and try deleting again.")
                    }
                    return@launch
                }
                val userRef = db.collection("users").document(uid)
                for (sub in listOf("devices", "sessions", "stats")) {
                    val docs = userRef.collection(sub).get().await()
                    docs.documents.forEach { doc -> doc.reference.delete().await() }
                }
                val feedbackDocs = db.collection("feedback").whereEqualTo("uid", uid).get().await()
                feedbackDocs.documents.forEach { doc -> doc.reference.delete().await() }
                userRef.delete().await()
                user.delete().await()
                clearPairedAccountData()
                context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit()
                    .remove("last_synced_uid")
                    .putString("login_status", LoginStatus.SIGNED_OUT.id)
                    .putBoolean("has_completed_onboarding", false)
                    .putString("onboarding_step", OnboardingStep.WELCOME.id)
                    .apply()
                launch(Dispatchers.Main) { onSuccess() }
            } catch (e: Exception) {
                Log.w(TAG, "Delete account failed: ${e.message}")
                val msg = if (e.message?.contains("recent", ignoreCase = true) == true) {
                    "For security, please sign out, sign back in, and try deleting again."
                } else {
                    e.localizedMessage ?: "Couldn't delete account."
                }
                launch(Dispatchers.Main) { onError(msg) }
            }
        }
    }

    fun subscribeToSession(uid: String) {
        val db = firestore ?: run {
            Log.w(TAG, "Cannot subscribe to sessions — Firestore unavailable")
            return
        }
        sessionListener?.remove()
        activeSubscribedUid = uid
        sessionListener = db.collection("users").document(uid)
            .collection("sessions").document("current")
            .addSnapshotListener { snapshot, error ->
                if (error != null) {
                    Log.w(TAG, "Listen failed", error)
                    return@addSnapshotListener
                }
                if (snapshot == null || !snapshot.exists()) return@addSnapshotListener

                val parsed = parseSessionFields(
                    active = snapshot.getBoolean("active"),
                    videoHost = snapshot.getString("videoHost"),
                    videoPort = snapshot.getLong("videoPort"),
                    controlHost = snapshot.getString("controlHost"),
                    controlPort = snapshot.getLong("controlPort"),
                    token = snapshot.getString("token"),
                    sessionId = snapshot.getString("sessionId"),
                )

                val now = System.currentTimeMillis()
                if (lastSessionId == parsed.sessionId && !parsed.active &&
                    lastDisconnectTime >= 0L && (now - lastDisconnectTime < 30_000)
                ) {
                    Log.i(TAG, "Mac restart detected — holding for reconnect")
                    return@addSnapshotListener
                }

                if (parsed.active && parsed.controlHost.isNotBlank()) {
                    val sessionKey = "${parsed.sessionId}|${parsed.controlHost}|${parsed.controlPort}|${parsed.videoHost}|${parsed.videoPort}|${parsed.token}"
                    if (sessionKey == lastActiveControlKey) {
                        return@addSnapshotListener
                    }
                    lastActiveControlKey = sessionKey
                    lastSessionId = parsed.sessionId
                    lastVideoHost = parsed.videoHost
                    lastVideoPort = parsed.videoPort
                    lastVideoToken = parsed.token
                    // Connect over the framed control channel; do NOT dial the legacy raw
                    // mirror_client handshake against the single Pinggy control port (54921),
                    // which macOS immediately drops and which used to kill active local mirrors.
                    scope.launch {
                        LinkConnectionService.instance?.connectToMac(
                            parsed.controlHost,
                            parsed.controlPort,
                            parsed.token,
                            "remote",
                        )
                    }
                } else {
                    lastActiveControlKey = ""
                    if (!parsed.active) lastDisconnectTime = now
                    pendingRemoteVideo = false
                    if (LinkConnectionService.activeTransport == "Remote Relay") {
                        LinkConnectionService.instance?.disconnect()
                        ScreenCameraStreamer.stopAllStreams()
                    }
                }
            }
    }

    fun startRemoteVideo() {
        if (ScreenCameraStreamer.activeMediaProjection == null) {
            pendingRemoteVideo = true
            return
        }
        pendingRemoteVideo = false
        if (lastVideoHost.isNotEmpty()) {
            ScreenCameraStreamer.startRemoteClient(lastVideoHost, lastVideoPort, lastVideoToken)
        }
    }

    fun shouldRequestScreenCapture(): Boolean =
        pendingRemoteVideo && ScreenCameraStreamer.activeMediaProjection == null

    fun unsubscribe() {
        sessionListener?.remove()
        sessionListener = null
        activeSubscribedUid = null
    }
}
