/**
 * CloudSessionSync.kt
 * LinktoMac Android Companion
 *
 * Role:
 * Listens to Firestore `users/{uid}/sessions/current` (and `sessions/{sessionId}`)
 * to discover relay endpoints (videoHost, videoPort, controlHost, controlPort, token)
 * when operating across different networks (NAT'd Wi-Fi, 4G/5G, WAN).
 * Drives both the control channel (LinkConnectionService) and video channel
 * (ScreenCameraStreamer) toward the secure Pinggy relay.
 *
 * Hard rule: Firebase is strictly OPTIONAL. Any failure degrades to local-only
 * mode with a clear message and must never block or break local pairing.
 */

package com.linktomac.android

import android.content.Context
import android.util.Log
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.auth.GoogleAuthProvider
import com.google.firebase.firestore.FieldValue
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.ListenerRegistration
import com.google.firebase.firestore.SetOptions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Listens to Firestore `users/{uid}/sessions/current` and drives both
 * the control channel (54921) and the video channel (27189) toward the relay.
 *
 * Replaces mDNS as the discovery mechanism when the Mac is on a different network.
 */
class CloudSessionSync private constructor(private val context: Context) {

    companion object {
        private const val TAG = "CloudSessionSync"
        @Volatile private var INSTANCE: CloudSessionSync? = null

        /**
         * Returns the singleton instance of [CloudSessionSync].
         *
         * @param context Application context used for initialization.
         * @return The active [CloudSessionSync] instance.
         */
        fun get(context: Context): CloudSessionSync =
            INSTANCE ?: synchronized(this) {
                INSTANCE ?: CloudSessionSync(context.applicationContext).also { INSTANCE = it }
            }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var auth: FirebaseAuth? = null
    private var firestore: FirebaseFirestore? = null
    private var sessionListener: ListenerRegistration? = null

    private var lastSessionId: String? = null
    private var lastDisconnectTime: Long = 0

    /** Last active relay session's video-channel facts (for consent resume). */
    var lastVideoHost: String = ""
        private set
    var lastVideoPort: Int = 27189
        private set
    var lastVideoToken: String = ""
        private set

    /**
     * True when a relay session is live but screen capture was never granted,
     * so MainActivity should ask for consent the next time it is foregrounded.
     */
    @Volatile
    var pendingRemoteVideo: Boolean = false

    fun isSignedIn(): Boolean = auth?.currentUser != null

    fun currentUserEmail(): String? = auth?.currentUser?.email

    /**
     * Initializes Firebase Auth and Firestore components.
     * Safe to call multiple times or during application startup. When Firebase
     * is unavailable (missing config, Play services issues) the app degrades
     * to local-only mode — sign-in and relay discovery simply stay dead and
     * local pairing continues to work untouched.
     */
    fun initialize() {
        try {
            auth = FirebaseAuth.getInstance()
            firestore = FirebaseFirestore.getInstance()
            Log.i(TAG, "CloudSessionSync initialized successfully")
            // Token persistence + refresh are handled by FirebaseAuth itself;
            // this listener restores the session subscription whenever a user
            // is (or becomes) signed in, including across app restarts.
            auth?.addAuthStateListener { firebaseAuth ->
                val user = firebaseAuth.currentUser
                if (user != null) {
                    publishAccount(user.uid, user.email ?: "")
                    subscribeToSession(user.uid)
                } else {
                    sessionListener?.remove()
                    sessionListener = null
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Firebase unavailable — continuing in local-only mode: ${e.message}")
        }
    }

    /**
     * Signs in with a Google OAuth ID token obtained from GoogleSignInClient.
     * Calls [onError] instead of silently doing nothing when Firebase never
     * initialized (the old dead-callback path left the UI hanging forever).
     *
     * @param idToken The verified Google ID token.
     * @param onSuccess Callback executed upon successful authentication and subscription.
     * @param onError Callback executed with an error message upon failure.
     */
    fun signInWithGoogle(idToken: String, onSuccess: () -> Unit, onError: (String) -> Unit) {
        val firebaseAuth = auth
        if (firebaseAuth == null) {
            onError("Google services unavailable — continuing in local-only mode")
            return
        }
        if (idToken.isBlank()) {
            onError("Sign-in was cancelled or returned no token")
            return
        }
        val credential = GoogleAuthProvider.getCredential(idToken, null)
        firebaseAuth.signInWithCredential(credential)
            .addOnSuccessListener { result ->
                val user = result.user
                if (user != null) {
                    publishAccount(user.uid, user.email ?: "")
                    subscribeToSession(user.uid)
                    onSuccess()
                } else {
                    onError("No user returned")
                }
            }
            .addOnFailureListener { e ->
                onError(e.localizedMessage ?: "Sign-in failed")
            }
    }

    /**
     * Signs out of Firebase and stops relay-session listening. Local pairing
     * is untouched by definition.
     */
    fun signOut() {
        sessionListener?.remove()
        sessionListener = null
        lastSessionId = null
        pendingRemoteVideo = false
        try {
            auth?.signOut()
        } catch (e: Exception) {
            Log.w(TAG, "Sign-out failed: ${e.message}")
        }
    }

    /**
     * Publishes account discovery metadata mirroring script.js::publishAccountForPhoneSync.
     */
    private fun publishAccount(uid: String, email: String) {
        val cleanEmail = email.lowercase().trim()
        val payload = hashMapOf(
            "uid" to uid,
            "email" to cleanEmail,
            "updatedAt" to FieldValue.serverTimestamp()
        )
        firestore?.collection("accounts")?.document(cleanEmail)
            ?.set(payload, SetOptions.merge())
    }

    /**
     * Subscribes to live session updates for the given authenticated user UID.
     * When the Mac publishes a relay endpoint with `active: true`, Android
     * connects to both the control channel and video channel.
     *
     * @param uid The authenticated user UID.
     */
    fun subscribeToSession(uid: String) {
        val db = firestore ?: run {
            Log.w(TAG, "Cannot subscribe to sessions — Firestore unavailable")
            return
        }
        sessionListener?.remove()
        sessionListener = db.collection("users").document(uid)
            .collection("sessions").document("current")
            .addSnapshotListener { snapshot, error ->
                if (error != null) {
                    Log.w(TAG, "Listen failed", error)
                    return@addSnapshotListener
                }
                if (snapshot == null || !snapshot.exists()) return@addSnapshotListener

                val active      = snapshot.getBoolean("active") ?: false
                val videoHost   = snapshot.getString("videoHost") ?: ""
                val videoPort   = snapshot.getLong("videoPort")?.toInt() ?: 27189
                val controlHost = snapshot.getString("controlHost") ?: ""
                val controlPort = snapshot.getLong("controlPort")?.toInt() ?: 54921
                val token       = snapshot.getString("token") ?: ""
                val sessionId   = snapshot.getString("sessionId") ?: ""

                val now = System.currentTimeMillis()
                if (lastSessionId == sessionId && !active && (now - lastDisconnectTime < 30_000)) {
                    // Mac is mid-restart; don't fully tear down, just hold for reconnect
                    Log.i(TAG, "Mac restart detected — holding for reconnect")
                    return@addSnapshotListener
                }

                if (active && videoHost.isNotEmpty()) {
                    Log.i(TAG, "Remote session active: $sessionId, video=$videoHost:$videoPort, control=$controlHost:$controlPort")
                    lastSessionId = sessionId
                    lastVideoHost = videoHost
                    lastVideoPort = videoPort
                    lastVideoToken = token
                    scope.launch {
                        if (controlHost.isNotBlank()) {
                            LinkConnectionService.instance?.connectToMac(controlHost, controlPort, token, "remote")
                        } else {
                            Log.w(TAG, "Remote session missing controlHost — skipping control connection")
                        }
                        startRemoteVideo()
                    }
                } else {
                    Log.i(TAG, "Remote session inactive")
                    if (!active) lastDisconnectTime = now
                    pendingRemoteVideo = false
                    // Never yank a LOCAL pairing session or stop its stream because
                    // of a stale cloud snapshot — cloud state only governs relay sessions.
                    if (LinkConnectionService.activeTransport == "Remote Relay") {
                        LinkConnectionService.instance?.disconnect()
                        ScreenCameraStreamer.stopAllStreams()
                    }
                }
            }
    }

    /**
     * Starts (or re-starts) the H.264 relay video channel. Screen capture
     * consent can only be granted while a visible activity is in the
     * foreground, so without a projection we flag [pendingRemoteVideo] and
     * MainActivity completes the flow the next time the user opens the app.
     */
    fun startRemoteVideo() {
        if (ScreenCameraStreamer.activeMediaProjection == null) {
            pendingRemoteVideo = true
            Log.i(TAG, "Relay video pending screen-capture consent")
            return
        }
        pendingRemoteVideo = false
        if (lastVideoHost.isNotEmpty()) {
            ScreenCameraStreamer.startRemoteClient(lastVideoHost, lastVideoPort, lastVideoToken)
        }
    }

    /** True when MainActivity should surface the system screen-capture dialog. */
    fun shouldRequestScreenCapture(): Boolean =
        pendingRemoteVideo && ScreenCameraStreamer.activeMediaProjection == null

    /**
     * Unsubscribes from live session updates and frees listener registrations.
     */
    fun unsubscribe() {
        sessionListener?.remove()
        sessionListener = null
    }
}
