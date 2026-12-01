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

        var instance: LinkConnectionService? = null
        var isConnectedState: Boolean = false
        var statusMessage: String = StatusCatalog.S.DISCONNECTED
        var discoveredMacHost: String = ""
        var discoveredMacPort: Int = 54921
        var discoveredMacName: String = ""
        // Transport of the active session (avoids an async-prefs read race
        // when the Mac's HELLO flips knock status to connected).
        var activeTransport: String = "Wi-Fi"
        // Bonjour serviceName ("LinkToMac-<Mac name>") → (host, port). Lets
        // reconnects resolve the PAIRED Mac by name so a DHCP IP change never
        // breaks a previously working setup.
        val discoveredMacs: MutableMap<String, Pair<String, Int>> = linkedMapOf()
        var connectedMacName: String = ""
    }

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    // One FIFO writer for control/video frames. Per-frame coroutine launches
    // used to reorder HELLO/sync packets and allocate a job for every frame.
    private val writeExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "LinkToMacWriter").apply { isDaemon = true }
    }

    @Volatile private var isMacAuthenticated = false
    @Volatile private var sessionToken = ""

    // Guarded by synchronized(this) for writes; @Volatile so the read loops,
    // heartbeats and senders see the swap immediately.
    @Volatile private var socket: Socket? = null
    @Volatile private var outputStream: OutputStream? = null

    private var nsdManager: NsdManager? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private val incomingFiles = mutableMapOf<String, FileOutputStream>()
    private var reconnectJob: Job? = null
    private var usbAutoConnectJob: Job? = null
    @Volatile private var userRequestedDisconnect: Boolean = false
    private var activeRingtone: Ringtone? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var callStateReceiver: BroadcastReceiver? = null

    // Monotonic id of the current connection attempt. A dying readLoop must
    // only tear down the socket it belongs to — a newer connectToMac may have
    // already replaced it (this race used to kill fresh connections and cause
    // disconnect/reconnect flapping).
    @Volatile private var connectionGeneration: Long = 0

    // NSD resolve serialization: Android's NSD daemon throws
    // FAILURE_ALREADY_ACTIVE when resolveService() is called while another
    // resolve is in flight (dual-band routers emit the same service on both
    // 2.4/5GHz radios), silently dropping the second discovery.
    private var resolveInFlight: Boolean = false
    private var pendingResolve: NsdServiceInfo? = null

    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        acquireKeepAwakeLocks()
        startForegroundNotification(StatusCatalog.S.NOTIF_READY)
        startMdnsDiscovery()
        startUsbAutoConnectMonitor()
        registerNetworkWatcher()
        ClipboardManagerBridge.init(this)
        registerCallStateReceiver(this)
        CloudSessionSync.get(this).initialize()

        // Automatically connect to remembered device on startup
        connectedMacName = getSharedPreferences("linktomac", MODE_PRIVATE).getString("lastMacName", "") ?: ""
        autoConnectRemembered()
    }

    private fun autoConnectRemembered() {
        val prefs = getSharedPreferences("linktomac", MODE_PRIVATE)
        val savedHost = prefs.getString("lastHost", null)
        val savedPort = prefs.getInt("lastPort", ReconnectPlanner.DEFAULT_PORT)
        val savedToken = prefs.getString("lastToken", "") ?: ""
        val savedMode = prefs.getString("lastMode", "") ?: ""
        if (!savedHost.isNullOrBlank()) {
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
            userRequestedDisconnect = true
            reconnectJob?.cancel()
            closeSocket()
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
        reconnectJob?.cancel()
        serviceScope.launch {
            try {
                val transport = ReconnectPlanner.transportFor(host, mode == "remote")
                establishSession(host, port, token, transport)
            } catch (e: Exception) {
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
    private fun establishSession(host: String, port: Int, token: String, transport: String) {
        val gen = ++connectionGeneration
        closeSocketInternal()
        sessionToken = token
        isMacAuthenticated = false
        // Plain language only — the dialed host:port must never reach the user.
        statusMessage = StatusCatalog.S.CONNECTING

        val s = Socket().apply {
            tcpNoDelay = true
            keepAlive = true
            connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MS)
        }
        socket = s
        outputStream = s.getOutputStream()
        isConnectedState = true
        activeTransport = transport

        // First-time knocks wait for the Mac's user to tap Accept —
        // keep the status honest instead of claiming "Connected".
        if (token.isEmpty()) {
            statusMessage = StatusCatalog.S.WAITING_APPROVAL
            startForegroundNotification(StatusCatalog.S.NOTIF_WAITING_APPROVAL)
        } else {
            statusMessage = StatusCatalog.connectedFor(transport)
            startForegroundNotification(StatusCatalog.connectedNotifFor(transport))
        }

        // Save last successful host, transport, and mode. Wi-Fi hosts are
        // ALSO kept separately: a USB session overwrites lastHost with
        // loopback, and reconnect must still be able to fall back to the
        // LAN address when the cable goes away.
        val prefsEditor = getSharedPreferences("linktomac", MODE_PRIVATE).edit()
            .putString("lastHost", host)
            .putInt("lastPort", port)
            .putString("lastToken", token)
            .putString("lastTransport", transport)
            .putString("lastMode", if (transport == StatusCatalog.TRANSPORT_INTERNET) "remote" else "local")
        if (!ReconnectPlanner.isLoopback(host)) {
            prefsEditor.putString("lastWifiHost", host)
        }
        prefsEditor.apply()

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
        connectionGeneration++
        closeSocketInternal()
        statusMessage = StatusCatalog.S.DISCONNECTED
        startForegroundNotification(StatusCatalog.S.NOTIF_DISCONNECTED)
        // A user disconnect must also stop camera/mic streams — otherwise they
        // keep holding the hardware and send frames into the void.
        ScreenCameraStreamer.stopAllStreams()
    }

    // Push the current clipboard and a fresh SMS/contacts snapshot on every
    // successful connection so the Mac is always up to date without manual taps.
    private fun runAutoSync() {
        ClipboardManagerBridge.sendCurrentClipboardToMac(this)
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
        val gen = connectionGeneration
        if (writeExecutor.isShutdown) return
        writeExecutor.execute {
            writeFrameNow(frameBytes, expectedSocket, gen)
        }
    }

    /** Ordered, backpressured writes for large file streams. */
    fun sendRawFrameBlocking(frameBytes: ByteArray) {
        if (!isMacAuthenticated) return
        val expectedSocket = socket ?: return
        writeFrameNow(frameBytes, expectedSocket, connectionGeneration)
    }

    private fun writeFrameNow(frameBytes: ByteArray, expectedSocket: Socket, gen: Long) {
        try {
            synchronized(this@LinkConnectionService) {
                // A queued frame from an old session must never leak into its
                // replacement. Complete frames share one lock, so no interleave.
                if (gen != connectionGeneration || socket !== expectedSocket) return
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
        connectedMacName = macName.ifBlank { "Mac" }
        getSharedPreferences("linktomac", MODE_PRIVATE).edit()
            .putString("lastToken", pairToken)
            .putString("lastMacName", connectedMacName)
            .apply()
        isMacAuthenticated = true
        statusMessage = StatusCatalog.connectedFor(activeTransport)
        startForegroundNotification(StatusCatalog.connectedNotifFor(activeTransport))
        runAutoSync()
    }

    private fun statusPayload(transport: String): Map<String, String> {
        val bm = getSystemService(BATTERY_SERVICE) as BatteryManager
        val battery = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        val charging = bm.isCharging
        val model = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        return mapOf(
            "deviceName" to model,
            "battery" to battery.toString(),
            "charging" to charging.toString(),
            "transport" to transport,
            "mediaTitle" to LinkNotificationService.currentMediaTitle,
            "mediaArtist" to LinkNotificationService.currentMediaArtist,
            "screenWidth" to resources.displayMetrics.widthPixels.toString(),
            "screenHeight" to resources.displayMetrics.heightPixels.toString(),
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
            while (isActive && isConnectedState && gen == connectionGeneration) {
                delay(HEARTBEAT_INTERVAL_MS)
                if (!isConnectedState || gen != connectionGeneration) break
                sendRawFrame(
                    WireProtocol.packJson(type = "STATUS_UPDATE", payloadMap = statusPayload(transport))
                )
            }
        }
    }

    private fun readLoop(input: DataInputStream, gen: Long) {
        try {
            while (isConnectedState && gen == connectionGeneration) {
                val length = input.readInt()
                val type = input.readByte()
                // A corrupted length word desynchronizes the stream permanently
                // (no magic bytes to resync on), so drop the connection.
                if (length <= 0 || length > MAX_FRAME_PAYLOAD_BYTES) {
                    throw IOException("Frame length $length out of bounds (max $MAX_FRAME_PAYLOAD_BYTES)")
                }
                val payload = ByteArray(length)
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
        if (gen == connectionGeneration) {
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

        // HELLO and PAIR_ACCEPTED are the authentication handshake. No other
        // command is actionable until this exact Mac proves its pairing token.
        if (!isMacAuthenticated && type != "HELLO" && type != "PAIR_ACCEPTED") {
            Log.w(TAG, "Ignoring '$type' before Mac authentication")
            return
        }

        try {
            when (type) {
                "HELLO" -> {
                    val macName = payload.optString("deviceName", "Mac")
                    val pairToken = payload.optString("pairToken", "")
                    when (SessionAuthentication.hello(sessionToken, pairToken, activeTransport == "USB")) {
                        SessionAuthentication.HelloDecision.ACCEPT -> markMacAuthenticated(macName, pairToken)
                        SessionAuthentication.HelloDecision.REJECT -> {
                            // Never let a different Mac rotate the saved credential.
                            Log.w(TAG, "Mac pairing token mismatch — closing unauthenticated session")
                            statusMessage = "This Mac doesn't match the saved pairing. Pair it again with its QR code."
                            closeSocket()
                        }
                        SessionAuthentication.HelloDecision.WAIT -> Unit
                    }
                }
                "PAIR_ACCEPTED" -> {
                    // Only a first-time knock may adopt a token from Accept.
                    val pairToken = payload.optString("pairToken", "")
                    val macName = payload.optString("macName", "Mac")
                    if (SessionAuthentication.canAcceptPairApproval(sessionToken, pairToken)) {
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
                "SMS_THREADS_REQ" -> {
                    SmsContactsCallBridge.syncSmsAndContactsToMac(this)
                }
                "SMS_SEND" -> {
                    val addr = payload.optString("address")
                    val body = payload.optString("body")
                    val msgId = payload.optString("msgId")
                    SmsContactsCallBridge.sendSms(this, addr, body, msgId)
                }
                "CALL_ACTION" -> {
                    val action = payload.optString("action")
                    val number = payload.optString("number")
                    val smsReply = payload.optString("smsReply")
                    SmsContactsCallBridge.handleCallAction(this, action, number, smsReply)
                }
                "CLIPBOARD_SYNC" -> {
                    val content = payload.optString("content")
                    ClipboardManagerBridge.applyFromMac(this, content)
                }
                "URL_HANDOFF" -> {
                    val url = payload.optString("url")
                    if (url.isNotEmpty()) {
                        val browserIntent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(browserIntent)
                    }
                }
                "FILE_LIST_REQ" -> {
                    val path = payload.optString("path", "/sdcard/Download")
                    FilePhotosBridge.sendDirectoryListing(path)
                }
                "PHOTOS_LIST_REQ" -> {
                    FilePhotosBridge.sendPhotosList(this)
                }
                "FILE_PULL_REQ" -> {
                    val path = payload.optString("path")
                    val fileName = payload.optString("fileName")
                    val reveal = payload.optString("revealInFinder", "true")
                    // Stream on a worker coroutine — streaming inline would block
                    // the readLoop, and simultaneous bidirectional transfers could
                    // deadlock on full TCP receive windows.
                    serviceScope.launch {
                        FilePhotosBridge.streamFileToMac(path, fileName, reveal)
                    }
                }
                "FILE_TRANSFER_START" -> {
                    val tid = payload.optString("transferId")
                    val fileName = payload.optString("fileName")
                    val destFolder = payload.optString("destFolder", "/sdcard/Download/LinkToMac")
                    try {
                        // Only the final path component is honored — a name like
                        // "../../data/..." must never traverse out of the
                        // transfer folder.
                        val safeName = File(fileName).name
                        val outFile = if (safeName.isEmpty() || safeName == "." || safeName == "..") {
                            File(destFolder, "incoming-${System.currentTimeMillis()}.bin")
                        } else {
                            File(destFolder, safeName)
                        }
                        val dir = outFile.parentFile ?: File(destFolder)
                        if (!dir.exists() && !dir.mkdirs()) {
                            throw java.io.FileNotFoundException(destFolder)
                        }
                        // A duplicate START for the same transferId must not
                        // leak the already-open stream.
                        synchronized(incomingFiles) {
                            incomingFiles.remove(tid)?.let { previous ->
                                try { previous.close() } catch (_: Exception) {}
                            }
                            incomingFiles[tid] = FileOutputStream(outFile)
                        }
                    } catch (e: Exception) {
                        Log.w(TAG, "Cannot open incoming transfer '$fileName': ${e.message}")
                        statusMessage = StatusCatalog.S.SAVE_FAILED
                    }
                }
                "FILE_TRANSFER_END" -> {
                    val tid = payload.optString("transferId")
                    incomingFiles.remove(tid)?.let { fos ->
                        try {
                            fos.flush()
                            fos.close()
                        } catch (e: Exception) {
                            Log.w(TAG, "Closing incoming transfer failed: ${e.message}")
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
                    handleMediaAction(action)
                }
                "STREAM_CONTROL" -> {
                    ScreenCameraStreamer.handleStreamControl(this, payload)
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
        val fos = incomingFiles[tid] ?: return
        try {
            fos.write(payload, 36, payload.size - 36)
        } catch (e: Exception) {
            Log.w(TAG, "Chunk write failed for $tid — aborting transfer: ${e.message}")
            incomingFiles.remove(tid)?.let { try { it.close() } catch (_: Exception) {} }
            statusMessage = StatusCatalog.S.TRANSFER_FAILED
        }
    }

    private fun handleMediaAction(action: String) {
        val audioManager = getSystemService(AUDIO_SERVICE) as AudioManager
        when (action) {
            "PLAY_PAUSE" -> dispatchMediaKey(android.view.KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            "NEXT"       -> dispatchMediaKey(android.view.KeyEvent.KEYCODE_MEDIA_NEXT)
            "PREV"       -> dispatchMediaKey(android.view.KeyEvent.KEYCODE_MEDIA_PREVIOUS)
            "VOL_UP"     -> audioManager.adjustVolume(AudioManager.ADJUST_RAISE, AudioManager.FLAG_SHOW_UI)
            "VOL_DOWN"   -> audioManager.adjustVolume(AudioManager.ADJUST_LOWER, AudioManager.FLAG_SHOW_UI)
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
                    synchronized(this@LinkConnectionService) {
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
        nsdManager?.resolveService(service, object : NsdManager.ResolveListener {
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
                // Auto-connect ONLY when we already hold a pairing
                // token (this Mac accepted us before) — a first-time
                // knock must be a deliberate user tap on the hero
                // card so the Mac's Accept prompt is never spammed.
                if (!isConnectedState && !userRequestedDisconnect) {
                    val prefs = getSharedPreferences("linktomac", MODE_PRIVATE)
                    val token = prefs.getString("lastToken", "") ?: ""
                    if (token.isNotEmpty()) {
                        connectToMac(host, resolved.port, token)
                    }
                }
                finishResolve()
            }
        })
    }

    /** Resolve finished: resume the queued service, or release the slot. */
    private fun finishResolve() {
        val next: NsdServiceInfo?
        synchronized(this@LinkConnectionService) {
            next = pendingResolve
            pendingResolve = null
        }
        if (next != null) {
            resolveMacService(next)
        } else {
            synchronized(this@LinkConnectionService) { resolveInFlight = false }
        }
    }

    /**
     * Best current endpoint for the PAIRED Mac: resolves by remembered Mac
     * name first (survives DHCP IP changes), then falls back to any other
     * discovered LinkToMac. Null when nothing has been discovered yet.
     */
    fun resolvePairedMacEndpoint(): Pair<String, Int>? {
        val savedName = getSharedPreferences("linktomac", MODE_PRIVATE).getString("lastMacName", "") ?: ""
        synchronized(discoveredMacs) {
            if (savedName.isNotBlank()) {
                discoveredMacs.forEach { (serviceName, endpoint) ->
                    if (serviceName.contains(savedName, ignoreCase = true)) return endpoint
                }
            }
            val single = discoveredMacs.entries.singleOrNull()
            if (single != null) return single.value
            if (discoveredMacHost.isNotEmpty()) return Pair(discoveredMacHost, discoveredMacPort)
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
        if (userRequestedDisconnect) return
        if (isConnectedState) {
            sendRawFrame(
                WireProtocol.packJson(
                    type = "STATUS_UPDATE",
                    payloadMap = statusPayload(activeTransport)
                )
            )
            return
        }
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
            // Persistent monitor (no break after first connect): re-fires after
            // any drop while a cable bridge exists.
            while (isActive && !userRequestedDisconnect) {
                if (!isConnectedState) {
                    if (probeLoopback()) {
                        // Bridge is live — reconnect over it with the saved token.
                        val token = getSharedPreferences("linktomac", MODE_PRIVATE)
                            .getString("lastToken", "") ?: ""
                        statusMessage = StatusCatalog.S.CABLE_DETECTED
                        connectToMac("127.0.0.1", ReconnectPlanner.DEFAULT_PORT, token)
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
        try { outputStream?.close() } catch (_: Exception) {}
        try { socket?.close() } catch (_: Exception) {}
        outputStream = null
        socket = null
        // Abandon any half-received incoming transfers — their handles would
        // otherwise leak and their partial files would never be closed.
        synchronized(incomingFiles) {
            incomingFiles.values.forEach { try { it.close() } catch (_: Exception) {} }
            incomingFiles.clear()
        }
    }

    private fun closeSocket(expectedGeneration: Long? = null) {
        // A late failure from an old writer/readLoop must not close a newer
        // healthy socket that happens to use the same service instance.
        if (expectedGeneration != null && expectedGeneration != connectionGeneration) return
        connectionGeneration++
        closeSocketInternal()
        // A user tap on Disconnect must never be told "reconnecting
        // automatically" — the engine honours that request and stays off.
        statusMessage = if (userRequestedDisconnect) {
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
        if (reconnectJob?.isActive == true || userRequestedDisconnect) return
        reconnectJob = serviceScope.launch {
            // An immediate kick (network change) starts with zero wait but must
            // still enter the exponential ladder after its first failed dial —
            // otherwise a zero initial delay would hammer the dial forever.
            var delayMs = if (initialDelayMs <= 0) 0L
                          else initialDelayMs.coerceAtMost(ReconnectPlanner.MAX_BACKOFF_MS)
            while (isActive && !userRequestedDisconnect) {
                if (delayMs > 0) delay(delayMs)
                if (isConnectedState || userRequestedDisconnect) return@launch

                val prefs = getSharedPreferences("linktomac", MODE_PRIVATE)
                val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
                    savedMode = prefs.getString("lastMode", "") ?: "",
                    savedHost = prefs.getString("lastHost", null),
                    savedWifiHost = prefs.getString("lastWifiHost", null),
                    savedPort = prefs.getInt("lastPort", ReconnectPlanner.DEFAULT_PORT),
                    mdnsResolved = resolvePairedMacEndpoint(),
                    usbBridgeLive = probeLoopback()
                ))

                if (target == null) {
                    // Nothing dialable (e.g. USB-only history, no cable). The USB
                    // monitor keeps probing the cable; re-plan shortly.
                    delay(ReconnectPlanner.REPLAN_DELAY_MS)
                    continue
                }

                statusMessage = StatusCatalog.S.RECONNECTING
                Log.i(TAG, "Reconnect attempt -> ${target.host}:${target.port} (${target.transport})")
                try {
                    establishSession(target.host, target.port, prefs.getString("lastToken", "") ?: "", target.transport)
                } catch (e: Exception) {
                    statusMessage = StatusCatalog.S.WAITING_MAC
                    Log.w(TAG, "Reconnect to ${target.host}:${target.port} failed: ${e.message}")
                }
                if (isConnectedState || userRequestedDisconnect) return@launch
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

    private fun startForegroundNotification(text: String) {
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(
                FGS_NOTIFICATION_ID,
                buildForegroundNotification(text),
                android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
            )
        } else {
            startForeground(FGS_NOTIFICATION_ID, buildForegroundNotification(text))
        }
    }

    /**
     * Android 14 requires the mediaProjection FGS type to be ACTIVE before
     * MediaProjectionManager.getMediaProjection() may be called. Called from
     * MainActivity right after the user grants screen-capture consent.
     */
    fun beginMediaProjectionForeground() {
        if (Build.VERSION.SDK_INT >= 34) {
            try {
                startForeground(
                    FGS_NOTIFICATION_ID,
                    buildForegroundNotification(statusMessage.ifBlank { StatusCatalog.S.NOTIF_ACTIVE }),
                    android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE or
                        android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
                )
            } catch (e: Exception) {
                Log.w(TAG, "FGS mediaProjection upgrade failed: ${e.message}")
            }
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

    // Holds a partial WakeLock + high-perf WifiLock for the lifetime of the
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
            wifiLock = wm?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "linktomac:connection")?.also {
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
                val incomingNumber = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER) ?: "Cellular Call"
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
                        "contactName" to incomingNumber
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
        activeRingtone?.stop()
        activeRingtone = null
        reconnectJob?.cancel()
        usbAutoConnectJob?.cancel()
        connectionGeneration++
        writeExecutor.shutdownNow()
        serviceScope.cancel()
        closeSocketInternal()
        releaseKeepAwakeLocks()
        unregisterNetworkWatcher()
        callStateReceiver?.let { try { unregisterReceiver(it) } catch (_: Exception) {} }
        callStateReceiver = null
        instance = null
    }

    override fun onBind(intent: Intent?): IBinder? = null
}

// MARK: - Clipboard Bridge Helper
object ClipboardManagerBridge {
    private var lastClipboardText = ""

    fun init(context: Context) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.addPrimaryClipChangedListener {
            val text = cm.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString()?.trim() ?: return@addPrimaryClipChangedListener
            if (text.isNotEmpty() && text != lastClipboardText) {
                lastClipboardText = text
                sendClipboardToMac(text)
            }
        }
    }

    fun sendCurrentClipboardToMac(context: Context) {
        Handler(Looper.getMainLooper()).post {
            try {
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                val text = cm?.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString()?.trim() ?: return@post
                if (text.isNotEmpty() && text != lastClipboardText) {
                    lastClipboardText = text
                    sendClipboardToMac(text)
                }
            } catch (e: Exception) {
                android.util.Log.w("ClipboardBridge", "Clipboard read failed: ${e.message}")
            }
        }
    }

    fun syncFromAccessibilityService(context: Context) {
        sendCurrentClipboardToMac(context)
    }

    fun sendClipboardToMac(text: String) {
        val isUrl = text.startsWith("http://") || text.startsWith("https://")
        val bytes = WireProtocol.packJson(
            type = "CLIPBOARD_SYNC",
            payloadMap = mapOf("content" to text, "isUrl" to isUrl.toString())
        )
        LinkConnectionService.instance?.sendRawFrame(bytes)
    }

    fun applyFromMac(context: Context, text: String) {
        if (text == lastClipboardText) return
        lastClipboardText = text
        Handler(Looper.getMainLooper()).post {
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("LinkToMac", text))
        }
    }
}
