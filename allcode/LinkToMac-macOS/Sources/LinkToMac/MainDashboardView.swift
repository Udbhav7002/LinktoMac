import SwiftUI

enum DashboardSection: String, CaseIterable, Identifiable {
    case overview = "Dashboard"
    case messages = "Messages"
    case contacts = "Contacts"
    case notifications = "Notifications"
    case files = "Files"
    case photos = "Photos"
    case clipboard = "Clipboard"
    case mirrorCamera = "Mirror & Camera"
    case pairSetup = "Pair Device"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .messages: return "message"
        case .contacts: return "person.crop.circle"
        case .notifications: return "bell"
        case .files: return "folder"
        case .photos: return "photo"
        case .clipboard: return "doc.on.clipboard"
        case .mirrorCamera: return "video"
        case .pairSetup: return "qrcode"
        }
    }

    @MainActor
    var localizedTitle: String {
        let key: String
        switch self {
        case .overview: key = "nav.dashboard"
        case .messages: key = "nav.messages"
        case .contacts: key = "nav.contacts"
        case .notifications: key = "nav.notifications"
        case .files: key = "nav.files"
        case .photos: key = "nav.photos"
        case .clipboard: key = "nav.clipboard"
        case .mirrorCamera: key = "nav.mirrorCamera"
        case .pairSetup: key = "nav.pairDevice"
        }
        return LocalizationManager.shared.tr(key, fallback: rawValue)
    }
}

struct MainDashboardView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var nav = DashboardNavigation.shared
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var onboarding = OnboardingStore.shared
    @ObservedObject private var auth = AuthSessionManager.shared
    @LocalState private var showSidebar = true
    @LocalState private var showCall = false
    @LocalState private var showAndroidApps = false
    @LocalState private var showWirelessDebug = false

    var body: some View {
        Group {
            if onboarding.mustShowOnboarding(isSignedIn: auth.isSignedIn) {
                OnboardingView()
            } else {
                dashboard
            }
        }
        .background(WindowChromeStabilizer())
        .sheet(item: Binding(
            get: { conn.canListenForPairing ? conn.incomingPairingRequest : nil },
            set: { conn.incomingPairingRequest = $0 }
        )) { _ in
            PairingRequestHUDView()
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $showCall) {
            IncomingCallHUDView()
        }
        .sheet(isPresented: $showAndroidApps) {
            VStack(spacing: 0) {
                HStack {
                    Text("Android Apps").font(.headline)
                    Spacer()
                    Button("Done") { showAndroidApps = false }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, LS.m)
                .padding(.vertical, LS.s)
                Divider()
                AndroidAppsPopoverView()
            }
            .frame(minWidth: 360, minHeight: 460)
        }
        .sheet(isPresented: $showWirelessDebug) {
            WirelessDebugSetupSheet(onClose: { showWirelessDebug = false })
        }
        .onAppear {
            showCall = conn.callState.isActive
        }
        .onChange(of: conn.callState.isActive) { active in
            showCall = active
        }
    }

    private var dashboard: some View {
        HStack(spacing: 0) {
            if showSidebar {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            sidebarRow(.overview)

                            sidebarGroupHeader("COMMUNICATE")
                            sidebarRow(.messages)
                            sidebarRow(.contacts)
                            sidebarRow(.notifications)

                            sidebarGroupHeader("WORKSPACE")
                            sidebarRow(.files)
                            sidebarRow(.photos)
                            sidebarRow(.clipboard)
                            sidebarRow(.mirrorCamera)

                            sidebarGroupHeader("DEVICES")
                            sidebarRow(.pairSetup)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, LS.m)
                        .padding(.bottom, LS.s)
                    }
                    .frame(maxHeight: .infinity)

                    Divider()

                    ConnectionStatusView()
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 222)
                .background(LinkTheme.surfaceAlt)

                Divider()
            }

            Group {
                switch nav.section {
                case .overview: OverviewWorkflowView(selectedSection: $nav.section)
                case .messages: MessagesWorkspaceView()
                case .contacts: ContactsWorkspaceView()
                case .notifications: NotificationsWorkspaceView()
                case .files: FilesWorkspaceView()
                case .photos: PhotosWorkspaceView()
                case .clipboard: ClipboardWorkspaceView()
                case .mirrorCamera:
                    MirrorAndCameraWorkspaceView(
                        onOpenApps: { showAndroidApps = true },
                        onWirelessDebug: { showWirelessDebug = true }
                    )
                case .pairSetup: PairingQRSetupView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LinkTheme.canvas)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    showSidebar.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                }
                .help("Toggle sidebar")
                .accessibilityLabel("Toggle sidebar")
                .keyboardShortcut("s", modifiers: [.command, .control])
            }
            if conn.connectedDevices.count >= 2 {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ForEach(conn.connectedDevices) { device in
                            Button {
                                conn.selectActiveDevice(device.id)
                            } label: {
                                if device.id == conn.activeSessionId {
                                    Label("\(device.name) · \(device.batteryLevel)%", systemImage: "checkmark")
                                } else {
                                    Text("\(device.name) · \(device.batteryLevel)%")
                                }
                            }
                        }
                        Divider()
                        Button("Pair another phone…") {
                            DashboardNavigation.shared.openMainWindow(to: .pairSetup)
                        }
                    } label: {
                        Label(conn.connectedDeviceName ?? "Switch phone", systemImage: "iphone")
                    }
                    .help("Switch active Android phone")
                }
            }
        }
    }

    private func sidebarGroupHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(LinkTheme.textTertiary)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    private func sidebarRow(_ section: DashboardSection) -> some View {
        let isSelected = nav.section == section
        let badgeCount = section == .notifications ? conn.notifications.count : 0
        return Button {
            nav.section = section
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.icon)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? LinkTheme.accent : LinkTheme.textSecondary)
                    .frame(width: 18)
                Text(section.localizedTitle)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? LinkTheme.textPrimary : LinkTheme.textPrimary.opacity(0.86))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isSelected ? LinkTheme.accent : LinkTheme.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(isSelected ? LinkTheme.accent.opacity(0.18) : Color.primary.opacity(0.08))
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: LR.row, style: .continuous)
                    .fill(isSelected ? LinkTheme.accent.opacity(0.14) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: LR.row, style: .continuous)
                    .strokeBorder(isSelected ? LinkTheme.accent.opacity(0.22) : Color.clear, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: LR.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Ensures the main macOS window does not extend content underneath the titlebar,
/// preventing sidebar rows and detail headers from clipping behind traffic lights
/// or the toolbar (observed on macOS 27.3 with `NavigationSplitView` + `safeAreaInset`).
private struct WindowChromeStabilizer: NSViewRepresentable {
    func makeNSView(context: Context) -> ObserverView {
        ObserverView()
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        guard let window = nsView.window else { return }
        DispatchQueue.main.async { [weak nsView, weak window] in
            guard let nsView, let window else { return }
            nsView.applyIfNeeded(window)
        }
    }

    final class ObserverView: NSView {
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let win = window, win !== observedWindow else { return }
            observedWindow = win
            DispatchQueue.main.async { [weak self, weak win] in
                guard let self, let win else { return }
                self.applyIfNeeded(win)
            }
        }

        func applyIfNeeded(_ win: NSWindow) {
            guard win.canBecomeMain,
                  !win.styleMask.contains(.fullScreen),
                  win.styleMask.contains(.fullSizeContentView) else { return }
            let savedFrame = win.frame
            win.styleMask.remove(.fullSizeContentView)
            win.titlebarAppearsTransparent = false
            win.setFrame(savedFrame, display: true)
        }
    }
}

