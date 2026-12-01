import Foundation
import Network
import AppKit
import UserNotifications
import AVFoundation

@MainActor
final class ConnectionManager: ObservableObject {
    static let shared = ConnectionManager()

    struct PairingRequest: Identifiable, Equatable {
        let id = UUID()
        var deviceName: String
        var host: String
        var receivedAt = Date()
    }

    // Connection State
    @Published var isConnected: Bool = false
    /// Nil when no device has been paired/connected yet. Never store a human
    /// sentence here — callers must branch on nil instead of string-comparing
    /// a sentinel (the old "No Android Connected" leaked into scrcpy titles).
    ///
    /// Audit M6/N1: the raw name the phone reports is hostile in the wild
    /// ("Google sdk_gphone64_arm64 is ready." in the hero). Every surface —
    /// sidebar card, banner, hero, menu bar, scrcpy title — reads this one
    /// property, so sanitization happens exactly once on this setter path.
    @Published private var connectedDeviceNameBacking: String? = nil
    var connectedDeviceName: String? {
        get { connectedDeviceNameBacking }
        set { connectedDeviceNameBacking = newValue.map(Self.sanitizedDeviceName) }
    }

    /// Audit M6/N1: normalize the peer-reported device name. Emulator/model
    /// strings ("sdk_gphone…", anything containing "emulator") collapse to a
    /// friendly "Android device", internal whitespace collapses, and the
    /// length is capped so single-line surfaces never truncate mid-word.
    static func sanitizedDeviceName(_ raw: String) -> String {
        var name = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if name.isEmpty {
            return "Android device"
        }
        let lowered = name.lowercased()
        if lowered.contains("sdk_gphone") || lowered.contains("emulator") {
            name = "Android device"
        }
        if name.count > 40 {
            name = String(name.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return name.isEmpty ? "Android device" : name
    }
    @Published var connectionTransport: String = "Waiting..." // "USB" or "Local Wi-Fi"
    @Published var batteryLevel: Int = 0
    @Published var isCharging: Bool = false
    @Published var localIPAddress: String = "127.0.0.1"
    @Published var listenPort: UInt16 = 54921
    @Published var pairingToken: String = ""

    // One-tap pairing: an unknown (first-time) peer that knocked and is waiting
    // for the user's Accept/Decline on the Mac.
    @Published var incomingPairingRequest: PairingRequest? = nil
    // Reconnect/last-seen affordances for the status pill.
    @Published var isAwaitingReconnect: Bool = false
    @Published var lastSeenDeviceName: String? = nil
    @Published var lastSeenDate: Date? = nil

    @Published var isRingingPhone: Bool = false
    // Non-nil when the TCP server failed to start (e.g. port taken by another
    // LinkToMac instance). Surfaced in the status pill and pairing screen.
    @Published var serverError: String? = nil
    @Published var notifications: [AndroidNotificationItem] = []
    /// Packages whose notifications are hidden. Persisted: users must not have
    /// to re-mute chatty apps on every launch.
    @Published var mutedApps: Set<String> = [] {
        didSet {
            UserDefaults.standard.set(Array(mutedApps), forKey: "LinkToMac.MutedApps")
        }
    }
    // Inline replies awaiting the phone's NOTIFICATION_REPLY_ACK: id → text
    // handed to the phone. The row only claims "sent" once the ack lands.
    var pendingReplies: [String: String] = [:]
    @Published private(set) var pendingReplyIds: Set<String> = []
    /// Last SMS the phone reported as failed (address + body) so the composer
    /// can restore the draft instead of leaving a dead bubble.
    struct FailedSms: Equatable {
        let address: String
        let body: String
    }
    @Published var lastFailedSms: FailedSms? = nil
    @Published var smsThreads: [SmsThreadItem] = []
    @Published var contacts: [AndroidContactItem] = []
    @Published var currentDirectoryPath: String = "/sdcard/Download"
    @Published var remoteFiles: [RemoteFileItem] = []
    @Published var remotePhotos: [RemotePhotoItem] = []
    @Published var transfers: [ActiveTransferItem] = []
    @Published var callState: IncomingCallState = IncomingCallState()

    // Media & Live Stream State
    @Published var nowPlayingTitle: String = "Nothing Playing"
    @Published var nowPlayingArtist: String = "Android Media Remote"
    @Published var liveVideoFrame: NSImage? = nil
    /// Mirrors the phone's real stream state (STATUS_UPDATE `streamMode` field
    /// is the source of truth; the optimistic value from setStreamMode is
    /// cleared after 5 s if no frame arrives — T19).
    @Published var activeStreamMode: String = "NONE" // "NONE", "MIRROR", "WEBCAM_BACK", "WEBCAM_FRONT", "MIC_STREAM"
    @Published var isScreenOffMirror: Bool = false
    /// Whether the phone's LinkTouchAccessibilityService is bound (STATUS_UPDATE
    /// `accessibilityOn`). Remote taps/keys silently no-op without it — Android
    /// disables accessibility services on every app update — so the Mac must
    /// surface that instead of looking alive (T8).
    @Published var isPhoneAccessibilityEnabled: Bool = true
    @Published var androidScreenWidth: Double = 1080.0
    @Published var androidScreenHeight: Double = 2400.0
    @Published var deviceScreenWidth: Int = 1080
    @Published var deviceScreenHeight: Int = 2400

    private var listener: NWListener?
    private var activeConnection: NWConnection?
    private var receiveBuffer = Data()
    private var incomingFileHandles: [String: (url: URL, handle: FileHandle, expectedBytes: Int64)] = [:]
    // Bytes actually received per incoming transfer. Only touched on the
    // serial fileWriteQueue, which is what makes the FILE_TRANSFER_END
    // byte-count verification race-free against in-flight chunk writes.
    // Only fileWriteQueue touches these two collections.
    nonisolated(unsafe) private var receivedByteCounts: [String: Int64] = [:]
    nonisolated(unsafe) private var failedIncomingTransfers: Set<String> = []
    // Incoming 64 KiB chunks are written on this serial queue so per-file chunk
    // ordering is preserved while keeping disk I/O off the main thread; close
    // operations route through the same queue so they land after the last write.
    private let fileWriteQueue = DispatchQueue(label: "linktomac.file.write", qos: .utility)
    // Newest encoded video frame awaiting background decode. Frames arriving
    // faster than they decode are coalesced — mirror latency prefers the
    // freshest frame over rendering every stale one.
    private var pendingEncodedFrame: Data?
    private var isVideoDecoderRunning = false
    // T19: last time any stream frame (video or audio) arrived. If a stream
    // mode was requested but no frame follows within 5 s, the phone couldn't
    // start it (busy camera, revoked permission) — clear the optimistic mode.
    private var lastFrameArrivalDate = Date.distantPast
    private var streamModeFallbackTask: Task<Void, Never>? = nil

    // Trust gate for the active connection: loopback and peers presenting the
    // pairing token (via QR or a previous Accept) are trusted immediately;
    // unknown peers are held as a pairing request until the user accepts.
    private var isPeerTrusted = false
    private var pairingRequestTimeout: Task<Void, Never>? = nil

    // MARK: Half-open connection detection
    // The phone sends a STATUS_UPDATE heartbeat every 8 seconds while connected
    // (plus continuous video/audio frames while streaming). If NOTHING arrives
    // over the socket for this long while we believe we are connected, the peer
    // has vanished without FIN/RST (Wi-Fi drop, elevator, cut tunnel): declare
    // it dead instead of letting a zombie connection pin the UI and block the
    // next connect. TCP keepalive (below) is the second line of defense.
    private static let heartbeatDeadlineSeconds: TimeInterval = 30
    private var lastReceiveDate = Date()
    private var heartbeatWatchdog: Timer?

    // C1 (jetsam `per-process-limit`): every stored collection must be
    // bounded. The phone's NOTIFICATION_POSTED stream and repeated transfers
    // used to grow these arrays without limit across a long session.
    private static let maxStoredNotifications = 50
    private static let maxStoredTransfers = 25

    // Audio player for live microphone/cast PCM frames
    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var audioConfigured = false

    private init() {
        self.localIPAddress = Self.detectLocalIPAddress() ?? "127.0.0.1"
        if let savedName = UserDefaults.standard.string(forKey: "LinkToMacLastDeviceName"), !savedName.isEmpty {
            self.connectedDeviceName = savedName
        }
        if let savedMuted = UserDefaults.standard.array(forKey: "LinkToMac.MutedApps") as? [String] {
            self.mutedApps = Set(savedMuted)
        }
        if let seenName = UserDefaults.standard.string(forKey: "LinkToMacLastSeenName"), !seenName.isEmpty {
            // Audit M6/N1: names persisted by older builds may be raw/unsanitized.
            self.lastSeenDeviceName = Self.sanitizedDeviceName(seenName)
        }
        if let seenDate = UserDefaults.standard.object(forKey: "LinkToMacLastSeenAt") as? Date {
            self.lastSeenDate = seenDate
        }
        if let savedToken = UserDefaults.standard.string(forKey: "LinkToMacPairingToken"), !savedToken.isEmpty {
            self.pairingToken = savedToken
        } else {
            let newToken = String(format: "%06d", Int.random(in: 100000...999999))
            UserDefaults.standard.set(newToken, forKey: "LinkToMacPairingToken")
            self.pairingToken = newToken
        }

        requestMacNotificationPermission()
        startServer()
        observeMacWake()
        startNetworkChangeMonitoring()
    }

    // MARK: - Server & Bonjour mDNS
    func startServer() {
        listener?.cancel()
        do {
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.enableKeepalive = true
            tcpOptions.keepaliveIdle = 5
            tcpOptions.keepaliveInterval = 5
            tcpOptions.keepaliveCount = 3
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.allowLocalEndpointReuse = true
            let nwPort = NWEndpoint.Port(rawValue: listenPort)!
            let newListener = try NWListener(using: params, on: nwPort)

            // Advertise Bonjour _linktomac._tcp so Android discovers Mac automatically
            let hostName = Host.current().localizedName ?? "Mac"
            newListener.service = NWListener.Service(
                name: "LinkToMac-\(hostName)",
                type: "_linktomac._tcp"
            )

            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    self?.acceptConnection(connection)
                }
            }

            // Bind failures (port taken) surface asynchronously via state,
            // not via the initializer's throw.
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self = self else { return }
                    switch state {
                    case .ready:
                        if self.serverError != nil {
                            print("[LinkToMac] Server recovered on port \(self.listenPort)")
                        }
                        self.serverError = nil
                        self.serverRetryTimer?.invalidate()
                        self.serverRetryTimer = nil
                    case .failed(let error):
                        self.serverError = "Can't listen on port \(self.listenPort) — another LinkToMac running?"
                        print("[LinkToMac] listener failed: \(error)")
                        self.scheduleServerRetry()
                    default:
                        break
                    }
                }
            }

