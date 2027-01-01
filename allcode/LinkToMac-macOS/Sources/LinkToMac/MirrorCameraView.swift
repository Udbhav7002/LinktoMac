import AppKit
import SwiftUI

struct MirrorAndCameraWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var adb = ADBBridge.shared
    @ObservedObject private var audio = AudioStreamPlayer.shared
    @ObservedObject private var popOut = MirrorPopOutController.shared
    /// Optional integration hooks populated once parallel Wave 4A/4B popovers
    /// (`AndroidAppsPopoverView`, `ADBBridge` wireless debugging) are wired.
    var onOpenApps: (() -> Void)? = nil
    var onWirelessDebug: (() -> Void)? = nil
    @LocalState private var showControlsHelp = false
    @LocalState private var showQuickType = false
    @LocalState private var quickText = ""

    private let studioBackground = Color(white: 0.08)

    var body: some View {
        VStack(spacing: 0) {
            topBar
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if showQuickType && conn.liveVideoFrame != nil && isMirrorMode && !popOut.isPoppedOut {
                quickTypeBar
            }
            if conn.liveVideoFrame != nil && ((isMirrorMode && !popOut.isPoppedOut) || isCameraMode) {
                bottomDock
            }
        }
        .background(studioBackground)
    }

    private var isMirrorMode: Bool {
        conn.activeStreamMode == "MIRROR"
    }

    private var isCameraMode: Bool {
        conn.activeStreamMode == "WEBCAM_BACK" || conn.activeStreamMode == "WEBCAM_FRONT"
    }

    private var isMicMode: Bool {
        conn.activeStreamMode == "MIC_STREAM"
    }

    // MARK: - Slim Top Source & Status Bar

    private var topBar: some View {
        HStack(spacing: LS.m) {
            HStack(spacing: LS.s) {
                StatusDot(state: conn.isConnected ? (conn.activeStreamMode != "NONE" ? .connected : .waiting) : .disconnected)
                VStack(alignment: .leading, spacing: 0) {
                    Text(conn.connectedDeviceName ?? "Mirror & Camera")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(statusSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 140, alignment: .leading)

            Spacer(minLength: LS.s)

            // Compact segmented source picker (replaces the cluttered left sidebar)
            HStack(spacing: 2) {
                sourcePill("Screen", "iphone", "MIRROR")
                sourcePill("Rear", "camera", "WEBCAM_BACK")
                sourcePill("Front", "person.crop.circle", "WEBCAM_FRONT")
                sourcePill("Mic", "mic", "MIC_STREAM")
            }
            .padding(3)
            .background(Color.white.opacity(0.08))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))

            Spacer(minLength: LS.s)

            HStack(spacing: LS.s) {
                if let onOpenApps {
                    Button(action: onOpenApps) {
                        Label("Apps", systemImage: "square.grid.2x2")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .disabled(!conn.isConnected)
                    .opacity(conn.isConnected ? 1 : 0.45)
                    .help("Browse and launch Android apps")
                }

                if let onWirelessDebug {
                    Button(action: onWirelessDebug) {
                        Label("Wireless", systemImage: "wifi")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("Pair or connect via ADB Wireless Debugging")
                }

                if conn.isConnected && isMirrorMode {
                    Button {
                        if popOut.isPoppedOut {
                            popOut.focusOrDockBack()
                        } else {
                            popOut.popOut()
                        }
                    } label: {
                        Label(
                            popOut.isPoppedOut ? "Dock back" : "Pop out",
                            systemImage: popOut.isPoppedOut ? "arrow.down.right.and.arrow.up.left" : "macwindow.on.rectangle"
                        )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(popOut.isPoppedOut ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.10))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(popOut.isPoppedOut ? "Return the phone screen to this window" : "Pop the phone screen out into its own window")
                    .accessibilityLabel(popOut.isPoppedOut ? "Dock mirror back" : "Pop out mirror window")

                    Menu {
                        ForEach(MirrorQualityOption.allCases) { option in
                            Button {
                                popOut.setQuality(option)
                            } label: {
                                if popOut.mirrorQuality == option {
                                    Label("\(option.label) — \(option.detail)", systemImage: "checkmark")
                                } else {
                                    Text("\(option.label) — \(option.detail)")
                                }
                            }
                        }
                    } label: {
                        Label(popOut.mirrorQuality.label, systemImage: "speedometer")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Adjust mirror bitrate and resolution for speed vs sharpness")
                    .accessibilityLabel("Mirror quality")

                    Button {
                        conn.sendEnvelope(LinkEnvelope(
                            type: "STREAM_CONTROL",
                            payload: ["mode": "REQUEST_MEDIA_PROJECTION"]
                        ))
                    } label: {
                        Label("HD", systemImage: "sparkles.tv")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("Request HD high-FPS screen capture on your phone")
                    .accessibilityLabel("Request HD capture mode")
                }

                if adb.isUSBDeviceConnected && adb.isScrcpyAvailable {
                    Menu {
                        Button("Open USB mirror") {
                            adb.launchNativeScrcpy(screenOff: conn.isScreenOffMirror, stayAwake: true)
                        }
                        Divider()
                        Toggle("Turn phone screen off", isOn: $conn.isScreenOffMirror)
                    } label: {
                        Label("USB", systemImage: "cable.connector")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Open low-latency scrcpy USB mirror")
                }

                if conn.activeStreamMode != "NONE" {
                    Button {
                        stopActiveStream()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color(nsColor: .systemRed))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(nsColor: .systemRed).opacity(0.16))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("Stop active stream")
                }

                Button {
                    showControlsHelp.toggle()
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Controls & keyboard shortcuts")
                .popover(isPresented: $showControlsHelp, arrowEdge: .bottom) {
                    ControlsHelpPopover()
                }
            }
            .frame(minWidth: 120, alignment: .trailing)
        }
        .padding(.horizontal, LS.l)
        .frame(height: 52)
        .background(Color(white: 0.11))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
        }
    }

    private func sourcePill(_ title: String, _ icon: String, _ mode: String) -> some View {
        let isActive = conn.activeStreamMode == mode
        return Button {
            if isMicMode && mode != "MIC_STREAM" {
                audio.stop()
            }
            if mode == "MIRROR" {
                popOut.sendCurrentQuality()
            }
            conn.setStreamMode(mode)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.caption.weight(isActive ? .semibold : .medium))
            }
            .foregroundStyle(isActive ? .white : .white.opacity(0.7))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isActive ? Color.accentColor : Color.clear)
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!conn.isConnected)
        .opacity(conn.isConnected ? 1 : 0.45)
    }

    private func stopActiveStream() {
        audio.stop()
        conn.setStreamMode("NONE")
    }

    private var statusSubtitle: String {
        guard conn.isConnected else {
            return conn.isAwaitingReconnect ? "Waiting to reconnect" : "Disconnected"
        }
        switch conn.activeStreamMode {
        case "MIRROR": return "Screen mirror · \(conn.connectionTransport)"
        case "WEBCAM_BACK": return "Rear camera · \(conn.connectionTransport)"
        case "WEBCAM_FRONT": return "Front camera · \(conn.connectionTransport)"
        case "MIC_STREAM": return "Microphone · \(conn.connectionTransport)"
        default: return "Ready · \(conn.connectionTransport)"
        }
    }

    // MARK: - Main Video / Hero Stage

    private var stage: some View {
        ZStack {
            studioBackground
            if isMicMode {
                LiveMicStudioView(
                    audio: audio,
                    transport: conn.connectionTransport,
                    onStop: stopActiveStream
                )
            } else if isMirrorMode && popOut.isPoppedOut {
                VStack(spacing: LS.l) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.06))
                            .frame(width: 68, height: 68)
                        Image(systemName: "macwindow.on.rectangle")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    VStack(spacing: LS.xs) {
                        Text("Mirroring in pop-out window")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("You can minimize LinkToMac and keep the phone window anywhere on screen.")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.55))
                            .multilineTextAlignment(.center)
                    }
                    HStack(spacing: LS.s) {
                        Button("Bring to Front") { popOut.bringToFront() }
                            .buttonStyle(.borderedProminent)
                        Button("Dock Back") { popOut.dockBack() }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(LS.xxl)
                .frame(maxWidth: 420)
            } else if (isMirrorMode || isCameraMode), let frame = conn.liveVideoFrame {
                RemoteScreenCanvas(
                    frame: frame,
                    rotationSteps: popOut.rotationSteps,
                    cornerRadius: isMirrorMode ? 18 : 12,
                    interactionEnabled: conn.isConnected && conn.isPhoneAccessibilityEnabled && isMirrorMode,
                    canDropFiles: conn.isConnected,
                    onTap: { x, y in
                        conn.sendRemoteTap(normalizedX: x, normalizedY: y)
                    },
                    onLongPress: { x, y in
                        conn.sendRemoteLongPress(normalizedX: x, normalizedY: y)
                    },
                    onTouch: { phase, x, y in
                        conn.sendRemoteTouch(phase: phase, normalizedX: x, normalizedY: y)
                    },
                    onScroll: { x, y, dx, dy, phase in
                        conn.sendRemoteScroll(normalizedX: x, normalizedY: y, deltaX: dx, deltaY: dy, phase: phase)
                    },
                    onPinch: { x, y, scale in
                        conn.sendRemotePinch(normalizedX: x, normalizedY: y, scale: scale)
                    },
                    onKey: { keyCode in
                        conn.sendRemoteKeyEvent(keyCode)
                    },
                    onText: { text in
                        conn.sendRemoteText(text)
                    },
                    onAction: { action in
                        conn.sendRemoteAction(action)
                    },
                    onDropFile: { url in
                        conn.sendFileToAndroid(fileURL: url)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyHero
            }

            if conn.isConnected && !conn.isPhoneAccessibilityEnabled && isMirrorMode && !popOut.isPoppedOut {
                VStack {
                    Label("Enable Accessibility on your phone for clicks, scrolling, and navigation.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(LinkTheme.warning.opacity(0.9))
                        .clipShape(Capsule())
                        .padding(.top, LS.m)
                    Spacer()
                }
            }
        }
    }

    private var emptyHero: some View {
        VStack(spacing: LS.l) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 72, height: 72)
                Image(systemName: "iphone")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.white.opacity(0.85))
            }

            VStack(spacing: LS.xs) {
                Text("Control your phone")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                Text(conn.isConnected
                     ? "Mirror your screen or pick a camera source above."
                     : "Connect your Android device to start mirroring.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: LS.m) {
                Button {
                    popOut.sendCurrentQuality()
                    conn.setStreamMode("MIRROR")
                } label: {
                    Label("Start Mirroring", systemImage: "play.fill")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!conn.isConnected)

                if adb.isUSBDeviceConnected && adb.isScrcpyAvailable {
                    Button {
                        adb.launchNativeScrcpy(screenOff: conn.isScreenOffMirror, stayAwake: true)
                    } label: {
                        Label("USB Mirror", systemImage: "cable.connector")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            if conn.isConnected && !conn.isPhoneAccessibilityEnabled {
                Label("Turn on LinkToMac Accessibility on your phone to enable clicks and scrolling.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(LinkTheme.warning)
            }
        }
        .padding(LS.xxl)
        .frame(maxWidth: 420)
    }

    // MARK: - Optional Quick Type Strip

    private var quickTypeBar: some View {
        HStack(spacing: LS.s) {
            TextField("Type text to send to focused phone field…", text: $quickText)
                .textFieldStyle(.roundedBorder)
                .onSubmit { sendQuickText() }
            Button("Send") { sendQuickText() }
                .buttonStyle(.borderedProminent)
                .disabled(quickText.isEmpty || !conn.isPhoneAccessibilityEnabled)
            Button("Paste Clipboard") {
                if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
                    conn.sendRemoteText(text)
                }
            }
            .buttonStyle(.bordered)
            .disabled(!conn.isPhoneAccessibilityEnabled)
            Button { showQuickType = false } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.white.opacity(0.7))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, LS.m)
        .padding(.vertical, LS.s)
        .background(Color(white: 0.14))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func sendQuickText() {
        guard !quickText.isEmpty else { return }
        conn.sendRemoteText(quickText)
        quickText = ""
    }

    // MARK: - Compact Floating Bottom Dock

    private var bottomDock: some View {
        HStack(spacing: 4) {
            if isMirrorMode {
                dockButton("chevron.left", "Back (Right-click or Esc)") {
                    conn.sendRemoteKeyEvent(4)
                }
                dockButton("circle", "Home (Cmd+Shift+H)") {
                    conn.sendRemoteKeyEvent(3)
                }
                dockButton("square", "Recent apps (Cmd+Shift+R)") {
                    conn.sendRemoteKeyEvent(187)
                }
                dockDivider
                dockButton("bell", "Notifications (Cmd+Shift+N)") {
                    conn.sendRemoteAction("NOTIFICATIONS")
                }
                dockButton("slider.horizontal.3", "Quick settings (Cmd+Shift+Q)") {
                    conn.sendRemoteAction("QUICK_SETTINGS")
                }
                dockButton("speaker.minus", "Volume down") {
                    conn.sendMediaAction("VOL_DOWN")
                }
                dockButton("speaker.plus", "Volume up") {
                    conn.sendMediaAction("VOL_UP")
                }
                dockDivider
                dockButton("arrow.clockwise", "Refresh frame") {
                    conn.sendEnvelope(LinkEnvelope(
                        type: "STREAM_CONTROL",
                        payload: ["mode": "REFRESH_FRAME"]
                    ))
                }
                dockButton("rotate.right", "Rotate preview 90°") {
                    popOut.rotationSteps = (popOut.rotationSteps + 1) % 4
                }
                dockButton("keyboard", "Quick type bar", active: showQuickType) {
                    showQuickType.toggle()
                }
                dockButton("camera.viewfinder", "Take screenshot (Cmd+Shift+S)") {
                    conn.sendRemoteAction("SCREENSHOT")
                }
                dockButton("macwindow.on.rectangle", "Pop out into floating window") {
                    popOut.popOut()
                }
                dockButton("lock", "Lock phone (Cmd+Shift+L)") {
                    conn.sendRemoteKeyEvent(26)
                }
            } else if isCameraMode {
                dockButton("arrow.clockwise", "Refresh frame") {
                    conn.sendEnvelope(LinkEnvelope(
                        type: "STREAM_CONTROL",
                        payload: ["mode": "REFRESH_FRAME"]
                    ))
                }
                dockButton("rotate.right", "Rotate preview 90°") {
                    popOut.rotationSteps = (popOut.rotationSteps + 1) % 4
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(white: 0.16))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        .padding(.vertical, LS.m)
        .opacity((isMirrorMode || isCameraMode) ? 1 : 0)
    }

    private var dockDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 4)
    }

    private func dockButton(_ symbol: String, _ tooltip: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? .white : .white.opacity(0.85))
                .frame(width: 30, height: 28)
                .background(active ? Color.accentColor : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!conn.isConnected)
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

// MARK: - Mirror Quality Presets

enum MirrorQualityOption: String, CaseIterable, Identifiable {
    case fast
    case balanced
    case sharp

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fast: return "Fast"
        case .balanced: return "Balanced"
        case .sharp: return "Sharp"
        }
    }

    var detail: String {
        switch self {
        case .fast: return "360p · lowest latency (600 Kbps)"
        case .balanced: return "480p/540p · balanced (1.1 Mbps)"
        case .sharp: return "720p · sharpest (2 Mbps)"
        }
    }
}

