import Foundation
import AppKit
import Carbon
import CryptoKit
import UniformTypeIdentifiers

enum ClipboardItemKind {
    static let text = "text"
    static let url = "url"
    static let image = "image"
    static let file = "file"
}

@MainActor
final class ClipboardSyncManager: ObservableObject {
    static let shared = ClipboardSyncManager()

    private static let keySyncEnabled = "LinkToMac.ClipboardSyncEnabled"
    private static let keyIgnoreConcealed = "LinkToMac.ClipboardIgnoreConcealed"
    private static let keySyncImages = "LinkToMac.ClipboardSyncImages"
    private static let maxHistoryItems = 60
    private static let maxImageJPEGBytes = 1_100_000 // keeps base64 under ~1.47 MB
    private static let echoWindowSeconds: TimeInterval = 2.0

    @Published var isSyncEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isSyncEnabled, forKey: Self.keySyncEnabled)
            if oldValue != isSyncEnabled {
                onSyncEnabledChanged?(isSyncEnabled)
            }
        }
    }
    @Published var ignoreConcealedPasswords: Bool = true {
        didSet { UserDefaults.standard.set(ignoreConcealedPasswords, forKey: Self.keyIgnoreConcealed) }
    }
    @Published var syncImages: Bool = true {
        didSet { UserDefaults.standard.set(syncImages, forKey: Self.keySyncImages) }
    }
    @Published var history: [ClipboardHistoryItem] = []

    /// Optional callback so the coordinator can mirror sync state changes to ConnectionManager.
    var onSyncEnabledChanged: ((Bool) -> Void)?

    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var lastIncomingSignature: String?
    private var lastIncomingAt: Date?
    private var lastOutgoingSignature: String?
    private var lastOutgoingAt: Date?
    private var pollTimer: Timer?
    private var appIconCache: [String: String] = [:]
    private let persistQueue = DispatchQueue(label: "com.linktomac.clipboard.persist", qos: .utility)

    private let historyFileURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("LinkToMac", isDirectory: true)
            .appendingPathComponent("clipboard_history.json")
    }()

    private init() {
        if UserDefaults.standard.object(forKey: Self.keySyncEnabled) != nil {
            isSyncEnabled = UserDefaults.standard.bool(forKey: Self.keySyncEnabled)
        }
        if UserDefaults.standard.object(forKey: Self.keyIgnoreConcealed) != nil {
            ignoreConcealedPasswords = UserDefaults.standard.bool(forKey: Self.keyIgnoreConcealed)
        }
        if UserDefaults.standard.object(forKey: Self.keySyncImages) != nil {
            syncImages = UserDefaults.standard.bool(forKey: Self.keySyncImages)
        }
        loadHistory()
        startMonitoring()
    }

    func startMonitoring() {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: 0.65, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkMacPasteboard()
            }
        }
        // Keep polling on .common so menu bar tracking does not pause clipboard capture.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    // MARK: - URL Validation
    nonisolated static func isValidWebURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    // MARK: - Mac Pasteboard Polling
    private func checkMacPasteboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        // Advance changeCount even while paused so re-enabling never pushes stale copies.
        lastChangeCount = pb.changeCount
        guard isSyncEnabled else { return }

        if ignoreConcealedPasswords {
            let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
            if pb.types?.contains(concealedType) == true {
                return
            }
        }

        let sourceApp = captureFrontmostApp()

        // 1. Check file URLs first (Finder puts icon TIFF + filename string alongside fileURL).
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let firstURL = urls.first {
            let path = firstURL.path
            let sig = "file:\(path)"
            guard !isRecentIncomingEcho(sig) else { return }
            recordHistory(
                content: firstURL.lastPathComponent.isEmpty ? path : firstURL.lastPathComponent,
                isUrl: false,
                source: "This Mac",
                kind: ClipboardItemKind.file,
                filePath: path,
                sourceAppName: sourceApp.name,
                sourceAppIconBase64: sourceApp.iconBase64
            )
            return
        }

        let rawText = pb.string(forType: .string)
        let hasNonEmptyText = rawText.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false

        // 2. Check images (screenshots, browser Copy Image, Preview, etc.).
        if syncImages, !hasNonEmptyText,
           let rawImageData = pb.data(forType: .png) ?? pb.data(forType: .tiff),
           let compressed = Self.compressImageToJPEG(rawImageData, maxBytes: Self.maxImageJPEGBytes) {
            let base64 = compressed.data.base64EncodedString()
            let sig = "image:\(Self.shortDigest(compressed.data))"
            guard !isRecentIncomingEcho(sig) else { return }

            markOutgoing(sig)
            let label = compressed.width > 0 && compressed.height > 0
                ? "Image · \(compressed.width)×\(compressed.height)"
                : "Image"
            recordHistory(
                content: label,
                isUrl: false,
                source: "This Mac",
                kind: ClipboardItemKind.image,
                imageBase64: base64,
                sourceAppName: sourceApp.name,
                sourceAppIconBase64: sourceApp.iconBase64
            )

            if ConnectionManager.shared.isConnected {
                ConnectionManager.shared.broadcastEnvelope(LinkEnvelope(
                    type: "CLIPBOARD_SYNC",
                    payload: [
                        "content": label,
                        "isUrl": "false",
                        "kind": ClipboardItemKind.image,
                        "imageBase64": base64,
                        "mimeType": "image/jpeg"
                    ]
                ))
            }
            return
        }

        // 3. Check text / web URLs (preserve whitespace verbatim).
        guard let text = rawText, hasNonEmptyText else { return }
        let isUrl = Self.isValidWebURL(text)
        let sig = "text:\(text)"
        guard !isRecentIncomingEcho(sig) else { return }

        markOutgoing(sig)
        recordHistory(
            content: text,
            isUrl: isUrl,
            source: "This Mac",
            kind: isUrl ? ClipboardItemKind.url : ClipboardItemKind.text,
            sourceAppName: sourceApp.name,
            sourceAppIconBase64: sourceApp.iconBase64
        )

        if ConnectionManager.shared.isConnected {
            ConnectionManager.shared.broadcastEnvelope(LinkEnvelope(
                type: "CLIPBOARD_SYNC",
                payload: [
                    "content": text,
                    "isUrl": isUrl ? "true" : "false",
                    "kind": isUrl ? ClipboardItemKind.url : ClipboardItemKind.text
                ]
            ))
        }
    }

    // MARK: - Incoming from Android
    /// Legacy overload retained for existing ConnectionManager callers.
    func applyIncomingFromAndroid(text: String) {
        applyIncomingFromAndroid(
            content: text,
            isUrl: Self.isValidWebURL(text),
            kind: nil,
            imageBase64: nil,
            fileName: nil
        )
    }

    /// Backwards-compatible text/URL overload.
    func applyIncomingFromAndroid(content: String, isUrl: Bool) {
        applyIncomingFromAndroid(
            content: content,
            isUrl: isUrl,
            kind: nil,
            imageBase64: nil,
            fileName: nil
        )
    }

    func applyIncomingFromAndroid(
        content: String,
        isUrl: Bool,
        kind: String?,
        imageBase64: String? = nil,
        fileName: String? = nil
    ) {
        guard isSyncEnabled else { return }

        if kind == ClipboardItemKind.image, let imageBase64, !imageBase64.isEmpty {
            guard syncImages,
                  let imageData = Self.decodeBase64(imageBase64),
                  let nsImage = NSImage(data: imageData) else { return }
            let sig = "image:\(Self.shortDigest(imageData))"
            guard !isRecentOutgoingEcho(sig) else { return }

            markIncoming(sig)
            let pb = NSPasteboard.general
            pb.clearContents()
            if let png = Self.encodePNG(from: nsImage) {
                pb.setData(png, forType: .png)
            }
            if let tiff = nsImage.tiffRepresentation {
                pb.setData(tiff, forType: .tiff)
            }
            lastChangeCount = pb.changeCount

            let label = content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (fileName ?? "Image from Android")
                : content
            recordHistory(
                content: label,
                isUrl: false,
                source: "Android",
                kind: ClipboardItemKind.image,
                imageBase64: imageBase64,
                sourceAppName: "Android"
            )
            return
        }

        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let sig = "text:\(content)"
        guard !isRecentOutgoingEcho(sig) else { return }

        markIncoming(sig)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(content, forType: .string)
        lastChangeCount = pb.changeCount

        let resolvedIsUrl = isUrl || Self.isValidWebURL(content)
        let resolvedKind = resolvedIsUrl ? ClipboardItemKind.url : (kind ?? ClipboardItemKind.text)
        recordHistory(
            content: content,
            isUrl: resolvedIsUrl,
            source: "Android",
            kind: resolvedKind,
            sourceAppName: "Android"
        )
    }

    // MARK: - Shelf Actions
    func copyItemToMac(_ item: ClipboardHistoryItem) {
        copyItemToPasteboard(item, pushToPhone: false)
    }

    func copyItemToPasteboard(_ item: ClipboardHistoryItem, pushToPhone: Bool = false) {
        let pb = NSPasteboard.general
        pb.clearContents()

        switch item.kind {
        case ClipboardItemKind.image:
            if let data = Self.imageData(for: item), let image = NSImage(data: data) {
                if let png = Self.encodePNG(from: image) {
                    pb.setData(png, forType: .png)
                }
                if let tiff = image.tiffRepresentation {
                    pb.setData(tiff, forType: .tiff)
                }
                markIncoming("image:\(Self.shortDigest(data))")
            }
        case ClipboardItemKind.file:
            if let path = item.filePath, FileManager.default.fileExists(atPath: path) {
                let url = URL(fileURLWithPath: path) as NSURL
                pb.writeObjects([url])
                markIncoming("file:\(path)")
            } else {
                pb.setString(item.content, forType: .string)
                markIncoming("text:\(item.content)")
            }
        default:
            pb.setString(item.content, forType: .string)
            markIncoming("text:\(item.content)")
        }

        lastChangeCount = pb.changeCount

        if pushToPhone {
            pushItemToPhone(item)
        }
    }

    func pushItemToPhone(_ item: ClipboardHistoryItem) {
        guard ConnectionManager.shared.isConnected else { return }
        switch item.kind {
        case ClipboardItemKind.image:
            guard let base64 = item.imageBase64 ?? Self.imageData(for: item)?.base64EncodedString() else { return }
            if let data = Self.decodeBase64(base64) {
                markOutgoing("image:\(Self.shortDigest(data))")
            }
            ConnectionManager.shared.broadcastEnvelope(LinkEnvelope(
                type: "CLIPBOARD_SYNC",
                payload: [
                    "content": item.content,
                    "isUrl": "false",
                    "kind": ClipboardItemKind.image,
                    "imageBase64": base64,
                    "mimeType": "image/jpeg"
                ]
            ))
        case ClipboardItemKind.file:
            guard let path = item.filePath, FileManager.default.fileExists(atPath: path) else { return }
            ConnectionManager.shared.sendFileToAndroid(fileURL: URL(fileURLWithPath: path))
        default:
            pushTextToPhone(item.content)
        }
    }

    func pushTextToPhone(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let isUrl = Self.isValidWebURL(text)
        markOutgoing("text:\(text)")
        guard ConnectionManager.shared.isConnected else { return }
        ConnectionManager.shared.broadcastEnvelope(LinkEnvelope(
            type: "CLIPBOARD_SYNC",
            payload: [
                "content": text,
                "isUrl": isUrl ? "true" : "false",
                "kind": isUrl ? ClipboardItemKind.url : ClipboardItemKind.text
            ]
        ))
    }

    func handoffURLToAndroid(_ urlString: String) {
        guard Self.isValidWebURL(urlString) else { return }
        ConnectionManager.shared.sendEnvelope(LinkEnvelope(
            type: "URL_HANDOFF",
            payload: ["url": urlString.trimmingCharacters(in: .whitespacesAndNewlines)]
        ))
    }

    func toggleFavorite(_ item: ClipboardHistoryItem) {
        guard let idx = history.firstIndex(where: { $0.id == item.id }) else { return }
        history[idx].isFavorite.toggle()
        persistHistory()
    }

    func deleteItem(_ item: ClipboardHistoryItem) {
        history.removeAll { $0.id == item.id }
        persistHistory()
    }

    func clearHistory(keepFavorites: Bool = true) {
        if keepFavorites {
            history.removeAll { !$0.isFavorite }
        } else {
            history.removeAll()
        }
        persistHistory()
    }

    func saveImageToDisk(_ item: ClipboardHistoryItem) {
        guard let data = Self.imageData(for: item) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.jpeg, .png]
        let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let ext = isPNG ? "png" : "jpg"
        let stamp = Int(item.timestamp.timeIntervalSince1970)
        panel.nameFieldStringValue = "LinkToMac-Clipboard-\(stamp).\(ext)"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let outputData: Data
            if url.pathExtension.lowercased() == "png", !isPNG,
               let image = NSImage(data: data),
               let png = Self.encodePNG(from: image) {
                outputData = png
            } else {
                outputData = data
            }
            try outputData.write(to: url, options: .atomic)
            if let idx = history.firstIndex(where: { $0.id == item.id }) {
                history[idx].filePath = url.path
                persistHistory()
            }
        } catch {
            NSSound.beep()
        }
    }

    func filteredHistory(query: String, favoritesOnly: Bool, kindFilter: String?) -> [ClipboardHistoryItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return history.filter { item in
            if favoritesOnly && !item.isFavorite { return false }
            if let kindFilter, !kindFilter.isEmpty, kindFilter != "all" {
                if kindFilter == ClipboardItemKind.url {
                    if !(item.kind == ClipboardItemKind.url || item.isUrl) { return false }
                } else if item.kind != kindFilter {
                    return false
                }
            }
            if !q.isEmpty {
                let hitContent = item.content.localizedCaseInsensitiveContains(q)
                let hitSource = item.source.localizedCaseInsensitiveContains(q)
                let hitApp = (item.sourceAppName ?? "").localizedCaseInsensitiveContains(q)
                if !hitContent && !hitSource && !hitApp { return false }
            }
            return true
        }
    }

    // MARK: - Dedup Helpers
    private func markIncoming(_ signature: String) {
        lastIncomingSignature = signature
        lastIncomingAt = Date()
    }

    private func markOutgoing(_ signature: String) {
        lastOutgoingSignature = signature
        lastOutgoingAt = Date()
    }

    private func isRecentIncomingEcho(_ signature: String) -> Bool {
        guard lastIncomingSignature == signature, let at = lastIncomingAt else { return false }
        return Date().timeIntervalSince(at) < Self.echoWindowSeconds
    }

    private func isRecentOutgoingEcho(_ signature: String) -> Bool {
        guard lastOutgoingSignature == signature, let at = lastOutgoingAt else { return false }
        return Date().timeIntervalSince(at) < Self.echoWindowSeconds
    }

    // MARK: - History & Persistence
    private func recordHistory(
        content: String,
        isUrl: Bool,
        source: String,
        kind: String,
        imageBase64: String? = nil,
        filePath: String? = nil,
        sourceAppName: String? = nil,
        sourceAppIconBase64: String? = nil
    ) {
        var preservedFavorite = false
        if kind != ClipboardItemKind.image {
            if let existing = history.first(where: { $0.kind == kind && $0.content == content && $0.filePath == filePath }) {
                preservedFavorite = existing.isFavorite
            }
            history.removeAll { $0.kind == kind && $0.content == content && $0.filePath == filePath }
        }

        history.insert(ClipboardHistoryItem(
            content: content,
            isUrl: isUrl,
            source: source,
            timestamp: Date(),
            kind: kind,
            imageBase64: imageBase64,
            filePath: filePath,
            sourceAppName: sourceAppName,
            sourceAppIconBase64: sourceAppIconBase64,
            isFavorite: preservedFavorite
        ), at: 0)

        trimHistoryPreservingFavorites()
        persistHistory()
    }

    private func trimHistoryPreservingFavorites() {
        guard history.count > Self.maxHistoryItems else { return }
        var nonFavoriteCount = 0
        let favoriteBudget = history.filter(\.isFavorite).count
        let nonFavoriteLimit = max(0, Self.maxHistoryItems - favoriteBudget)
        history = history.filter { item in
            if item.isFavorite { return true }
            if nonFavoriteCount < nonFavoriteLimit {
                nonFavoriteCount += 1
                return true
            }
            return false
        }
    }

    private func loadHistory() {
        guard FileManager.default.fileExists(atPath: historyFileURL.path),
              let data = try? Data(contentsOf: historyFileURL),
              let decoded = try? JSONDecoder().decode([ClipboardHistoryItem].self, from: data) else {
            return
        }
        history = decoded
        trimHistoryPreservingFavorites()
    }

    private func persistHistory() {
        let snapshot = history
        let targetURL = historyFileURL
        guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
        persistQueue.async {
            let dir = targetURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? encoded.write(to: targetURL, options: .atomic)
        }
    }

    // MARK: - Source App & Image Helpers
    private func captureFrontmostApp() -> (name: String?, iconBase64: String?) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return (nil, nil) }
        let name = app.localizedName
        let cacheKey = app.bundleIdentifier ?? name ?? "unknown"
        if let cached = appIconCache[cacheKey] {
            return (name, cached)
        }
        if let icon = app.icon, let base64 = Self.renderSmallIconPNGBase64(icon, size: 32) {
            appIconCache[cacheKey] = base64
            return (name, base64)
        }
        return (name, nil)
    }

    static func imageData(for item: ClipboardHistoryItem) -> Data? {
        if let base64 = item.imageBase64, let data = decodeBase64(base64) {
            return data
        }
        if let path = item.filePath, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            return data
        }
        return nil
    }

    nonisolated static func decodeBase64(_ raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload: String
        if let range = trimmed.range(of: "base64,") {
            payload = String(trimmed[range.upperBound...])
        } else {
            payload = trimmed
        }
        return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
    }

    private static func shortDigest(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func encodePNG(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private static func renderSmallIconPNGBase64(_ icon: NSImage, size: Int) -> String? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        ctx.flushGraphics()

        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return png.base64EncodedString()
    }

    private static func compressImageToJPEG(_ rawData: Data, maxBytes: Int) -> (data: Data, width: Int, height: Int)? {
        guard let image = NSImage(data: rawData),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        let origW = cgImage.width
        let origH = cgImage.height
        guard origW > 0, origH > 0 else { return nil }

        let maxEdge: CGFloat = 1920
        var scale: CGFloat = min(1.0, maxEdge / CGFloat(max(origW, origH)))
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        for _ in 0..<3 {
            let w = max(1, Int(CGFloat(origW) * scale))
            let h = max(1, Int(CGFloat(origH) * scale))
            guard let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return nil }

            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

            guard let rendered = ctx.makeImage() else { return nil }
            let rep = NSBitmapImageRep(cgImage: rendered)

            for quality in [0.82, 0.68, 0.54, 0.40, 0.28] {
                if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]),
                   jpeg.count <= maxBytes {
                    return (jpeg, origW, origH)
                }
            }
            scale *= 0.7
        }
        return nil
    }
}

