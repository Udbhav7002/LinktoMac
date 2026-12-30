import SwiftUI
import AppKit

struct NotificationsWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @LocalState private var replyDrafts: [String: String] = [:]

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(title: "Notifications", subtitle: "Alerts from your Android, with inline replies and quick actions") {
                if !conn.mutedApps.isEmpty {
                    Button("Unmute all") { conn.mutedApps.removeAll() }
                }
                Button("Clear all") { conn.clearAllNotifications() }
                    .disabled(conn.notifications.isEmpty)
            }

            if conn.macNotificationAccess == .denied {
                HStack {
                    Label("Desktop alerts are disabled for LinkToMac", systemImage: "bell.slash")
                    Spacer()
                    Button("Open Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .font(.callout)
                .padding(LS.m)
                .background(LinkTheme.warning.opacity(0.10))
            }

            if !conn.mutedApps.isEmpty {
                mutedAppsBar
            }

            if conn.notifications.isEmpty {
                EmptyStateView(
                    icon: "bell",
                    title: "You’re all caught up",
                    message: "New notifications from your phone will appear here while it is connected."
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: LS.m) {
                        ForEach(conn.notifications) { item in
                            notificationCard(item)
                        }
                    }
                    .padding(.horizontal, LS.xxl)
                    .padding(.bottom, LS.xxl)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(LinkTheme.canvas)
    }

    private var mutedAppsBar: some View {
        HStack(spacing: LS.s) {
            Label("Muted", systemImage: "bell.slash")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LS.s) {
                    ForEach(conn.mutedApps.sorted(), id: \.self) { packageName in
                        HStack(spacing: LS.xs) {
                            Text(packageName)
                                .font(.caption)
                                .lineLimit(1)
                            Button("Unmute") {
                                conn.mutedApps.remove(packageName)
                            }
                            .buttonStyle(.borderless)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LinkTheme.accent)
                            .accessibilityLabel("Unmute \(packageName)")
                        }
                        .padding(.horizontal, LS.s)
                        .padding(.vertical, LS.xs)
                        .background(LinkTheme.surface)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(LinkTheme.hairline, lineWidth: 1))
                    }
                }
            }
        }
        .padding(.horizontal, LS.xxl)
        .padding(.vertical, LS.s)
        .background(LinkTheme.surfaceAlt)
    }

    private func notificationCard(_ item: AndroidNotificationItem) -> some View {
        let detectedURLs = NotificationURLDetector.urls(in: item.body)
        return MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                HStack(alignment: .top, spacing: LS.m) {
                    if let icon = NotificationIconCache.image(for: item.packageName, base64: item.appIconBase64) {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityHidden(true)
                    } else {
                        AvatarView(name: item.appName, size: 36)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(item.appName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Text(item.timestamp.notificationTime).font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(item.title).font(.headline)
                    }
                }
                if !item.body.isEmpty {
                    Text(item.body)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if !detectedURLs.isEmpty {
                    VStack(alignment: .leading, spacing: LS.xs) {
                        ForEach(detectedURLs, id: \.absoluteString) { url in
                            HStack(spacing: LS.s) {
                                Image(systemName: "link")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let host = url.host, !host.isEmpty {
                                    Text(host)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Button("Open on Mac") {
                                    NSWorkspace.shared.open(url)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                                Text("·")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button("Open on phone") {
                                    ClipboardSyncManager.shared.handoffURLToAndroid(url.absoluteString)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                                .disabled(!conn.isConnected)
                            }
                        }
                    }
                }
                HStack(spacing: LS.s) {
                    if let code = item.otpCode, !code.isEmpty {
                        Button("Copy code \(code)") { copy(code) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    Spacer()
                    Menu {
                        Button("Mute \(item.appName)") {
                            mute(item.packageName)
                        }
                        Button("Dismiss", role: .destructive) {
                            conn.dismissNotification(notificationId: item.id)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .accessibilityLabel("Notification actions")
                }
                if conn.pendingReplyIds.contains(item.id) {
                    Label("Sending reply from your phone…", systemImage: "arrow.up.circle")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let sent = item.replySentText {
                    Label("Reply sent: \(sent)", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(LinkTheme.success)
                } else if item.canReply {
                    HStack {
                        TextField("Reply", text: Binding(
                            get: { replyDrafts[item.id] ?? "" },
                            set: { replyDrafts[item.id] = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            if conn.isConnected {
                                reply(to: item.id)
                            }
                        }
                        Button("Reply") { reply(to: item.id) }
                            .disabled(!conn.isConnected || (replyDrafts[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .contextMenu {
            if let code = item.otpCode, !code.isEmpty {
                Button("Copy code") { copy(code) }
            }
            Button("Mute \(item.appName)") {
                mute(item.packageName)
            }
            Button("Dismiss", role: .destructive) { conn.dismissNotification(notificationId: item.id) }
        }
    }

    private func mute(_ packageName: String) {
        conn.mutedApps.insert(packageName)
        let removedIds = conn.notifications
            .filter { $0.packageName == packageName }
            .map(\.id)
        conn.notifications.removeAll { $0.packageName == packageName }
        NotificationCenterBridge.shared.removeDelivered(ids: removedIds)
    }

    private func reply(to id: String) {
        guard conn.isConnected else { return }
        let text = (replyDrafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        conn.sendNotificationReply(notificationId: id, replyText: text)
        replyDrafts[id] = ""
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private enum NotificationIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 80
        return c
    }()

    static func image(for packageName: String, base64: String?) -> NSImage? {
        guard let base64, !base64.isEmpty else { return nil }
        let key = "\(packageName):\(base64.hashValue)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              let image = NSImage(data: data) else {
            return nil
        }
        cache.setObject(image, forKey: key)
        return image
    }
}

private enum NotificationURLDetector {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func urls(in text: String) -> [URL] {
        guard !text.isEmpty, let detector else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var seen = Set<String>()
        var result: [URL] = []
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host,
                  !host.isEmpty else {
                continue
            }
            if seen.insert(url.absoluteString).inserted {
                result.append(url)
                if result.count >= 3 { break }
            }
        }
        return result
    }
}

private extension Int64 {
    var notificationTime: String {
        Date(timeIntervalSince1970: Double(self) / 1000).formatted(.relative(presentation: .named))
    }
}