// MARK: - Standalone Pop-Out Window for Wireless Screen Mirror

@MainActor
final class MirrorPopOutController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = MirrorPopOutController()

    @Published var isPoppedOut: Bool = false
    @Published var isAlwaysOnTop: Bool = false
    @Published var rotationSteps: Int = 0
    @Published var mirrorQuality: MirrorQualityOption

    private static let qualityDefaultsKey = "LinkToMac.MirrorQuality"
    private var window: NSWindow?

    private override init() {
        let saved = UserDefaults.standard.string(forKey: Self.qualityDefaultsKey) ?? ""
        self.mirrorQuality = MirrorQualityOption(rawValue: saved) ?? .fast
        super.init()
    }

    func setQuality(_ option: MirrorQualityOption) {
        mirrorQuality = option
        UserDefaults.standard.set(option.rawValue, forKey: Self.qualityDefaultsKey)
        sendCurrentQuality()
    }

    func sendCurrentQuality() {
        guard ConnectionManager.shared.isConnected else { return }
        ConnectionManager.shared.sendEnvelope(LinkEnvelope(
            type: "STREAM_CONTROL",
            payload: ["mode": "SET_QUALITY", "quality": mirrorQuality.rawValue]
        ))
    }

    func refreshForActiveDevice() {
        rotationSteps = 0
        if let existing = window {
            existing.title = windowTitle(for: ConnectionManager.shared)
        }
    }

    func popOut() {
        let conn = ConnectionManager.shared
        if let existing = window {
            existing.title = windowTitle(for: conn)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            isPoppedOut = true
            return
        }

        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetSize = initialContentSize(for: conn.liveVideoFrame, maxVisible: visibleFrame.size)
        let contentRect = NSRect(origin: .zero, size: targetSize)

        let win = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = windowTitle(for: conn)
        win.isReleasedWhenClosed = false
        win.contentMinSize = NSSize(width: 240, height: 340)
        win.backgroundColor = NSColor(white: 0.08, alpha: 1)
        win.level = isAlwaysOnTop ? .floating : .normal
        win.delegate = self
        win.contentView = NSHostingView(rootView: MirrorPopOutView(controller: self))
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.window = win
        self.isPoppedOut = true
    }

    func bringToFront() {
        guard let window else {
            popOut()
            return
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func focusOrDockBack() {
        dockBack()
    }

    func dockBack() {
        window?.close()
    }

    func toggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        window?.level = isAlwaysOnTop ? .floating : .normal
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        isPoppedOut = false
    }

    private func windowTitle(for conn: ConnectionManager) -> String {
        "LinkToMac — \(conn.connectedDeviceName ?? "Android")"
    }

    private func initialContentSize(for frame: NSImage?, maxVisible: NSSize) -> NSSize {
        let controlBarHeight: CGFloat = 46
        let maxHeight = max(420, min(780, maxVisible.height * 0.84))
        let maxWidth = max(260, min(900, maxVisible.width * 0.84))
        let aspect: CGFloat
        if let frame, frame.size.width > 0, frame.size.height > 0 {
            let rotated = rotationSteps % 2 == 1
            let w = rotated ? frame.size.height : frame.size.width
            let h = rotated ? frame.size.width : frame.size.height
            aspect = w / h
        } else {
            aspect = 9.0 / 20.0
        }
        var contentH = maxHeight
        var contentW = contentH * aspect
        if contentW > maxWidth {
            contentW = maxWidth
            contentH = contentW / aspect
        }
        return NSSize(width: max(260, contentW.rounded()), height: max(360, (contentH + controlBarHeight).rounded()))
    }
}

