import SwiftUI

struct OverviewWorkflowView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var clip = ClipboardSyncManager.shared
    @Binding var selectedSection: DashboardSection

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LS.xl) {
                SectionHeader(
                    title: conn.isConnected ? "Welcome back" : "Connect your Android",
                    subtitle: conn.isConnected
                        ? "\(conn.connectedDeviceName ?? "Your phone") is ready over \(conn.connectionTransport)."
                        : "Pair your phone to bring its essential features into your Mac workspace."
                )

                connectionCard
                quickActions
                HStack(alignment: .top, spacing: LS.l) {
                    mediaCard
                    clipboardCard
                }
            }
            .padding(.horizontal, LS.xxl)
            .padding(.bottom, LS.xxl)
            .frame(maxWidth: 1200)
        }
        .background(LinkTheme.canvas)
    }

    private var connectionCard: some View {
        MacCard {
            HStack(alignment: .center, spacing: LS.l) {
                Image(systemName: conn.isConnected ? "iphone.radiowaves.left.and.right" : "iphone.and.arrow.forward")
                    .font(.system(size: 28))
                    .foregroundStyle(conn.isConnected ? LinkTheme.success : Color.accentColor)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LS.xs) {
                    Text(conn.isConnected ? (conn.connectedDeviceName ?? "Android device") : "No phone connected")
                        .font(.title3.weight(.semibold))
                    Text(conn.isConnected
                         ? "\(conn.connectionTransport) · \(conn.batteryLevel)% battery\(conn.isCharging ? " · charging" : "")"
                         : "Use QR pairing, nearby Wi-Fi, or USB. Your existing connections reconnect automatically.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(conn.isConnected ? "Connection details" : "Pair a device") {
                    selectedSection = .pairSetup
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var quickActions: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: LS.l)], spacing: LS.l) {
            quickCard("Messages", "\(conn.smsThreads.count) conversations · \(conn.notifications.count) alerts", "message", .messages)
            quickCard("Files & Photos", "\(conn.remotePhotos.count) recent photos · Android storage", "folder", .files)
            quickCard("Mirror & Camera", "Screen control, webcam, microphone, and media", "video", .mirrorCamera)
        }
    }

    private func quickCard(_ title: String, _ subtitle: String, _ icon: String, _ section: DashboardSection) -> some View {
        Button {
            selectedSection = section
        } label: {
            VStack(alignment: .leading, spacing: LS.m) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Label("Open", systemImage: "arrow.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
            .linkCard()
            .contentShape(RoundedRectangle(cornerRadius: LR.card))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Open \(title)")
    }

    private var mediaCard: some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                Label("Media on Android", systemImage: "music.note").font(.headline)
                VStack(alignment: .leading, spacing: 2) {
                    Text(conn.nowPlayingTitle).lineLimit(1)
                    Text(conn.nowPlayingArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: LS.m) {
                    mediaButton("backward.fill", "Previous") { conn.sendMediaAction("PREV") }
                    mediaButton("playpause.fill", "Play or pause") { conn.sendMediaAction("PLAY_PAUSE") }
                    mediaButton("forward.fill", "Next") { conn.sendMediaAction("NEXT") }
                    Divider().frame(height: 20)
                    mediaButton("speaker.minus.fill", "Volume down") { conn.sendMediaAction("VOL_DOWN") }
                    mediaButton("speaker.plus.fill", "Volume up") { conn.sendMediaAction("VOL_UP") }
                }
                .disabled(!conn.isConnected)
                Button(conn.isRingingPhone ? "Stop ringing phone" : "Ring phone") {
                    conn.isRingingPhone ? conn.stopRingingPhone() : conn.ringPhone()
                }
                .buttonStyle(.bordered)
                .disabled(!conn.isConnected)
            }
        }
    }

    private func mediaButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 24, height: 24)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }

    private var clipboardCard: some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                HStack {
                    Label("Clipboard", systemImage: "doc.on.clipboard").font(.headline)
                    Spacer()
                    Toggle("Sync", isOn: $clip.isSyncEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                if !clip.isSyncEnabled {
                    Text("Clipboard sync is off.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if let latest = clip.history.first {
                    Text(latest.content)
                        .lineLimit(3)
                        .textSelection(.enabled)
                    Text("From \(latest.source) · \(latest.timestamp.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Copy text on either device and it will appear here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button("Open clipboard") { selectedSection = .clipboard }
                    .buttonStyle(.bordered)
            }
        }
    }
}
