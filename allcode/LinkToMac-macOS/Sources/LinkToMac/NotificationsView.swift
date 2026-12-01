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
                    .frame(maxWidth: 1000)
                }
            }
        }
        .background(LinkTheme.canvas)
    }

    private func notificationCard(_ item: AndroidNotificationItem) -> some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                HStack(alignment: .top, spacing: LS.m) {
                    AvatarView(name: item.appName, size: 36)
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
                HStack(spacing: LS.s) {
                    if let code = item.otpCode, !code.isEmpty {
                        Button("Copy code \(code)") { copy(code) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    Spacer()
                    Menu {
                        Button("Mute \(item.appName)") {
                            conn.mutedApps.insert(item.packageName)
                            conn.notifications.removeAll { $0.packageName == item.packageName }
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
                        .onSubmit { reply(to: item.id) }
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
                conn.mutedApps.insert(item.packageName)
                conn.notifications.removeAll { $0.packageName == item.packageName }
            }
            Button("Dismiss", role: .destructive) { conn.dismissNotification(notificationId: item.id) }
        }
    }

    private func reply(to id: String) {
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

private extension Int64 {
    var notificationTime: String {
        Date(timeIntervalSince1970: Double(self) / 1000).formatted(.relative(presentation: .named))
    }
}
