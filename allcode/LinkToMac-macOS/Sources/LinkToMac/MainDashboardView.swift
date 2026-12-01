import SwiftUI

enum DashboardSection: String, CaseIterable, Identifiable {
    case overview = "Dashboard"
    case messages = "Messages"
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
        case .notifications: return "bell"
        case .files: return "folder"
        case .photos: return "photo"
        case .clipboard: return "doc.on.clipboard"
        case .mirrorCamera: return "video"
        case .pairSetup: return "qrcode"
        }
    }
}

struct MainDashboardView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var nav = DashboardNavigation.shared
    @LocalState private var hasCompletedOnboarding = false
    @LocalState private var showCall = false

    var body: some View {
        Group {
            if hasCompletedOnboarding {
                dashboard
            } else {
                OnboardingView { hasCompletedOnboarding = true }
            }
        }
        .sheet(item: $conn.incomingPairingRequest) { _ in
            PairingRequestHUDView()
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $showCall) {
            IncomingCallHUDView()
        }
        .onChange(of: conn.callState.isActive) { active in
            showCall = active
        }
        .onAppear {
            hasCompletedOnboarding = UserDefaults.standard.bool(forKey: "LinkToMac.OnboardingCompleted")
        }
        .onChange(of: hasCompletedOnboarding) { completed in
            if completed {
                UserDefaults.standard.set(true, forKey: "LinkToMac.OnboardingCompleted")
            }
        }
    }

    private var dashboard: some View {
        NavigationSplitView {
            List(DashboardSection.allCases, selection: $nav.section) { section in
                Label(section.rawValue, systemImage: section.icon)
                    .badge(section == .notifications && !conn.notifications.isEmpty ? conn.notifications.count : 0)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 260)
            .safeAreaInset(edge: .bottom) {
                ConnectionStatusView()
                    .padding(LS.m)
                    .background(.bar)
            }
        } detail: {
            Group {
                switch nav.section {
                case .overview: OverviewWorkflowView(selectedSection: $nav.section)
                case .messages: MessagesWorkspaceView()
                case .notifications: NotificationsWorkspaceView()
                case .files: FilesWorkspaceView()
                case .photos: PhotosWorkspaceView()
                case .clipboard: ClipboardWorkspaceView()
                case .mirrorCamera: MirrorAndCameraWorkspaceView()
                case .pairSetup: PairingQRSetupView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LinkTheme.canvas)
        }
        .navigationSplitViewStyle(.balanced)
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
                Text("Only accept if you started this connection. A paired device can access the features you enable, including notifications, files, and remote control.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
