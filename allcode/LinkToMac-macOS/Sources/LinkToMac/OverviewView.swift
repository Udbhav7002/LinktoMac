import SwiftUI

struct OverviewWorkflowView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var clip = ClipboardSyncManager.shared
    @Binding var selectedSection: DashboardSection
    @LocalState private var isScrubbingMedia = false
    @LocalState private var scrubPositionMs: Double = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LS.l) {
                SectionHeader(
                    title: conn.isConnected ? "Welcome back" : "Connect your Android",
                    subtitle: conn.isConnected
                        ? "\(conn.connectedDeviceName ?? "Your phone") is ready over \(conn.connectionTransport)."
                        : "Pair your phone to bring its essential features into your Mac workspace."
                )

                connectionCard
                    .padding(.horizontal, LS.xxl)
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
    }

    private var connectionCard: some View {
        Group {
            if conn.connectedDevices.count >= 2 {
                VStack(alignment: .leading, spacing: LS.s) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: LS.l)], spacing: LS.l) {
                        ForEach(conn.connectedDevices) { device in
                            let isActive = device.id == conn.activeSessionId
                            MacCard {
                                HStack(spacing: LS.m) {
                                    Image(systemName: device.isRinging ? "phone.arrow.down.left.fill" : "iphone.radiowaves.left.and.right")
                                        .font(.system(size: 24))
                                        .foregroundStyle(isActive ? LinkTheme.success : Color.accentColor)
                                        .frame(width: 36, height: 36)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: LS.xs) {
                                            Text(device.name)
                                                .font(.headline)
                                                .lineLimit(1)
                                            if isActive {
                                                Text("Active")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(Color.white)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Capsule().fill(LinkTheme.accent))
                                            }
                                        }
                                        Text("\(device.transport) · \(device.batteryLevel)% battery\(device.isCharging ? " · charging" : "")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    if !isActive {
                                        Button("Switch") {
                                            conn.selectActiveDevice(device.id)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    }
                                    Button("Disconnect") {
                                        conn.disconnectDevice(device.id)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                    HStack {
                        Text("\(conn.connectedDevices.count) phones connected simultaneously. Clipboard syncs across all devices.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Add another phone") {
                            selectedSection = .pairSetup
                        }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LinkTheme.accent)
                    }
                }
            } else {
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
                                 : "Use QR pairing, nearby Wi-Fi, or USB. Multiple phones can stay connected together.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button(conn.isConnected ? "Add phone" : "Pair a device") {
                            selectedSection = .pairSetup
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }

    private var quickActions: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: LS.l)], spacing: LS.l) {
            quickCard("Messages", "\(conn.smsThreads.count) conversations · \(conn.notifications.count) alerts", "message", .messages)
            quickCard("Contacts", "\(conn.contacts.count) synced contacts · Dialer", "person.crop.circle", .contacts)
            quickCard("Files & Photos", "\(max(conn.remotePhotosTotalCount, conn.remotePhotos.count)) photos · Android storage", "folder", .files)
            quickCard("Mirror & Camera", "Screen control, pop-out, webcam, and mic", "video", .mirrorCamera)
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

    private var isMediaActive: Bool {
        conn.isConnected && !conn.nowPlayingTitle.isEmpty && conn.nowPlayingTitle != "Nothing Playing"
    }

    private var mediaCard: some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                HStack(alignment: .center, spacing: LS.s) {
                    Label("Media on Android", systemImage: "music.note")
                        .font(.headline)
                    Spacer(minLength: LS.s)
                    Text(!conn.isConnected ? "Offline" : (conn.nowPlayingIsPlaying ? "Playing" : (isMediaActive ? "Paused" : "Idle")))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(conn.nowPlayingIsPlaying ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, LS.s)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(conn.nowPlayingIsPlaying ? Color.accentColor.opacity(0.12) : LinkTheme.surfaceAlt)
                        )
                }

                HStack(alignment: .center, spacing: LS.m) {
                    if let art = conn.nowPlayingArt {
                        Image(nsImage: art)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                                    .strokeBorder(LinkTheme.hairline.opacity(0.6), lineWidth: 1)
                            )
                    } else {
                        RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                            .fill(LinkTheme.surfaceAlt)
                            .frame(width: 48, height: 48)
                            .overlay(
                                RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                                    .strokeBorder(LinkTheme.hairline.opacity(0.6), lineWidth: 1)
                            )
                            .overlay(
                                Image(systemName: isMediaActive ? "music.quarternote.3" : "music.note")
                                    .font(.title3)
                                    .foregroundStyle(isMediaActive ? Color.accentColor : Color.secondary)
                            )
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(conn.nowPlayingTitle)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        Text(conn.nowPlayingArtist)
                            .font(.caption)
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

                // Transport + volume controls.
                HStack(spacing: LS.s) {
                    HStack(spacing: LS.xs) {
                        mediaButton("backward.fill", "Previous track") { conn.sendMediaAction("PREV") }
                        mediaButton(conn.nowPlayingIsPlaying ? "pause.fill" : "play.fill", conn.nowPlayingIsPlaying ? "Pause" : "Play", prominent: true) { conn.sendMediaAction("PLAY_PAUSE") }
                        mediaButton("forward.fill", "Next track") { conn.sendMediaAction("NEXT") }
                    }

                    Divider().frame(height: 20)

                    HStack(spacing: LS.xs) {
                        mediaButton("speaker.minus.fill", "Decrease phone volume by one step") { conn.sendMediaAction("VOL_DOWN") }
                        mediaButton("speaker.plus.fill", "Increase phone volume by one step") { conn.sendMediaAction("VOL_UP") }
                    }

                    Spacer(minLength: 0)

                    Text("Vol: 1 step / tap")
                        .font(.caption2)
                        .foregroundStyle(LinkTheme.textTertiary)
                        .lineLimit(1)
                        .help("Each volume press adjusts Android media volume by one step.")
                }
                .disabled(!conn.isConnected)

                Divider()

                HStack(alignment: .center, spacing: LS.s) {
                    Button {
                        conn.isRingingPhone ? conn.stopRingingPhone() : conn.ringPhone()
                    } label: {
                        Label(
                            conn.isRingingPhone ? "Stop ringing" : "Ring phone",
                            systemImage: conn.isRingingPhone ? "bell.slash.fill" : "bell.and.waves.left.and.right.fill"
                        )
                    }
                    .buttonStyle(.bordered)
                    .tint(conn.isRingingPhone ? LinkTheme.danger : nil)
                    .disabled(!conn.isConnected)

                    Text(conn.isRingingPhone ? "Ringing phone…" : "Play a sound to locate your device")
                        .font(.caption)
                        .foregroundStyle(conn.isRingingPhone ? LinkTheme.danger : .secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func formatMediaTime(_ ms: Double) -> String {
        let totalSeconds = max(0, Int(ms / 1000))
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    private func mediaButton(_ icon: String, _ label: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: prominent ? 14 : 13, weight: prominent ? .semibold : .regular))
                .frame(width: prominent ? 32 : 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                        .fill(prominent ? LinkTheme.surfaceAlt : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                        .strokeBorder(prominent ? LinkTheme.hairline.opacity(0.6) : Color.clear, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .help(label)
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
                Spacer(minLength: 0)
                HStack(spacing: LS.s) {
                    Button("Open clipboard") { selectedSection = .clipboard }
                        .buttonStyle(.bordered)
                    if let latest = clip.history.first, latest.isUrl,
                       let url = URL(string: latest.content.trimmingCharacters(in: .whitespacesAndNewlines)),
                       ClipboardSyncManager.isValidWebURL(latest.content) {
                        Button("Open on Mac") { NSWorkspace.shared.open(url) }
                            .buttonStyle(.bordered)
                        Button("Open on phone") { clip.handoffURLToAndroid(latest.content) }
                            .buttonStyle(.bordered)
                            .disabled(!conn.isConnected)
                    }
                }
            }
        }
    }

    private var recentNotificationsCard: some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                HStack {
                    Label("Recent notifications", systemImage: "bell").font(.headline)
                    Spacer()
                    Button("View all") { selectedSection = .notifications }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LinkTheme.accent)
                }
                if conn.notifications.isEmpty {
                    Text("You’re all caught up. New phone alerts will appear here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, LS.s)
                } else {
                    ForEach(Array(conn.notifications.prefix(3))) { item in
                        HStack(alignment: .top, spacing: LS.s) {
                            AvatarView(name: item.appName, size: 28)
                            VStack(alignment: .leading, spacing: 2) {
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
                }
            }
        }
    }

    private var recentPhotosCard: some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                HStack {
                    Label("Recent photos", systemImage: "photo").font(.headline)
                    Spacer()
                    Button("Open gallery") { selectedSection = .photos }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LinkTheme.accent)
                }
                let recent = Array(conn.remotePhotos.prefix(6))
                if recent.isEmpty {
                    Text(conn.isConnected ? "Open Photos to load your Android gallery." : "Connect your phone to preview recent photos.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, LS.s)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: LS.s), count: 6), spacing: LS.s) {
                        ForEach(recent) { item in
                            Button {
                                selectedSection = .photos
                            } label: {
                                OverviewPhotoThumb(id: item.id, base64: item.thumbnailBase64, isVideo: item.isVideo)
                                    .frame(height: 76)
                                    .frame(maxWidth: .infinity)
                                    .background(LinkTheme.surfaceAlt)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if conn.remotePhotosTotalCount > conn.remotePhotos.count {
                        Text("\(conn.remotePhotos.count) of \(conn.remotePhotosTotalCount) loaded")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct OverviewPhotoThumb: View {
    let id: String
    let base64: String?
    let isVideo: Bool

    private var cachedImage: NSImage? {
        if let hit = photoThumbnailCache.object(forKey: id as NSString) {
            return hit
        }
        guard let base64, !base64.isEmpty,
              let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              let img = NSImage(data: data) else {
            return nil
        }
        photoThumbnailCache.setObject(img, forKey: id as NSString)
        return img
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let img = cachedImage {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: isVideo ? "film" : "photo")
                    .foregroundStyle(.secondary)
            }
            if isVideo {
                Image(systemName: "play.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(Color.black.opacity(0.6))
                    .clipShape(Circle())
                    .padding(3)
            }
        }
        .clipped()
    }
}
