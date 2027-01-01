import SwiftUI

struct OverviewWorkflowView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var clip = ClipboardSyncManager.shared
    @ObservedObject private var auth = AuthSessionManager.shared
    @ObservedObject private var tunnel = PinggyTunnelManager.shared
    @Binding var selectedSection: DashboardSection
    @LocalState private var isScrubbingMedia = false
    @LocalState private var scrubPositionMs: Double = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LS.l) {
                headerRow
                    .padding(.horizontal, LS.xxl)
                    .padding(.top, LS.xl)

                heroDeviceCard
                    .padding(.horizontal, LS.xxl)

                if !auth.accountDevices.isEmpty {
                    accountDevicesCard
                        .padding(.horizontal, LS.xxl)
                }

                quickActions
                    .padding(.horizontal, LS.xxl)

                HStack(alignment: .top, spacing: LS.l) {
                    mediaCard
                        .frame(maxHeight: .infinity, alignment: .top)
                    clipboardCard
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, LS.xxl)

                HStack(alignment: .top, spacing: LS.l) {
                    recentNotificationsCard
                        .frame(maxHeight: .infinity, alignment: .top)
                    recentPhotosCard
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, LS.xxl)
            }
            .padding(.bottom, LS.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(LinkTheme.canvas)
        .task {
            await auth.fetchAccountDevices()
        }
    }

    // MARK: - Header
    private var headerRow: some View {
        HStack(alignment: .center, spacing: LS.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(conn.isConnected ? "Welcome back" : "Connect your Android")
                    .font(.system(size: 26, weight: .bold))
                Text(conn.isConnected
                     ? "\(conn.connectedDeviceName ?? "Your phone") is synced and ready."
                     : "Pair once with your Google account to unlock everything.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                selectedSection = .pairSetup
            } label: {
                Label("Add phone", systemImage: "plus")
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - Hero Device Card
    private var heroDeviceCard: some View {
        Group {
            if conn.connectedDevices.count >= 2 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: LS.l)], spacing: LS.l) {
                    ForEach(conn.connectedDevices) { device in
                        let isActive = device.id == conn.activeSessionId
                        MacCard(padding: 14) {
                            HStack(spacing: LS.m) {
                                TintedIconBadge(
                                    icon: device.isRinging ? "phone.arrow.down.left.fill" : "iphone",
                                    color: isActive ? LinkTheme.success : LinkTheme.accent,
                                    size: 40, iconSize: 18
                                )
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(device.name).font(.headline).lineLimit(1)
                                        if isActive {
                                            HoverPill(icon: "checkmark", text: "Active", tint: LinkTheme.success)
                                        }
                                    }
                                    HStack(spacing: 6) {
                                        HoverPill(icon: device.transport == "USB" ? "cable.connector" : "wifi", text: device.transport)
                                        HoverPill(icon: device.isCharging ? "battery.100.bolt" : "battery.75", text: "\(device.batteryLevel)%")
                                    }
                                }
                                Spacer(minLength: 0)
                                if !isActive {
                                    Button("Switch") { conn.selectActiveDevice(device.id) }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                }
                                Button("Disconnect") { conn.disconnectDevice(device.id) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            } else {
                HStack(alignment: .center, spacing: LS.l) {
                    TintedIconBadge(
                        icon: conn.isConnected ? "iphone.radiowaves.left.and.right" : "iphone.and.arrow.forward",
                        color: conn.isConnected ? LinkTheme.success : LinkTheme.accent,
                        size: 48, iconSize: 22
                    )
                    VStack(alignment: .leading, spacing: 5) {
                        Text(conn.isConnected ? (conn.connectedDeviceName ?? "Android device") : "No phone connected")
                            .font(.title3.weight(.semibold))
                        HStack(spacing: 6) {
                            if conn.isConnected {
                                HoverPill(
                                    icon: conn.connectionTransport == "USB" ? "cable.connector" : (conn.connectionTransport == "Remote Relay" ? "globe" : "wifi"),
                                    text: conn.connectionTransport,
                                    tint: LinkTheme.success
                                )
                                HoverPill(
                                    icon: conn.isCharging ? "battery.100.bolt" : "battery.75",
                                    text: "\(conn.batteryLevel)%\(conn.isCharging ? " · Charging" : "")"
                                )
                            }
                            HoverPill(
                                icon: tunnel.isRunning ? "checkmark.shield.fill" : "clock",
                                text: tunnel.isRunning ? "Anywhere ready" : "Linking relay…",
                                tint: tunnel.isRunning ? LinkTheme.accent : .secondary
                            )
                        }
                    }
                    Spacer()
                    if conn.isConnected {
                        Button {
                            selectedSection = .mirrorCamera
                        } label: {
                            Label("Mirror screen", systemImage: "rectangle.inset.filled.and.person.filled")
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Pair a device") {
                            selectedSection = .pairSetup
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(LS.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                            .fill(LinkTheme.surface)
                        LinearGradient(
                            colors: [(conn.isConnected ? LinkTheme.success : LinkTheme.accent).opacity(0.11), Color.clear],
                            startPoint: .leading, endPoint: .center
                        )
                        .clipShape(RoundedRectangle(cornerRadius: LR.card, style: .continuous))
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)
            }
        }
    }

    // MARK: - Same-Account Devices
    private var accountDevicesCard: some View {
        MacCard(padding: 14) {
            VStack(alignment: .leading, spacing: LS.s) {
                HStack {
                    Text("Devices on your account").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button {
                        Task { await auth.fetchAccountDevices() }
                    } label: {
                        Image(systemName: "arrow.clockwise").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Refresh devices")
                }
                ForEach(auth.accountDevices) { dev in
                    let isLive = conn.connectedDevices.contains { $0.deviceKey == "id:\(dev.id)" }
                    HStack(spacing: LS.s) {
                        StatusDot(state: isLive ? .connected : .disconnected)
                        Text(dev.displayName).font(.callout.weight(.medium))
                        Text("· \(dev.platform.capitalized)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if isLive {
                            HoverPill(icon: "checkmark", text: "Connected", tint: LinkTheme.success)
                        } else {
                            Button("Pair") { selectedSection = .pairSetup }
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Compact Quick-Action Tiles
    private var quickActions: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: LS.m)], spacing: LS.m) {
            quickCard("Messages", "\(conn.smsThreads.count) threads · \(conn.notifications.count) alerts", "message.fill", LinkTheme.messagesTint, .messages)
            quickCard("Contacts", "\(conn.contacts.count) contacts", "person.crop.circle.fill", LinkTheme.contactsTint, .contacts)
            quickCard("Files & Photos", "\(max(conn.remotePhotosTotalCount, conn.remotePhotos.count)) photos", "folder.fill", LinkTheme.filesTint, .files)
            quickCard("Mirror & Camera", "Screen & webcam", "video.fill", LinkTheme.mirrorTint, .mirrorCamera)
        }
    }

    private func quickCard(_ title: String, _ subtitle: String, _ icon: String, _ color: Color, _ section: DashboardSection) -> some View {
        Button {
            selectedSection = section
        } label: {
            HStack(spacing: 12) {
                TintedIconBadge(icon: icon, color: color, size: 38, iconSize: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LinkTheme.textTertiary)
            }
            .linkCard(padding: 14)
            .contentShape(RoundedRectangle(cornerRadius: LR.card, style: .continuous))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityHint("Open \(title)")
    }

    // MARK: - Now Playing Media Card
    private var isMediaActive: Bool {
        conn.isConnected && !conn.nowPlayingTitle.isEmpty && conn.nowPlayingTitle != "Nothing Playing"
    }

    private var mediaCard: some View {
        VStack(alignment: .leading, spacing: LS.m) {
            HStack {
                Label("Media", systemImage: "music.note")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                HoverPill(
                    icon: conn.nowPlayingIsPlaying ? "waveform" : "pause.fill",
                    text: !conn.isConnected ? "Offline" : (conn.nowPlayingIsPlaying ? "Playing" : (isMediaActive ? "Paused" : "Idle")),
                    tint: conn.nowPlayingIsPlaying ? LinkTheme.accent : .secondary
                )
            }

            HStack(spacing: 14) {
                Group {
                    if let art = conn.nowPlayingArt {
                        Image(nsImage: art)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        ZStack {
                            Color.primary.opacity(0.06)
                            Image(systemName: "music.note")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(conn.nowPlayingTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Text(conn.nowPlayingArtist)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            if conn.isConnected && conn.nowPlayingDurationMs > 0 {
                VStack(spacing: 2) {
                    Slider(
                        value: Binding(
                            get: { isScrubbingMedia ? scrubPositionMs : min(conn.nowPlayingPositionMs, conn.nowPlayingDurationMs) },
                            set: { scrubPositionMs = $0 }
                        ),
                        in: 0...max(1, conn.nowPlayingDurationMs),
                        onEditingChanged: { editing in
                            if editing {
                                scrubPositionMs = min(conn.nowPlayingPositionMs, conn.nowPlayingDurationMs)
                                isScrubbingMedia = true
                            } else {
                                isScrubbingMedia = false
                                conn.seekMedia(toMs: scrubPositionMs)
                            }
                        }
                    )
                    .controlSize(.small)
                    HStack {
                        Text(formatMediaTime(isScrubbingMedia ? scrubPositionMs : conn.nowPlayingPositionMs))
                        Spacer()
                        Text(formatMediaTime(conn.nowPlayingDurationMs))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                mediaButton("backward.fill", "Previous track") { conn.sendMediaAction("PREV") }
                mediaButton(conn.nowPlayingIsPlaying ? "pause.fill" : "play.fill", conn.nowPlayingIsPlaying ? "Pause" : "Play", prominent: true) { conn.sendMediaAction("PLAY_PAUSE") }
                mediaButton("forward.fill", "Next track") { conn.sendMediaAction("NEXT") }

                Divider().frame(height: 18).padding(.horizontal, 4)

                mediaButton("speaker.minus.fill", "Volume down") { conn.sendMediaAction("VOL_DOWN") }
                mediaButton("speaker.plus.fill", "Volume up") { conn.sendMediaAction("VOL_UP") }

                Spacer(minLength: 0)

                Button {
                    conn.isRingingPhone ? conn.stopRingingPhone() : conn.ringPhone()
                } label: {
                    Label(
                        conn.isRingingPhone ? "Stop" : "Ring",
                        systemImage: conn.isRingingPhone ? "bell.slash.fill" : "bell.and.waves.left.and.right.fill"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(conn.isRingingPhone ? LinkTheme.danger : nil)
                .help("Ring your phone to locate it")
            }
            .disabled(!conn.isConnected)
        }
        .padding(LS.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            ZStack {
                LinkTheme.surface
                if let art = conn.nowPlayingArt {
                    Color.clear
                        .overlay(
                            Image(nsImage: art)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .blur(radius: 40)
                                .opacity(0.24)
                        )
                        .clipped()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: LR.card, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)
    }

    private func formatMediaTime(_ ms: Double) -> String {
        let totalSeconds = max(0, Int(ms / 1000))
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    private func mediaButton(_ icon: String, _ label: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: prominent ? 13 : 12, weight: .semibold))
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .frame(width: prominent ? 34 : 28, height: prominent ? 34 : 28)
                .background(
                    Circle()
                        .fill(prominent ? LinkTheme.accent : Color.primary.opacity(0.06))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    // MARK: - Clipboard Card
    private var clipboardCard: some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                HStack {
                    Label("Clipboard", systemImage: "doc.on.clipboard")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Toggle("Sync", isOn: $clip.isSyncEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 6) {
                    if !clip.isSyncEnabled {
                        Text("Clipboard sync is paused.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else if let latest = clip.history.first {
                        Text(latest.content)
                            .font(.system(size: 13, design: latest.isUrl ? .default : .monospaced))
                            .lineLimit(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("From \(latest.source) · \(latest.timestamp.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(LinkTheme.textTertiary)
                    } else {
                        Text("Copy anything on either device — it appears here automatically.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
                )

                HStack(spacing: LS.s) {
                    Button("Open clipboard") { selectedSection = .clipboard }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    if let latest = clip.history.first, latest.isUrl,
                       let url = URL(string: latest.content.trimmingCharacters(in: .whitespacesAndNewlines)),
                       ClipboardSyncManager.isValidWebURL(latest.content) {
                        Button("Open on Mac") { NSWorkspace.shared.open(url) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("Open on phone") { clip.handoffURLToAndroid(latest.content) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!conn.isConnected)
                    }
                    Spacer()
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: - Equal-Height Bottom Row
    private var recentNotificationsCard: some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                HStack {
                    Label("Recent notifications", systemImage: "bell")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("View all") { selectedSection = .notifications }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LinkTheme.accent)
                }
                if conn.notifications.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "bell.badge.slash")
                            .font(.title2)
                            .foregroundStyle(LinkTheme.textTertiary)
                        Text("You're all caught up")
                            .font(.callout.weight(.medium))
                        Text("New phone alerts appear here automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 12)
                } else {
                    ForEach(Array(conn.notifications.prefix(3))) { item in
                        HStack(alignment: .center, spacing: LS.s) {
                            AvatarView(name: item.appName, size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                Text(item.body.isEmpty ? item.appName : item.body)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var recentPhotosCard: some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                HStack {
                    Label("Recent photos", systemImage: "photo")
                        .font(.subheadline.weight(.semibold))
                    if conn.remotePhotosTotalCount > 0 {
                        Text("\(conn.remotePhotosTotalCount)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(LinkTheme.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                    Spacer()
                    Button("Open gallery") { selectedSection = .photos }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LinkTheme.accent)
                }
                let recent = Array(conn.remotePhotos.prefix(6))
                if recent.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.title2)
                            .foregroundStyle(LinkTheme.textTertiary)
                        Text(conn.isConnected ? "Open Photos to load gallery" : "Connect your phone to preview photos")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 12)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                        ForEach(recent) { item in
                            Button {
                                selectedSection = .photos
                            } label: {
                                OverviewPhotoThumb(id: item.id, base64: item.thumbnailBase64, isVideo: item.isVideo)
                                    .frame(height: 82)
                                    .frame(maxWidth: .infinity)
                                    .background(LinkTheme.surfaceAlt)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                                    )
                            }
                            .buttonStyle(CardPressStyle())
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct OverviewPhotoThumb: View {
    let id: String
    let base64: String?
    let isVideo: Bool

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let base64, let data = Data(base64Encoded: base64), let img = NSImage(data: data) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .clipped()
            } else {
                Color.primary.opacity(0.06)
                    .overlay(
                        Image(systemName: isVideo ? "video.fill" : "photo")
                            .foregroundStyle(LinkTheme.textTertiary)
                    )
            }
            if isVideo {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .padding(4)
            }
        }
    }
}