struct WirelessDebugSetupSheet: View {
    @ObservedObject private var adb = ADBBridge.shared
    let onClose: () -> Void
    @LocalState private var pairAddress = ""
    @LocalState private var pairingCode = ""
    @LocalState private var connectAddress = ""

    var body: some View {
        VStack(alignment: .leading, spacing: LS.l) {
            HStack {
                Label("Wireless Debugging (ADB)", systemImage: "wifi")
                    .font(.title3.bold())
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            Text("Enable Developer Options → Wireless Debugging on Android 11+ to pair once and use high-FPS scrcpy over Wi-Fi.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: LS.s) {
                Text("1. Pair (first time)").font(.headline)
                HStack {
                    TextField("IP:pair port (e.g. 192.168.1.25:37451)", text: $pairAddress)
                        .textFieldStyle(.roundedBorder)
                    TextField("6-digit code", text: $pairingCode)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                    Button("Pair") {
                        adb.pairWirelessDebugging(address: pairAddress, pairingCode: pairingCode)
                    }
                    .buttonStyle(.bordered)
                    .disabled(pairAddress.isEmpty || pairingCode.count != 6)
                }
            }

            VStack(alignment: .leading, spacing: LS.s) {
                Text("2. Connect").font(.headline)
                HStack {
                    TextField("IP:connect port (e.g. 192.168.1.25:41234)", text: $connectAddress)
                        .textFieldStyle(.roundedBorder)
                    Button("Connect") {
                        adb.connectWirelessDebugging(address: connectAddress)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(connectAddress.isEmpty)
                    if adb.isWirelessDebugConnected {
                        Button("Disconnect") { adb.disconnectWirelessDebugging() }
                            .buttonStyle(.bordered)
                    }
                }
            }

            if !adb.adbLastResult.isEmpty {
                Text(adb.adbLastResult)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(LS.xl)
        .frame(width: 520)
        .onAppear {
            if connectAddress.isEmpty {
                connectAddress = adb.wirelessDebugAddress
            }
        }
    }
}

struct PairingRequestHUDView: View {
    @ObservedObject private var conn = ConnectionManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: LS.l) {
            Label("Pairing request", systemImage: "iphone.and.arrow.forward")
                .font(.title2.bold())
            if let request = conn.incomingPairingRequest {
                Text("\(request.deviceName) wants to connect to this Mac.")
                    .font(.body)
                if conn.isConnected {
                    Text("Your already-connected phone(s) will stay connected. You can switch between phones anytime from the sidebar or toolbar.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Only accept if you started this connection. A paired device can access the features you enable, including notifications, files, and remote control.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button("Decline", role: .cancel) { conn.declinePairingRequest() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Accept and pair") { conn.acceptPairingRequest() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(LS.xxl)
        .frame(width: 440)
    }
}
