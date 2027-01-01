import Foundation

// MARK: - Binary Wire Frame Constants
enum WireFrameType: UInt8 {
    case jsonControl = 0x01
    case fileChunk   = 0x02
    case videoFrame  = 0x03
    case audioFrame  = 0x04
    case videoH264   = 0x05
}

// MARK: - Top-Level JSON Envelope
struct LinkEnvelope: Codable {
    var type: String
    var timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var payload: [String: String] = [:]
    var notifications: [AndroidNotificationItem]? = nil
    var smsThreads: [SmsThreadItem]? = nil
    var contacts: [AndroidContactItem]? = nil
    var files: [RemoteFileItem]? = nil
    var photos: [RemotePhotoItem]? = nil
    var apps: [AndroidAppItem]? = nil
}

// MARK: - Feature Models
struct AndroidNotificationItem: Identifiable, Codable, Hashable {
    var id: String
    var packageName: String
    var appName: String
    var title: String
    var body: String
    var timestamp: Int64
    var canReply: Bool
    var otpCode: String?
    var replySentText: String?
    var appIconBase64: String? = nil
}

struct SmsMessageItem: Identifiable, Codable, Hashable {
    var id: String
    var address: String
    var body: String
    var date: Int64
    var isIncoming: Bool
    /// Optimistic outgoing bubbles only: "pending" until the phone's
    /// SMS_SENT/SMS_FAILED verdict, then "sent"/"failed". Nil for messages
    /// synced from the phone (their delivery is already a fact). Optional so
    /// older sync payloads decode unchanged (T11).
    var deliveryState: String? = nil
    var isMms: Bool? = nil
    var imageBase64: String? = nil
}

struct SmsThreadItem: Identifiable, Codable, Hashable {
    var id: String // phone number / address
    var contactName: String
    var address: String
    var lastMessage: String
    var timestamp: Int64
    var messages: [SmsMessageItem]
}

struct AndroidContactItem: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var phoneNumber: String
}

struct RemoteFileItem: Identifiable, Codable, Hashable {
    var id: String { path }
    var name: String
    var path: String
    var sizeBytes: Int64
    var isDirectory: Bool
    var lastModified: Int64
}

struct RemotePhotoItem: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var path: String
    var dateTaken: Int64
    var sizeBytes: Int64
    var isVideo: Bool
    var thumbnailBase64: String?
}

struct ClipboardHistoryItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var content: String
    var isUrl: Bool
    var source: String // "Android" or "This Mac"
    var timestamp: Date
    var kind: String = "text" // "text" | "url" | "image" | "file"
    var imageBase64: String? = nil
    var filePath: String? = nil
    var sourceAppName: String? = nil
    var sourceAppIconBase64: String? = nil
    var isFavorite: Bool = false

    init(
        id: UUID = UUID(),
        content: String,
        isUrl: Bool,
        source: String,
        timestamp: Date,
        kind: String = "text",
        imageBase64: String? = nil,
        filePath: String? = nil,
        sourceAppName: String? = nil,
        sourceAppIconBase64: String? = nil,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.content = content
        self.isUrl = isUrl
        self.source = source
        self.timestamp = timestamp
        self.kind = kind
        self.imageBase64 = imageBase64
        self.filePath = filePath
        self.sourceAppName = sourceAppName
        self.sourceAppIconBase64 = sourceAppIconBase64
        self.isFavorite = isFavorite
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        content = try c.decode(String.self, forKey: .content)
        isUrl = try c.decodeIfPresent(Bool.self, forKey: .isUrl) ?? false
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "This Mac"
        timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? (isUrl ? "url" : "text")
        imageBase64 = try c.decodeIfPresent(String.self, forKey: .imageBase64)
        filePath = try c.decodeIfPresent(String.self, forKey: .filePath)
        sourceAppName = try c.decodeIfPresent(String.self, forKey: .sourceAppName)
        sourceAppIconBase64 = try c.decodeIfPresent(String.self, forKey: .sourceAppIconBase64)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
    }
}

struct ActiveTransferItem: Identifiable {
    let id: String
    var fileName: String
    var direction: String // "Sending to Android" or "Receiving from Android"
    var totalBytes: Int64
    var transferredBytes: Int64
    var transport: String
    var isCompleted: Bool = false
    var isFailed: Bool = false

    var progress: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, Double(transferredBytes) / Double(totalBytes))
    }
}

struct IncomingCallState: Equatable {
    var isActive: Bool = false
    var state: String = "IDLE" // "RINGING", "OFFHOOK", "IDLE"
    var phoneNumber: String = ""
    var contactName: String = ""
    var isMuted: Bool = false
}

// MARK: - Wire Framing Helper
enum WireFramer {
    static func packJSON(_ envelope: LinkEnvelope) -> Data? {
        guard let jsonData = try? JSONEncoder().encode(envelope) else { return nil }
        return packFrame(type: .jsonControl, payload: jsonData)
    }

    static func packFrame(type: WireFrameType, payload: Data) -> Data {
        precondition(payload.count <= 16 * 1024 * 1024, "Wire frame exceeds 16 MB limit")
        var lengthBE = UInt32(payload.count).bigEndian
        var header = Data(bytes: &lengthBE, count: 4)
        header.append(type.rawValue)
        header.append(payload)
        return header
    }
}
