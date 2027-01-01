package com.linktomac.android

import android.app.*
import android.content.*
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.*
import android.telephony.TelephonyManager
import android.util.Log
import kotlinx.coroutines.*
import org.json.JSONObject
import java.io.DataInputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.Executors

class LinkConnectionService : Service() {

    companion object {
        private const val TAG = "LinkConnectionService"

        // Matches the macOS ConnectionManager frame cap; a length word beyond
        // this indicates stream corruption and aborts the connection.
        private const val MAX_FRAME_PAYLOAD_BYTES = 16 * 1024 * 1024
        private const val CONNECT_TIMEOUT_MS = 5000
        // Armed on the first STATUS_ACK from the Mac (see handleIncomingJson):
        // once the Mac proves it heartbeats back, total inbound silence for
        // this long means the link is half-open — tear down and reconnect.
        private const val READ_DEADLINE_MS = 35000
        private const val HEARTBEAT_INTERVAL_MS = 8000L
        private const val FGS_NOTIFICATION_ID = 1001
        private const val USB_REJECT_COOLDOWN_MS = 15_000L
        private const val MAX_PENDING_AUTH_ACTIONS = 20
        private const val PENDING_AUTH_ACTION_TTL_MS = 60_000L

        private data class PendingAuthAction(
            val enqueuedAtMs: Long,
            val action: (LinkConnectionService) -> Unit
        )

        private val pendingAuthActions = ArrayDeque<PendingAuthAction>()

        /**
         * Runs [action] on the service IO scope once the Mac is authenticated.
         * If connected and authenticated now, runs immediately; otherwise queues
         * up to [MAX_PENDING_AUTH_ACTIONS] items with a 60s expiry and flushes
         * them when [markMacAuthenticated] completes.
         */
        fun runWhenAuthenticated(action: (LinkConnectionService) -> Unit) {
            val active = synchronized(pendingAuthActions) {
                val svc = instance
                if (svc != null && svc.isMacAuthenticated && isConnectedState) {
                    svc
                } else {
                    val now = SystemClock.elapsedRealtime()
                    pruneExpiredPendingActionsLocked(now)
                    while (pendingAuthActions.size >= MAX_PENDING_AUTH_ACTIONS) {
                        pendingAuthActions.removeFirst()
                    }
                    pendingAuthActions.addLast(PendingAuthAction(now, action))
                    null
                }
            }
            if (active != null) {
                active.serviceScope.launch {
                    try {
                        action(active)
                    } catch (e: Exception) {
                        Log.w(TAG, "Authenticated action failed: ${e.message}")
                    }
                }
            }
        }

        private fun pruneExpiredPendingActionsLocked(nowMs: Long) {
            while (pendingAuthActions.isNotEmpty() &&
                nowMs - pendingAuthActions.first().enqueuedAtMs > PENDING_AUTH_ACTION_TTL_MS
            ) {
                pendingAuthActions.removeFirst()
            }
        }

        private fun drainPendingAuthActionsLocked(): List<(LinkConnectionService) -> Unit> {
            pruneExpiredPendingActionsLocked(SystemClock.elapsedRealtime())
            val actions = pendingAuthActions.map { it.action }
            pendingAuthActions.clear()
            return actions
        }

        private fun clearPendingAuthActions() {
            synchronized(pendingAuthActions) {
                pendingAuthActions.clear()
            }
        }

        @Volatile var instance: LinkConnectionService? = null
        @Volatile var isConnectedState: Boolean = false
        @Volatile var statusMessage: String = StatusCatalog.S.DISCONNECTED
        @Volatile var discoveredMacHost: String = ""
        @Volatile var discoveredMacPort: Int = 54921
        @Volatile var discoveredMacName: String = ""
        // Transport of the active session (avoids an async-prefs read race
        // when the Mac's HELLO flips knock status to connected).
        @Volatile var activeTransport: String = "Wi-Fi"
        // Bonjour serviceName ("LinkToMac-<Mac name>") → (host, port). Lets
        // reconnects resolve the PAIRED Mac by name so a DHCP IP change never
        // breaks a previously working setup.
        val discoveredMacs: MutableMap<String, Pair<String, Int>> = linkedMapOf()
        @Volatile var connectedMacName: String = ""
    }

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    // Dedicated socket write lock so blocking network writes never block NSD callbacks or onDestroy().
    private val writeLock = Any()
    private val resolveLock = Any()
    // Bounded FIFO writer: drops queued frames when saturated instead of OOMing on slow links.
    private val writeExecutor = java.util.concurrent.ThreadPoolExecutor(
        1, 1, 0L, java.util.concurrent.TimeUnit.MILLISECONDS,
        java.util.concurrent.ArrayBlockingQueue(64),
        { runnable -> Thread(runnable, "LinkToMacWriter").apply { isDaemon = true } },
        java.util.concurrent.ThreadPoolExecutor.DiscardOldestPolicy()
    )

    @Volatile private var isMacAuthenticated = false
    @Volatile private var isConnecting = false
    @Volatile private var sessionToken = ""

    // Guarded by synchronized(this) for writes; @Volatile so the read loops,
    // heartbeats and senders see the swap immediately.
    @Volatile private var socket: Socket? = null
    @Volatile private var outputStream: OutputStream? = null

    private var nsdManager: NsdManager? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private data class IncomingFileState(
        val file: File,
        val output: FileOutputStream,
        val expectedBytes: Long,
        var receivedBytes: Long = 0L
    )
    private val incomingFiles = mutableMapOf<String, IncomingFileState>()
    private var reconnectJob: Job? = null
    private var usbAutoConnectJob: Job? = null
    @Volatile private var userRequestedDisconnect: Boolean = false
    @Volatile private var usbRetryNotBeforeMs: Long = 0L
    private var activeRingtone: Ringtone? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var callStateReceiver: BroadcastReceiver? = null

    // Monotonic id of the current connection attempt. A dying readLoop must
    // only tear down the socket it belongs to — a newer connectToMac may have
    // already replaced it (this race used to kill fresh connections and cause
    // disconnect/reconnect flapping).
    private val connectionGeneration = java.util.concurrent.atomic.AtomicLong(0L)

    // NSD resolve serialization: Android's NSD daemon throws
    // FAILURE_ALREADY_ACTIVE when resolveService() is called while another
    // resolve is in flight (dual-band routers emit the same service on both
    // 2.4/5GHz radios), silently dropping the second discovery.
    private var resolveInFlight: Boolean = false
    private var pendingResolve: NsdServiceInfo? = null
    private var pendingConnectHost: String = ""
    private var pendingConnectPort: Int = ReconnectPlanner.DEFAULT_PORT
    private var pendingConnectTransport: String = ""

    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        acquireKeepAwakeLocks()
        if (!startForegroundNotification(StatusCatalog.S.NOTIF_READY)) {
            stopSelf()
            return
        }
        startMdnsDiscovery()
        startUsbAutoConnectMonitor()
        registerNetworkWatcher()
        ClipboardManagerBridge.init(this)
        registerCallStateReceiver(this)
        SmsLiveObserver.start(this)
        CloudSessionSync.get(this).initialize()