            newListener.start(queue: .main)
            self.listener = newListener
        } catch {
            // e.g. another LinkToMac instance owns the port. Surface it and
            // retry in the background so we recover when it's freed.
            serverError = "Can't listen on port \(listenPort) — another LinkToMac running?"
            print("[LinkToMac] Failed to start listener: \(error)")
            scheduleServerRetry()
        }
    }

    private var serverRetryTimer: Timer?

    private func scheduleServerRetry() {
        guard serverRetryTimer == nil else { return }
        serverRetryTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.serverError != nil else {
                    self?.serverRetryTimer?.invalidate()
                    self?.serverRetryTimer = nil
                    return
                }
                self.startServer()
            }
        }
    }

    // MARK: - Live network-change monitoring
    // Wi-Fi/network switches change this Mac's address; without this, the QR
    // and pairing facts keep showing a stale IP until the app relaunches.
    private var pathMonitor: NWPathMonitor?
    private var networkRefreshTask: Task<Void, Never>?

    private func startNetworkChangeMonitoring() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                // Path updates arrive in bursts while interfaces settle; debounce.
                self.networkRefreshTask?.cancel()
                self.networkRefreshTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard let self = self, !Task.isCancelled else { return }
                    let newIP = Self.detectLocalIPAddress() ?? "127.0.0.1"
                    if newIP != self.localIPAddress {
                        print("[LinkToMac] Network changed — IP \(self.localIPAddress) → \(newIP); re-advertising")
                        self.localIPAddress = newIP
                        self.startServer()
                    }
                }
            }
        }
        monitor.start(queue: .main)
        self.pathMonitor = monitor
    }

    private func acceptConnection(_ connection: NWConnection) {
        // LinkToMac is deliberately single-peer. Never let an unauthenticated
        // socket (including a port-health probe) evict a healthy paired phone.
        // A half-open session is reclaimed by the 30-second watchdog, after
        // which the phone's normal reconnect succeeds.
        if activeConnection != nil && isConnected {
            connection.cancel()
            return
        }
        activeConnection?.cancel()
        activeConnection = connection
        receiveBuffer.removeAll()
        cancelPairingRequestTimeout()
        incomingPairingRequest = nil
        heldHelloEnvelope = nil
        isPeerTrusted = false

        let endpointStr = "\(connection.endpoint)"
        let isLoopback = endpointStr.contains("127.0.0.1") || endpointStr.contains("::1") || endpointStr.contains("localhost")
        // Loopback auto-trust exists for the zero-tap USB path: `adb reverse`
        // makes the phone dial 127.0.0.1 on this Mac. It must NOT apply while
        // the Pinggy relay is running — relayed INTERNET peers also surface as
        // 127.0.0.1 here (the local ssh process dials the listener on their
        // behalf), so auto-trusting loopback with the tunnel up would hand
        // anyone who knows the tunnel host:port trusted clipboard / file /
        // SMS / remote-control access without ever pairing. With the tunnel
        // up, loopback peers go through the same pairToken gate as LAN peers.
        if isLoopback && !PinggyTunnelManager.shared.isRunning {
            isPeerTrusted = true
        }

        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self = self else { return }
                switch state {
                case .ready:
                    // A late .ready from a superseded connection must not emit
                    // a duplicate HELLO against the NEW session or claim its
                    // state.
                    guard self.activeConnection === connection else { break }
                    self.isConnected = true
                    self.isAwaitingReconnect = false
                    self.lastReceiveDate = Date()
                    self.startHeartbeatWatchdog()
                    if isLoopback {
                        if ADBBridge.shared.isUSBDeviceConnected {
                            self.connectionTransport = "USB"
                        } else if PinggyTunnelManager.shared.isRunning {
                            self.connectionTransport = "Remote Relay"
                        } else {
                            self.connectionTransport = "USB"
                        }
                    } else {
                        self.connectionTransport = "Local Wi-Fi"
                    }
                    self.sendHello()
                    self.readNextChunk(from: connection)
                case .failed, .cancelled:
                    if self.activeConnection === connection {
                        self.noteDisconnected()
                        self.connectionTransport = "Disconnected"
                    }
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
    }

    /// Records a dropped session: flags the reconnect affordance, persists
    /// last-seen info for the status pill, and clears any stale live-stream
    /// state so a ghost frame from the old session never lingers on screen.
    private func noteDisconnected() {
        isConnected = false
        isPeerTrusted = false
        isRingingPhone = false
        liveVideoFrame = nil
        pendingEncodedFrame = nil
        activeStreamMode = "NONE"
        streamModeFallbackTask?.cancel()
        streamModeFallbackTask = nil
        heartbeatWatchdog?.invalidate()
        heartbeatWatchdog = nil
        playerNode.stop()
        audioEngine.stop()
        // C1: per-session transient state dies with the session. A parked
        // HELLO, unanswered reply texts, or the pending pairing knock of a
        // vanished peer must not outlive the socket (the knock otherwise kept
        // the HUD + timeout alive for a peer that was already gone).
        heldHelloEnvelope = nil
        pendingReplies.removeAll()
        pendingReplyIds.removeAll()
        if incomingPairingRequest != nil {
            incomingPairingRequest = nil
            cancelPairingRequestTimeout()
        }
        // Close any mid-flight incoming files and mark their rows failed, so a
        // dead session never leaves an open FileHandle (leak) or a transfer
        // stuck at partial progress.
        if !incomingFileHandles.isEmpty {
            let openHandles = incomingFileHandles
            incomingFileHandles.removeAll()
            fileWriteQueue.async { [weak self] in
                for entry in openHandles.values {
                    try? entry.handle.close()
                }
                self?.receivedByteCounts.removeAll()
                self?.failedIncomingTransfers.removeAll()
            }
            for (tid, _) in openHandles {
                if let idx = transfers.firstIndex(where: { $0.id == tid }) {
                    transfers[idx].isFailed = true
                }
            }
        }
        if connectedDeviceName != nil {
            isAwaitingReconnect = true
            lastSeenDeviceName = connectedDeviceName
            lastSeenDate = Date()
            UserDefaults.standard.set(connectedDeviceName, forKey: "LinkToMacLastSeenName")
            UserDefaults.standard.set(Date(), forKey: "LinkToMacLastSeenAt")
        }
    }

    // MARK: - Half-open (zombie) connection watchdog
    // Any inbound byte refreshes lastReceiveDate; the phone's 8-second
    // STATUS_UPDATE heartbeat guarantees traffic on a healthy link, so a
    // silent 30-second window means the peer is gone without FIN/RST. We
    // then drop the session so the UI flips to disconnected immediately and
    // the listener is free to accept the phone's fresh connection.
    private func startHeartbeatWatchdog() {
        heartbeatWatchdog?.invalidate()
        let timer = Timer(timeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkHeartbeatDeadline()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatWatchdog = timer
    }

    private func checkHeartbeatDeadline() {
        guard isConnected, activeConnection != nil else { return }
        let elapsed = Date().timeIntervalSince(lastReceiveDate)
        guard elapsed > Self.heartbeatDeadlineSeconds else { return }
        print("[LinkToMac] No data from phone for \(Int(elapsed))s — half-open connection detected; marking disconnected")
        noteDisconnected()
        connectionTransport = "Disconnected"
        activeConnection?.cancel()
        activeConnection = nil
    }

    // MARK: - One-tap pairing (unknown peer knock → Accept / Decline)

    /// How long an unanswered pairing request waits before auto-declining.
    private var pairingRequestTimeoutSeconds: Double {
        let stored = UserDefaults.standard.double(forKey: "LinkToMacPairingRequestTimeout")
        return stored > 0 ? stored : 45.0
    }

    private func beginPairingRequest(deviceName: String) {
        guard let connection = activeConnection else { return }
        var host = "\(connection.endpoint)"
        if let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
        // Audit M6/N1: the knocking device's raw name goes on the HUD too —
        // same sanitizer, so "sdk_gphone…" never reads as a friendly label.
        incomingPairingRequest = PairingRequest(deviceName: Self.sanitizedDeviceName(deviceName),
                                                host: host)
        cancelPairingRequestTimeout()
        pairingRequestTimeout = Task { [weak self] in
            let seconds = self?.pairingRequestTimeoutSeconds ?? 45.0
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self = self, !Task.isCancelled else { return }
            if self.incomingPairingRequest != nil {
                self.declinePairingRequest()
            }
        }
    }

    /// Accepts a knocking device: trusts the peer, hands it the pairing token
    /// (so future connects are instant), and applies its pending HELLO.
    func acceptPairingRequest() {
        guard incomingPairingRequest != nil else { return }
        cancelPairingRequestTimeout()
        isPeerTrusted = true
        sendEnvelope(LinkEnvelope(type: "PAIR_ACCEPTED", payload: [
            "pairToken": pairingToken,
            "macName": Host.current().localizedName ?? "Mac"
        ]))
        incomingPairingRequest = nil
        if let env = heldHelloEnvelope {
            heldHelloEnvelope = nil
            applyHelloPayload(env)
        }
    }

    func declinePairingRequest() {
        cancelPairingRequestTimeout()
        incomingPairingRequest = nil
        heldHelloEnvelope = nil
        activeConnection?.cancel()
    }

    private func cancelPairingRequestTimeout() {
        pairingRequestTimeout?.cancel()
        pairingRequestTimeout = nil
    }

    /// HELLO from an untrusted peer, parked until the user accepts the request.
    private var heldHelloEnvelope: LinkEnvelope? = nil

    private func readNextChunk(from connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 131072) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self = self else { return }
                // A superseded (cancelled) connection's final in-flight read
                // must never splice its bytes into the replacement session's
                // framing buffer, nor reset its liveness clock.
                guard self.activeConnection === connection else { return }
                if let data = data, !data.isEmpty {
                    self.lastReceiveDate = Date()
                    self.receiveBuffer.append(data)
                    self.processReceiveBuffer()
                }
                if isComplete || error != nil {
                    self.noteDisconnected()
                    return
                }
                self.readNextChunk(from: connection)
            }
        }
    }

    private func processReceiveBuffer() {
        // Wire framing: [UInt32 big-endian payload length][UInt8 frame type][payload].
        // A corrupted length word must never translate into a multi-gigabyte
        // buffer wait, so frames above the cap abort the connection instead.
        let maxFramePayloadBytes = 16 * 1024 * 1024
        while receiveBuffer.count >= 5 {
            let b = [UInt8](receiveBuffer.prefix(5))
            let length = (Int(b[0]) << 24) | (Int(b[1]) << 16) | (Int(b[2]) << 8) | Int(b[3])
            let frameTypeByte = b[4]

            if length > maxFramePayloadBytes {
                print("[ConnectionManager] Frame length \(length) exceeds \(maxFramePayloadBytes) byte cap — dropping desynchronized connection")
                receiveBuffer.removeAll()
                noteDisconnected()
                activeConnection?.cancel()
                activeConnection = nil
                return
            }

            let totalFrameSize = 5 + length

            guard receiveBuffer.count >= totalFrameSize else { break }
            let payload = receiveBuffer.subdata(in: 5..<totalFrameSize)
            receiveBuffer.removeSubrange(0..<totalFrameSize)

            guard let frameType = WireFrameType(rawValue: frameTypeByte) else { continue }
            // HELLO is the only unauthenticated payload. Binary video, audio,
            // and file chunks from a pending pairing peer are ignored too.
            if frameType != .jsonControl && !isPeerTrusted { continue }
            switch frameType {
            case .jsonControl:
                handleJSONPayload(payload)
            case .fileChunk:
                handleBinaryFileChunk(payload)
            case .videoFrame:
                handleVideoFramePayload(payload)
            case .audioFrame:
                playPCMFrame(payload)
            }
        }
    }

    // MARK: - Video Frame Decode (off the main thread)
    // Decoding every JPEG frame on the main actor stutters the whole window at
    // ~20 fps, so frames decode on a detached task and only the resulting
    // NSImage assignment hops back to the main actor.
    private func handleVideoFramePayload(_ payload: Data) {
        lastFrameArrivalDate = Date()
        pendingEncodedFrame = payload
        guard !isVideoDecoderRunning else { return }
        isVideoDecoderRunning = true
        Task.detached(priority: .userInitiated) { [weak self] in
            while let self = self {
                guard let payload = await self.takePendingEncodedFrame() else { break }
                if let img = NSImage(data: payload) {
                    await MainActor.run { self.liveVideoFrame = img }
                }
            }
        }
    }

    @MainActor
    private func takePendingEncodedFrame() -> Data? {
        guard let payload = pendingEncodedFrame else {
            isVideoDecoderRunning = false
            return nil
        }
        pendingEncodedFrame = nil
        return payload
    }

    // MARK: - Handle Incoming JSON Commands
    /// Applies device facts from a (trusted) HELLO / STATUS_UPDATE envelope.
    private func applyHelloPayload(_ env: LinkEnvelope) {
        if let name = env.payload["deviceName"] {
            self.connectedDeviceName = name
            UserDefaults.standard.set(name, forKey: "LinkToMacLastDeviceName")
        }
        if let batStr = env.payload["battery"], let bat = Int(batStr) { self.batteryLevel = bat }
        if let chg = env.payload["charging"] { self.isCharging = (chg == "true") }
        if let trans = env.payload["transport"] {
            if ADBBridge.shared.isUSBDeviceConnected {
                self.connectionTransport = "USB"
            } else if trans == "Remote Relay" || PinggyTunnelManager.shared.isRunning {
                self.connectionTransport = "Remote Relay"
            } else {
                self.connectionTransport = trans
            }
        }
        if let track = env.payload["mediaTitle"] {
            // T18: empty title — or the phone's "Nothing Playing" sentinel —
            // means playback stopped: reset instead of pinning the stale last
            // track on the media remote as if it were still playing.
            if track.isEmpty || track == "Nothing Playing" {
                self.nowPlayingTitle = "Nothing Playing"
                self.nowPlayingArtist = "Android Media Remote"
            } else {
                self.nowPlayingTitle = track
                self.nowPlayingArtist = env.payload["mediaArtist"] ?? "Android Media"
            }
        }
        // T8: the phone reports whether its accessibility service is bound;
        // remote taps/keys no-op without it.
        if let acc = env.payload["accessibilityOn"] {
            self.isPhoneAccessibilityEnabled = (acc == "true")
        }
        // T19: the phone's actual stream state is the source of truth for the
        // mirror/camera checkmarks and chips.
        if let mode = env.payload["streamMode"], !mode.isEmpty {
            self.updateStreamMode(mode, optimistic: false)
        }
        if let wStr = env.payload["screenWidth"], let w = Double(wStr), w > 0 {
            self.androidScreenWidth = w
            self.deviceScreenWidth = Int(w)
            ADBBridge.shared.deviceScreenWidth = Int(w)
        }
        if let hStr = env.payload["screenHeight"], let h = Double(hStr), h > 0 {
            self.androidScreenHeight = h
            self.deviceScreenHeight = Int(h)
            ADBBridge.shared.deviceScreenHeight = Int(h)
        }
        if env.type == "HELLO" {
            requestDirectoryListing(path: currentDirectoryPath)
            requestPhotosList()
            requestSmsAndContacts()
        }
    }

    private func handleJSONPayload(_ data: Data) {
        guard let env = try? JSONDecoder().decode(LinkEnvelope.self, from: data) else {
            // A silently dropped envelope is undiagnosable field-drift; log a
            // bounded preview so mismatches surface in Console immediately.
            let preview = String(data: data.prefix(240), encoding: .utf8) ?? "<binary>"
            print("[LinkToMac] Dropped malformed JSON envelope: \(preview)")
            return
        }

        // A knock grants permission to ask for pairing, nothing else. Gate at
        // the shared entry point so no current or future envelope accidentally
        // bypasses consent (clipboard, SMS, files, calls, or remote control).
        if !isPeerTrusted && env.type != "HELLO" {
            print("[LinkToMac] Ignored \(env.type) from an unapproved peer")
            return
        }

        switch env.type {
        case "HELLO", "STATUS_UPDATE":
            // Trust gate: a returning device presents the pairing token it got
            // from the QR code (or from a previous Accept). A first-time peer
            // without the token is held for the user's Accept/Decline instead
            // of being trusted — or rejected — silently.
            if env.type == "HELLO" && !isPeerTrusted {
                let presented = env.payload["pairToken"] ?? ""
                if !pairingToken.isEmpty && presented == pairingToken {
                    isPeerTrusted = true
                    // Complete mutual authentication: returning Android peers
                    // verify this token before uploading clipboard/SMS data or
                    // accepting privileged commands from this Mac.
                    sendHello()
                } else {
                    heldHelloEnvelope = env
                    beginPairingRequest(deviceName: env.payload["deviceName"] ?? "")
                    return
                }
            }
            applyHelloPayload(env)
            // Acknowledge the phone's heartbeat so IT can detect a dead link
            // in this direction too: Android arms its read deadline on the
            // first STATUS_ACK and tears down + reconnects when the Mac stops
            // acknowledging (the symmetric half of the Mac's 30s watchdog).
            sendEnvelope(LinkEnvelope(type: "STATUS_ACK", payload: ["ok": "true"]))

        case "PAIR_ACCEPTED_ACK":
            // Android confirming it stored the token — nothing to do.
            break

        case "NOTIFICATION_POSTED":
            if let items = env.notifications {
                for item in items {
                    guard !mutedApps.contains(item.packageName) else { continue }
                    notifications.removeAll { $0.id == item.id }
                    notifications.insert(item, at: 0)
                    // C1: chatty apps spam NOTIFICATION_POSTED for hours — the
                    // list is capped with oldest eviction, it never grows
                    // without limit.
                    if notifications.count > Self.maxStoredNotifications {
                        notifications.removeLast(notifications.count - Self.maxStoredNotifications)
                    }
                    postNativeMacNotification(item)
                }
            }

        case "NOTIFICATION_REMOVED":
            if let id = env.payload["id"] {
                notifications.removeAll { $0.id == id }
            }

        case "SMS_THREADS_SYNC":
            if let threads = env.smsThreads {
                // Merge, don't clobber: a local thread whose address the phone
                // hasn't synced back yet (optimistic outgoing message, or the
                // user mid-compose to a brand-new number) must not silently
                // vanish mid-conversation (T10).
                var merged = threads
                for local in smsThreads
                where !threads.contains(where: { $0.address == local.address }) {
                    merged.append(local)
                }
                self.smsThreads = merged
            }
            if let contactList = env.contacts {
                self.contacts = contactList
            }

        case "SMS_SENT", "SMS_FAILED":
            // The phone's verdict on an optimistic SMS bubble (T11).
            guard let msgId = env.payload["msgId"] else { return }
            let state = env.type == "SMS_SENT" ? "sent" : "failed"
            updateSmsDelivery(msgId: msgId, state: state)
            if state == "failed" {
                if let (address, body) = smsMessageContent(msgId: msgId) {
                    lastFailedSms = FailedSms(address: address, body: body)
                }
            }

        case "NOTIFICATION_REPLY_ACK":
            // The phone confirms (or rejects) an inline reply (T20). The row
            // only claims "sent" once this lands.
            if let id = env.payload["id"] {
                pendingReplyIds.remove(id)
                if env.payload["ok"] == "true", let text = pendingReplies.removeValue(forKey: id),
                   let idx = notifications.firstIndex(where: { $0.id == id }) {
                    notifications[idx].replySentText = text
                } else {
                    pendingReplies.removeValue(forKey: id)
                }
            }

        case "CALL_STATE":
            let state = env.payload["state"] ?? "IDLE"
            let number = env.payload["number"] ?? "Unknown"
            let name = env.payload["contactName"] ?? number
            self.callState = IncomingCallState(
                isActive: state != "IDLE",
                state: state,
                phoneNumber: number,
                contactName: name,
                isMuted: env.payload["isMuted"] == "true"
            )

        case "CLIPBOARD_SYNC":
            if let text = env.payload["content"], !text.isEmpty {
                ClipboardSyncManager.shared.applyIncomingFromAndroid(text: text)
            }

        case "URL_HANDOFF":
            if let urlStr = env.payload["url"], let url = URL(string: urlStr) {
                NSWorkspace.shared.open(url)
            }

        case "FILE_LIST_RES":
            if let path = env.payload["path"] {
                self.currentDirectoryPath = path
            }
            if let files = env.files {
                self.remoteFiles = files.sorted {
                    if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
            }

        case "PHOTOS_LIST_RES":
            if let photos = env.photos {
                self.remotePhotos = photos
            }

        case "FILE_TRANSFER_START":
            guard let tid = env.payload["transferId"],
                  let fileName = env.payload["fileName"],
                  let sizeStr = env.payload["totalBytes"],
                  let totalBytes = Int64(sizeStr) else { return }

            let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
                .appendingPathComponent("LinkToMac", isDirectory: true)
            try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
            // Only the final path component is honored: a hostile or compromised
            // sender must never traverse out of ~/Downloads/LinkToMac with a
            // name like "../../.zshenv".
            let safeName = (fileName as NSString).lastPathComponent
            let destURL: URL
            if safeName.isEmpty || safeName == "." || safeName == ".." {
                destURL = downloadsDir.appendingPathComponent("incoming-\(Int(Date().timeIntervalSince1970 * 1000)).bin")
            } else {
                destURL = downloadsDir.appendingPathComponent(safeName)
            }
            FileManager.default.createFile(atPath: destURL.path, contents: nil)
            if let handle = try? FileHandle(forWritingTo: destURL) {
                incomingFileHandles[tid] = (destURL, handle, totalBytes)
                fileWriteQueue.async { [weak self] in
                    self?.receivedByteCounts[tid] = 0
                    self?.failedIncomingTransfers.remove(tid)
                }
                recordTransfer(ActiveTransferItem(
                    id: tid,
                    fileName: fileName,
                    direction: "Receiving from Android",
                    totalBytes: totalBytes,
                    transferredBytes: 0,
                    transport: connectionTransport
                ))
            } else {
                print("[LinkToMac] Could not open \(destURL.path) for writing — incoming transfer dropped")
                recordTransfer(ActiveTransferItem(
                    id: tid,
                    fileName: fileName,
                    direction: "Receiving from Android",
                    totalBytes: totalBytes,
                    transferredBytes: 0,
                    transport: connectionTransport,
                    isFailed: true
                ))
            }

        case "FILE_TRANSFER_END":
            guard let tid = env.payload["transferId"] else { return }
            if let entry = incomingFileHandles.removeValue(forKey: tid) {
                let shouldReveal = env.payload["revealInFinder"] == "true"
                let expectedBytes = entry.expectedBytes
                // Close through the write queue so the handle is closed after
                // the final queued chunk write, never between chunks.
                fileWriteQueue.async { [weak self] in
                    try? entry.handle.close()
                    // Verify the stream actually carried every promised byte:
                    // a truncated upload must not finalize as a complete file.
                    let received = self?.receivedByteCounts.removeValue(forKey: tid) ?? 0
                    let writeFailed = self?.failedIncomingTransfers.remove(tid) != nil
                    // Exact length + successful writes are required. Extra or
                    // missing bytes and disk errors must never look complete.
                    let isComplete = received == expectedBytes && !writeFailed
                    if shouldReveal && isComplete {
                        Task { @MainActor in
                            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                        }
                    }
                    Task { @MainActor in
                        if let idx = self?.transfers.firstIndex(where: { $0.id == tid }) {
                            if isComplete {
                                self?.transfers[idx].transferredBytes = self?.transfers[idx].totalBytes ?? received
                                self?.transfers[idx].isCompleted = true
                            } else {
                                print("[LinkToMac] Incoming transfer '\(entry.url.lastPathComponent)' truncated: \(received)/\(expectedBytes) bytes — marked failed")
                                self?.transfers[idx].isFailed = true
                            }
                        }
                    }
                }
            }

        default:
            break
        }
    }

    // MARK: - Handle Incoming Binary File Chunks
    private func handleBinaryFileChunk(_ payload: Data) {
        guard payload.count > 36 else { return }
        let tidData = payload.subdata(in: 0..<36)
        guard let tid = String(data: tidData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        let chunkData = payload.subdata(in: 36..<payload.count)

        guard let entry = incomingFileHandles[tid] else { return }
        // Disk writes stay off the main thread; the serial queue preserves
        // chunk order per file. Progress publishing hops back to the main actor.
        let bytesWritten = Int64(chunkData.count)
        fileWriteQueue.async { [weak self] in
            guard let self else { return }
            do {
                try entry.handle.write(contentsOf: chunkData)
                self.receivedByteCounts[tid, default: 0] += bytesWritten
                Task { @MainActor in
                    if let idx = self.transfers.firstIndex(where: { $0.id == tid }) {
                        self.transfers[idx].transferredBytes += bytesWritten
                    }
                }
            } catch {
                self.failedIncomingTransfers.insert(tid)
                print("[LinkToMac] Write failed for incoming transfer '\(entry.url.lastPathComponent)': \(error.localizedDescription)")
                Task { @MainActor in
                    if let idx = self.transfers.firstIndex(where: { $0.id == tid }) {
                        self.transfers[idx].isFailed = true
                    }
                }
            }
        }
    }

    // MARK: - Outgoing Commands

    /// Single entry point for transfer rows: newest first, capped with
    /// oldest-first eviction (C1). Finished rows are evicted before still
    /// active ones so a long session never loses live progress rows.
    private func recordTransfer(_ item: ActiveTransferItem) {
        transfers.insert(item, at: 0)
        while transfers.count > Self.maxStoredTransfers {
            if let idx = transfers.lastIndex(where: { $0.isCompleted || $0.isFailed }) {
                transfers.remove(at: idx)
            } else {
                transfers.removeLast() // oldest (list is newest-first)
            }
        }
    }

    func sendEnvelope(_ env: LinkEnvelope) {
        // The initial Mac HELLO is public; every other envelope requires a
        // live, approved session. This also blocks stale UI actions after a
        // disconnect from writing into a replacement socket.
        guard isConnected, isPeerTrusted || env.type == "HELLO",
              let connection = activeConnection,
              let data = WireFramer.packJSON(env) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func sendHello() {
        let hostName = Host.current().localizedName ?? "Mac"
        // The pairing token is only shared with trusted peers (loopback, QR-
        // scanned, or previously accepted). Unknown peers must knock first.
        var payload = ["deviceName": hostName]
        if isPeerTrusted {
            payload["pairToken"] = pairingToken
        }
        sendEnvelope(LinkEnvelope(type: "HELLO", payload: payload))
    }

    func sendNotificationReply(notificationId: String, replyText: String) {
        guard !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        sendEnvelope(LinkEnvelope(
            type: "NOTIFICATION_REPLY",
            payload: [
                "id": notificationId,
                "replyText": replyText
            ]
        ))
        // Optimistic "sent" was a lie: the phone's inline reply can fail
        // (notification gone, permission revoked). Hold a pending state and
        // flip to "sent" only on the phone's NOTIFICATION_REPLY_ACK (T20).
        pendingReplies[notificationId] = replyText
        pendingReplyIds.insert(notificationId)
    }

    func dismissNotification(notificationId: String) {
        notifications.removeAll { $0.id == notificationId }
        sendEnvelope(LinkEnvelope(
            type: "NOTIFICATION_REMOVED",
            payload: ["id": notificationId]
        ))
    }

    /// "Clear all" must behave exactly like the per-row dismiss: every
    /// removed notification also tells the phone, or NOTIFICATION_POSTED can
    /// resurrect the cleared items on this Mac (T9).
    func clearAllNotifications() {
        let ids = notifications.map(\.id)
        notifications.removeAll()
        for id in ids {
            sendEnvelope(LinkEnvelope(
                type: "NOTIFICATION_REMOVED",
                payload: ["id": id]
            ))
        }
    }

    func sendSms(address: String, body: String) {
        guard !body.isEmpty else { return }
        let msgId = UUID().uuidString
        sendEnvelope(LinkEnvelope(
            type: "SMS_SEND",
            payload: [
                "address": address,
                "body": body,
                "msgId": msgId
            ]
        ))
        // Optimistically append to local thread, marked pending until the
        // phone's SMS_SENT/SMS_FAILED verdict arrives (T11).
        let newMsg = SmsMessageItem(
            id: msgId,
            address: address,
            body: body,
            date: Int64(Date().timeIntervalSince1970 * 1000),
            isIncoming: false,
            deliveryState: "pending"
        )
        if let idx = smsThreads.firstIndex(where: { $0.address == address }) {
            smsThreads[idx].messages.append(newMsg)
            smsThreads[idx].lastMessage = body
        } else {
            smsThreads.insert(SmsThreadItem(
                id: address,
                contactName: address,
                address: address,
                lastMessage: body,
                timestamp: newMsg.date,
                messages: [newMsg]
            ), at: 0)
        }
    }

    private func updateSmsDelivery(msgId: String, state: String) {
        for tIdx in smsThreads.indices {
            if let mIdx = smsThreads[tIdx].messages.firstIndex(where: { $0.id == msgId }) {
                smsThreads[tIdx].messages[mIdx].deliveryState = state
                return
            }
        }
    }

    private func smsMessageContent(msgId: String) -> (address: String, body: String)? {
        for thread in smsThreads {
            if let msg = thread.messages.first(where: { $0.id == msgId }) {
                return (msg.address, msg.body)
            }
        }
        return nil
    }

    func sendCallAction(_ action: String, smsReply: String? = nil) {
        var payload = ["action": action]
        if let smsReply = smsReply {
            payload["smsReply"] = smsReply
            payload["number"] = callState.phoneNumber
        }
        sendEnvelope(LinkEnvelope(type: "CALL_ACTION", payload: payload))
        if action == "DECLINE" || action == "END" || action == "DECLINE_WITH_SMS" {
            callState.isActive = false
            callState.state = "IDLE"
        } else if action == "MUTE" {
            callState.isMuted.toggle()
        }
    }

    func dialPhoneNumber(_ number: String) {
        sendEnvelope(LinkEnvelope(
            type: "CALL_ACTION",
            payload: ["action": "DIAL", "number": number]
        ))
    }

    func requestDirectoryListing(path: String) {
        sendEnvelope(LinkEnvelope(
            type: "FILE_LIST_REQ",
            payload: ["path": path]
        ))
    }

    func requestPhotosList() {
        sendEnvelope(LinkEnvelope(type: "PHOTOS_LIST_REQ"))
    }

    func requestSmsAndContacts() {
        sendEnvelope(LinkEnvelope(type: "SMS_THREADS_REQ"))
    }

    func pullRemoteFileToMac(remotePath: String, fileName: String, revealInFinder: Bool = true) {
        sendEnvelope(LinkEnvelope(
            type: "FILE_PULL_REQ",
            payload: [
                "path": remotePath,
                "fileName": fileName,
                "revealInFinder": revealInFinder ? "true" : "false"
            ]
        ))
    }

    // MARK: - Send File from Mac Finder to Android (Chunked High-Speed Stream)
    func sendFileToAndroid(fileURL: URL, destinationFolder: String = "/sdcard/Download/LinkToMac") {
        guard let connection = activeConnection else {
            print("[LinkToMac] Drop/send ignored — no phone connected")
            return
        }
        let fileName = fileURL.lastPathComponent
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let fileSize = attrs[.size] as? Int64 else {
            print("[LinkToMac] Could not read \(fileName) — transfer aborted")
            recordTransfer(ActiveTransferItem(
                id: UUID().uuidString,
                fileName: fileName,
                direction: "Sending to Android",
                totalBytes: 0,
                transferredBytes: 0,
                transport: connectionTransport,
                isFailed: true
            ))
            return
        }

        let transferId = UUID().uuidString // 36 chars
        let transportLabel = connectionTransport

        recordTransfer(ActiveTransferItem(
            id: transferId,
            fileName: fileName,
            direction: "Sending to Android",
            totalBytes: fileSize,
            transferredBytes: 0,
            transport: transportLabel
        ))

        sendEnvelope(LinkEnvelope(
            type: "FILE_TRANSFER_START",
            payload: [
                "transferId": transferId,
                "fileName": fileName,
                "totalBytes": "\(fileSize)",
                "destFolder": destinationFolder
            ]
        ))

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                await MainActor.run {
                    print("[LinkToMac] Could not open \(fileName) for reading — transfer failed")
                    if let idx = self.transfers.firstIndex(where: { $0.id == transferId }) {
                        self.transfers[idx].isFailed = true
                    }
                }
                return
            }
            defer { try? handle.close() }

            let tidBytes = transferId.padding(toLength: 36, withPad: " ", startingAt: 0).data(using: .utf8)!
            var sent: Int64 = 0
            var sendFailed = false
            let chunkSize = 65536

            while true {
                let chunk: Data
                do {
                    chunk = try handle.read(upToCount: chunkSize) ?? Data()
                } catch {
                    print("[LinkToMac] Read error during \(fileName): \(error.localizedDescription)")
                    sendFailed = true
                    break
                }
                if chunk.isEmpty { break }

                var framePayload = Data(tidBytes)
                framePayload.append(chunk)
                let packed = WireFramer.packFrame(type: .fileChunk, payload: framePayload)
                // Await each contentProcessed callback for real backpressure:
                // a multi-GB file can no longer queue unbounded Data buffers.
                let sendError: NWError? = await withCheckedContinuation { continuation in
                    connection.send(content: packed, completion: .contentProcessed { error in
                        continuation.resume(returning: error)
                    })
                }
                if let sendError {
                    print("[LinkToMac] Send error during \(fileName): \(sendError)")
                    sendFailed = true
                    break
                }

                sent += Int64(chunk.count)
                let currentSent = sent
                if currentSent == fileSize || currentSent % (1024 * 1024) == 0 {
                    await MainActor.run {
                        if let idx = self.transfers.firstIndex(where: { $0.id == transferId }) {
                            self.transfers[idx].transferredBytes = currentSent
                        }
                    }
                }
            }

            let didFail = sendFailed
            await MainActor.run {
                // A transfer may finish only on the same live session that
                // carried its chunks, never as a false success after reconnect.
                if didFail || !self.isConnected || self.activeConnection !== connection {
                    if let idx = self.transfers.firstIndex(where: { $0.id == transferId }) {
                        self.transfers[idx].isFailed = true
                    }
                    return
                }
                self.sendEnvelope(LinkEnvelope(
                    type: "FILE_TRANSFER_END",
                    payload: ["transferId": transferId, "fileName": fileName]
                ))
                if let idx = self.transfers.firstIndex(where: { $0.id == transferId }) {
                    self.transfers[idx].isCompleted = true
                }
                if !self.currentDirectoryPath.isEmpty {
                    self.requestDirectoryListing(path: self.currentDirectoryPath)
                }
            }
        }
    }

    func ringPhone() {
        isRingingPhone = true
        sendMediaAction("RING_PHONE")
    }

    func stopRingingPhone() {
        isRingingPhone = false
        sendMediaAction("STOP_RING")
    }

    func sendMediaAction(_ action: String) {
        if action == "RING_PHONE" {
            isRingingPhone = true
        } else if action == "STOP_RING" || action == "STOP_RINGING" {
            isRingingPhone = false
        }
        sendEnvelope(LinkEnvelope(
            type: "MEDIA_ACTION",
            payload: ["action": action]
        ))
    }

    func setStreamMode(_ mode: String) {
        updateStreamMode(mode, optimistic: true)
        if mode == "NONE" {
            self.liveVideoFrame = nil
        }
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: ["mode": mode]
        ))
    }

    /// Single writer for `activeStreamMode`. Optimistic changes (user taps a
    /// stream button) arm a 5 s fallback: if no frame arrives from the phone
    /// after the change, the mode is cleared instead of showing a checkmark
    /// for a stream that never started (T19). Phone-reported changes
    /// (STATUS_UPDATE `streamMode`) land here without re-arming.
    private func updateStreamMode(_ mode: String, optimistic: Bool) {
        activeStreamMode = mode
        streamModeFallbackTask?.cancel()
        streamModeFallbackTask = nil
        guard optimistic, mode != "NONE" else { return }
        let changeDate = Date()
        streamModeFallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, !Task.isCancelled else { return }
            guard self.isConnected, self.activeStreamMode == mode,
                  self.lastFrameArrivalDate < changeDate else { return }
            print("[LinkToMac] No frame arrived 5s after '\(mode)' — clearing optimistic stream mode")
            self.activeStreamMode = "NONE"
        }
    }

    /// Injects a normalized tap (0.0 - 1.0) on the remote Android screen.
    /// Sent over the wire on every transport; the accessibility service on the
    /// phone performs the gesture. (The old adb injection here double-fired
    /// taps on USB now that the wire path is always live.)
    func sendRemoteTap(normalizedX: Double, normalizedY: Double) {
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: [
                "mode": "REMOTE_TAP",
                "x": String(format: "%.4f", normalizedX),
                "y": String(format: "%.4f", normalizedY)
            ]
        ))
    }

    /// Streams a continuous mouse drag on the remote screen.
    /// phase: "began" | "moved" | "ended" | "cancelled".
    func sendRemoteTouch(phase: String, normalizedX: Double, normalizedY: Double) {
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: [
                "mode": "REMOTE_TOUCH",
                "phase": phase,
                "x": String(format: "%.4f", normalizedX),
                "y": String(format: "%.4f", normalizedY)
            ]
        ))
    }

    /// Trackpad-style scroll at a normalized position; deltaY is in
    /// screen-height fractions (positive = finger/content moves down).
    func sendRemoteScroll(normalizedX: Double, normalizedY: Double, deltaY: Double) {
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: [
                "mode": "REMOTE_SCROLL",
                "x": String(format: "%.4f", normalizedX),
                "y": String(format: "%.4f", normalizedY),
                "dy": String(format: "%.4f", deltaY)
            ]
        ))
    }

    /// Injects an Android key code event into the remote device.
    func sendRemoteKeyEvent(_ keyCode: Int) {
        // Wire-only: the phone's accessibility service performs the global
        // action (Home/Back/Recents/Lock). The legacy adb `input keyevent`
        // fallback here double-fired every key on USB now that the wire path
        // is always live — same rationale as the remote-tap fix above.
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: ["mode": "REMOTE_KEY", "keyCode": "\(keyCode)"]
        ))
    }

    // MARK: - Live Audio Playback (Android Mic / Cast)
    private func playPCMFrame(_ pcmData: Data) {
        lastFrameArrivalDate = Date()
        if !audioConfigured {
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
            audioEngine.attach(playerNode)
            audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
            audioConfigured = true
        }
        // The engine can fail to start once (route change, sleep) and must
        // not mute the whole session silently — retry per frame, log failure.
        if !audioEngine.isRunning {
            do {
                try audioEngine.start()
                playerNode.play()
            } catch {
                print("[LinkToMac] Audio engine failed to start: \(error.localizedDescription)")
            }
        }
        let sampleCount = pcmData.count / 2
        guard sampleCount > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)) else { return }

        buffer.frameLength = AVAudioFrameCount(sampleCount)
        if let floatChannel = buffer.floatChannelData?[0] {
            pcmData.withUnsafeBytes { rawBuf in
                let int16Ptr = rawBuf.bindMemory(to: Int16.self)
                for i in 0..<sampleCount {
                    floatChannel[i] = Float(int16Ptr[i]) / 32768.0
                }
            }
            playerNode.scheduleBuffer(buffer, completionHandler: nil)
        }
    }

    // MARK: - Native macOS Notification Dispatch
    /// UNUserNotificationCenter traps with NSInternalInconsistencyException
    /// when the process bundle has no identifier — which is exactly the
    /// `swift build && .build/debug/LinkToMac` developer/CI launch path — so
    /// every use is guarded behind this check.
    private var canUseUserNotifications: Bool { Bundle.main.bundleIdentifier != nil }

    /// macOS notification permission state, surfaced in the Notifications
    /// workspace: when denied, Notification Center silently receives nothing
    /// while the in-app list still fills up — the UI must say so (T17).
    enum MacNotificationAccess: Equatable {
        case unknown
        case granted
        case denied
    }
    @Published var macNotificationAccess: MacNotificationAccess = .unknown

    private func requestMacNotificationPermission() {
        guard canUseUserNotifications else {
            print("[LinkToMac] No bundle identifier (bare binary run) — native notifications skipped")
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            Task { @MainActor in
                self.refreshMacNotificationAccess()
            }
        }
    }

    private func refreshMacNotificationAccess() {
        guard canUseUserNotifications else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            Task { @MainActor in
                switch settings.authorizationStatus {
                case .authorized, .provisional:
                    self.macNotificationAccess = .granted
                case .denied:
                    self.macNotificationAccess = .denied
                default:
                    self.macNotificationAccess = .unknown
                }
            }
        }
    }

    private func postNativeMacNotification(_ item: AndroidNotificationItem) {
        guard canUseUserNotifications else { return }
        // Re-check before every post: the user can flip permission off in
        // System Settings at any time; posting into a denied center is a
        // silent drop.
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                guard let self else { return }
                switch settings.authorizationStatus {
                case .authorized, .provisional:
                    self.macNotificationAccess = .granted
                case .denied:
                    self.macNotificationAccess = .denied
                default:
                    self.macNotificationAccess = .unknown
                }
                guard settings.authorizationStatus == .authorized
                     || settings.authorizationStatus == .provisional else { return }
                let content = UNMutableNotificationContent()
                content.title = "\(item.appName) • \(item.title)"
                content.body = item.body
                content.sound = .default
                let req = UNNotificationRequest(identifier: item.id, content: content, trigger: nil)
                UNUserNotificationCenter.current().add(req) { error in
                    if let error {
                        print("[LinkToMac] Could not post desktop notification: \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    // MARK: - Sleep / Wake Reconnect & Local IP
    private func observeMacWake() {
        // Sleep: tear the live socket down gracefully so the FIN reaches the
        // phone and it can reconnect immediately after wake instead of hanging
        // on a dead socket until its own keepalive gives up. The Pinggy tunnel
        // has its own willSleep/didWake handling (PinggyTunnelManager).
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, let connection = self.activeConnection else { return }
                print("[LinkToMac] System going to sleep — closing phone connection gracefully")
                self.noteDisconnected()
                connection.cancel()
                self.activeConnection = nil
            }
        }

        // Wake: restart the listener and re-advertise Bonjour right away, then
        // chase DHCP with deferred re-checks. A single synchronous address
        // lookup at didWake races the DHCP lease (it often still returns no
        // address, pinning the QR/status to 127.0.0.1 until the next network
        // flap), so the real address is adopted as soon as it lands.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.startServer()
                self.refreshLocalIPAddress()
                ADBBridge.shared.pollUSBDevices()
                self.scheduleWakeIPRechecks()
            }
        }
    }

    /// Deferred IP re-detections after wake (DHCP can take seconds to renew;
    /// Wi-Fi can also roam to a different network while asleep).
    private func scheduleWakeIPRechecks() {
        for delaySeconds in [1.5, 4.0, 8.0, 15.0] {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
                guard let self = self, !Task.isCancelled else { return }
                self.refreshLocalIPAddress()
            }
        }
    }

    /// Re-detects the LAN IP; when it changed (or the listener never came up),
    /// publishes the new address — QR and status facts observe it — and
    /// recreates the listener so Bonjour advertises the fresh interface.
    private func refreshLocalIPAddress() {
        let newIP = Self.detectLocalIPAddress() ?? "127.0.0.1"
        let changed = newIP != localIPAddress
        if changed {
            print("[LinkToMac] Local IP \(localIPAddress) → \(newIP); re-advertising")
            localIPAddress = newIP
        }
        if changed || listener == nil || serverError != nil {
            startServer()
        }
    }

    static func detectLocalIPAddress() -> String? {
        var preferred: String? = nil
        var fallback: String? = nil
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr {
            for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
                let interface = ptr.pointee
                let addrFamily = interface.ifa_addr.pointee.sa_family
                if addrFamily == UInt8(AF_INET) {
                    let name = String(cString: interface.ifa_name)
                    // Prefer standard physical interfaces (Wi-Fi/Ethernet/bridges);
                    // keep any other real interface (USB ethernet en5+, etc.) as a
                    // fallback. Skip loopback and point-to-point VPN tunnels —
                    // peers there can't reach the listener.
                    let isPhysical = name == "en0" || name == "en1" || name.hasPrefix("bridge")
                    let isExcluded = name == "lo0" || name.hasPrefix("lo") || name.hasPrefix("utun") || name.hasPrefix("ppp") || name.hasPrefix("awdl") || name.hasPrefix("llw")
                    if isExcluded { continue }
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                                &hostname, socklen_t(hostname.count),
                                nil, socklen_t(0), NI_NUMERICHOST)
                    let candidate = String(cString: hostname)
                    guard !candidate.hasPrefix("127.") else { continue }
                    if isPhysical {
                        if preferred == nil { preferred = candidate }
                    } else if fallback == nil {
                        fallback = candidate
                    }
                }
            }
            freeifaddrs(ifaddr)
        }
        return preferred ?? fallback
    }
}