private struct MirrorPopOutView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject var controller: MirrorPopOutController

    private let studioBackground = Color(white: 0.08)

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                studioBackground
                if let frame = conn.liveVideoFrame, conn.activeStreamMode == "MIRROR" {
                    RemoteScreenCanvas(
                        frame: frame,
                        rotationSteps: controller.rotationSteps,
                        cornerRadius: 0,
                        interactionEnabled: conn.isConnected && conn.isPhoneAccessibilityEnabled,
                        canDropFiles: conn.isConnected,
                        onTap: { x, y in
                            conn.sendRemoteTap(normalizedX: x, normalizedY: y)
                        },
                        onLongPress: { x, y in
                            conn.sendRemoteLongPress(normalizedX: x, normalizedY: y)
                        },
                        onTouch: { phase, x, y in
                            conn.sendRemoteTouch(phase: phase, normalizedX: x, normalizedY: y)
                        },
                        onScroll: { x, y, dx, dy, phase in
                            conn.sendRemoteScroll(normalizedX: x, normalizedY: y, deltaX: dx, deltaY: dy, phase: phase)
                        },
                        onPinch: { x, y, scale in
                            conn.sendRemotePinch(normalizedX: x, normalizedY: y, scale: scale)
                        },
                        onKey: { keyCode in
                            conn.sendRemoteKeyEvent(keyCode)
                        },
                        onText: { text in
                            conn.sendRemoteText(text)
                        },
                        onAction: { action in
                            conn.sendRemoteAction(action)
                        },
                        onDropFile: { url in
                            conn.sendFileToAndroid(fileURL: url)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: LS.m) {
                        Image(systemName: "iphone")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(.white.opacity(0.6))
                        Text(conn.isConnected ? "Screen mirror stopped" : (conn.isAwaitingReconnect ? "Waiting to reconnect…" : "Disconnected"))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.white.opacity(0.8))
                        Button("Start Mirroring") {
                            controller.sendCurrentQuality()
                            conn.setStreamMode("MIRROR")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!conn.isConnected)
                    }
                    .padding(LS.l)
                }

                if conn.isConnected && !conn.isPhoneAccessibilityEnabled && conn.activeStreamMode == "MIRROR" {
                    VStack {
                        Text("Enable Accessibility on your phone for clicks & scrolling.")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(LinkTheme.warning.opacity(0.9))
                            .clipShape(Capsule())
                            .padding(LS.s)
                        Spacer()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 2) {
                popButton("chevron.left", "Back") { conn.sendRemoteKeyEvent(4) }
                popButton("circle", "Home") { conn.sendRemoteKeyEvent(3) }
                popButton("square", "Recent apps") { conn.sendRemoteKeyEvent(187) }
                Divider().frame(height: 16).padding(.horizontal, 2)
                popButton("speaker.minus", "Volume down") { conn.sendMediaAction("VOL_DOWN") }
                popButton("speaker.plus", "Volume up") { conn.sendMediaAction("VOL_UP") }
                popButton("rotate.right", "Rotate 90°") {
                    controller.rotationSteps = (controller.rotationSteps + 1) % 4
                }
                Menu {
                    ForEach(MirrorQualityOption.allCases) { option in
                        Button {
                            controller.setQuality(option)
                        } label: {
                            if controller.mirrorQuality == option {
                                Label("\(option.label) — \(option.detail)", systemImage: "checkmark")
                            } else {
                                Text("\(option.label) — \(option.detail)")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "speedometer")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 26, height: 26)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Quality: \(controller.mirrorQuality.label)")
                .accessibilityLabel("Mirror quality")
                Spacer(minLength: 4)
                popButton(
                    controller.isAlwaysOnTop ? "pin.fill" : "pin",
                    controller.isAlwaysOnTop ? "Unpin from top" : "Keep on top",
                    active: controller.isAlwaysOnTop
                ) {
                    controller.toggleAlwaysOnTop()
                }
                popButton("arrow.down.right.and.arrow.up.left", "Dock back to LinkToMac") {
                    controller.dockBack()
                    DashboardNavigation.shared.openMainWindow(to: .mirrorCamera)
                }
                popButton("stop.fill", "Stop mirroring", tint: Color(nsColor: .systemRed)) {
                    conn.setStreamMode("NONE")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 44)
            .background(Color(white: 0.12))
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }
        }
        .background(studioBackground)
    }

    private func popButton(_ symbol: String, _ tooltip: String, active: Bool = false, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint ?? (active ? .white : .white.opacity(0.82)))
                .frame(width: 26, height: 26)
                .background(active ? Color.accentColor : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

private struct LiveMicStudioView: View {
    @ObservedObject var audio: AudioStreamPlayer
    let transport: String
    let onStop: () -> Void
    @LocalState private var idlePulse = false

    private let barCount = 24

    private var visualLevel: Double {
        min(1.0, max(0.0, Double(audio.level) * 3.0))
    }

    private var statusText: String {
        if audio.isMuted {
            return "Monitoring muted"
        }
        if audio.isPlaying {
            return "Receiving live audio · \(transport)"
        }
        return "Waiting for audio from phone…"
    }

    var body: some View {
        VStack(spacing: LS.l) {
            ZStack {
                Circle()
                    .fill(audio.isMuted ? Color.white.opacity(0.06) : Color.accentColor.opacity(0.18))
                    .frame(width: 96, height: 96)
                    .scaleEffect(audio.isMuted ? 1.0 : (1.0 + visualLevel * 0.42 + (idlePulse ? 0.08 : 0.0)))
                    .animation(interfaceReduceMotion ? nil : .easeOut(duration: 0.12), value: audio.level)

                Circle()
                    .fill(audio.isMuted ? Color.white.opacity(0.10) : Color.accentColor.opacity(0.28))
                    .frame(width: 78, height: 78)
                    .scaleEffect(audio.isMuted ? 1.0 : (1.0 + visualLevel * 0.20))
                    .animation(interfaceReduceMotion ? nil : .easeOut(duration: 0.08), value: audio.level)

                Circle()
                    .fill(audio.isMuted ? Color.white.opacity(0.12) : Color.accentColor)
                    .frame(width: 64, height: 64)

                Image(systemName: audio.isMuted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(audio.isMuted ? .white.opacity(0.7) : .white)
            }
            .frame(width: 140, height: 112)
            .onAppear {
                guard !interfaceReduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    idlePulse = true
                }
            }

            VStack(spacing: LS.xs) {
                Text("Live Microphone")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                Text(statusText)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.6))
            }

            // Live RMS bar meter
            VStack(spacing: LS.xs) {
                HStack(spacing: 4) {
                    ForEach(0..<barCount, id: \.self) { index in
                        let threshold = Double(index + 1) / Double(barCount)
                        let active = visualLevel >= threshold
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(barColor(index: index, active: active))
                            .frame(width: 8, height: active ? 22 : 14)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                )
                .animation(interfaceReduceMotion ? nil : .easeOut(duration: 0.08), value: audio.level)

                Text("RMS \(Int((min(1.0, max(0.0, audio.level)) * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45))
            }

            HStack(spacing: LS.m) {
                Button {
                    audio.isMuted.toggle()
                } label: {
                    Label(
                        audio.isMuted ? "Unmute Monitoring" : "Mute Monitoring",
                        systemImage: audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                    )
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(audio.isMuted ? Color.accentColor : Color.white.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)

                Button(action: onStop) {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color(nsColor: .systemRed))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color(nsColor: .systemRed).opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Text("Listening on Mac speakers. A system-wide 'LinkToMac Mic' driver requires a signed CoreAudio HAL extension.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.5))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .padding(LS.xxl)
        .frame(maxWidth: 440)
    }

    private func barColor(index: Int, active: Bool) -> Color {
        guard active else { return Color.white.opacity(0.12) }
        if audio.isMuted { return Color.white.opacity(0.35) }
        let ratio = Double(index + 1) / Double(barCount)
        if ratio >= 0.85 { return Color(nsColor: .systemRed) }
        if ratio >= 0.65 { return LinkTheme.warning }
        return LinkTheme.success
    }
}

private struct ControlsHelpPopover: View {
    private let rows: [(String, String)] = [
        ("Left-click", "Tap"),
        ("Click and hold", "Long press"),
        ("Click, hold, and drag", "Swipe / live drag"),
        ("Right-click", "Back"),
        ("Mouse wheel", "Vertical scroll"),
        ("Shift + mouse wheel", "Horizontal scroll"),
        ("Two-finger trackpad", "Smooth 2D scroll"),
        ("Pinch / Option + scroll", "Pinch-to-zoom"),
        ("Type / Cmd+V", "Type or paste into focused field"),
        ("Cmd+A / C / X", "Select all / copy / cut"),
        ("Esc", "Back"),
        ("Cmd+Shift+H / R", "Home / Recent apps"),
        ("Cmd+Shift+N / Q", "Notifications / Quick settings"),
        ("Cmd+Shift+S / L", "Screenshot / Lock screen"),
        ("Drag file onto preview", "Send file to phone Downloads")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: LS.s) {
            Text("Screen Share Controls").font(.headline)
            Divider()
            ForEach(rows, id: \.0) { row in
                HStack {
                    Text(row.0)
                        .font(.caption.weight(.medium))
                        .frame(width: 165, alignment: .leading)
                    Text(row.1)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(LS.m)
        .frame(width: 350)
    }
}

// MARK: - Unified AppKit Canvas (replaces SwiftUI DragGesture + background ScrollWheelCatcher)

private struct RemoteScreenCanvas: NSViewRepresentable {
    let frame: NSImage
    let rotationSteps: Int
    let cornerRadius: CGFloat
    let interactionEnabled: Bool
    let canDropFiles: Bool
    let onTap: (Double, Double) -> Void
    let onLongPress: (Double, Double) -> Void
    let onTouch: (String, Double, Double) -> Void
    let onScroll: (Double, Double, Double, Double, String) -> Void
    let onPinch: (Double, Double, Double) -> Void
    let onKey: (Int) -> Void
    let onText: (String) -> Void
    let onAction: (String) -> Void
    let onDropFile: (URL) -> Void

    func makeNSView(context: Context) -> RemoteScreenInteractiveView {
        let view = RemoteScreenInteractiveView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: RemoteScreenInteractiveView, context: Context) {
        view.currentFrame = frame
        view.rotationSteps = rotationSteps
        view.screenCornerRadius = cornerRadius
        view.interactionEnabled = interactionEnabled
        view.canDropFiles = canDropFiles
        view.onTap = onTap
        view.onLongPress = onLongPress
        view.onTouch = onTouch
        view.onScroll = onScroll
        view.onPinch = onPinch
        view.onKey = onKey
        view.onText = onText
        view.onAction = onAction
        view.onDropFile = onDropFile
        view.needsDisplay = true
    }
}

/// First-responder AppKit view that renders the mirrored phone frame inside a
/// clean rounded bezel and handles clicks, long presses, live drags, right-click
/// Back, mouse wheel, two-finger trackpad scrolling, pinch-to-zoom, keyboard
/// typing, and Finder file drops.
final class RemoteScreenInteractiveView: NSView {
    var currentFrame: NSImage?
    var rotationSteps: Int = 0
    var screenCornerRadius: CGFloat = 18
    var interactionEnabled: Bool = false
    var canDropFiles: Bool = false

    var onTap: ((Double, Double) -> Void)?
    var onLongPress: ((Double, Double) -> Void)?
    var onTouch: ((String, Double, Double) -> Void)?
    var onScroll: ((Double, Double, Double, Double, String) -> Void)?
    var onPinch: ((Double, Double, Double) -> Void)?
    var onKey: ((Int) -> Void)?
    var onText: ((String) -> Void)?
    var onAction: ((String) -> Void)?
    var onDropFile: ((URL) -> Void)?

    private var pointerDown = false
    private var dragMoved = false
    private var longPressFired = false
    private var downPoint: NSPoint = .zero
    private var downNorm: (x: Double, y: Double) = (0.5, 0.5)
    private var lastMoveSendTime: TimeInterval = 0
    private var longPressTimer: Timer?

    // Trackpad pinch accumulation
    private var pinchScale = 1.0
    private var isDropTargetHighlighted = false

    // Transient visual click / back / long-press ripple
    private var ripplePoint: NSPoint?
    private var rippleColor: NSColor = .white
    private var rippleExpiresAt: TimeInterval = 0
    private var rippleTimer: Timer?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
    }

    deinit {
        longPressTimer?.invalidate()
        rippleTimer?.invalidate()
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    // MARK: - Frame Layout & Coordinate Mapping

    private func displayedImageSize() -> CGSize {
        guard let image = currentFrame else { return .zero }
        let base = image.size
        guard base.width > 0, base.height > 0 else { return .zero }
        return (rotationSteps % 2 == 0) ? base : CGSize(width: base.height, height: base.width)
    }

    private func videoRect() -> NSRect {
        let imgSize = displayedImageSize()
        let available = bounds.insetBy(dx: 24, dy: 16)
        guard imgSize.width > 0, imgSize.height > 0, available.width > 1, available.height > 1 else {
            return .zero
        }
        let imageAspect = imgSize.width / imgSize.height
        let containerAspect = available.width / available.height
        let targetW: CGFloat
        let targetH: CGFloat
        if imageAspect > containerAspect {
            targetW = available.width
            targetH = available.width / imageAspect
        } else {
            targetH = available.height
            targetW = available.height * imageAspect
        }
        return NSRect(
            x: available.minX + (available.width - targetW) / 2,
            y: available.minY + (available.height - targetH) / 2,
            width: targetW,
            height: targetH
        )
    }

    private func normalizedPoint(for localPoint: NSPoint, clamped: Bool = true) -> (x: Double, y: Double)? {
        let rect = videoRect()
        guard rect.width > 1, rect.height > 1 else { return nil }
        if !clamped && !rect.contains(localPoint) { return nil }
        let vx = max(0, min(1, Double((localPoint.x - rect.minX) / rect.width)))
        let vy = max(0, min(1, Double((localPoint.y - rect.minY) / rect.height)))
        switch rotationSteps % 4 {
        case 1: return (vy, 1.0 - vx)         // preview rotated 90° CW -> inverse 90° CCW
        case 2: return (1.0 - vx, 1.0 - vy)   // preview rotated 180°
        case 3: return (1.0 - vy, vx)         // preview rotated 270° CW -> inverse 90° CW
        default: return (vx, vy)
        }
    }

    private func rotateScrollDelta(dx: Double, dy: Double) -> (dx: Double, dy: Double) {
        switch rotationSteps % 4 {
        case 1: return (dy, -dx)
        case 2: return (-dx, -dy)
        case 3: return (-dy, dx)
        default: return (dx, dy)
        }
    }

    private func showRipple(at point: NSPoint, color: NSColor) {
        ripplePoint = point
        rippleColor = color
        rippleExpiresAt = ProcessInfo.processInfo.systemUptime + 0.24
        rippleTimer?.invalidate()
        rippleTimer = Timer.scheduledTimer(withTimeInterval: 0.26, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.ripplePoint = nil
            self.needsDisplay = true
        }
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor(white: 0.08, alpha: 1.0).setFill()
        bounds.fill()

        guard let image = currentFrame else { return }
        let rect = videoRect()
        guard rect.width > 1, rect.height > 1 else { return }

        let clipPath = NSBezierPath(roundedRect: rect, xRadius: screenCornerRadius, yRadius: screenCornerRadius)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .high

        // Soft shadow behind the device frame
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.shadowBlurRadius = 24
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.set()
        NSColor.black.setFill()
        clipPath.fill()
        shadow.shadowColor = nil
        shadow.set()

        // Draw clipped frame
        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()
        if rotationSteps % 4 == 0 {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
        } else {
            let transform = NSAffineTransform()
            transform.translateX(by: rect.midX, yBy: rect.midY)
            transform.rotate(byDegrees: CGFloat((rotationSteps % 4) * 90))
            transform.concat()
            let drawSize = (rotationSteps % 2 == 0) ? rect.size : CGSize(width: rect.height, height: rect.width)
            let drawRect = NSRect(x: -drawSize.width / 2, y: -drawSize.height / 2, width: drawSize.width, height: drawSize.height)
            image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
        }

        // Visual feedback ring for click / long-press / right-click Back
        if let pt = ripplePoint, ProcessInfo.processInfo.systemUptime < rippleExpiresAt {
            let ringRect = NSRect(x: pt.x - 16, y: pt.y - 16, width: 32, height: 32)
            let ring = NSBezierPath(ovalIn: ringRect)
            rippleColor.withAlphaComponent(0.28).setFill()
            ring.fill()
            ring.lineWidth = 2
            rippleColor.withAlphaComponent(0.85).setStroke()
            ring.stroke()
        }

        // Drop-to-send highlight overlay
        if isDropTargetHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            rect.fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Crisp bezel outline (accent tinted when focused for typing or dragging files)
        let border = NSBezierPath(roundedRect: rect, xRadius: screenCornerRadius, yRadius: screenCornerRadius)
        if isDropTargetHighlighted {
            border.lineWidth = 3
            NSColor.controlAccentColor.setStroke()
        } else if interactionEnabled && window?.firstResponder === self {
            border.lineWidth = 1.5
            NSColor.controlAccentColor.withAlphaComponent(0.75).setStroke()
        } else {
            border.lineWidth = 1
            NSColor.white.withAlphaComponent(0.14).setStroke()
        }
        border.stroke()

        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Pointer Events (Tap, Long Press, Live Drag, Right-Click Back)

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard interactionEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard let norm = normalizedPoint(for: local, clamped: false) else { return }

        pointerDown = true
        dragMoved = false
        longPressFired = false
        downPoint = local
        downNorm = norm
        lastMoveSendTime = ProcessInfo.processInfo.systemUptime

        onTouch?("began", norm.x, norm.y)

        longPressTimer?.invalidate()
        longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            guard let self, self.pointerDown, !self.dragMoved else { return }
            self.longPressFired = true
            self.onTouch?("cancelled", self.downNorm.x, self.downNorm.y)
            self.onLongPress?(self.downNorm.x, self.downNorm.y)
            self.showRipple(at: self.downPoint, color: .systemBlue)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard interactionEnabled, pointerDown, !longPressFired else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard let norm = normalizedPoint(for: local, clamped: true) else { return }

        if !dragMoved {
            let dist = hypot(local.x - downPoint.x, local.y - downPoint.y)
            if dist <= 6 { return }
            dragMoved = true
            longPressTimer?.invalidate()
            longPressTimer = nil
        }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastMoveSendTime >= 0.016 else { return }
        lastMoveSendTime = now
        onTouch?("moved", norm.x, norm.y)
    }

    override func mouseUp(with event: NSEvent) {
        longPressTimer?.invalidate()
        longPressTimer = nil
        guard pointerDown else { return }
        defer {
            pointerDown = false
            dragMoved = false
            longPressFired = false
        }
        guard interactionEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        let norm = normalizedPoint(for: local, clamped: true) ?? downNorm

        if longPressFired {
            return
        }
        if dragMoved {
            onTouch?("moved", norm.x, norm.y)
            onTouch?("ended", norm.x, norm.y)
        } else {
            onTouch?("cancelled", norm.x, norm.y)
            onTap?(norm.x, norm.y)
            showRipple(at: local, color: .white)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard interactionEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard videoRect().contains(local) else { return }
        onKey?(4) // KEYCODE_BACK — matches Microsoft Phone Link right-click behavior
        showRipple(at: local, color: .systemOrange)
    }

    // MARK: - Mouse Wheel, Two-Finger Trackpad Scroll & Option+Scroll Zoom

    override func scrollWheel(with event: NSEvent) {
        guard interactionEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard let norm = normalizedPoint(for: local, clamped: false) else { return }
        let rect = videoRect()
        guard rect.width > 1, rect.height > 1 else { return }

        if event.modifierFlags.contains(.option) {
            if event.momentumPhase != [] { return }
            let raw = event.hasPreciseScrollingDeltas ? Double(event.scrollingDeltaY) / 120.0 : Double(event.scrollingDeltaY) * 0.12
            guard abs(raw) > 0.01 else { return }
            let scale = max(0.45, min(2.2, 1.0 + raw))
            onPinch?(norm.x, norm.y, scale)
            return
        }

        if event.hasPreciseScrollingDeltas {
            if event.momentumPhase != [] { return }

            let phaseName: String
            switch event.phase {
            case .began: phaseName = "began"
            case .changed: phaseName = "changed"
            case .ended: phaseName = "ended"
            case .cancelled: phaseName = "cancelled"
            case .mayBegin: return
            default: phaseName = "wheel"
            }

            var rawDx = Double(event.scrollingDeltaX)
            var rawDy = Double(event.scrollingDeltaY)
            if abs(rawDx) < abs(rawDy) * 0.25 { rawDx = 0 }
            else if abs(rawDy) < abs(rawDx) * 0.25 { rawDy = 0 }

            let speedScale = 1.35
            let dx = (rawDx / Double(rect.width)) * speedScale
            let dy = (rawDy / Double(rect.height)) * speedScale
            let rotated = rotateScrollDelta(dx: dx, dy: dy)
            if phaseName == "wheel" && abs(rotated.dx) < 0.0005 && abs(rotated.dy) < 0.0005 {
                return
            }
            onScroll?(norm.x, norm.y, rotated.dx, rotated.dy, phaseName)
        } else {
            var rawDx = Double(event.scrollingDeltaX)
            var rawDy = Double(event.scrollingDeltaY)
            if event.modifierFlags.contains(.shift) && abs(rawDx) < 0.001 {
                rawDx = rawDy
                rawDy = 0
            }
            let clampedDx = max(-0.42, min(0.42, rawDx * 0.16))
            let clampedDy = max(-0.42, min(0.42, rawDy * 0.15))
            let rotated = rotateScrollDelta(dx: clampedDx, dy: clampedDy)
            guard abs(rotated.dx) > 0.001 || abs(rotated.dy) > 0.001 else { return }
            onScroll?(norm.x, norm.y, rotated.dx, rotated.dy, "wheel")
        }
    }

    // MARK: - Trackpad Two-Finger Pinch-to-Zoom

    override func magnify(with event: NSEvent) {
        guard interactionEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard let norm = normalizedPoint(for: local, clamped: false) else { return }

        if event.phase == .began {
            pinchScale = 1.0
        }
        pinchScale *= Double(1.0 + event.magnification)
        if event.phase == .ended || abs(pinchScale - 1.0) >= 0.18 {
            let scale = max(0.4, min(2.5, pinchScale))
            if abs(scale - 1.0) >= 0.04 {
                onPinch?(norm.x, norm.y, scale)
            }
            pinchScale = 1.0
        }
    }

    // MARK: - Keyboard Typing & Shortcuts

    override func keyDown(with event: NSEvent) {
        guard interactionEnabled else {
            super.keyDown(with: event)
            return
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if mods.contains(.command) {
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if mods.contains(.shift) {
                switch key {
                case "h": onKey?(3); return
                case "r": onKey?(187); return
                case "n": onAction?("NOTIFICATIONS"); return
                case "q": onAction?("QUICK_SETTINGS"); return
                case "s": onAction?("SCREENSHOT"); return
                case "l": onKey?(26); return
                default: break
                }
            } else {
                switch key {
                case "v":
                    if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
                        onText?(text)
                    } else {
                        onAction?("PASTE")
                    }
                    return
                case "a": onAction?("SELECT_ALL"); return
                case "c": onAction?("COPY"); return
                case "x": onAction?("CUT"); return
                default: break
                }
            }
            super.keyDown(with: event)
            return
        }

        if mods.contains(.control) {
            super.keyDown(with: event)
            return
        }

        switch event.keyCode {
        case 53:  onKey?(4); return
        case 51:  onKey?(67); return
        case 117: onKey?(112); return
        case 36, 76: onKey?(66); return
        case 48:  onKey?(61); return
        case 123: onKey?(21); return
        case 124: onKey?(22); return
        case 125: onKey?(20); return
        case 126: onKey?(19); return
        case 116: onKey?(92); return
        case 121: onKey?(93); return
        case 115: onKey?(122); return
        case 119: onKey?(123); return
        default: break
        }

        if let chars = event.characters, !chars.isEmpty,
           !chars.unicodeScalars.allSatisfy({ $0.value < 0x20 || ($0.value >= 0xF700 && $0.value <= 0xF8FF) }) {
            onText?(chars)
        }
    }

    // MARK: - Drag & Drop Files onto Phone Screen

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canDropFiles, sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else {
            return []
        }
        isDropTargetHighlighted = true
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTargetHighlighted = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropTargetHighlighted = false
        needsDisplay = true
        guard canDropFiles else { return false }
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        for url in urls {
            onDropFile?(url)
        }
        return true
    }
}