// MARK: - Global Shelf Hotkey (Carbon RegisterEventHotKey — no Accessibility permission required)
private let kClipboardHotKeySignature: OSType = 0x4C544D43 // "LTMC"
private let kClipboardHotKeyID: UInt32 = 1

enum ClipboardHotKeyPreset: String, CaseIterable, Identifiable {
    case ctrlOptV
    case cmdShiftOptV
    case ctrlShiftSpace
    case cmdShiftE

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ctrlOptV: return "⌃⌥V (Default)"
        case .cmdShiftOptV: return "⌘⇧⌥V"
        case .ctrlShiftSpace: return "⌃⇧Space"
        case .cmdShiftE: return "⌘⇧E"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .ctrlOptV, .cmdShiftOptV: return UInt32(kVK_ANSI_V)
        case .ctrlShiftSpace: return UInt32(kVK_Space)
        case .cmdShiftE: return UInt32(kVK_ANSI_E)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .ctrlOptV: return UInt32(controlKey | optionKey)
        case .cmdShiftOptV: return UInt32(cmdKey | shiftKey | optionKey)
        case .ctrlShiftSpace: return UInt32(controlKey | shiftKey)
        case .cmdShiftE: return UInt32(cmdKey | shiftKey)
        }
    }
}

@MainActor
final class ClipboardHotKeyManager: ObservableObject {
    static let shared = ClipboardHotKeyManager()

