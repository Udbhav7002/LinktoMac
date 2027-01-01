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
        let sessionId: UUID
        var deviceName: String
        var host: String
        var receivedAt = Date()
    }

    // Multi-phone summary list + active selection
    @Published var connectedDevices: [ConnectedPhoneSummary] = []
    @Published var activeSessionId: UUID? = nil

    // Active-phone projected connection state (keeps existing views unchanged)
    @Published var isConnected: Bool = false
    @Published private var connectedDeviceNameBacking: String? = nil
    var connectedDeviceName: String? {
        get { connectedDeviceNameBacking }
        set { connectedDeviceNameBacking = newValue.map(Self.sanitizedDeviceName) }
    }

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

    @Published var connectionTransport: String = "Waiting..."
    @Published var batteryLevel: Int = 0
    @Published var isCharging: Bool = false
    @Published var localIPAddress: String = "127.0.0.1"
    @Published var listenPort: UInt16 = 54921
    @Published var pairingToken: String = ""

    // One-tap pairing queue (tracks the knocking phone's specific session)
    @Published var incomingPairingRequest: PairingRequest? = nil
    @Published var isAwaitingReconnect: Bool = false
    @Published var lastSeenDeviceName: String? = nil
    @Published var lastSeenDate: Date? = nil

    @Published var isRingingPhone: Bool = false
    @Published var serverError: String? = nil
    @Published var notifications: [AndroidNotificationItem] = []
    @Published var mutedApps: Set<String> = [] {
        didSet {
            UserDefaults.standard.set(Array(mutedApps), forKey: "LinkToMac.MutedApps")
            sendMutedAppsSync()
        }
    }
    @Published private(set) var pendingReplyIds: Set<String> = []
    struct FailedSms: Equatable {
        let address: String
        let body: String
    }
    @Published var lastFailedSms: FailedSms? = nil
    @Published var smsThreads: [SmsThreadItem] = []
    @Published var contacts: [AndroidContactItem] = []
    @Published var currentDirectoryPath: String = "/sdcard/Download"
    @Published var remoteFiles: [RemoteFileItem] = []
    @Published var remoteFilesError: String? = nil
    @Published var isStorageAccessRestricted: Bool = false
    @Published var remotePhotos: [RemotePhotoItem] = []
    @Published var remotePhotosError: String? = nil
    @Published var remotePhotosHasMore: Bool = false
    @Published var remotePhotosTotalCount: Int = 0
    var directoryCache: [String: [RemoteFileItem]] {
        get { activeSession?.directoryCache ?? [:] }
        set { activeSession?.directoryCache = newValue }
    }
    @Published var transfers: [ActiveTransferItem] = []
    @Published var callState: IncomingCallState = IncomingCallState()
    @Published var activeCallSessionId: UUID? = nil
    @Published var activeCallDeviceName: String? = nil

    // Media & Live Stream State (projected from active phone)
    @Published var nowPlayingTitle: String = "Nothing Playing"
    @Published var nowPlayingArtist: String = "Android Media Remote"
    @Published var nowPlayingIsPlaying: Bool = false
    @Published var nowPlayingDurationMs: Double = 0
    @Published var nowPlayingPositionMs: Double = 0
    @Published var nowPlayingArt: NSImage? = nil
    @Published var liveVideoFrame: NSImage? = nil
    private var videoStreamGeneration: UInt64 = 0
    @Published var activeStreamMode: String = "NONE"
    @Published var isScreenOffMirror: Bool = false
    @Published var isPhoneAccessibilityEnabled: Bool = true
    @Published var androidScreenWidth: Double = 1080.0
    @Published var androidScreenHeight: Double = 2400.0
    @Published var deviceScreenWidth: Int = 1080
    @Published var deviceScreenHeight: Int = 2400

    private(set) var isActiveConnectionLoopback = false
    private(set) var isActiveConnectionRelay = false

    private var listener: NWListener?
    private var sessions: [UUID: PhoneSession] = [:]
    private var notificationOwner: [String: UUID] = [:]
    private var pendingPairingQueue: [PairingRequest] = []

    nonisolated(unsafe) private var receivedByteCounts: [String: Int64] = [:]
    nonisolated(unsafe) private var failedIncomingTransfers: Set<String> = []
    private let fileWriteQueue = DispatchQueue(label: "linktomac.file.write", qos: .utility)

    private var pendingEncodedFrame: Data?
    private var isVideoDecoderRunning = false

    private static let heartbeatDeadlineSeconds: TimeInterval = 30
    private static let unauthenticatedTimeoutSeconds: TimeInterval = 10
    private static let maxStoredNotifications = 50
    private static let maxStoredTransfers = 25
    private static let maxConnectedSessions = 8

    private let h264Decoder = VideoToolboxH264Decoder()
    private let h264DecodeQueue = DispatchQueue(label: "linktomac.h264.decode", qos: .userInteractive)

    private var activeSession: PhoneSession? {
        guard let id = activeSessionId else { return nil }
        return sessions[id]
    }

    private var trustedSessions: [PhoneSession] {
        sessions.values
            .filter(\.isPeerTrusted)
            .sorted { $0.connectedAt < $1.connectedAt }
    }

    private init() {
        self.localIPAddress = Self.detectLocalIPAddress() ?? "127.0.0.1"
        if let savedName = UserDefaults.standard.string(forKey: "LinkToMacLastDeviceName"), !savedName.isEmpty {
            self.connectedDeviceName = savedName
        }
        if let savedMuted = UserDefaults.standard.array(forKey: "LinkToMac.MutedApps") as? [String] {
            self.mutedApps = Set(savedMuted)
        }
        if let seenName = UserDefaults.standard.string(forKey: "LinkToMacLastSeenName"), !seenName.isEmpty {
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

        ClipboardSyncManager.shared.onSyncEnabledChanged = { [weak self] enabled in
            self?.sendClipboardSyncState(enabled)
        }
        PinggyTunnelManager.shared.onEndpointChanged = { [weak self] host, port, active in
            guard let self else { return }
            guard AuthSessionManager.shared.isSignedIn else { return }
            AuthSessionManager.shared.publishRelaySession(
                active: active,
                host: host,
                port: port,
                token: self.pairingToken
            )
        }
        if !OnboardingStore.shared.mustShowOnboarding(isSignedIn: AuthSessionManager.shared.isSignedIn) {
            NotificationCenterBridge.shared.requestAuthorization()
            startServer()
        }
        observeMacWake()
        startNetworkChangeMonitoring()
    }

    // MARK: - Multi-Phone Management

    func rotatePairingToken() {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let newToken = bytes.map { String(format: "%02x", $0) }.joined()
        self.pairingToken = newToken
        UserDefaults.standard.set(newToken, forKey: "LinkToMacPairingToken")
    }

    func selectActiveDevice(_ id: UUID) {
        guard let session = sessions[id], session.isPeerTrusted else { return }
        guard activeSessionId != id else { return }
        activeSessionId = id
        resetVideoPipeline()
        AudioStreamPlayer.shared.stop()
        AndroidAppsStore.shared.reset()
        MirrorPopOutController.shared.refreshForActiveDevice()
        syncPublishedStateFromActiveSession()
        ADBBridge.shared.deviceScreenWidth = session.deviceScreenWidth
        ADBBridge.shared.deviceScreenHeight = session.deviceScreenHeight
        refreshConnectedDevicesList()
        if session.activeStreamMode == "MIRROR" || session.activeStreamMode == "WEBCAM_BACK" || session.activeStreamMode == "WEBCAM_FRONT" {
            sendEnvelope(LinkEnvelope(type: "STREAM_CONTROL", payload: ["mode": "REFRESH_FRAME"]), to: id)
        }
    }

    func disconnectDevice(_ id: UUID) {
        guard let session = sessions[id] else { return }
        closeSession(session, markDisconnectedIfEmpty: true)
    }

    private func refreshConnectedDevicesList() {
        let trusted = trustedSessions
        connectedDevices = trusted.map { $0.summary() }
        if let current = activeSessionId, sessions[current]?.isPeerTrusted == true {
            isConnected = true
        } else if let next = trusted.first {
            activeSessionId = next.id
            resetVideoPipeline()
            AudioStreamPlayer.shared.stop()
            syncPublishedStateFromActiveSession()
            isConnected = true
        } else {
            activeSessionId = nil
            isConnected = false
        }
        refreshCallOverlay()
    }

    private func syncPublishedStateFromActiveSession() {
        guard let session = activeSession, session.isPeerTrusted else {
            isConnected = false
            isActiveConnectionLoopback = false
            isActiveConnectionRelay = false
            isRingingPhone = false
            nowPlayingTitle = "Nothing Playing"
            nowPlayingArtist = "Android Media Remote"
            nowPlayingIsPlaying = false
            nowPlayingDurationMs = 0
            nowPlayingPositionMs = 0
            nowPlayingArt = nil
            notifications = []
            pendingReplyIds = []
            smsThreads = []
            contacts = []
            remoteFiles = []
            remoteFilesError = nil
            isStorageAccessRestricted = false
            remotePhotos = []
            remotePhotosError = nil
            remotePhotosHasMore = false
            remotePhotosTotalCount = 0
            activeStreamMode = "NONE"
            isPhoneAccessibilityEnabled = true
            connectionTransport = "Disconnected"
            batteryLevel = 0
            isCharging = false
            return
        }

        isConnected = true
        isAwaitingReconnect = false
        isActiveConnectionLoopback = session.isLoopback
        isActiveConnectionRelay = session.isRelay
        connectedDeviceName = session.deviceName
        connectionTransport = session.connectionTransport
        batteryLevel = session.batteryLevel
        isCharging = session.isCharging
        isRingingPhone = session.isRingingPhone
        notifications = session.notifications
        pendingReplyIds = session.pendingReplyIds
        smsThreads = session.smsThreads
        contacts = session.contacts
        currentDirectoryPath = session.currentDirectoryPath
        remoteFiles = session.remoteFiles
        remoteFilesError = session.remoteFilesError
        isStorageAccessRestricted = session.isStorageAccessRestricted
        remotePhotos = session.remotePhotos
        remotePhotosError = session.remotePhotosError
        remotePhotosHasMore = session.remotePhotosHasMore
        remotePhotosTotalCount = session.remotePhotosTotalCount
        nowPlayingTitle = session.nowPlayingTitle
        nowPlayingArtist = session.nowPlayingArtist
        nowPlayingIsPlaying = session.nowPlayingIsPlaying
        nowPlayingDurationMs = session.nowPlayingDurationMs
        nowPlayingPositionMs = session.nowPlayingPositionMs
        nowPlayingArt = session.nowPlayingArt
        activeStreamMode = session.activeStreamMode
        isPhoneAccessibilityEnabled = session.isPhoneAccessibilityEnabled
        androidScreenWidth = session.androidScreenWidth
        androidScreenHeight = session.androidScreenHeight
        deviceScreenWidth = session.deviceScreenWidth
        deviceScreenHeight = session.deviceScreenHeight
    }

    private func refreshCallOverlay() {
        let trusted = trustedSessions
        let ringing = trusted.first { $0.callState.isActive && $0.callState.state == "RINGING" }
        let ongoing = trusted.first { $0.callState.isActive }
        if let target = ringing ?? ongoing {
            activeCallSessionId = target.id
            activeCallDeviceName = target.deviceName ?? "Android device"
            callState = target.callState
        } else {
            activeCallSessionId = nil
            activeCallDeviceName = nil
            callState = IncomingCallState()
        }
    }

    private func resetVideoPipeline() {
        liveVideoFrame = nil
        pendingEncodedFrame = nil
        videoStreamGeneration &+= 1
        h264Decoder.reset()
    }

    private static let declinedCooldownSeconds: TimeInterval = 300
    private var declinedDeviceCooldowns: [String: Date] = [:]

    var canAcceptConnections: Bool {
        AuthSessionManager.shared.isSignedIn &&
            !OnboardingStore.shared.mustShowOnboarding(isSignedIn: AuthSessionManager.shared.isSignedIn)
    }

    /// True while signed in on Step 5 (pairing) so the user can pair during onboarding
    /// without opening the listener on Step 1 or Step 2.
    var canListenForPairing: Bool {
        AuthSessionManager.shared.isSignedIn &&
            (OnboardingStore.shared.step == .pairing ||
             !OnboardingStore.shared.mustShowOnboarding(isSignedIn: true))
    }

    // MARK: - Server & Bonjour mDNS
    func startServerIfNeeded() {
        guard canListenForPairing else { return }
        if listener == nil { startServer() }
    }

    func stopServer() {
        serverRetryTimer?.invalidate()
        serverRetryTimer = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        PinggyTunnelManager.shared.stopTunnel()
        pendingPairingQueue.removeAll()
        incomingPairingRequest = nil
        let all = Array(sessions.values)
        for s in all {
            closeSession(s, markDisconnectedIfEmpty: false)
        }
    }

    func clearDeclineCooldowns() {
        declinedDeviceCooldowns.removeAll()
    }

    func startServer() {
        guard canListenForPairing else {
            print("[LinkToMac] Skipping server start until signed in and ready to pair")
            return
        }
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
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

            let hostName = OnboardingStore.shared.effectiveMacName
            newListener.service = NWListener.Service(
                name: "LinkToMac-\(hostName)",
                type: "_linktomac._tcp"
            )

            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, self.listener === newListener else {
                        connection.cancel()
                        return
                    }
                    self.acceptConnection(connection)
                }
            }

            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self = self, self.listener === newListener else { return }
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
            // Always keep remote relay running silently so devices stay linked across Wi-Fi & mobile data.
            if !PinggyTunnelManager.shared.isRunning && !PinggyTunnelManager.shared.isConnecting {
                PinggyTunnelManager.shared.startTunnel()
            }
        } catch {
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
    private var pathMonitor: NWPathMonitor?
    private var networkRefreshTask: Task<Void, Never>?

    private func startNetworkChangeMonitoring() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.networkRefreshTask?.cancel()
                self.networkRefreshTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard let self = self, !Task.isCancelled else { return }
                    let newIP = Self.detectLocalIPAddress() ?? "127.0.0.1"
                    if newIP != self.localIPAddress {
                        print("[LinkToMac] Network changed — IP \(self.localIPAddress) → \(newIP); re-advertising")
                        self.localIPAddress = newIP
                        if self.canListenForPairing {
                            self.startServer()
                        }
                    }
                }
            }
        }
        monitor.start(queue: .main)
        self.pathMonitor = monitor
    }

    private func acceptConnection(_ connection: NWConnection) {
        // Hard security gate: ignore all incoming sockets before sign-in / pairing step.
        guard canListenForPairing else {
            connection.cancel()
            return
        }
        // Guard against unbounded sockets while allowing multiple phones at once.
        if sessions.count >= Self.maxConnectedSessions {
            if let stale = sessions.values.first(where: { !$0.isPeerTrusted && !$0.hasReceivedAnyData })
                ?? sessions.values.filter({ !$0.isPeerTrusted }).min(by: { $0.connectedAt < $1.connectedAt }) {
                closeSession(stale, markDisconnectedIfEmpty: false)
            } else {
                connection.cancel()
                return
            }
        }

        let endpointStr = "\(connection.endpoint)"
        let host: String
        let isLoopback: Bool
        if case .hostPort(let epHost, _) = connection.endpoint {
            switch epHost {
            case .ipv4(let v4):
                host = v4.debugDescription
                isLoopback = v4.isLoopback
            case .ipv6(let v6):
                host = v6.debugDescription
                isLoopback = v6.isLoopback
            case .name(let name, _):
                host = name
                isLoopback = (name.lowercased() == "localhost")
            @unknown default:
                host = endpointStr
                isLoopback = false
            }
        } else {
            host = endpointStr
            isLoopback = false
        }
        let isRelay = isLoopback && PinggyTunnelManager.shared.isRunning

        let session = PhoneSession(
            connection: connection,
            endpointHost: host,
            isLoopback: isLoopback,
            isRelay: isRelay
        )
        sessions[session.id] = session

        connection.stateUpdateHandler = { [weak self, weak session] state in
            Task { @MainActor in
                guard let self = self, let session = session else { return }
                guard self.sessions[session.id] === session else { return }
                switch state {
                case .ready:
                    session.isReady = true
                    session.lastReceiveDate = Date()
                    self.startHeartbeatWatchdog(for: session)
                    if !session.isPeerTrusted {
                        self.startUnauthenticatedTimeout(for: session)
                    } else if self.activeSessionId == nil {
                        self.activeSessionId = session.id
                        self.syncPublishedStateFromActiveSession()
                        self.refreshConnectedDevicesList()
                    }
                    self.sendHello(to: session)
                    self.readNextChunk(from: session)
                case .failed, .cancelled:
                    self.closeSession(session, markDisconnectedIfEmpty: true)
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func closeSession(_ session: PhoneSession, markDisconnectedIfEmpty: Bool) {
        guard sessions[session.id] === session else { return }
        let wasActive = (activeSessionId == session.id)
        let lastName = session.deviceName

        sessions.removeValue(forKey: session.id)
        session.cancelTimers()
        session.connection.cancel()

        // Drop pending pairing requests belonging to this vanished session.
        pendingPairingQueue.removeAll { $0.sessionId == session.id }
        if incomingPairingRequest?.sessionId == session.id {
            incomingPairingRequest = nil
            presentNextPairingRequestIfAny()
        }

        // Clean notification ownership records pointing at this session.
        notificationOwner = notificationOwner.filter { $0.value != session.id }

        // Close any mid-flight incoming files owned by this session.
        if !session.incomingFileHandles.isEmpty {
            let openHandles = session.incomingFileHandles
            let sidPrefix = "\(session.id.uuidString):"
            session.incomingFileHandles.removeAll()
            fileWriteQueue.async { [weak self] in
                for (tid, entry) in openHandles {
                    let key = sidPrefix + tid
                    try? entry.handle.close()
                    try? FileManager.default.removeItem(at: entry.url)
                    self?.receivedByteCounts.removeValue(forKey: key)
                    self?.failedIncomingTransfers.remove(key)
                }
            }
            for (tid, _) in openHandles {
                if let idx = transfers.firstIndex(where: { $0.id == tid }) {
                    transfers[idx].isFailed = true
                }
            }
        }

        if wasActive {
            resetVideoPipeline()
            AudioStreamPlayer.shared.stop()
            activeSessionId = nil
        }

        refreshConnectedDevicesList()

        if sessions.values.contains(where: \.isPeerTrusted) {
            if wasActive {
                syncPublishedStateFromActiveSession()
            }
        } else if markDisconnectedIfEmpty {
            syncPublishedStateFromActiveSession()
            if let name = lastName ?? connectedDeviceName {
                isAwaitingReconnect = true
                lastSeenDeviceName = name
                lastSeenDate = Date()
                UserDefaults.standard.set(name, forKey: "LinkToMacLastSeenName")
                UserDefaults.standard.set(Date(), forKey: "LinkToMacLastSeenAt")
            }
        }
    }

    // MARK: - Half-open watchdog (per phone)
    private func startHeartbeatWatchdog(for session: PhoneSession) {
        session.heartbeatWatchdog?.invalidate()
        let timer = Timer(timeInterval: 10.0, repeats: true) { [weak self, weak session] _ in
            Task { @MainActor in
                guard let self, let session else { return }
                self.checkHeartbeatDeadline(for: session)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        session.heartbeatWatchdog = timer
    }

    private func checkHeartbeatDeadline(for session: PhoneSession) {
        guard sessions[session.id] === session, session.isReady else { return }
        let elapsed = Date().timeIntervalSince(session.lastReceiveDate)
        guard elapsed > Self.heartbeatDeadlineSeconds else { return }
        print("[LinkToMac] No data from '\(session.deviceName ?? session.endpointHost)' for \(Int(elapsed))s — closing stale session")
        closeSession(session, markDisconnectedIfEmpty: true)
    }

    // MARK: - One-tap pairing (per knocking session)
    private var pairingRequestTimeoutSeconds: Double {
        let stored = UserDefaults.standard.double(forKey: "LinkToMacPairingRequestTimeout")
        return stored > 0 ? stored : 45.0
    }

    private func isOnDeclineCooldown(key: String) -> Bool {
        if let until = declinedDeviceCooldowns[key] {
            if Date() < until { return true }
            declinedDeviceCooldowns.removeValue(forKey: key)
        }
        return false
    }

    private func sendPairDeclined(to session: PhoneSession, reason: String) {
        guard session.isReady, let data = WireFramer.packJSON(LinkEnvelope(type: "PAIR_DECLINED", payload: [
            "reason": reason,
            "macName": OnboardingStore.shared.effectiveMacName
        ])) else { return }
        session.connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func startPairingTimeout(for session: PhoneSession) {
        session.pairingRequestTimeout?.cancel()
        session.pairingRequestTimeout = Task { [weak self, weak session] in
            let seconds = self?.pairingRequestTimeoutSeconds ?? 45.0
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, let session, !Task.isCancelled else { return }
            if self.incomingPairingRequest?.sessionId == session.id {
                self.declinePairingRequest(applyCooldown: false)
            } else if self.pendingPairingQueue.contains(where: { $0.sessionId == session.id }) {
                self.closeSession(session, markDisconnectedIfEmpty: true)
            }
        }
    }

    private func beginPairingRequest(for session: PhoneSession, deviceName: String) {
        let dedupeKey = session.remoteDeviceId ?? (session.isLoopback ? session.id.uuidString : session.endpointHost)
        if incomingPairingRequest.map({ sessions[$0.sessionId]?.remoteDeviceId ?? (sessions[$0.sessionId]?.isLoopback == true ? $0.sessionId.uuidString : $0.host) }) == dedupeKey {
            return
        }
        if pendingPairingQueue.contains(where: { (sessions[$0.sessionId]?.remoteDeviceId ?? (sessions[$0.sessionId]?.isLoopback == true ? $0.sessionId.uuidString : $0.host)) == dedupeKey }) {
            return
        }
        session.unauthenticatedTimeoutTask?.cancel()
        session.unauthenticatedTimeoutTask = nil
        let request = PairingRequest(
            sessionId: session.id,
            deviceName: Self.sanitizedDeviceName(deviceName),
            host: session.endpointHost
        )

        if incomingPairingRequest == nil {
            incomingPairingRequest = request
            startPairingTimeout(for: session)
        } else if incomingPairingRequest?.sessionId != session.id,
                  !pendingPairingQueue.contains(where: { $0.sessionId == session.id }) {
            pendingPairingQueue.append(request)
        }
    }

    private func presentNextPairingRequestIfAny() {
        while !pendingPairingQueue.isEmpty {
            let next = pendingPairingQueue.removeFirst()
            if let session = sessions[next.sessionId] {
                incomingPairingRequest = next
                startPairingTimeout(for: session)
                return
            }
        }
    }

    func acceptPairingRequest() {
        guard let request = incomingPairingRequest,
              let session = sessions[request.sessionId] else {
            incomingPairingRequest = nil
            presentNextPairingRequestIfAny()
            return
        }
        session.pairingRequestTimeout?.cancel()
        session.pairingRequestTimeout = nil
        session.unauthenticatedTimeoutTask?.cancel()
        session.unauthenticatedTimeoutTask = nil
        session.isPeerTrusted = true

        var acceptPayload: [String: String] = [
            "pairToken": pairingToken,
            "macName": OnboardingStore.shared.effectiveMacName
        ]
        if let uid = AuthSessionManager.shared.currentUser?.uid, !uid.isEmpty {
            acceptPayload["accountUid"] = uid
        }
        sendEnvelope(LinkEnvelope(type: "PAIR_ACCEPTED", payload: acceptPayload), to: session.id)

        incomingPairingRequest = nil
        if let env = session.heldHelloEnvelope {
            session.heldHelloEnvelope = nil
            applyHelloPayload(env, for: session)
        } else {
            promoteTrustedSession(session)
        }
        presentNextPairingRequestIfAny()
    }

    func declinePairingRequest(applyCooldown: Bool = true) {
        guard let request = incomingPairingRequest else { return }
        incomingPairingRequest = nil
        if let session = sessions[request.sessionId] {
            if applyCooldown, let cooldownKey = session.remoteDeviceId ?? (session.isLoopback ? nil : session.endpointHost) {
                declinedDeviceCooldowns[cooldownKey] = Date().addingTimeInterval(Self.declinedCooldownSeconds)
            }
            sendPairDeclined(to: session, reason: "user_declined")
            Task { @MainActor [weak self, weak session] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, let session else { return }
                self.closeSession(session, markDisconnectedIfEmpty: true)
            }
        }
        presentNextPairingRequestIfAny()
    }

    private func startUnauthenticatedTimeout(for session: PhoneSession) {
        session.unauthenticatedTimeoutTask?.cancel()
        session.unauthenticatedTimeoutTask = Task { [weak self, weak session] in
            try? await Task.sleep(nanoseconds: UInt64(Self.unauthenticatedTimeoutSeconds * 1_000_000_000))
            guard let self, let session, !Task.isCancelled else { return }
            guard self.sessions[session.id] === session,
                  !session.isPeerTrusted,
                  self.incomingPairingRequest?.sessionId != session.id,
                  !self.pendingPairingQueue.contains(where: { $0.sessionId == session.id }) else { return }
            print("[LinkToMac] Closing idle unauthenticated connection after \(Int(Self.unauthenticatedTimeoutSeconds))s")
            self.closeSession(session, markDisconnectedIfEmpty: true)
        }
    }

    // MARK: - Socket Framing
    private func readNextChunk(from session: PhoneSession) {
        let connection = session.connection
        connection.receive(minimumIncompleteLength: 1, maximumLength: 131072) { [weak self, weak session] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, let session else { return }
                guard self.sessions[session.id] === session else { return }
                if let data = data, !data.isEmpty {
                    session.hasReceivedAnyData = true
                    session.lastReceiveDate = Date()
                    session.receiveBuffer.append(data)
                    self.processReceiveBuffer(for: session)
                }
                if isComplete || error != nil {
                    self.closeSession(session, markDisconnectedIfEmpty: true)
                    return
                }
                self.readNextChunk(from: session)
            }
        }
    }

    private func processReceiveBuffer(for session: PhoneSession) {
        let maxFramePayloadBytes = 16 * 1024 * 1024
        while session.receiveBuffer.count >= 5 {
            let b = [UInt8](session.receiveBuffer.prefix(5))
            let length = (Int(b[0]) << 24) | (Int(b[1]) << 16) | (Int(b[2]) << 8) | Int(b[3])
            let frameTypeByte = b[4]

            if length > maxFramePayloadBytes {
                print("[ConnectionManager] Frame length \(length) exceeds \(maxFramePayloadBytes) byte cap — dropping desynchronized session")
                session.receiveBuffer.removeAll()
                closeSession(session, markDisconnectedIfEmpty: true)
                return
            }

            let totalFrameSize = 5 + length
            guard session.receiveBuffer.count >= totalFrameSize else { break }
            let payload = session.receiveBuffer.subdata(in: 5..<totalFrameSize)
            session.receiveBuffer.removeSubrange(0..<totalFrameSize)

            guard let frameType = WireFrameType(rawValue: frameTypeByte) else { continue }
            if frameType != .jsonControl && !session.isPeerTrusted { continue }
            switch frameType {
            case .jsonControl:
                handleJSONPayload(payload, for: session)
            case .fileChunk:
                handleBinaryFileChunk(payload, for: session)
            case .videoFrame:
                guard session.id == activeSessionId else { break }
                handleVideoFramePayload(payload, for: session)
            case .videoH264:
                guard session.id == activeSessionId else { break }
                guard session.activeStreamMode == "MIRROR" || session.activeStreamMode == "WEBCAM_BACK" || session.activeStreamMode == "WEBCAM_FRONT" else {
                    break
                }
                session.lastFrameArrivalDate = Date()
                let gen = videoStreamGeneration
                let sid = session.id
                let decoder = h264Decoder
                h264DecodeQueue.async { [weak self] in
                    decoder.decode(annexBData: payload) { [weak self] img in
                        Task { @MainActor in
                            guard let self,
                                  self.activeSessionId == sid,
                                  self.videoStreamGeneration == gen,
                                  self.activeStreamMode == "MIRROR" || self.activeStreamMode == "WEBCAM_BACK" || self.activeStreamMode == "WEBCAM_FRONT" else {
                                return
                            }
                            self.liveVideoFrame = img
                        }
                    }
                }
            case .audioFrame:
                guard session.id == activeSessionId else { break }
                session.lastFrameArrivalDate = Date()
                AudioStreamPlayer.shared.playPCMFrame(payload)
            }
        }
    }

    // MARK: - Video Frame Decode (off the main thread)
    private func handleVideoFramePayload(_ payload: Data, for session: PhoneSession) {
        guard session.activeStreamMode == "MIRROR" || session.activeStreamMode == "WEBCAM_BACK" || session.activeStreamMode == "WEBCAM_FRONT" else {
            return
        }
        session.lastFrameArrivalDate = Date()
        pendingEncodedFrame = payload
        guard !isVideoDecoderRunning else { return }
        isVideoDecoderRunning = true
        Task.detached(priority: .userInitiated) { [weak self] in
            while let self = self {
                guard let (frameData, frameGen, frameSessionId) = await self.takePendingEncodedFrameWithGen() else { break }
                if let img = NSImage(data: frameData) {
                    await MainActor.run {
                        guard self.activeSessionId == frameSessionId,
                              self.videoStreamGeneration == frameGen,
                              self.activeStreamMode == "MIRROR" || self.activeStreamMode == "WEBCAM_BACK" || self.activeStreamMode == "WEBCAM_FRONT" else {
                            return
                        }
                        self.liveVideoFrame = img
                    }
                }
            }
        }
    }

    @MainActor
    private func takePendingEncodedFrameWithGen() -> (Data, UInt64, UUID?)? {
        guard let payload = pendingEncodedFrame else {
            isVideoDecoderRunning = false
            return nil
        }
        pendingEncodedFrame = nil
        return (payload, videoStreamGeneration, activeSessionId)
    }

    // MARK: - Handle Incoming JSON Commands
    private func resolveDeviceKey(for session: PhoneSession, env: LinkEnvelope) -> String {
        if let rawId = env.payload["deviceId"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawId.isEmpty {
            return "id:\(rawId)"
        }
        let name = Self.sanitizedDeviceName(env.payload["deviceName"] ?? session.deviceName ?? "Android device")
        return "legacy:\(name)|\(session.endpointHost)"
    }

    /// Ensures a newly-trusted phone replaces any stale socket for the SAME
    /// physical phone (matching `deviceKey`) without touching any other phone.
    private func promoteTrustedSession(_ session: PhoneSession) {
        let duplicates = sessions.values.filter { $0.id != session.id && $0.isPeerTrusted && $0.deviceKey == session.deviceKey }
        var shouldBecomeActive = (activeSessionId == nil)
        for dup in duplicates {
            if activeSessionId == dup.id {
                shouldBecomeActive = true
            }
            closeSession(dup, markDisconnectedIfEmpty: false)
        }
        if shouldBecomeActive {
            activeSessionId = session.id
        }
        refreshConnectedDevicesList()
        if session.id == activeSessionId {
            syncPublishedStateFromActiveSession()
        }
    }

    private func applyHelloPayload(_ env: LinkEnvelope, for session: PhoneSession) {
        session.deviceKey = resolveDeviceKey(for: session, env: env)
        if let name = env.payload["deviceName"] {
            session.deviceName = Self.sanitizedDeviceName(name)
            UserDefaults.standard.set(session.deviceName, forKey: "LinkToMacLastDeviceName")
        }
        if let batStr = env.payload["battery"], let bat = Int(batStr) {
            session.batteryLevel = bat
        }
        if let chg = env.payload["charging"] {
            session.isCharging = (chg == "true")
        }
        if let trans = env.payload["transport"] {
            if trans == "Remote Relay" {
                session.isRelay = true
                session.connectionTransport = "Remote Relay"
            } else if trans == "USB" {
                session.isRelay = false
                session.connectionTransport = "USB"
            } else if session.isRelay {
                session.connectionTransport = "Remote Relay"
            } else if session.isLoopback {
                session.connectionTransport = "USB"
            } else {
                session.connectionTransport = trans
            }
        }
        if let track = env.payload["mediaTitle"] {
            if track.isEmpty || track == "Nothing Playing" {
                session.nowPlayingTitle = "Nothing Playing"
                session.nowPlayingArtist = "Android Media Remote"
                session.nowPlayingIsPlaying = false
                session.nowPlayingDurationMs = 0
                session.nowPlayingPositionMs = 0
                session.nowPlayingArt = nil
                session.lastNowPlayingArtBase64 = ""
            } else {
                session.nowPlayingTitle = track
                session.nowPlayingArtist = env.payload["mediaArtist"] ?? "Android Media"
            }
        }
        if let playing = env.payload["mediaIsPlaying"] {
            session.nowPlayingIsPlaying = (playing == "true")
        }
        if let durStr = env.payload["mediaDurationMs"], let dur = Double(durStr) {
            session.nowPlayingDurationMs = max(0, dur)
        }
        if let posStr = env.payload["mediaPositionMs"], let pos = Double(posStr) {
            session.nowPlayingPositionMs = max(0, pos)
        }
        if let artB64 = env.payload["mediaAlbumArt"], artB64 != session.lastNowPlayingArtBase64 {
            session.lastNowPlayingArtBase64 = artB64
            if artB64.isEmpty {
                session.nowPlayingArt = nil
            } else if let data = Data(base64Encoded: artB64, options: .ignoreUnknownCharacters) {
                session.nowPlayingArt = NSImage(data: data)
            } else {
                session.nowPlayingArt = nil
            }
        }
        if let acc = env.payload["accessibilityOn"] {
            session.isPhoneAccessibilityEnabled = (acc == "true")
        }
        if let mode = env.payload["streamMode"], !mode.isEmpty {
            updateStreamMode(mode, optimistic: false, for: session)
        }
        if let wStr = env.payload["screenWidth"], let w = Double(wStr), w > 0 {
            session.androidScreenWidth = w
            session.deviceScreenWidth = Int(w)
            if session.id == activeSessionId {
                ADBBridge.shared.deviceScreenWidth = Int(w)
            }
        }
        if let hStr = env.payload["screenHeight"], let h = Double(hStr), h > 0 {
            session.androidScreenHeight = h
            session.deviceScreenHeight = Int(h)
            if session.id == activeSessionId {
                ADBBridge.shared.deviceScreenHeight = Int(h)
            }
        }

        if env.type == "HELLO" {
            promoteTrustedSession(session)
            requestDirectoryListing(path: session.currentDirectoryPath, for: session.id)
            requestPhotosList(for: session.id)
            requestSmsAndContacts(for: session.id)
            sendMutedAppsSync(to: session.id)
            sendClipboardSyncState(ClipboardSyncManager.shared.isSyncEnabled, to: session.id)
        } else {
            refreshConnectedDevicesList()
            if session.id == activeSessionId {
                syncPublishedStateFromActiveSession()
            }
        }
    }

    private func handleJSONPayload(_ data: Data, for session: PhoneSession) {
        guard let env = try? JSONDecoder().decode(LinkEnvelope.self, from: data) else {
            let preview = String(data: data.prefix(240), encoding: .utf8) ?? "<binary>"
            print("[LinkToMac] Dropped malformed JSON envelope: \(preview)")
            return
        }

        if !session.isPeerTrusted && env.type != "HELLO" {
            print("[LinkToMac] Ignored \(env.type) from an unapproved peer")
            return
        }

        switch env.type {
        case "HELLO", "STATUS_UPDATE":
            if env.type == "HELLO" && !session.isPeerTrusted {
                let myUid = AuthSessionManager.shared.currentUser?.uid ?? ""
                let peerUid = env.payload["accountUid"] ?? ""
                let peerDeviceId = env.payload["deviceId"] ?? ""
                session.accountUid = peerUid.isEmpty ? nil : peerUid
                session.remoteDeviceId = peerDeviceId.isEmpty ? nil : peerDeviceId

                // Strict same-account security gate: never prompt or connect devices on another account.
                guard canListenForPairing, !myUid.isEmpty, !peerUid.isEmpty, peerUid == myUid else {
                    print("[LinkToMac] Rejected HELLO: account mismatch or not ready (peerUid empty=\(peerUid.isEmpty))")
                    sendPairDeclined(to: session, reason: myUid.isEmpty ? "not_ready" : "account_mismatch")
                    if let key = peerDeviceId.isEmpty ? (session.isLoopback ? nil : session.endpointHost) : peerDeviceId {
                        declinedDeviceCooldowns[key] = Date().addingTimeInterval(60)
                    }
                    Task { @MainActor [weak self, weak session] in
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        guard let self, let session else { return }
                        self.closeSession(session, markDisconnectedIfEmpty: false)
                    }
                    return
                }

                if let cooldownKey = peerDeviceId.isEmpty ? (session.isLoopback ? nil : session.endpointHost) : peerDeviceId,
                   isOnDeclineCooldown(key: cooldownKey) {
                    sendPairDeclined(to: session, reason: "cooldown")
                    Task { @MainActor [weak self, weak session] in
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        guard let self, let session else { return }
                        self.closeSession(session, markDisconnectedIfEmpty: false)
                    }
                    return
                }

                let presented = env.payload["pairToken"] ?? ""
                if !pairingToken.isEmpty && presented == pairingToken {
                    session.isPeerTrusted = true
                    session.unauthenticatedTimeoutTask?.cancel()
                    session.unauthenticatedTimeoutTask = nil
                    sendHello(to: session)
                } else {
                    session.heldHelloEnvelope = env
                    beginPairingRequest(for: session, deviceName: env.payload["deviceName"] ?? "")
                    return
                }
            }
            applyHelloPayload(env, for: session)
            sendEnvelope(LinkEnvelope(type: "STATUS_ACK", payload: ["ok": "true"]), to: session.id)

        case "PAIR_ACCEPTED_ACK":
            break

        case "NOTIFICATION_POSTED":
            if let items = env.notifications {
                let multiPhone = connectedDevices.count > 1
                for item in items {
                    guard !mutedApps.contains(item.packageName) else { continue }
                    session.notifications.removeAll { $0.id == item.id }
                    session.notifications.insert(item, at: 0)
                    if session.notifications.count > Self.maxStoredNotifications {
                        session.notifications.removeLast(session.notifications.count - Self.maxStoredNotifications)
                    }
                    let scopedKey = "\(session.id.uuidString)::\(item.id)"
                    notificationOwner[scopedKey] = session.id
                    NotificationCenterBridge.shared.post(
                        item: item,
                        muted: mutedApps.contains(item.packageName),
                        deviceName: multiPhone ? session.deviceName : nil,
                        sessionId: session.id.uuidString
                    )
                }
                if session.id == activeSessionId {
                    self.notifications = session.notifications
                }
                refreshConnectedDevicesList()
            }

        case "NOTIFICATION_REMOVED":
            if let id = env.payload["id"] {
                let scopedKey = "\(session.id.uuidString)::\(id)"
                session.notifications.removeAll { $0.id == id }
                notificationOwner.removeValue(forKey: scopedKey)
                NotificationCenterBridge.shared.removeDelivered(ids: [scopedKey, id])
                if session.id == activeSessionId {
                    self.notifications = session.notifications
                }
                refreshConnectedDevicesList()
            }

        case "SMS_THREADS_SYNC":
            if let threads = env.smsThreads {
                var merged = threads
                for local in session.smsThreads {
                    if let idx = merged.firstIndex(where: { $0.address == local.address }) {
                        // Preserve optimistic pending/failed outgoing bubbles not yet persisted on Android.
                        let existingIds = Set(merged[idx].messages.map(\.id))
                        let pending = local.messages.filter {
                            ($0.deliveryState == "pending" || $0.deliveryState == "failed") && !existingIds.contains($0.id)
                        }
                        if !pending.isEmpty {
                            merged[idx].messages.append(contentsOf: pending)
                        }
                    } else {
                        merged.append(local)
                    }
                }
                session.smsThreads = merged
            }
            if let contactList = env.contacts {
                var seenIds = Set<String>()
                var seenNameNumber = Set<String>()
                session.contacts = contactList.filter { contact in
                    guard seenIds.insert(contact.id).inserted else { return false }
                    let digits = contact.phoneNumber.filter(\.isNumber)
                    if !digits.isEmpty {
                        let nameKey = contact.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        let numberKey = digits.count >= 10 ? String(digits.suffix(10)) : digits
                        if !seenNameNumber.insert("\(nameKey)|\(numberKey)").inserted {
                            return false
                        }
                    }
                    return true
                }
            }
            if session.id == activeSessionId {
                self.smsThreads = session.smsThreads
                self.contacts = session.contacts
            }

        case "SMS_SENT", "SMS_FAILED":
            guard let msgId = env.payload["msgId"] else { return }
            let state = env.type == "SMS_SENT" ? "sent" : "failed"
            updateSmsDelivery(msgId: msgId, state: state, in: session)
            if session.id == activeSessionId {
                self.smsThreads = session.smsThreads
                if state == "failed", let (address, body) = smsMessageContent(msgId: msgId, in: session) {
                    lastFailedSms = FailedSms(address: address, body: body)
                }
            }

        case "NOTIFICATION_REPLY_ACK":
            if let id = env.payload["id"] {
                session.pendingReplyIds.remove(id)
                if env.payload["ok"] == "true", let text = session.pendingReplies.removeValue(forKey: id),
                   let idx = session.notifications.firstIndex(where: { $0.id == id }) {
                    session.notifications[idx].replySentText = text
                } else {
                    session.pendingReplies.removeValue(forKey: id)
                }
                if session.id == activeSessionId {
                    self.pendingReplyIds = session.pendingReplyIds
                    self.notifications = session.notifications
                }
            }

        case "CALL_STATE":
            let state = env.payload["state"] ?? "IDLE"
            let number = env.payload["number"] ?? "Unknown"
            let name = env.payload["contactName"] ?? number
            session.callState = IncomingCallState(
                isActive: state != "IDLE",
                state: state,
                phoneNumber: number,
                contactName: name,
                isMuted: env.payload["isMuted"] == "true"
            )
            refreshCallOverlay()
            refreshConnectedDevicesList()

        case "CLIPBOARD_SYNC":
            let content = env.payload["content"] ?? ""
            // Derive isUrl strictly from web URL validation — never trust peer-supplied isUrl flag.
            let isUrl = ClipboardSyncManager.isValidWebURL(content)
            let kind = env.payload["kind"]
            let imageBase64 = env.payload["imageBase64"]
            let fileName = env.payload["fileName"]
            if !content.isEmpty || (kind == "image" && imageBase64 != nil) {
                ClipboardSyncManager.shared.applyIncomingFromAndroid(
                    content: content,
                    isUrl: isUrl,
                    kind: kind,
                    imageBase64: imageBase64,
                    fileName: fileName,
                    relaySourceSessionId: session.id,
                    relayEnvelope: env
                )
            }

        case "URL_HANDOFF":
            if let urlStr = env.payload["url"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               ClipboardSyncManager.isValidWebURL(urlStr),
               let url = URL(string: urlStr) {
                NSWorkspace.shared.open(url)
            }

        case "FILE_LIST_RES":
            let resolvedPath = env.payload["path"]
            if let path = resolvedPath {
                session.currentDirectoryPath = path
            }
            let error = env.payload["error"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            session.remoteFilesError = (error?.isEmpty == false) ? error : nil
            session.isStorageAccessRestricted = env.payload["accessRestricted"] == "true"
            if let files = env.files {
                let sorted = files.sorted {
                    if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                session.remoteFiles = sorted
                if let path = resolvedPath {
                    let key = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
                    session.directoryCache[key] = sorted
                }
            }
            if session.id == activeSessionId {
                self.currentDirectoryPath = session.currentDirectoryPath
                self.remoteFilesError = session.remoteFilesError
                self.isStorageAccessRestricted = session.isStorageAccessRestricted
                self.remoteFiles = session.remoteFiles
            }

        case "PHOTOS_LIST_RES":
            let photoError = env.payload["error"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            session.remotePhotosError = (photoError?.isEmpty == false) ? photoError : nil
            session.remotePhotosHasMore = env.payload["hasMore"] == "true"
            if let photos = env.photos {
                let offset = Int(env.payload["offset"] ?? "0") ?? 0
                if offset > 0 {
                    var combined = session.remotePhotos
                    let existingIds = Set(combined.map(\.id))
                    for item in photos where !existingIds.contains(item.id) {
                        combined.append(item)
                    }
                    session.remotePhotos = combined
                } else {
                    session.remotePhotos = photos
                }
                if let total = Int(env.payload["totalCount"] ?? ""), total > 0 {
                    session.remotePhotosTotalCount = total
                } else {
                    session.remotePhotosTotalCount = session.remotePhotos.count
                }
            }
            if session.id == activeSessionId {
                self.remotePhotosError = session.remotePhotosError
                self.remotePhotosHasMore = session.remotePhotosHasMore
                self.remotePhotos = session.remotePhotos
                self.remotePhotosTotalCount = session.remotePhotosTotalCount
            }

        case "APP_LIST_RES":
            if session.id == activeSessionId {
                AndroidAppsStore.shared.handleAppListResponse(env.apps ?? [])
            }

        case "FILE_TRANSFER_START":
            guard let tid = env.payload["transferId"],
                  let fileName = env.payload["fileName"],
                  let sizeStr = env.payload["totalBytes"],
                  let totalBytes = Int64(sizeStr),
                  totalBytes >= -1 else { return }

            guard let downloadsBase = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
                print("[LinkToMac] Downloads directory unavailable")
                return
            }
            let downloadsDir = downloadsBase.appendingPathComponent("LinkToMac", isDirectory: true)
            try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
            let safeName = (fileName as NSString).lastPathComponent
            let baseName = (safeName.isEmpty || safeName == "." || safeName == "..")
                ? "incoming-\(Int(Date().timeIntervalSince1970 * 1000)).bin"
                : safeName
            let destURL = Self.uniqueDestinationURL(in: downloadsDir, fileName: baseName)
            let transportLabel = transferTransportLabel(for: session)
            let transferKey = "\(session.id.uuidString):\(tid)"
            if let existing = session.incomingFileHandles.removeValue(forKey: tid) {
                fileWriteQueue.async {
                    try? existing.handle.close()
                    try? FileManager.default.removeItem(at: existing.url)
                }
            }
            FileManager.default.createFile(atPath: destURL.path, contents: nil)
            if let handle = try? FileHandle(forWritingTo: destURL) {
                session.incomingFileHandles[tid] = (destURL, handle, totalBytes)
                fileWriteQueue.async { [weak self] in
                    self?.receivedByteCounts[transferKey] = 0
                    self?.failedIncomingTransfers.remove(transferKey)
                }
                recordTransfer(ActiveTransferItem(
                    id: tid,
                    fileName: destURL.lastPathComponent,
                    direction: "Receiving from Android",
                    totalBytes: max(0, totalBytes),
                    transferredBytes: 0,
                    transport: transportLabel
                ))
            } else {
                print("[LinkToMac] Could not open \(destURL.path) for writing — incoming transfer dropped")
                recordTransfer(ActiveTransferItem(
                    id: tid,
                    fileName: destURL.lastPathComponent,
                    direction: "Receiving from Android",
                    totalBytes: max(0, totalBytes),
                    transferredBytes: 0,
                    transport: transportLabel,
                    isFailed: true
                ))
            }

        case "FILE_TRANSFER_END":
            guard let tid = env.payload["transferId"] else { return }
            if let entry = session.incomingFileHandles.removeValue(forKey: tid) {
                let shouldReveal = env.payload["revealInFinder"] == "true"
                let expectedBytes = entry.expectedBytes
                let transferKey = "\(session.id.uuidString):\(tid)"
                fileWriteQueue.async { [weak self] in
                    try? entry.handle.close()
                    let received = self?.receivedByteCounts.removeValue(forKey: transferKey) ?? 0
                    let writeFailed = self?.failedIncomingTransfers.remove(transferKey) != nil
                    // Treat negative expectedBytes as unknown-length stream (e.g., virtual content:// URI).
                    let isComplete = (expectedBytes < 0 || received == expectedBytes) && !writeFailed
                    if shouldReveal && isComplete {
                        Task { @MainActor in
                            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                        }
                    }
                    if !isComplete {
                        try? FileManager.default.removeItem(at: entry.url)
                    }
                    Task { @MainActor in
                        if let idx = self?.transfers.firstIndex(where: { $0.id == tid }) {
                            if isComplete {
                                self?.transfers[idx].totalBytes = max(self?.transfers[idx].totalBytes ?? 0, received)
                                self?.transfers[idx].transferredBytes = received
                                self?.transfers[idx].isCompleted = true
                            } else {
                                print("[LinkToMac] Incoming transfer '\(entry.url.lastPathComponent)' truncated: \(received)/\(expectedBytes) bytes — marked failed")
                                self?.transfers[idx].isFailed = true
                            }
                        }
                    }
                }
            }

        case "FILE_TRANSFER_FAILED":
            guard let tid = env.payload["transferId"] else { return }
            if let entry = session.incomingFileHandles.removeValue(forKey: tid) {
                let transferKey = "\(session.id.uuidString):\(tid)"
                fileWriteQueue.async { [weak self] in
                    try? entry.handle.close()
                    try? FileManager.default.removeItem(at: entry.url)
                    self?.receivedByteCounts.removeValue(forKey: transferKey)
                    self?.failedIncomingTransfers.remove(transferKey)
                }
            }
            if let idx = transfers.firstIndex(where: { $0.id == tid }) {
                transfers[idx].isFailed = true
            }

        default:
            break
        }
    }

    private func transferTransportLabel(for session: PhoneSession) -> String {
        if connectedDevices.count > 1, let name = session.deviceName {
            return "\(session.connectionTransport) · \(name)"
        }
        return session.connectionTransport
    }

    private static func uniqueDestinationURL(in directory: URL, fileName: String) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(fileName)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        let ext = (fileName as NSString).pathExtension
        let stem = (fileName as NSString).deletingPathExtension
        for index in 1...9999 {
            let nextName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let nextURL = directory.appendingPathComponent(nextName)
            if !fm.fileExists(atPath: nextURL.path) { return nextURL }
        }
        return directory.appendingPathComponent("\(UUID().uuidString)-\(fileName)")
    }

    // MARK: - Incoming Binary File Chunks
    private func handleBinaryFileChunk(_ payload: Data, for session: PhoneSession) {
        guard payload.count > 36 else { return }
        let tidData = payload.subdata(in: 0..<36)
        guard let tid = String(data: tidData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        let chunkData = payload.subdata(in: 36..<payload.count)

        guard let entry = session.incomingFileHandles[tid] else { return }
        let transferKey = "\(session.id.uuidString):\(tid)"
        let bytesWritten = Int64(chunkData.count)
        fileWriteQueue.async { [weak self] in
            guard let self else { return }
            do {
                try entry.handle.write(contentsOf: chunkData)
                let newTotal = (self.receivedByteCounts[transferKey] ?? 0) + bytesWritten
                self.receivedByteCounts[transferKey] = newTotal
                if newTotal == entry.expectedBytes || newTotal % (262144) < bytesWritten {
                    Task { @MainActor in
                        if let idx = self.transfers.firstIndex(where: { $0.id == tid }) {
                            self.transfers[idx].transferredBytes = newTotal
                        }
                    }
                }
            } catch {
                self.failedIncomingTransfers.insert(transferKey)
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
    private func recordTransfer(_ item: ActiveTransferItem) {
        transfers.insert(item, at: 0)
        while transfers.count > Self.maxStoredTransfers {
            if let idx = transfers.lastIndex(where: { $0.isCompleted || $0.isFailed }) {
                transfers.remove(at: idx)
            } else {
                transfers.removeLast()
            }
        }
    }

    func sendEnvelope(_ env: LinkEnvelope, to sessionId: UUID? = nil) {
        let targetId = sessionId ?? activeSessionId
        guard let targetId,
              let session = sessions[targetId],
              session.isReady,
              session.isPeerTrusted || env.type == "HELLO",
              let data = WireFramer.packJSON(env) else { return }
        session.connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func broadcastEnvelope(_ env: LinkEnvelope, excluding excludedSessionId: UUID? = nil) {
        guard let data = WireFramer.packJSON(env) else { return }
        for session in trustedSessions where session.isReady && session.id != excludedSessionId {
            session.connection.send(content: data, completion: .contentProcessed { _ in })
        }
    }

    private func sendHello(to session: PhoneSession) {
        let hostName = OnboardingStore.shared.effectiveMacName
        var payload = ["deviceName": hostName]
        if let uid = AuthSessionManager.shared.currentUser?.uid, !uid.isEmpty {
            payload["accountUid"] = uid
        }
        if session.isPeerTrusted {
            payload["pairToken"] = pairingToken
        }
        sendEnvelope(LinkEnvelope(type: "HELLO", payload: payload), to: session.id)
    }

    func muteApp(_ packageName: String) {
        mutedApps.insert(packageName)
        var removedIds: [String] = []
        for session in sessions.values {
            let matches = session.notifications.filter { $0.packageName == packageName }
            for item in matches {
                let scopedKey = "\(session.id.uuidString)::\(item.id)"
                notificationOwner.removeValue(forKey: scopedKey)
                removedIds.append(scopedKey)
                removedIds.append(item.id)
            }
            session.notifications.removeAll { $0.packageName == packageName }
        }
        notifications.removeAll { $0.packageName == packageName }
        NotificationCenterBridge.shared.removeDelivered(ids: removedIds)
        refreshConnectedDevicesList()
    }

    func sendNotificationReply(notificationId: String, replyText: String, sessionId: UUID? = nil) {
        guard !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let ownerId = sessionId.flatMap { notificationOwner["\($0.uuidString)::\(notificationId)"] }
            ?? notificationOwner.first(where: { $0.key.hasSuffix("::\(notificationId)") })?.value
        let targetId = sessionId ?? ownerId ?? activeSessionId
        guard let targetId, let session = sessions[targetId] else { return }
        sendEnvelope(LinkEnvelope(
            type: "NOTIFICATION_REPLY",
            payload: [
                "id": notificationId,
                "replyText": replyText
            ]
        ), to: targetId)
        session.pendingReplies[notificationId] = replyText
        session.pendingReplyIds.insert(notificationId)
        if targetId == activeSessionId {
            pendingReplyIds = session.pendingReplyIds
        }
        // Clear stuck pending state if ACK never arrives.
        Task { @MainActor [weak self, weak session] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, let session, session.pendingReplyIds.contains(notificationId) else { return }
            session.pendingReplyIds.remove(notificationId)
            session.pendingReplies.removeValue(forKey: notificationId)
            if targetId == self.activeSessionId {
                self.pendingReplyIds = session.pendingReplyIds
            }
        }
    }

    func dismissNotification(notificationId: String, sessionId: UUID? = nil) {
        let ownerId = sessionId.flatMap { notificationOwner["\($0.uuidString)::\(notificationId)"] }
            ?? notificationOwner.first(where: { $0.key.hasSuffix("::\(notificationId)") })?.value
        let targetId = sessionId ?? ownerId ?? activeSessionId
        if let targetId {
            let scopedKey = "\(targetId.uuidString)::\(notificationId)"
            notificationOwner.removeValue(forKey: scopedKey)
            NotificationCenterBridge.shared.removeDelivered(ids: [scopedKey, notificationId])
        } else {
            NotificationCenterBridge.shared.removeDelivered(ids: [notificationId])
        }
        if let targetId, let session = sessions[targetId] {
            session.notifications.removeAll { $0.id == notificationId }
            if targetId == activeSessionId {
                notifications = session.notifications
            }
            sendEnvelope(LinkEnvelope(
                type: "NOTIFICATION_REMOVED",
                payload: ["id": notificationId]
            ), to: targetId)
            refreshConnectedDevicesList()
        }
    }

    func clearAllNotifications() {
        guard let session = activeSession else { return }
        let ids = session.notifications.map(\.id)
        let scopedIds = ids.map { "\(session.id.uuidString)::\($0)" }
        session.notifications.removeAll()
        notifications = []
        for scoped in scopedIds { notificationOwner.removeValue(forKey: scoped) }
        NotificationCenterBridge.shared.removeDelivered(ids: scopedIds + ids)
        for id in ids {
            sendEnvelope(LinkEnvelope(
                type: "NOTIFICATION_REMOVED",
                payload: ["id": id]
            ), to: session.id)
        }
        refreshConnectedDevicesList()
    }

    func sendMutedAppsSync(to sessionId: UUID? = nil) {
        let csv = mutedApps.sorted().joined(separator: ",")
        let env = LinkEnvelope(type: "MUTED_APPS_SYNC", payload: ["packages": csv])
        if let sessionId {
            sendEnvelope(env, to: sessionId)
        } else {
            broadcastEnvelope(env)
        }
    }

    func sendClipboardSyncState(_ enabled: Bool, to sessionId: UUID? = nil) {
        let env = LinkEnvelope(type: "CLIPBOARD_SYNC_STATE", payload: ["enabled": enabled ? "true" : "false"])
        if let sessionId {
            sendEnvelope(env, to: sessionId)
        } else {
            broadcastEnvelope(env)
        }
    }

    func sendSms(address: String, body: String) {
        guard !body.isEmpty, let session = activeSession else { return }
        let msgId = UUID().uuidString
        sendEnvelope(LinkEnvelope(
            type: "SMS_SEND",
            payload: [
                "address": address,
                "body": body,
                "msgId": msgId
            ]
        ), to: session.id)
        let newMsg = SmsMessageItem(
            id: msgId,
            address: address,
            body: body,
            date: Int64(Date().timeIntervalSince1970 * 1000),
            isIncoming: false,
            deliveryState: "pending"
        )
        if let idx = session.smsThreads.firstIndex(where: { $0.address == address }) {
            session.smsThreads[idx].messages.append(newMsg)
            session.smsThreads[idx].lastMessage = body
            session.smsThreads[idx].timestamp = newMsg.date
        } else {
            session.smsThreads.insert(SmsThreadItem(
                id: address,
                contactName: address,
                address: address,
                lastMessage: body,
                timestamp: newMsg.date,
                messages: [newMsg]
            ), at: 0)
        }
        smsThreads = session.smsThreads
    }

    private func updateSmsDelivery(msgId: String, state: String, in session: PhoneSession) {
        for tIdx in session.smsThreads.indices {
            if let mIdx = session.smsThreads[tIdx].messages.firstIndex(where: { $0.id == msgId }) {
                session.smsThreads[tIdx].messages[mIdx].deliveryState = state
                return
            }
        }
    }

    private func smsMessageContent(msgId: String, in session: PhoneSession) -> (address: String, body: String)? {
        for thread in session.smsThreads {
            if let msg = thread.messages.first(where: { $0.id == msgId }) {
                return (msg.address, msg.body)
            }
        }
        return nil
    }

    func sendCallAction(_ action: String, smsReply: String? = nil) {
        let targetId = activeCallSessionId ?? activeSessionId
        guard let targetId, let session = sessions[targetId] else { return }
        var payload = ["action": action]
        if let smsReply = smsReply {
            payload["smsReply"] = smsReply
            payload["number"] = session.callState.phoneNumber
        } else if action == "MUTE" {
            payload["number"] = session.callState.phoneNumber
        }
        sendEnvelope(LinkEnvelope(type: "CALL_ACTION", payload: payload), to: targetId)
        if action == "DECLINE" || action == "END" || action == "DECLINE_WITH_SMS" {
            session.callState.isActive = false
            session.callState.state = "IDLE"
        } else if action == "MUTE" {
            session.callState.isMuted.toggle()
        }
        refreshCallOverlay()
        refreshConnectedDevicesList()
    }

    func dialPhoneNumber(_ number: String) {
        sendEnvelope(LinkEnvelope(
            type: "CALL_ACTION",
            payload: ["action": "DIAL", "number": number]
        ))
    }

    func requestDirectoryListing(path: String, for sessionId: UUID? = nil) {
        sendEnvelope(LinkEnvelope(
            type: "FILE_LIST_REQ",
            payload: ["path": path]
        ), to: sessionId)
    }

    func requestPhotosList(for sessionId: UUID? = nil) {
        sendEnvelope(LinkEnvelope(
            type: "PHOTOS_LIST_REQ",
            payload: ["offset": "0", "limit": "60", "mediaFilter": "all"]
        ), to: sessionId)
    }

    func requestSmsAndContacts(for sessionId: UUID? = nil) {
        sendEnvelope(LinkEnvelope(type: "SMS_THREADS_REQ"), to: sessionId)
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

    // MARK: - Send File from Mac Finder to Active Android
    func sendFileToAndroid(fileURL: URL, destinationFolder: String = "/sdcard/Download/LinkToMac") {
        guard let session = activeSession, session.isReady, session.isPeerTrusted else {
            print("[LinkToMac] Drop/send ignored — no trusted phone connected")
            return
        }
        let connection = session.connection
        let sessionId = session.id
        let fileName = fileURL.lastPathComponent
        let transportLabel = transferTransportLabel(for: session)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue,
              let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let fileSize = attrs[.size] as? Int64,
              let handle = try? FileHandle(forReadingFrom: fileURL) else {
            print("[LinkToMac] Could not open \(fileName) for reading — transfer aborted")
            recordTransfer(ActiveTransferItem(
                id: UUID().uuidString,
                fileName: fileName,
                direction: "Sending to Android",
                totalBytes: 0,
                transferredBytes: 0,
                transport: transportLabel,
                isFailed: true
            ))
            return
        }

        let transferId = UUID().uuidString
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
        ), to: sessionId)

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else {
                try? handle.close()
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
                guard !didFail, let liveSession = self.sessions[sessionId], liveSession.connection === connection else {
                    if let idx = self.transfers.firstIndex(where: { $0.id == transferId }) {
                        self.transfers[idx].isFailed = true
                    }
                    if let liveSession = self.sessions[sessionId], liveSession.connection === connection {
                        self.sendEnvelope(LinkEnvelope(
                            type: "FILE_TRANSFER_FAILED",
                            payload: ["transferId": transferId, "fileName": fileName]
                        ), to: sessionId)
                    }
                    return
                }
                self.sendEnvelope(LinkEnvelope(
                    type: "FILE_TRANSFER_END",
                    payload: ["transferId": transferId, "fileName": fileName]
                ), to: sessionId)
                if let idx = self.transfers.firstIndex(where: { $0.id == transferId }) {
                    self.transfers[idx].isCompleted = true
                }
                if !liveSession.currentDirectoryPath.isEmpty {
                    self.requestDirectoryListing(path: liveSession.currentDirectoryPath, for: sessionId)
                }
            }
        }
    }

    func ringPhone() {
        activeSession?.isRingingPhone = true
        isRingingPhone = true
        sendMediaAction("RING_PHONE")
    }

    func stopRingingPhone() {
        activeSession?.isRingingPhone = false
        isRingingPhone = false
        sendMediaAction("STOP_RING")
    }

    func seekMedia(toMs positionMs: Double) {
        let clamped = max(0, Int64(positionMs))
        activeSession?.nowPlayingPositionMs = Double(clamped)
        nowPlayingPositionMs = Double(clamped)
        sendEnvelope(LinkEnvelope(
            type: "MEDIA_ACTION",
            payload: ["action": "SEEK", "positionMs": "\(clamped)"]
        ))
    }

    func sendMediaAction(_ action: String) {
        if action == "RING_PHONE" {
            activeSession?.isRingingPhone = true
            isRingingPhone = true
        } else if action == "STOP_RING" || action == "STOP_RINGING" {
            activeSession?.isRingingPhone = false
            isRingingPhone = false
        }
        sendEnvelope(LinkEnvelope(
            type: "MEDIA_ACTION",
            payload: ["action": action]
        ))
    }

    func setStreamMode(_ mode: String) {
        guard let session = activeSession else { return }
        updateStreamMode(mode, optimistic: true, for: session)
        if mode != "MIC_STREAM" {
            AudioStreamPlayer.shared.stop()
        }
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: ["mode": mode]
        ), to: session.id)
    }

    private func updateStreamMode(_ mode: String, optimistic: Bool, for session: PhoneSession) {
        let previousMode = session.activeStreamMode
        session.activeStreamMode = mode
        if session.id == activeSessionId {
            activeStreamMode = mode
            if mode == "NONE" || mode == "MIC_STREAM" || mode != previousMode {
                resetVideoPipeline()
            }
        }
        session.streamModeFallbackTask?.cancel()
        session.streamModeFallbackTask = nil
        refreshConnectedDevicesList()
        guard optimistic, mode != "NONE" else { return }
        let changeDate = Date()
        session.streamModeFallbackTask = Task { [weak self, weak session] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, let session, !Task.isCancelled else { return }
            guard self.sessions[session.id] === session,
                  session.activeStreamMode == mode,
                  session.lastFrameArrivalDate < changeDate else { return }
            print("[LinkToMac] No frame arrived 5s after '\(mode)' — clearing optimistic stream mode")
            session.activeStreamMode = "NONE"
            if self.activeSessionId == session.id {
                self.activeStreamMode = "NONE"
                self.resetVideoPipeline()
            }
            self.refreshConnectedDevicesList()
        }
    }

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

    func sendRemoteLongPress(normalizedX: Double, normalizedY: Double, durationMs: Int = 650) {
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: [
                "mode": "REMOTE_LONG_PRESS",
                "x": String(format: "%.4f", normalizedX),
                "y": String(format: "%.4f", normalizedY),
                "durationMs": "\(durationMs)"
            ]
        ))
    }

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

    func sendRemoteScroll(
        normalizedX: Double,
        normalizedY: Double,
        deltaX: Double = 0,
        deltaY: Double,
        phase: String = "wheel"
    ) {
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: [
                "mode": "REMOTE_SCROLL",
                "x": String(format: "%.4f", normalizedX),
                "y": String(format: "%.4f", normalizedY),
                "dx": String(format: "%.4f", deltaX),
                "dy": String(format: "%.4f", deltaY),
                "phase": phase
            ]
        ))
    }

    func sendRemotePinch(normalizedX: Double, normalizedY: Double, scale: Double) {
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: [
                "mode": "REMOTE_PINCH",
                "x": String(format: "%.4f", normalizedX),
                "y": String(format: "%.4f", normalizedY),
                "scale": String(format: "%.4f", scale)
            ]
        ))
    }

    func sendRemoteText(_ text: String) {
        guard !text.isEmpty else { return }
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: ["mode": "REMOTE_TEXT", "text": text]
        ))
    }

    func sendRemoteAction(_ action: String) {
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: ["mode": "REMOTE_ACTION", "action": action]
        ))
    }

    func sendRemoteKeyEvent(_ keyCode: Int) {
        sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: ["mode": "REMOTE_KEY", "keyCode": "\(keyCode)"]
        ))
    }

    // MARK: - Native macOS Notification Access State
    enum MacNotificationAccess: Equatable {
        case unknown
        case granted
        case denied
    }
    @Published var macNotificationAccess: MacNotificationAccess = .unknown

    // MARK: - Sleep / Wake Reconnect & Local IP
    private func observeMacWake() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let allSessions = Array(self.sessions.values)
                guard !allSessions.isEmpty else { return }
                print("[LinkToMac] System going to sleep — closing \(allSessions.count) phone session(s) gracefully")
                for session in allSessions {
                    self.closeSession(session, markDisconnectedIfEmpty: true)
                }
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.canListenForPairing {
                    self.startServer()
                    self.refreshLocalIPAddress()
                }
                ADBBridge.shared.pollUSBDevices()
                self.scheduleWakeIPRechecks()
            }
        }
    }

    private func scheduleWakeIPRechecks() {
        for delaySeconds in [1.5, 4.0, 8.0, 15.0] {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
                guard let self = self, !Task.isCancelled else { return }
                self.refreshLocalIPAddress()
            }
        }
    }

    private func refreshLocalIPAddress() {
        let newIP = Self.detectLocalIPAddress() ?? "127.0.0.1"
        let changed = newIP != localIPAddress
        if changed {
            print("[LinkToMac] Local IP \(localIPAddress) → \(newIP); re-advertising")
            localIPAddress = newIP
        }
        if (changed || listener == nil || serverError != nil) && canListenForPairing {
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
                guard let addr = interface.ifa_addr else { continue }
                let flags = Int32(bitPattern: interface.ifa_flags)
                guard (flags & IFF_UP) != 0,
                      (flags & IFF_RUNNING) != 0,
                      (flags & IFF_LOOPBACK) == 0,
                      (flags & IFF_POINTOPOINT) == 0 else { continue }
                let addrFamily = addr.pointee.sa_family
                if addrFamily == UInt8(AF_INET) {
                    let name = String(cString: interface.ifa_name)
                    let isPhysical = name == "en0" || name == "en1" || name.hasPrefix("bridge")
                    let isExcluded = name == "lo0" || name.hasPrefix("lo") || name.hasPrefix("utun") || name.hasPrefix("ppp") || name.hasPrefix("awdl") || name.hasPrefix("llw")
                    if isExcluded { continue }
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                &hostname, socklen_t(hostname.count),
                                nil, socklen_t(0), NI_NUMERICHOST)
                    let candidate = String(cString: hostname)
                    guard !candidate.hasPrefix("127."),
                          !candidate.hasPrefix("169.254.") else { continue }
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