        // Automatically connect to remembered device on startup
        connectedMacName = getSharedPreferences("linktomac", MODE_PRIVATE).getString("lastMacName", "") ?: ""
        autoConnectRemembered()
    }

    private fun autoConnectRemembered() {
        // Never dial a Mac before the user signs into their Google account.
        if (!CloudSessionSync.get(this).isSignedIn()) return
        val prefs = getSharedPreferences("linktomac", MODE_PRIVATE)
        val savedHost = prefs.getString("lastHost", null)
        val savedPort = prefs.getInt("lastPort", ReconnectPlanner.DEFAULT_PORT)
        val savedToken = prefs.getString("lastToken", "") ?: ""
        val savedMode = prefs.getString("lastMode", "") ?: ""
        if (!savedHost.isNullOrBlank() && savedToken.isNotBlank()) {
            connectToMac(savedHost, savedPort, savedToken, savedMode)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        if (action == "CONNECT_HOST") {
            userRequestedDisconnect = false
            reconnectJob?.cancel()
            val host = intent.getStringExtra("host") ?: "127.0.0.1"
            val port = intent.getIntExtra("port", ReconnectPlanner.DEFAULT_PORT)
            val token = intent.getStringExtra("token") ?: ""
            val macName = intent.getStringExtra("macName") ?: ""
            val mode = intent.getStringExtra("mode") ?: ""
            if (macName.isNotBlank()) {
                connectedMacName = macName
                getSharedPreferences("linktomac", MODE_PRIVATE).edit()
                    .putString("lastMacName", macName)
                    .apply()
            }
            connectToMac(host, port, token, mode)
        } else if (action == "DISCONNECT") {
            disconnect()
        }
        return START_STICKY
    }

    /**
     * Initiates a TCP connection to the specified Mac host and port, performing
     * token verification and launching read/heartbeat loops.
     *
     * @param host Target IP address or hostname of the Mac host or Pinggy relay.
     * @param port Target TCP port.
     * @param token Authentication / pairing token.
     */
    fun connectToMac(host: String, port: Int, token: String, mode: String = "") {
        userRequestedDisconnect = false
        usbRetryNotBeforeMs = 0L
        isConnecting = true
        val attemptGen = connectionGeneration.incrementAndGet()
        reconnectJob?.cancel()
        startUsbAutoConnectMonitor()
        serviceScope.launch {
            if (attemptGen != connectionGeneration.get() || userRequestedDisconnect) {
                if (attemptGen == connectionGeneration.get()) isConnecting = false
                return@launch
            }
            try {
                val transport = ReconnectPlanner.transportFor(host, mode == "remote")
                establishSession(host, port, token, transport, expectedGeneration = attemptGen)
            } catch (e: Exception) {
                if (attemptGen != connectionGeneration.get()) return@launch
                isConnecting = false
                isConnectedState = false
                // Never leak raw exception text (IPs, ports, ECONNREFUSED) into
                // the status — map it to one honest, jargon-free line.
                statusMessage = StatusCatalog.connectFailure(
                    e.message ?: e.javaClass.simpleName,
                    host,
                    ReconnectPlanner.transportFor(host, mode == "remote")
                )
                Log.w(TAG, "Connect to $host:$port failed: ${e.message}")
                if (!userRequestedDisconnect) {
                    scheduleReconnectAfterDrain()
                }
            }
        }
    }

    /**
     * scheduleReconnect() is a no-op while a previous reconnect job is still
     * draining (a cancelled job blocked in a dying readLoop still reports
     * isActive). Wait for that drain first so a failed manual connect always
     * resumes the reconnect engine instead of silently going dead.
     */
    private fun scheduleReconnectAfterDrain() {
        val draining = reconnectJob
        if (draining != null && draining.isActive) {
            serviceScope.launch {
                try { draining.join() } catch (_: Exception) {}
                scheduleReconnect()
            }
        } else {
            scheduleReconnect()
        }
    }

    /**
     * Dials [host]:[port] and runs the full session (HELLO, heartbeats,
     * readLoop) until the connection ends. Throws on dial failure; returns
     * when the session is over — the caller decides whether to reconnect.
     * The macOS server listens in PLAIN TCP (NWParameters(tls: nil)), so the
     * old dead TLS branch (its ca_cert_pem pref is never written anywhere)
     * was removed to keep every path identical.
     */
    private fun establishSession(
        host: String,
        port: Int,
        token: String,
        transport: String,
        existingSocket: Socket? = null,
        expectedGeneration: Long? = null
    ) {
        val gen = expectedGeneration ?: connectionGeneration.incrementAndGet()
        if (gen != connectionGeneration.get()) {
            try { existingSocket?.close() } catch (_: Exception) {}
            return
        }
        isConnecting = true
        closeSocketInternal()
        sessionToken = token
        isMacAuthenticated = false
        // Plain language only — the dialed host:port must never reach the user.
        statusMessage = StatusCatalog.S.CONNECTING

        val s = try {
            existingSocket?.apply {
                tcpNoDelay = true
                keepAlive = true
            } ?: Socket().apply {
                tcpNoDelay = true
                keepAlive = true
                connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MS)
            }
        } catch (e: Exception) {
            if (gen == connectionGeneration.get()) isConnecting = false
            throw e
        }
        if (gen != connectionGeneration.get()) {
            try { s.close() } catch (_: Exception) {}
            return
        }
        socket = s
        outputStream = s.getOutputStream()
        isConnectedState = true
        isConnecting = false
        activeTransport = transport

        // First-time knocks wait for the Mac's user to tap Accept —
        // keep the status honest instead of claiming "Connected".
        if (token.isEmpty()) {
            statusMessage = StatusCatalog.S.WAITING_APPROVAL
            updateNotification(StatusCatalog.S.NOTIF_WAITING_APPROVAL)
        } else {
            statusMessage = StatusCatalog.connectedFor(transport)
            updateNotification(StatusCatalog.connectedNotifFor(transport))
        }

        // Record candidate endpoint in memory ONLY; persist to SharedPreferences
        // only after the Mac proves the same Google account and authenticates.
        pendingConnectHost = host
        pendingConnectPort = port
        pendingConnectTransport = transport

        sendHelloAndStatus(transport, token)
        startStatusHeartbeat(transport, gen)
        // Clipboard/SMS sync starts only after the Mac proves it owns the
        // expected pairing token (or approves a first-time knock).
        readLoop(DataInputStream(s.getInputStream()), gen)
    }

    /**
     * Gracefully disconnects the current socket session, suppresses automatic
     * reconnects, and updates foreground notifications.
     */
    fun disconnect() {
        userRequestedDisconnect = true
        reconnectJob?.cancel()
        connectionGeneration.incrementAndGet()
        isConnecting = false
        clearPendingAuthActions()
        closeSocketInternal()
        statusMessage = StatusCatalog.S.DISCONNECTED
        updateNotification(StatusCatalog.S.NOTIF_DISCONNECTED)
        activeRingtone?.stop()
        activeRingtone = null
        // A user disconnect must also stop camera/mic streams — otherwise they
        // keep holding the hardware and send frames into the void.
        ScreenCameraStreamer.stopAllStreams()
    }

    // Push the current clipboard and a fresh SMS/contacts snapshot on every
    // successful connection so the Mac is always up to date without manual taps.
    private fun runAutoSync() {
        ClipboardManagerBridge.sendCurrentClipboardToMac(this)
        if (!BuildConfig.ENABLE_RESTRICTED_SMS_CALL_LOG) return
        serviceScope.launch {
            try {
                SmsContactsCallBridge.syncSmsAndContactsToMac(this@LinkConnectionService)
            } catch (e: Exception) {
                Log.w(TAG, "Auto sync failed: ${e.message}")
            }
        }
    }

    /**
     * Sends a raw wire-protocol frame across the active socket connection.
     * A write failure tears the connection down so the reconnect engine can
     * take over — writes never fail silently into a dead socket.
     *
     * @param frameBytes Packed wire frame bytes.
     */
    fun sendRawFrame(frameBytes: ByteArray, allowUnauthenticated: Boolean = false) {
        if (!allowUnauthenticated && !isMacAuthenticated) return
        val expectedSocket = socket ?: return
        val gen = connectionGeneration.get()
        if (writeExecutor.isShutdown) return
        try {
            writeExecutor.execute {
                writeFrameNow(frameBytes, expectedSocket, gen)
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            // Service shutting down concurrently; ignore.
        }
    }

    /** Ordered, backpressured writes for large file streams. */
    fun sendRawFrameBlocking(frameBytes: ByteArray) {
        if (!isMacAuthenticated) return
        val expectedSocket = socket ?: return
        writeFrameNow(frameBytes, expectedSocket, connectionGeneration.get())
    }

    private fun writeFrameNow(frameBytes: ByteArray, expectedSocket: Socket, gen: Long) {
        try {
            synchronized(writeLock) {
                // A queued frame from an old session must never leak into its
                // replacement. Complete frames share one lock, so no interleave.
                if (gen != connectionGeneration.get() || socket !== expectedSocket) return
                outputStream?.write(frameBytes)
                outputStream?.flush()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Write failed — closing socket: ${e.message}")
            closeSocket(expectedGeneration = gen)
        }
    }

    private fun markMacAuthenticated(macName: String, pairToken: String) {
        if (pairToken.isEmpty() || isMacAuthenticated) return
        sessionToken = pairToken
        val trimmedName = macName.trim()
        connectedMacName = trimmedName.ifBlank { "Mac" }
        usbRetryNotBeforeMs = 0L
        val prefsEditor = getSharedPreferences("linktomac", MODE_PRIVATE).edit()
            .putString("lastToken", pairToken)
        // Only persist a real Mac name so generic fallback "Mac" never matches every LAN host.
        if (trimmedName.isNotEmpty() && !trimmedName.equals("Mac", ignoreCase = true)) {
            prefsEditor.putString("lastMacName", trimmedName)
        }
        if (pendingConnectHost.isNotBlank()) {
            prefsEditor
                .putString("lastHost", pendingConnectHost)
                .putInt("lastPort", pendingConnectPort)
                .putString("lastTransport", pendingConnectTransport.ifBlank { activeTransport })
                .putString("lastMode", if (pendingConnectTransport == StatusCatalog.TRANSPORT_INTERNET) "remote" else "local")
            if (pendingConnectTransport != StatusCatalog.TRANSPORT_INTERNET &&
                !ReconnectPlanner.isLoopback(pendingConnectHost) &&
                ReconnectPlanner.isLocalLanHost(pendingConnectHost)
            ) {
                prefsEditor.putString("lastWifiHost", pendingConnectHost)
            }
        }
        prefsEditor.apply()
        val pending = synchronized(pendingAuthActions) {
            isMacAuthenticated = true
            drainPendingAuthActionsLocked()
        }
        statusMessage = StatusCatalog.connectedFor(activeTransport)
        updateNotification(StatusCatalog.connectedNotifFor(activeTransport))
        runAutoSync()
        serviceScope.launch {
            LinkNotificationService.syncActiveNotifications()
        }
        pending.forEach { action ->
            serviceScope.launch {
                try {
                    action(this@LinkConnectionService)
                } catch (e: Exception) {
                    Log.w(TAG, "Queued authenticated action failed: ${e.message}")
                }
            }
        }
    }

    private fun getOrCreateDeviceId(): String {
        val prefs = getSharedPreferences("linktomac", MODE_PRIVATE)
        val existing = prefs.getString("device_id", null)
        if (!existing.isNullOrBlank()) return existing
        val fresh = java.util.UUID.randomUUID().toString()
        prefs.edit().putString("device_id", fresh).apply()
        return fresh
    }

    private fun statusPayload(transport: String): Map<String, String> {
        val bm = getSystemService(BATTERY_SERVICE) as BatteryManager
        val battery = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        val charging = bm.isCharging
        val model = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        val customName = getSharedPreferences("linktomac", MODE_PRIVATE)
            .getString("device_display_name", null)
        val displayName = OnboardingStateMachine.sanitizeDeviceName(customName, model)
        val (screenW, screenH) = LinkTouchAccessibilityService.getRealScreenSize(this)
        return mapOf(
            "deviceId" to getOrCreateDeviceId(),
            "accountUid" to (CloudSessionSync.get(this).currentUserUid() ?: ""),
            "deviceName" to displayName,
            "battery" to battery.toString(),
            "charging" to charging.toString(),
            "transport" to transport,
            "mediaTitle" to LinkNotificationService.currentMediaTitle,
            "mediaArtist" to LinkNotificationService.currentMediaArtist,
            "mediaIsPlaying" to LinkNotificationService.currentMediaIsPlaying.toString(),
            "mediaDurationMs" to LinkNotificationService.currentMediaDurationMs.toString(),
            "mediaPositionMs" to LinkNotificationService.currentMediaPositionMs.toString(),
            "mediaAlbumArt" to LinkNotificationService.currentMediaAlbumArtBase64,
            "screenWidth" to screenW.toString(),
            "screenHeight" to screenH.toString(),
            // T8 (Mac fixlist): remote taps/keys silently no-op when the
            // accessibility service is unbound (Android disables it on every
            // app update) — the Mac must know instead of looking alive.
            "accessibilityOn" to (LinkTouchAccessibilityService.instance != null).toString(),
            // T19 (Mac fixlist): the Mac's stream checkmarks follow the phone's
            // REAL stream state, not its optimistic request.
            "streamMode" to ScreenCameraStreamer.activeStreamMode
        )
    }

    private fun sendHelloAndStatus(transport: String, token: String) {
        sendRawFrame(
            WireProtocol.packJson(
                type = "HELLO",
                payloadMap = statusPayload(transport) + mapOf("pairToken" to token)
            ),
            allowUnauthenticated = true
        )
    }

    private fun startStatusHeartbeat(transport: String, gen: Long) {
        serviceScope.launch {
            while (isActive && isConnectedState && gen == connectionGeneration.get()) {
                delay(HEARTBEAT_INTERVAL_MS)
                if (!isConnectedState || gen != connectionGeneration.get()) break
                sendRawFrame(
                    WireProtocol.packJson(type = "STATUS_UPDATE", payloadMap = statusPayload(transport))
                )
            }
        }
    }

    private fun readLoop(input: DataInputStream, gen: Long) {
        try {
            while (isConnectedState && gen == connectionGeneration.get()) {
                val length = input.readInt()
                val type = input.readByte()
                // A corrupted length word desynchronizes the stream permanently
                // (no magic bytes to resync on), so drop the connection.
                if (length <= 0 || length > MAX_FRAME_PAYLOAD_BYTES) {
                    throw IOException("Frame length $length out of bounds (max $MAX_FRAME_PAYLOAD_BYTES)")
                }
                val payload = try {
                    ByteArray(length)
                } catch (_: OutOfMemoryError) {
                    throw IOException("Out of memory allocating frame of $length bytes")
                }
                input.readFully(payload)

                when (type) {
                    WireProtocol.FRAME_JSON -> handleIncomingJson(String(payload, Charsets.UTF_8))
                    WireProtocol.FRAME_FILE_CHUNK -> handleIncomingFileChunk(payload)
                }
            }
        } catch (e: java.net.SocketTimeoutException) {
            // The armed read deadline expired: the Mac stopped acknowledging
            // heartbeats (half-open link). End the session like any other
            // failure — the reconnect engine takes over.
            Log.w(TAG, "Read deadline expired — Mac stopped responding, ending session")
        } catch (e: Exception) {
            Log.w(TAG, "readLoop ended: ${e.message}")
        }
        // Tear down only if this is STILL the active connection — a newer
        // connectToMac may already have replaced this dying session.
        if (gen == connectionGeneration.get()) {
            closeSocket()
        }
    }

    private fun handleIncomingJson(jsonStr: String) {
        // Per-frame isolation: one malformed or handler-failing envelope must
        // never kill the whole connection (a FileOutputStream failure in
        // FILE_TRANSFER_START used to tear down + reconnect-loop forever).
        val obj = try {
            JSONObject(jsonStr)
        } catch (e: Exception) {
            Log.w(TAG, "Dropping malformed JSON envelope: ${e.message}")
            return
        }
        val type = obj.optString("type")
        val payload = obj.optJSONObject("payload") ?: JSONObject()

        // HELLO, PAIR_ACCEPTED, and PAIR_DECLINED are the authentication handshake.
        // No other command is actionable until this exact Mac proves its pairing token.
        if (!isMacAuthenticated && type != "HELLO" && type != "PAIR_ACCEPTED" && type != "PAIR_DECLINED") {
            Log.w(TAG, "Ignoring '$type' before Mac authentication")
            return
        }

        try {
            when (type) {
                "PAIR_DECLINED" -> {
                    val reason = payload.optString("reason", "user_declined")
                    Log.w(TAG, "Mac declined pairing: reason=$reason")
                    userRequestedDisconnect = true
                    if (activeTransport == "USB") {
                        usbRetryNotBeforeMs = SystemClock.elapsedRealtime() + 300_000L
                    }
                    val msg = when (reason) {
                        "account_mismatch" -> StatusCatalog.S.PAIR_ACCOUNT_MISMATCH
                        "not_ready" -> StatusCatalog.S.PAIR_MAC_NOT_READY
                        "cooldown" -> StatusCatalog.S.PAIR_COOLDOWN
                        else -> StatusCatalog.S.PAIR_DECLINED
                    }
                    closeSocket(overrideStatus = msg)
                }
                "HELLO" -> {
                    val macName = payload.optString("deviceName", "Mac")
                    val pairToken = payload.optString("pairToken", "")
                    val macUid = payload.optString("accountUid", "")
                    val myUid = CloudSessionSync.get(this).currentUserUid() ?: ""
                    if (myUid.isNotEmpty() && macUid != myUid) {
                        Log.w(TAG, "Mac accountUid missing/mismatch — closing and suppressing reconnect")
                        userRequestedDisconnect = true
                        if (activeTransport == "USB") {
                            usbRetryNotBeforeMs = SystemClock.elapsedRealtime() + 300_000L
                        }
                        closeSocket(
                            overrideStatus = StatusCatalog.S.HELLO_ACCOUNT_MISMATCH
                        )
                        return
                    }
                    when (SessionAuthentication.hello(sessionToken, pairToken, activeTransport == "USB")) {
                        SessionAuthentication.HelloDecision.ACCEPT -> markMacAuthenticated(macName, pairToken)
                        SessionAuthentication.HelloDecision.REJECT -> {
                            // Never let a different Mac rotate the saved credential.
                            Log.w(TAG, "Mac pairing token mismatch — closing unauthenticated session")
                            if (activeTransport == "USB") {
                                usbRetryNotBeforeMs = SystemClock.elapsedRealtime() + USB_REJECT_COOLDOWN_MS
                            }
                            closeSocket(
                                overrideStatus = StatusCatalog.S.HELLO_TOKEN_MISMATCH
                            )
                        }
                        SessionAuthentication.HelloDecision.WAIT -> Unit
                    }
                }
                "PAIR_ACCEPTED" -> {
                    // Only a first-time knock (or explicit Accept over USB)
                    // may adopt a token from PAIR_ACCEPTED.
                    val pairToken = payload.optString("pairToken", "")
                    val macName = payload.optString("macName", "Mac")
                    val macUid = payload.optString("accountUid", "")
                    val myUid = CloudSessionSync.get(this).currentUserUid() ?: ""
                    if (myUid.isNotEmpty() && macUid.isNotEmpty() && macUid != myUid) {
                        Log.w(TAG, "Ignoring PAIR_ACCEPTED from mismatched accountUid")
                        userRequestedDisconnect = true
                        closeSocket(overrideStatus = StatusCatalog.S.HELLO_ACCOUNT_MISMATCH)
                        return
                    }
                    if (SessionAuthentication.canAcceptPairApproval(sessionToken, pairToken, activeTransport == "USB")) {
                        markMacAuthenticated(macName, pairToken)
                        sendRawFrame(WireProtocol.packJson(
                            type = "PAIR_ACCEPTED_ACK",
                            payloadMap = mapOf("ok" to "true")
                        ))
                    } else {
                        Log.w(TAG, "Ignoring unexpected PAIR_ACCEPTED")
                    }
                }
                "NOTIFICATION_REPLY" -> {
                    val id = payload.optString("id")
                    val replyText = payload.optString("replyText")
                    val ok = LinkNotificationService.performInlineReply(this, id, replyText)
                    // T20 (Mac fixlist): the Mac shows "Reply handed to your
                    // phone…" until this ack flips its row to "Reply sent".
                    LinkConnectionService.instance?.sendRawFrame(WireProtocol.packJson(
                        type = "NOTIFICATION_REPLY_ACK",
                        payloadMap = mapOf("id" to id, "ok" to ok.toString())
                    ))
                }
                "NOTIFICATION_REMOVED" -> {
                    val id = payload.optString("id")
                    LinkNotificationService.dismissNotification(id)
                }
                "MUTED_APPS_SYNC" -> {
                    val raw = payload.optString("packages")
                    LinkNotificationService.mutedPackages = raw.split(",")
                        .map { it.trim() }
                        .filter { it.isNotEmpty() }
                        .toSet()
                }
                "SMS_THREADS_REQ" -> {
                    if (BuildConfig.ENABLE_RESTRICTED_SMS_CALL_LOG) {
                        serviceScope.launch {
                            SmsContactsCallBridge.syncSmsAndContactsToMac(this@LinkConnectionService)
                        }
                    }
                }
                "SMS_SEND" -> {
                    if (BuildConfig.ENABLE_RESTRICTED_SMS_CALL_LOG) {
                        val addr = payload.optString("address")
                        val body = payload.optString("body")
                        val msgId = payload.optString("msgId")
                        SmsContactsCallBridge.sendSms(this, addr, body, msgId)
                    }
                }
                "CALL_ACTION" -> {
                    val action = payload.optString("action")
                    val number = payload.optString("number")
                    val smsReply = payload.optString("smsReply")
                    SmsContactsCallBridge.handleCallAction(this, action, number, smsReply)
                }
                "CLIPBOARD_SYNC_STATE" -> {
                    ClipboardManagerBridge.syncEnabled = payload.optString("enabled", "true") == "true"
                }
                "CLIPBOARD_SYNC" -> {
                    val content = payload.optString("content")
                    val isUrl = payload.optString("isUrl") == "true" || ClipboardHistoryStore.isValidWebUrl(content)
                    val kind = payload.optString("kind", if (isUrl) "url" else "text")
                    val imageBase64 = payload.optString("imageBase64").takeIf { it.isNotEmpty() }
                    val fileName = payload.optString("fileName").takeIf { it.isNotEmpty() }
                    if (kind == "image" && imageBase64 != null) {
                        ClipboardHistoryStore.record(
                            context = this,
                            content = fileName ?: content.ifBlank { "Image from Mac" },
                            isUrl = false,
                            source = "Mac",
                            kind = "image",
                            imageBase64 = imageBase64
                        )
                    } else if (content.isNotBlank()) {
                        ClipboardHistoryStore.record(
                            context = this,
                            content = content,
                            isUrl = isUrl,
                            source = "Mac",
                            kind = kind
                        )
                        ClipboardManagerBridge.applyFromMac(this, content)
                    }
                }
                "URL_HANDOFF" -> {
                    val url = payload.optString("url").trim()
                    if (ClipboardHistoryStore.isValidWebUrl(url)) {
                        try {
                            val browserIntent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(browserIntent)
                        } catch (e: Exception) {
                            Log.w(TAG, "Background URL open failed — posting notification fallback: ${e.message}")
                            postUrlFallbackNotification(url)
                        }
                    } else {
                        Log.w(TAG, "Rejected unsafe or invalid URL_HANDOFF scheme")
                    }
                }
                "FILE_LIST_REQ" -> {
                    val path = payload.optString("path", "/sdcard/Download")
                    val includeHidden = payload.optString("includeHidden") == "true"
                    serviceScope.launch {
                        FilePhotosBridge.sendDirectoryListing(path, includeHidden)
                    }
                }
                "OPEN_STORAGE_SETTINGS" -> {
                    if (BuildConfig.ENABLE_ALL_FILES && !FilePhotosBridge.openAllFilesAccessSettings(this)) {
                        postStorageSettingsFallbackNotification()
                    }
                }
                "PHOTOS_LIST_REQ" -> {
                    val offset = payload.optString("offset", "0").toIntOrNull() ?: 0
                    val limit = payload.optString("limit", "40").toIntOrNull() ?: 40
                    val mediaFilter = payload.optString("mediaFilter", "all").lowercase().trim()
                    serviceScope.launch {
                        FilePhotosBridge.sendPhotosList(this@LinkConnectionService, offset, limit, mediaFilter)
                    }
                }
                "FILE_MKDIR" -> {
                    val parentPath = payload.optString("parentPath")
                    val name = payload.optString("name")
                    serviceScope.launch {
                        val (ok, msg) = FilePhotosBridge.createFolder(parentPath, name)
                        if (!ok) statusMessage = msg
                    }
                }
                "FILE_RENAME" -> {
                    val path = payload.optString("path")
                    val newName = payload.optString("newName")
                    serviceScope.launch {
                        val (ok, msg) = FilePhotosBridge.renameEntry(path, newName)
                        if (!ok) statusMessage = msg
                    }
                }
                "FILE_DELETE" -> {
                    val path = payload.optString("path")
                    serviceScope.launch {
                        val (ok, msg) = FilePhotosBridge.deleteEntry(path)
                        if (!ok) statusMessage = msg
                    }
                }
                "FILE_PULL_REQ" -> {
                    val path = payload.optString("path")
                    val fileName = payload.optString("fileName")
                    val contentUri = payload.optString("contentUri")
                    val reveal = payload.optString("revealInFinder", "true")
                    // Stream on a worker coroutine — streaming inline would block
                    // the readLoop, and simultaneous bidirectional transfers could
                    // deadlock on full TCP receive windows.
                    serviceScope.launch {
                        FilePhotosBridge.streamMediaItemToMac(
                            this@LinkConnectionService, contentUri, path, fileName, reveal
                        )
                    }
                }
                "FILE_TRANSFER_START" -> {
                    val tid = payload.optString("transferId")
                    val fileName = payload.optString("fileName")
                    val expectedBytes = payload.optString("totalBytes").toLongOrNull() ?: -1L
                    val destFolder = payload.optString("destFolder", "/sdcard/Download/LinkToMac")
                    try {
                        val safeDest = if (FilePhotosBridge.isAllowedPath(destFolder)) {
                            destFolder
                        } else {
                            "/sdcard/Download/LinkToMac"
                        }
                        val dir = File(safeDest)
                        if (!dir.exists() && !dir.mkdirs()) {
                            throw java.io.FileNotFoundException(safeDest)
                        }
                        val outFile = FilePhotosBridge.resolveUniqueFile(dir, fileName)
                        val fos = FileOutputStream(outFile)
                        // A duplicate START for the same transferId must not
                        // leak the already-open stream.
                        synchronized(incomingFiles) {
                            incomingFiles.remove(tid)?.let { previous ->
                                try { previous.output.close() } catch (_: Exception) {}
                                previous.file.delete()
                            }
                            if (incomingFiles.size >= 16) {
                                try { fos.close() } catch (_: Exception) {}
                                outFile.delete()
                                throw IllegalStateException("Too many concurrent transfers")
                            }
                            incomingFiles[tid] = IncomingFileState(outFile, fos, expectedBytes)
                        }
                    } catch (e: Exception) {
                        Log.w(TAG, "Cannot open incoming transfer '$fileName': ${e.message}")
                        statusMessage = StatusCatalog.S.SAVE_FAILED
                        sendRawFrame(
                            WireProtocol.packJson(
                                type = "FILE_TRANSFER_FAILED",
                                payloadMap = mapOf(
                                    "transferId" to tid,
                                    "fileName" to fileName,
                                    "reason" to (e.message ?: "Save failed")
                                )
                            )
                        )
                    }
                }
                "FILE_TRANSFER_END" -> {
                    val tid = payload.optString("transferId")
                    val state = synchronized(incomingFiles) { incomingFiles.remove(tid) }
                    state?.let { entry ->
                        try {
                            entry.output.flush()
                            entry.output.close()
                            val ok = entry.expectedBytes < 0 || entry.receivedBytes == entry.expectedBytes
                            if (ok) {
                                FilePhotosBridge.scanMediaFile(this, entry.file)
                            } else {
                                entry.file.delete()
                                statusMessage = StatusCatalog.S.TRANSFER_FAILED
                                sendRawFrame(
                                    WireProtocol.packJson(
                                        type = "FILE_TRANSFER_FAILED",
                                        payloadMap = mapOf(
                                            "transferId" to tid,
                                            "fileName" to entry.file.name,
                                            "reason" to "Incomplete transfer (${entry.receivedBytes}/${entry.expectedBytes})"
                                        )
                                    )
                                )
                            }
                        } catch (e: Exception) {
                            Log.w(TAG, "Closing incoming transfer failed: ${e.message}")
                            entry.file.delete()
                            sendRawFrame(
                                WireProtocol.packJson(
                                    type = "FILE_TRANSFER_FAILED",
                                    payloadMap = mapOf(
                                        "transferId" to tid,
                                        "fileName" to entry.file.name,
                                        "reason" to (e.message ?: "Close failed")
                                    )
                                )
                            )
                        }
                    }
                }
                "STATUS_ACK" -> {
                    // The Mac acknowledges our heartbeat — inbound proof the
                    // link is alive. Arm the read deadline once: from now on,
                    // total inbound silence means the Mac vanished and the
                    // session must be torn down instead of hanging forever.
                    // (Older Mac builds never send this — then no deadline is
                    // armed and detection falls back to write failures and
                    // the network watcher.)
                    val s = socket
                    if (s != null && s.soTimeout == 0) {
                        try {
                            s.soTimeout = READ_DEADLINE_MS
                            Log.i(TAG, "Read deadline armed (${READ_DEADLINE_MS}ms) after first STATUS_ACK")
                        } catch (e: Exception) {
                            Log.w(TAG, "Could not arm read deadline: ${e.message}")
                        }
                    }
                }
                "MEDIA_ACTION" -> {
                    val action = payload.optString("action")
                    val positionMs = payload.optString("positionMs").toLongOrNull()
                    handleMediaAction(action, positionMs)
                }
                "STREAM_CONTROL" -> {
                    ScreenCameraStreamer.handleStreamControl(this, payload)
                }
                "APP_LIST_REQ" -> {
                    serviceScope.launch {
                        AppControlBridge.sendInstalledApps(this@LinkConnectionService)
                    }
                }
                "APP_LAUNCH" -> {
                    val pkg = payload.optString("packageName")
                    val (ok, msg) = AppControlBridge.launchApp(this, pkg)
                    if (!ok) statusMessage = msg
                }
                else -> {
                    Log.i(TAG, "Ignoring unknown envelope type '$type'")
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Handler for '$type' failed — connection kept alive: ${e.message}")
        }
    }

    private fun handleIncomingFileChunk(payload: ByteArray) {
        if (payload.size <= 36) return
        val tid = String(payload, 0, 36, Charsets.UTF_8).trim()
        val chunkLen = payload.size - 36
        try {
            synchronized(incomingFiles) {
                val entry = incomingFiles[tid] ?: return
                entry.output.write(payload, 36, chunkLen)
                entry.receivedBytes += chunkLen.toLong()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Chunk write failed for $tid — aborting transfer: ${e.message}")
            synchronized(incomingFiles) { incomingFiles.remove(tid) }?.let { failed ->
                try { failed.output.close() } catch (_: Exception) {}
                failed.file.delete()
                sendRawFrame(
                    WireProtocol.packJson(
                        type = "FILE_TRANSFER_FAILED",
                        payloadMap = mapOf(
                            "transferId" to tid,
                            "fileName" to failed.file.name,
                            "reason" to (e.message ?: "Write failed")
                        )
                    )
                )
            }
            statusMessage = StatusCatalog.S.TRANSFER_FAILED
        }
    }

    private fun handleMediaAction(action: String, positionMs: Long? = null) {
        val audioManager = getSystemService(AUDIO_SERVICE) as AudioManager
        when (action) {
            "PLAY", "PAUSE", "PLAY_PAUSE" -> if (!LinkNotificationService.dispatchTransportAction(action)) {
                dispatchMediaKey(android.view.KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            }
            "NEXT"       -> if (!LinkNotificationService.dispatchTransportAction(action)) {
                dispatchMediaKey(android.view.KeyEvent.KEYCODE_MEDIA_NEXT)
            }
            "PREV"       -> if (!LinkNotificationService.dispatchTransportAction(action)) {
                dispatchMediaKey(android.view.KeyEvent.KEYCODE_MEDIA_PREVIOUS)
            }
            "SEEK"       -> positionMs?.let { LinkNotificationService.seekTo(it) }
            "VOL_UP"     -> audioManager.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_RAISE, AudioManager.FLAG_SHOW_UI)
            "VOL_DOWN"   -> audioManager.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_LOWER, AudioManager.FLAG_SHOW_UI)
            "RING_PHONE" -> {
                val current = activeRingtone
                if (current != null && current.isPlaying) {
                    current.stop()
                    activeRingtone = null
                } else {
                    val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                        ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                    val ringtone = RingtoneManager.getRingtone(applicationContext, uri)
                    activeRingtone = ringtone
                    ringtone?.play()
                }
            }
            "STOP_RING", "STOP_RINGING" -> {
                activeRingtone?.stop()
                activeRingtone = null
            }
            else -> Log.i(TAG, "Ignoring unknown media action '$action'")
        }
    }

    private fun dispatchMediaKey(keyCode: Int) {
        val audioManager = getSystemService(AUDIO_SERVICE) as AudioManager
        audioManager.dispatchMediaKeyEvent(android.view.KeyEvent(android.view.KeyEvent.ACTION_DOWN, keyCode))
        audioManager.dispatchMediaKeyEvent(android.view.KeyEvent(android.view.KeyEvent.ACTION_UP, keyCode))
    }

    // MARK: - mDNS Automatic Discovery (_linktomac._tcp)
    private fun startMdnsDiscovery() {
        try {
            nsdManager = getSystemService(NSD_SERVICE) as NsdManager
            val listener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(regType: String) {}
                override fun onServiceFound(service: NsdServiceInfo) {
                    if (!service.serviceType.contains("_linktomac._tcp")) return
                    // One resolve at a time: concurrent resolveService() calls
                    // fail with FAILURE_ALREADY_ACTIVE (dual-band routers emit
                    // the service on both radios). Later finds queue; the
                    // newest is resolved when the current one finishes.
                    synchronized(resolveLock) {
                        if (resolveInFlight) {
                            pendingResolve = service
                            return
                        }
                        resolveInFlight = true
                    }
                    resolveMacService(service)
                }
                override fun onServiceLost(service: NsdServiceInfo) {
                    synchronized(discoveredMacs) { discoveredMacs.remove(service.serviceName) }
                }
                override fun onDiscoveryStopped(serviceType: String) {}
                override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                    Log.w(TAG, "mDNS discovery start failed: $errorCode")
                }
                override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            }
            discoveryListener = listener
            nsdManager?.discoverServices("_linktomac._tcp.", NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (e: Exception) {
            Log.w(TAG, "NsdManager unavailable — mDNS discovery disabled: ${e.message}")
        }
    }

    /** Runs exactly one NSD resolve (see onServiceFound's serialization). */
    private fun resolveMacService(service: NsdServiceInfo) {
        val manager = nsdManager ?: run {
            finishResolve()
            return
        }
        try {
            manager.resolveService(service, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                    Log.w(TAG, "mDNS resolve failed (${serviceInfo.serviceName}): $errorCode")
                    finishResolve()
                }
                override fun onServiceResolved(resolved: NsdServiceInfo) {
                    val host = resolved.host?.hostAddress
                    if (host == null) {
                        finishResolve()
                        return
                    }
                    val name = service.serviceName
                    discoveredMacHost = host
                    discoveredMacPort = resolved.port
                    discoveredMacName = name
                    synchronized(discoveredMacs) {
                        discoveredMacs[name] = Pair(host, resolved.port)
                    }
                    if (!isConnectedState && !isConnecting && !userRequestedDisconnect &&
                        CloudSessionSync.get(this@LinkConnectionService).isSignedIn()
                    ) {
                        val prefs = getSharedPreferences("linktomac", MODE_PRIVATE)
                        val token = prefs.getString("lastToken", "") ?: ""
                        val savedMode = prefs.getString("lastMode", "") ?: ""
                        val savedMacName = prefs.getString("lastMacName", "") ?: ""
                        if (savedMode != "remote" &&
                            token.isNotEmpty() &&
                            savedMacName.isNotBlank() &&
                            !savedMacName.equals("Mac", ignoreCase = true) &&
                            name.equals(savedMacName, ignoreCase = true)
                        ) {
                            connectToMac(host, resolved.port, token)
                        } else if (savedMode != "remote" &&
                            token.isNotEmpty() &&
                            savedMacName.isNotBlank() &&
                            !savedMacName.equals("Mac", ignoreCase = true) &&
                            name.equals("LinkToMac-$savedMacName", ignoreCase = true)
                        ) {
                            connectToMac(host, resolved.port, token)
                        }
                    }
                    finishResolve()
                }
            })
        } catch (e: Exception) {
            Log.w(TAG, "mDNS resolveService threw: ${e.message}")
            finishResolve()
        }
    }

    /** Resolve finished: resume the queued service, or release the slot. */
    private fun finishResolve() {
        val next: NsdServiceInfo?
        synchronized(resolveLock) {
            next = pendingResolve
            pendingResolve = null
        }
        if (next != null) {
            resolveMacService(next)
        } else {
            synchronized(resolveLock) { resolveInFlight = false }
        }
    }

    /**
     * Best current endpoint for the PAIRED Mac: resolves by remembered Mac
     * name first (survives DHCP IP changes), then falls back to any other
     * discovered LinkToMac. Null when nothing has been discovered yet.
     */
    fun resolvePairedMacEndpoint(): Pair<String, Int>? {
        val savedName = getSharedPreferences("linktomac", MODE_PRIVATE).getString("lastMacName", "") ?: ""
        if (savedName.isBlank()) return null
        synchronized(discoveredMacs) {
            discoveredMacs.forEach { (serviceName, endpoint) ->
                if (serviceName.contains(savedName, ignoreCase = true)) return endpoint
            }
        }
        return null
    }

    // MARK: - Network watcher (immediate reconnect on Wi-Fi <-> cellular changes)
    // A transport transition used to wait out the full backoff before the next
    // dial; now every newly available network triggers an immediate reconnect
    // attempt (mDNS/relay targets are re-planned with the correct transport),
    // and while connected the fresh network triggers a heartbeat probe whose
    // write failure tears a zombie socket down right away.
    private fun registerNetworkWatcher() {
        try {
            val cm = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
            connectivityManager = cm
            val request = NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    Log.i(TAG, "Network available ($network) — reconnect check")
                    kickImmediateReconnect()
                }
            }
            cm.registerNetworkCallback(request, cb)
            networkCallback = cb
        } catch (e: Exception) {
            Log.w(TAG, "NetworkCallback registration failed: ${e.message}")
        }
    }

    private fun unregisterNetworkWatcher() {
        try {
            networkCallback?.let { connectivityManager?.unregisterNetworkCallback(it) }
        } catch (e: Exception) {
            Log.w(TAG, "NetworkCallback unregister failed: ${e.message}")
        }
        networkCallback = null
        connectivityManager = null
    }

    /**
     * Called on any network availability change. Connected: probe the socket
     * with a heartbeat (a dead write triggers teardown + reconnect on the new
     * network). Disconnected: skip the remaining backoff and re-dial now.
     */
    private fun kickImmediateReconnect() {
        if (userRequestedDisconnect || !CloudSessionSync.get(this).isSignedIn()) return
        if (isConnectedState) {
            sendRawFrame(
                WireProtocol.packJson(
                    type = "STATUS_UPDATE",
                    payloadMap = statusPayload(activeTransport)
                )
            )
            return
        }
        // Don't interrupt an in-flight USB dial when a Wi-Fi network callback fires at startup.
        if (isConnecting && activeTransport == "USB") return
        reconnectJob?.cancel()
        scheduleReconnect(initialDelayMs = 0L)
    }

    // MARK: - Zero-tap USB auto-connect
    // The Mac (which polls adb) keeps `adb reverse tcp:54921` alive — so
    // loopback:54921 is reachable exactly when a paired Mac is on the other
    // end of the cable. Probing it while disconnected turns "plug in the
    // cable" into the whole connect flow. No UsbManager gate: the phone is a
    // USB *peripheral* when cabled to a computer, so its host-mode device
    // list is empty precisely in this scenario; the probe itself is the gate
    // (refused instantly when no bridge is present).
    private fun startUsbAutoConnectMonitor() {
        if (usbAutoConnectJob?.isActive == true) return
        usbAutoConnectJob = serviceScope.launch {
            // Persistent monitor: dials loopback:54921 directly and promotes
            // the live socket into establishSession so no sacrificial probe
            // socket is opened and slammed shut against the Mac listener.
            while (isActive && !userRequestedDisconnect) {
                val signedIn = CloudSessionSync.get(this@LinkConnectionService).isSignedIn()
                val hasSavedToken = !(getSharedPreferences("linktomac", MODE_PRIVATE)
                    .getString("lastToken", "").isNullOrBlank())
                if (signedIn && hasSavedToken && !isConnectedState && !isConnecting &&
                    SystemClock.elapsedRealtime() >= usbRetryNotBeforeMs
                ) {
                    val usbSocket = try {
                        Socket().apply {
                            tcpNoDelay = true
                            keepAlive = true
                            connect(InetSocketAddress("127.0.0.1", ReconnectPlanner.DEFAULT_PORT), 600)
                        }
                    } catch (_: Exception) {
                        null
                    }
                    if (usbSocket != null) {
                        if (!isConnectedState && !isConnecting && !userRequestedDisconnect) {
                            val token = getSharedPreferences("linktomac", MODE_PRIVATE)
                                .getString("lastToken", "") ?: ""
                            statusMessage = StatusCatalog.S.CABLE_DETECTED
                            reconnectJob?.cancel()
                            try {
                                establishSession("127.0.0.1", ReconnectPlanner.DEFAULT_PORT, token, "USB", existingSocket = usbSocket)
                            } catch (e: Exception) {
                                isConnecting = false
                                isConnectedState = false
                                try { usbSocket.close() } catch (_: Exception) {}
                                Log.w(TAG, "USB session failed: ${e.message}")
                            }
                            if (!isConnectedState && !userRequestedDisconnect) {
                                scheduleReconnectAfterDrain()
                            }
                        } else {
                            try { usbSocket.close() } catch (_: Exception) {}
                        }
                    }
                }
                delay(2000)
            }
        }
    }

    /** Fast TCP reachability probe of the adb-reverse loopback bridge. */
    private fun probeLoopback(): Boolean {
        val probe = Socket()
        return try {
            probe.connect(
                InetSocketAddress("127.0.0.1", ReconnectPlanner.DEFAULT_PORT), 600
            )
            true
        } catch (_: Exception) {
            false
        } finally {
            try { probe.close() } catch (_: Exception) {}
        }
    }

    private fun closeSocketInternal() {
        isConnectedState = false
        isMacAuthenticated = false
        val oldOut: OutputStream?
        val oldSock: Socket?
        synchronized(writeLock) {
            oldOut = outputStream
            oldSock = socket
            outputStream = null
            socket = null
        }
        try { oldOut?.close() } catch (_: Exception) {}
        try { oldSock?.close() } catch (_: Exception) {}
        // Abandon any half-received incoming transfers — their handles would
        // otherwise leak and their partial files would never be closed.
        synchronized(incomingFiles) {
            incomingFiles.values.forEach { entry ->
                try { entry.output.close() } catch (_: Exception) {}
                entry.file.delete()
            }
            incomingFiles.clear()
        }
    }

    private fun closeSocket(expectedGeneration: Long? = null, overrideStatus: String? = null) {
        // A late failure from an old writer/readLoop must not close a newer
        // healthy socket that happens to use the same service instance.
        if (expectedGeneration != null && expectedGeneration != connectionGeneration.get()) return
        connectionGeneration.incrementAndGet()
        closeSocketInternal()
        // A user tap on Disconnect must never be told "reconnecting
        // automatically" — the engine honours that request and stays off.
        statusMessage = overrideStatus ?: if (userRequestedDisconnect) {
            StatusCatalog.S.DISCONNECTED
        } else {
            StatusCatalog.S.CONNECTION_LOST
        }
        if (!userRequestedDisconnect) {
            scheduleReconnect()
        }
    }

    /**
     * Reconnect engine: one long-lived job that re-plans a target each tick
     * (via [ReconnectPlanner.selectTarget]), dials it, and — once the session
     * ends — keeps looping with exponential backoff (1.5x, capped). Stops the
     * moment the user explicitly disconnects or another path connects.
     */
    private fun scheduleReconnect(initialDelayMs: Long = ReconnectPlanner.INITIAL_BACKOFF_MS) {
        if (reconnectJob?.isActive == true || userRequestedDisconnect || !CloudSessionSync.get(this).isSignedIn()) return
        reconnectJob = serviceScope.launch {
            // An immediate kick (network change) starts with zero wait but must
            // still enter the exponential ladder after its first failed dial —
            // otherwise a zero initial delay would hammer the dial forever.
            var delayMs = if (initialDelayMs <= 0) 0L
                          else initialDelayMs.coerceAtMost(ReconnectPlanner.MAX_BACKOFF_MS)
            while (isActive && !userRequestedDisconnect) {
                if (delayMs > 0) delay(delayMs)
                if (isConnectedState || isConnecting || userRequestedDisconnect) return@launch

                val prefs = getSharedPreferences("linktomac", MODE_PRIVATE)
                val savedHost = prefs.getString("lastHost", null)
                val usbCooldownActive = SystemClock.elapsedRealtime() < usbRetryNotBeforeMs
                if (ReconnectPlanner.isLoopback(savedHost ?: "") && usbCooldownActive) {
                    delay(ReconnectPlanner.REPLAN_DELAY_MS)
                    continue
                }
                val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
                    savedMode = prefs.getString("lastMode", "") ?: "",
                    savedHost = savedHost,
                    savedWifiHost = prefs.getString("lastWifiHost", null),
                    savedPort = prefs.getInt("lastPort", ReconnectPlanner.DEFAULT_PORT),
                    mdnsResolved = resolvePairedMacEndpoint(),
                    usbBridgeLive = if (usbCooldownActive) false else probeLoopback()
                ))

                if (target == null || (target.transport == "USB" && usbCooldownActive)) {
                    // Nothing dialable (e.g. USB-only history, no cable). The USB
                    // monitor keeps probing the cable; re-plan shortly.
                    delay(ReconnectPlanner.REPLAN_DELAY_MS)
                    continue
                }
                // Re-check after blocking probeLoopback() so a QR scan or Disconnect isn't clobbered.
                if (!isActive || isConnectedState || isConnecting || userRequestedDisconnect) return@launch

                statusMessage = StatusCatalog.S.RECONNECTING
                Log.i(TAG, "Reconnect attempt -> ${target.host}:${target.port} (${target.transport})")
                try {
                    establishSession(target.host, target.port, prefs.getString("lastToken", "") ?: "", target.transport)
                } catch (e: Exception) {
                    statusMessage = StatusCatalog.S.WAITING_MAC
                    Log.w(TAG, "Reconnect to ${target.host}:${target.port} failed: ${e.message}")
                }
                if (isConnectedState || isConnecting || userRequestedDisconnect) return@launch
                delayMs = if (delayMs <= 0) ReconnectPlanner.INITIAL_BACKOFF_MS
                          else ReconnectPlanner.nextBackoffMs(delayMs)
            }
        }
    }

    private fun buildForegroundNotification(text: String): Notification {
        val channelId = "linktomac_channel"
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        nm.getNotificationChannel(channelId)
            ?: NotificationChannel(channelId, StatusCatalog.S.NOTIF_CHANNEL_NAME, NotificationManager.IMPORTANCE_LOW).also {
                nm.createNotificationChannel(it)
            }
        return Notification.Builder(this, channelId)
            .setContentTitle(StatusCatalog.S.NOTIF_TITLE)
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setOngoing(true)
            .build()
    }

    private fun startForegroundNotification(text: String): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(
                    FGS_NOTIFICATION_ID,
                    buildForegroundNotification(text),
                    android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
                )
            } else {
                startForeground(FGS_NOTIFICATION_ID, buildForegroundNotification(text))
            }
            true
        } catch (e: Exception) {
            Log.w(TAG, "startForeground failed: ${e.message}")
            false
        }
    }

    private fun updateNotification(text: String) {
        try {
            val nm = getSystemService(NOTIFICATION_SERVICE) as? NotificationManager ?: return
            nm.notify(FGS_NOTIFICATION_ID, buildForegroundNotification(text))
        } catch (_: Exception) {}
    }

    /**
     * Android 14 requires the mediaProjection FGS type to be ACTIVE before
     * MediaProjectionManager.getMediaProjection() may be called. Called from
     * MainActivity right after the user grants screen-capture consent.
     */
    fun beginMediaProjectionForeground(): Boolean {
        if (Build.VERSION.SDK_INT >= 34) {
            return try {
                startForeground(
                    FGS_NOTIFICATION_ID,
                    buildForegroundNotification(statusMessage.ifBlank { StatusCatalog.S.NOTIF_ACTIVE }),
                    android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE or
                        android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
                )
                true
            } catch (e: Exception) {
                Log.w(TAG, "FGS mediaProjection upgrade failed: ${e.message}")
                false
            }
        }
        return true
    }

    fun downgradeForegroundTypes() {
        if (Build.VERSION.SDK_INT >= 34) {
            try {
                startForeground(
                    FGS_NOTIFICATION_ID,
                    buildForegroundNotification(statusMessage.ifBlank { StatusCatalog.S.NOTIF_READY }),
                    android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
                )
            } catch (_: Exception) {}
        }
    }

    /**
     * Android 14 also requires camera/microphone FGS types while streaming
     * those devices. Best effort: on failure the stream continues and the
     * platform may silence background camera/mic access (logged, never fatal).
     */
    fun upgradeForegroundTypes(camera: Boolean, microphone: Boolean) {
        if (Build.VERSION.SDK_INT >= 34 && (camera || microphone)) {
            try {
                var types = android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
                if (camera) types = types or android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
                if (microphone) types = types or android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                startForeground(FGS_NOTIFICATION_ID, buildForegroundNotification(statusMessage.ifBlank { StatusCatalog.S.NOTIF_STREAMING }), types)
            } catch (e: Exception) {
                Log.w(TAG, "FGS camera/mic upgrade failed: ${e.message}")
            }
        }
    }

    // Holds a partial WakeLock + low-latency WifiLock for the lifetime of the
    // service (deliberately broader than the connected lifetime per the GA
    // audit: the reconnect engine, mDNS discovery and USB probing must keep
    // running through Doze with the screen off) so streaming and heartbeats
    // survive Doze mode without the CPU or Wi-Fi radio being throttled.
    private fun acquireKeepAwakeLocks() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
            wakeLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "linktomac:connection")?.also {
                it.setReferenceCounted(false)
                it.acquire()
            }
        } catch (e: Exception) {
            Log.w(TAG, "WakeLock acquire failed: ${e.message}")
        }
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            wifiLock = wm?.createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "linktomac:connection")?.also {
                it.setReferenceCounted(false)
                it.acquire()
            }
        } catch (e: Exception) {
            Log.w(TAG, "WifiLock acquire failed: ${e.message}")
        }
    }

    private fun releaseKeepAwakeLocks() {
        try { wakeLock?.takeIf { it.isHeld }?.release() } catch (_: Exception) {}
        wakeLock = null
        try { wifiLock?.takeIf { it.isHeld }?.release() } catch (_: Exception) {}
        wifiLock = null
    }

    private fun registerCallStateReceiver(context: Context) {
        if (callStateReceiver != null) return
        val filter = IntentFilter(TelephonyManager.ACTION_PHONE_STATE_CHANGED)
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                val stateStr = intent?.getStringExtra(TelephonyManager.EXTRA_STATE) ?: return
                val rawNumber = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER).orEmpty().trim()
                val incomingNumber = rawNumber.ifEmpty { "Cellular Call" }
                val resolverContext = ctx ?: context
                val resolvedName = if (rawNumber.isNotEmpty()) {
                    SmsContactsCallBridge.resolveCallerName(resolverContext, rawNumber)
                } else {
                    incomingNumber
                }
                val mappedState = when (stateStr) {
                    TelephonyManager.EXTRA_STATE_RINGING -> "RINGING"
                    TelephonyManager.EXTRA_STATE_OFFHOOK -> "OFFHOOK"
                    else -> "IDLE"
                }
                val frame = WireProtocol.packJson(
                    type = "CALL_STATE",
                    payloadMap = mapOf(
                        "state" to mappedState,
                        "number" to incomingNumber,
                        "contactName" to resolvedName,
                        "isMuted" to SmsContactsCallBridge.isMicrophoneMuted(resolverContext).toString()
                    )
                )
                LinkConnectionService.instance?.sendRawFrame(frame)
            }
        }
        callStateReceiver = receiver
        androidx.core.content.ContextCompat.registerReceiver(
            context,
            receiver,
            filter,
            androidx.core.content.ContextCompat.RECEIVER_EXPORTED
        )
    }

    override fun onDestroy() {
        super.onDestroy()
        instance = null
        ScreenCameraStreamer.stopAllStreams(releaseProjection = true)
        activeRingtone?.stop()
        activeRingtone = null
        reconnectJob?.cancel()
        usbAutoConnectJob?.cancel()
        connectionGeneration.incrementAndGet()
        writeExecutor.shutdownNow()
        serviceScope.cancel()
        closeSocketInternal()
        releaseKeepAwakeLocks()
        discoveryListener?.let { listener ->
            try {
                nsdManager?.stopServiceDiscovery(listener)
            } catch (e: Exception) {
                Log.w(TAG, "stopServiceDiscovery failed: ${e.message}")
            }
        }
        discoveryListener = null
        nsdManager = null
        synchronized(resolveLock) {
            pendingResolve = null
            resolveInFlight = false
        }
        unregisterNetworkWatcher()
        ClipboardManagerBridge.release(this)
        SmsLiveObserver.stop(this)
        callStateReceiver?.let { try { unregisterReceiver(it) } catch (_: Exception) {} }
        callStateReceiver = null
    }

    private fun postStorageSettingsFallbackNotification() {
        try {
            val channelId = "linktomac_channel"
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Intent(
                    android.provider.Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:$packageName")
                ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
            } else {
                Intent(
                    android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:$packageName")
                ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
            }
            val pi = PendingIntent.getActivity(
                this,
                7704,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val notif = Notification.Builder(this, channelId)
                .setContentTitle("Allow All files access")
                .setContentText("Tap to let your Mac browse Quick Share, Downloads, and documents")
                .setSmallIcon(android.R.drawable.ic_menu_save)
                .setContentIntent(pi)
                .setAutoCancel(true)
                .build()
            nm.notify(7704, notif)
        } catch (e: Exception) {
            Log.w(TAG, "Storage settings fallback notification failed: ${e.message}")
        }
    }

    private fun postUrlFallbackNotification(url: String) {
        try {
            val channelId = "linktomac_channel"
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            val viewIntent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            val pi = PendingIntent.getActivity(
                this,
                url.hashCode(),
                viewIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val notif = Notification.Builder(this, channelId)
                .setContentTitle("Open link from Mac")
                .setContentText(url)
                .setSmallIcon(android.R.drawable.ic_menu_share)
                .setContentIntent(pi)
                .setAutoCancel(true)
                .build()
            nm.notify(url.hashCode(), notif)
        } catch (e: Exception) {
            Log.w(TAG, "URL fallback notification failed: ${e.message}")
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null
}

// MARK: - Clipboard Bridge Helper
object ClipboardManagerBridge {
    @Volatile var syncEnabled: Boolean = true
    @Volatile private var lastClipboardText = ""
    @Volatile private var lastOutgoingAtMs = 0L
    @Volatile private var lastIncomingAtMs = 0L
    @Volatile private var lastA11ySyncMs = 0L
    private const val MAX_CLIPBOARD_BINDER_CHARS = 250_000
    private var clipListener: ClipboardManager.OnPrimaryClipChangedListener? = null
    private var listenerManager: ClipboardManager? = null

    private fun isSensitiveClip(cm: ClipboardManager?): Boolean {
        return try {
            val extras = cm?.primaryClipDescription?.extras ?: return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                extras.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false)
            } else {
                extras.getBoolean("android.content.extra.IS_SENSITIVE", false)
            }
        } catch (_: Exception) {
            false
        }
    }

    fun init(context: Context) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        release(context)
        val listener = ClipboardManager.OnPrimaryClipChangedListener {
            if (!syncEnabled) return@OnPrimaryClipChangedListener
            try {
                if (isSensitiveClip(cm)) return@OnPrimaryClipChangedListener
                val text = cm.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString() ?: return@OnPrimaryClipChangedListener
                if (text.isBlank() || text == lastClipboardText) return@OnPrimaryClipChangedListener
                val now = SystemClock.elapsedRealtime()
                lastClipboardText = text
                lastOutgoingAtMs = now
                Thread {
                    ClipboardHistoryStore.record(
                        context = context.applicationContext,
                        content = text,
                        isUrl = ClipboardHistoryStore.isValidWebUrl(text),
                        source = "Android",
                        kind = if (ClipboardHistoryStore.isValidWebUrl(text)) "url" else "text"
                    )
                }.start()
                sendClipboardToMac(text)
            } catch (e: Exception) {
                Log.w("ClipboardBridge", "Clipboard listener read failed: ${e.message}")
            }
        }
        try {
            cm.addPrimaryClipChangedListener(listener)
            clipListener = listener
            listenerManager = cm
        } catch (e: Exception) {
            Log.w("ClipboardBridge", "Could not register clipboard listener: ${e.message}")
        }
    }

    fun release(context: Context) {
        val listener = clipListener ?: return
        try {
            (listenerManager ?: context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager)
                ?.removePrimaryClipChangedListener(listener)
        } catch (_: Exception) {}
        clipListener = null
        listenerManager = null
    }

    fun sendCurrentClipboardToMac(context: Context, force: Boolean = true) {
        if (!syncEnabled) return
        Handler(Looper.getMainLooper()).post {
            try {
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return@post
                if (isSensitiveClip(cm)) return@post
                val text = cm.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString() ?: return@post
                if (text.isBlank()) return@post
                val now = SystemClock.elapsedRealtime()
                if (!force && text == lastClipboardText) return@post
                if (force && text == lastClipboardText && (now - lastIncomingAtMs < 2500L || now - lastOutgoingAtMs < 1500L)) return@post
                lastClipboardText = text
                lastOutgoingAtMs = now
                Thread {
                    ClipboardHistoryStore.record(
                        context = context.applicationContext,
                        content = text,
                        isUrl = ClipboardHistoryStore.isValidWebUrl(text),
                        source = "Android",
                        kind = if (ClipboardHistoryStore.isValidWebUrl(text)) "url" else "text"
                    )
                }.start()
                sendClipboardToMac(text)
            } catch (e: Exception) {
                Log.w("ClipboardBridge", "Clipboard read failed: ${e.message}")
            }
        }
    }

    fun syncFromAccessibilityService(context: Context) {
        if (!syncEnabled) return
        val now = SystemClock.elapsedRealtime()
        if (now - lastA11ySyncMs < 1500L) return
        lastA11ySyncMs = now
        sendCurrentClipboardToMac(context, force = false)
    }

    fun sendClipboardToMac(text: String) {
        if (!syncEnabled || text.isBlank()) return
        val isUrl = ClipboardHistoryStore.isValidWebUrl(text)
        val bytes = WireProtocol.packJson(
            type = "CLIPBOARD_SYNC",
            payloadMap = mapOf(
                "content" to text,
                "isUrl" to isUrl.toString(),
                "kind" to if (isUrl) "url" else "text"
            )
        )
        LinkConnectionService.instance?.sendRawFrame(bytes)
    }

    fun applyFromMac(context: Context, text: String) {
        if (!syncEnabled || text.isBlank()) return
        val safeText = if (text.length > MAX_CLIPBOARD_BINDER_CHARS) text.take(MAX_CLIPBOARD_BINDER_CHARS) else text
        lastClipboardText = safeText
        lastIncomingAtMs = SystemClock.elapsedRealtime()
        Handler(Looper.getMainLooper()).post {
            try {
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return@post
                cm.setPrimaryClip(ClipData.newPlainText("LinkToMac", safeText))
            } catch (e: Exception) {
                Log.w("ClipboardBridge", "setPrimaryClip failed: ${e.message}")
            }
        }
    }
}