    private static let keyEnabled = "LinkToMac.ClipboardHotKeyEnabled"
    private static let keyKeyCode = "LinkToMac.ClipboardHotKeyKeyCode"
    private static let keyModifiers = "LinkToMac.ClipboardHotKeyModifiers"

    @Published var isEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.keyEnabled)
            registerHotKey()
        }
    }
    @Published var keyCode: UInt32 = ClipboardHotKeyPreset.ctrlOptV.keyCode {
        didSet {
            UserDefaults.standard.set(Int(keyCode), forKey: Self.keyKeyCode)
            registerHotKey()
        }
    }
    @Published var modifiers: UInt32 = ClipboardHotKeyPreset.ctrlOptV.modifiers {
        didSet {
            UserDefaults.standard.set(Int(modifiers), forKey: Self.keyModifiers)
            registerHotKey()
        }
    }

    var onHotKeyPressed: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    var selectedPreset: ClipboardHotKeyPreset? {
        ClipboardHotKeyPreset.allCases.first { $0.keyCode == keyCode && $0.modifiers == modifiers }
    }

    var displayShortcut: String {
        Self.formatShortcut(keyCode: keyCode, carbonModifiers: modifiers)
    }

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.keyEnabled) != nil {
            isEnabled = defaults.bool(forKey: Self.keyEnabled)
        }
        if defaults.object(forKey: Self.keyKeyCode) != nil {
            keyCode = UInt32(defaults.integer(forKey: Self.keyKeyCode))
        }
        if defaults.object(forKey: Self.keyModifiers) != nil {
            modifiers = UInt32(defaults.integer(forKey: Self.keyModifiers))
        }
        onHotKeyPressed = {
            DashboardNavigation.shared.openMainWindow(to: .clipboard)
        }
        registerHotKey()
    }

    func applyPreset(_ preset: ClipboardHotKeyPreset) {
        keyCode = preset.keyCode
        modifiers = preset.modifiers
    }

    func setCustomShortcut(keyCode: UInt32, carbonModifiers: UInt32) {
        guard carbonModifiers != 0 else { return }
        self.keyCode = keyCode
        self.modifiers = carbonModifiers
    }

    func registerHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }

        guard isEnabled else { return }

        if eventHandlerRef == nil {
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            let status = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, _ -> OSStatus in
                    guard let event else { return OSStatus(eventNotHandledErr) }
                    var hkID = EventHotKeyID()
                    let err = GetEventParameter(
                        event,
                        EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        &hkID
                    )
                    guard err == noErr,
                          hkID.signature == kClipboardHotKeySignature,
                          hkID.id == kClipboardHotKeyID else {
                        return OSStatus(eventNotHandledErr)
                    }
                    Task { @MainActor in
                        ClipboardHotKeyManager.shared.onHotKeyPressed?()
                    }
                    return noErr
                },
                1,
                &eventType,
                nil,
                &eventHandlerRef
            )
            if status != noErr {
                return
            }
        }

        let id = EventHotKeyID(signature: kClipboardHotKeySignature, id: kClipboardHotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            hotKeyRef = ref
        }
    }

    nonisolated static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        return result
    }

    nonisolated static func formatShortcut(keyCode: UInt32, carbonModifiers: UInt32) -> String {
        var parts = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { parts += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { parts += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { parts += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { parts += "⌘" }
        return parts + keyDisplayName(for: keyCode)
    }

    nonisolated static func keyDisplayName(for keyCode: UInt32) -> String {
        let map: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
            kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
            kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
            kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
            kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "⎋",
            kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",",
            kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Backslash: "\\",
            kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]", kVK_ANSI_Grave: "`",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "="
        ]
        return map[Int(keyCode)] ?? "Key\(keyCode)"
    }
}
