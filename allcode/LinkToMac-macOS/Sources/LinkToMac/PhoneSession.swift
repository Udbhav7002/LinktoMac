import Foundation
import Network
import AppKit

/// Lightweight, view-ready summary of a connected, trusted Android phone.
struct ConnectedPhoneSummary: Identifiable, Equatable {
    let id: UUID
    let deviceKey: String
    let name: String
    let transport: String
    let batteryLevel: Int
    let isCharging: Bool
    let notificationCount: Int
    let isCallActive: Bool
    let isRinging: Bool
    let activeStreamMode: String
    let connectedAt: Date
}

/// Complete per-phone connection and synchronized state.
/// Each connected Android phone owns its own `PhoneSession` so multiple phones
/// can stay paired and connected simultaneously without evicting one another or
/// mixing notifications, calls, SMS, contacts, files, photos, or streams.
@MainActor
final class PhoneSession {
    let id: UUID = UUID()
    let connection: NWConnection
    let endpointHost: String
    let isLoopback: Bool
    let isRelay: Bool
    let connectedAt: Date = Date()

    var deviceKey: String
    var deviceName: String? = nil
    var connectionTransport: String = "Connecting…"
    var batteryLevel: Int = 0
    var isCharging: Bool = false
    var isRingingPhone: Bool = false

    // Trust & lifecycle
    var isReady: Bool = false
    var isPeerTrusted: Bool = false
    var hasReceivedAnyData: Bool = false
    var lastReceiveDate: Date = Date()
    var receiveBuffer = Data()
    var heldHelloEnvelope: LinkEnvelope? = nil
    var pairingRequestTimeout: Task<Void, Never>? = nil
    var unauthenticatedTimeoutTask: Task<Void, Never>? = nil
    var heartbeatWatchdog: Timer? = nil

    // Notifications & inline replies
    var notifications: [AndroidNotificationItem] = []
    var pendingReplies: [String: String] = [:]
    var pendingReplyIds: Set<String> = []

    // Comms
    var smsThreads: [SmsThreadItem] = []
    var contacts: [AndroidContactItem] = []
    var callState: IncomingCallState = IncomingCallState()

    // Files & Photos
    var currentDirectoryPath: String = "/sdcard/Download"
    var remoteFiles: [RemoteFileItem] = []
    var remoteFilesError: String? = nil
    var isStorageAccessRestricted: Bool = false
    var directoryCache: [String: [RemoteFileItem]] = [:]
    var remotePhotos: [RemotePhotoItem] = []
    var remotePhotosError: String? = nil
    var remotePhotosHasMore: Bool = false
    var remotePhotosTotalCount: Int = 0

    // Media & streaming
    var nowPlayingTitle: String = "Nothing Playing"
    var nowPlayingArtist: String = "Android Media Remote"
    var nowPlayingIsPlaying: Bool = false
    var nowPlayingDurationMs: Double = 0
    var nowPlayingPositionMs: Double = 0
    var nowPlayingArt: NSImage? = nil
    var lastNowPlayingArtBase64: String = ""
    var activeStreamMode: String = "NONE"
    var isPhoneAccessibilityEnabled: Bool = true
    var androidScreenWidth: Double = 1080.0
    var androidScreenHeight: Double = 2400.0
    var deviceScreenWidth: Int = 1080
    var deviceScreenHeight: Int = 2400
    var lastFrameArrivalDate: Date = Date.distantPast
    var streamModeFallbackTask: Task<Void, Never>? = nil

    // Per-session incoming file handles so simultaneous transfers from
    // multiple phones never collide or leak across sessions.
    var incomingFileHandles: [String: (url: URL, handle: FileHandle, expectedBytes: Int64)] = [:]

    init(
        connection: NWConnection,
        endpointHost: String,
        isLoopback: Bool,
        isRelay: Bool
    ) {
        self.connection = connection
        self.endpointHost = endpointHost
        self.isLoopback = isLoopback
        self.isRelay = isRelay
        self.deviceKey = "pending:\(id.uuidString)"
        if isLoopback {
            self.connectionTransport = isRelay ? "Remote Relay" : "USB"
            if !isRelay {
                self.isPeerTrusted = true
            }
        } else {
            self.connectionTransport = "Local Wi-Fi"
        }
    }

    func summary() -> ConnectedPhoneSummary {
        ConnectedPhoneSummary(
            id: id,
            deviceKey: deviceKey,
            name: deviceName ?? "Android device",
            transport: connectionTransport,
            batteryLevel: batteryLevel,
            isCharging: isCharging,
            notificationCount: notifications.count,
            isCallActive: callState.isActive,
            isRinging: callState.isActive && callState.state == "RINGING",
            activeStreamMode: activeStreamMode,
            connectedAt: connectedAt
        )
    }

    func cancelTimers() {
        pairingRequestTimeout?.cancel()
        pairingRequestTimeout = nil
        unauthenticatedTimeoutTask?.cancel()
        unauthenticatedTimeoutTask = nil
        streamModeFallbackTask?.cancel()
        streamModeFallbackTask = nil
        heartbeatWatchdog?.invalidate()
        heartbeatWatchdog = nil
    }
}
