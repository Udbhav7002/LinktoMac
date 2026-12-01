import SwiftUI

@main
struct LinkToMacApp: App {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var clip = ClipboardSyncManager.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("LinkToMac") {
            MainDashboardView()
                .frame(minWidth: 860, minHeight: 560)
        }
        .commands {
            CommandMenu("Go") {
                ForEach(Array(DashboardSection.allCases.enumerated()), id: \.element) { pair in
                    Button(pair.element.rawValue) {
                        DashboardNavigation.shared.openMainWindow(to: pair.element)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(pair.offset + 1)")), modifiers: .command)
                }
            }
            CommandMenu("Android") {
                Button("Play / Pause Android Media") { conn.sendMediaAction("PLAY_PAUSE") }
                    .disabled(!conn.isConnected)
                Button("Ring My Android Phone") { conn.ringPhone() }
                    .disabled(!conn.isConnected || conn.isRingingPhone)
                Button("Stop Ringing Phone") { conn.stopRingingPhone() }
                    .disabled(!conn.isConnected || !conn.isRingingPhone)
                Divider()
                Button("Stop Streaming") { conn.setStreamMode("NONE") }
                    .disabled(!conn.isConnected || conn.activeStreamMode == "NONE")
            }
        }

        Settings {
            SettingsView()
        }

        MenuBarExtra {
            VStack(alignment: .leading, spacing: LS.m) {
                HStack(spacing: LS.s) {
                    StatusDot(state: conn.isConnected ? .connected : .waiting)
                    Text(menuBarStatusText).font(.headline).lineLimit(1)
                }
                if conn.isConnected {
                    Text("Battery \(conn.batteryLevel)%\(conn.isCharging ? " · charging" : "") · \(conn.notifications.count) notifications")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if conn.nowPlayingTitle != "Nothing Playing" {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(conn.nowPlayingTitle).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(conn.nowPlayingArtist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Divider()
                Toggle("Universal Clipboard Sync", isOn: $clip.isSyncEnabled)
                if !conn.isConnected {
                    Button("Pair a device…") { DashboardNavigation.shared.openMainWindow(to: .pairSetup) }
                }
                Button("Play / Pause Android Media") { conn.sendMediaAction("PLAY_PAUSE") }
                    .disabled(!conn.isConnected)
                if conn.isRingingPhone {
                    Button("Stop Ringing Phone") { conn.stopRingingPhone() }
                } else {
                    Button("Ring My Android Phone") { conn.ringPhone() }
                        .disabled(!conn.isConnected)
                }
                Divider()
                Button("Open LinkToMac") { DashboardNavigation.shared.openMainWindow(to: .overview) }
                Button("Quit LinkToMac") { NSApplication.shared.terminate(nil) }
            }
            .padding(LS.m)
            .frame(width: 280)
        } label: {
            Image(systemName: conn.isConnected ? "iphone.radiowaves.left.and.right" : "iphone")
                .accessibilityLabel("LinkToMac status")
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarStatusText: String {
        if conn.isConnected {
            return "\(conn.connectedDeviceName ?? "Android") · \(conn.connectionTransport)"
        }
        if let name = conn.connectedDeviceName {
            return "Waiting for \(name)"
        }
        return "Waiting for your phone"
    }
}

// MARK: - Keyboard page scrolling
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var scrollKeyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        scrollKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.routeScrollKeys(event) ?? event
        }
        #if LTM_M7_SELFTEST
        let selfLog = "/tmp/ltm_m7_selftest.log"
        func m7log(_ s: String) {
            FileHandle(forWritingAtPath: selfLog)?.seekToEndOfFile()
            FileHandle(forWritingAtPath: selfLog)?.write(Data("\(s)\n".utf8))
        }
        try? FileManager.default.removeItem(atPath: selfLog)
        let selfPid = Int(ProcessInfo.processInfo.processIdentifier)
        func tryPost(attempt: Int) {
            if NSApp.isActive, NSApp.keyWindow != nil {
                m7log("key window ready — self-posting PageDown")
                let down = CGEvent(keyboardEventSource: nil, virtualKey: 121, keyDown: true)
                down?.postToPid(pid_t(selfPid))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    let up = CGEvent(keyboardEventSource: nil, virtualKey: 121, keyDown: false)
                    up?.postToPid(pid_t(selfPid))
                }
            } else if attempt < 60 {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first { $0.isVisible && $0.title == "LinkToMac" }?
                    .makeKeyAndOrderFront(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    tryPost(attempt: attempt + 1)
                }
            } else {
                m7log("never became key — no self-post (active=\(NSApp.isActive))")
            }
        }
        tryPost(attempt: 0)
        #endif
    }

    private enum ScrollAction { case pageUp, pageDown, home, end }

    private func routeScrollKeys(_ event: NSEvent) -> NSEvent? {
        #if LTM_M7_SELFTEST
        print("[M7] keyDown keyCode=\(event.keyCode) keyWindow=\(NSApp.keyWindow != nil) isKey=\(NSApp.keyWindow?.isKeyWindow ?? false)")
        #endif
        guard let window = NSApp.keyWindow, window.isKeyWindow else { return event }
        let mods = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.function, .numericPad, .shift])
        if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
            return event
        }
        switch event.keyCode {
        case 121: return scroll(window, .pageDown, event)
        case 116: return scroll(window, .pageUp, event)
        case 119: return scroll(window, .end, event)
        case 115: return scroll(window, .home, event)
        case 49: return scroll(window, mods.contains(.shift) ? .pageUp : .pageDown, event)
        default: return event
        }
    }

    @discardableResult
    private func scroll(_ window: NSWindow, _ action: ScrollAction, _ event: NSEvent) -> NSEvent? {
        guard let scrollView = targetScrollView(in: window, event: event) else {
            #if LTM_M7_SELFTEST
            print("[M7] no target scroll view for \(action)")
            #endif
            return event
        }
        #if LTM_M7_SELFTEST
        print("[M7] \(action) before=\(scrollView.contentView.bounds.origin) docH=\(scrollView.documentView?.bounds.height ?? -1) contentH=\(scrollView.contentSize.height)")
        #endif
        page(scrollView, action: action)
        #if LTM_M7_SELFTEST
        print("[M7] after=\(scrollView.contentView.bounds.origin)")
        #endif
        return nil
    }

    private func page(_ scrollView: NSScrollView, action: ScrollAction) {
        let clipView = scrollView.contentView
        let contentHeight = scrollView.contentSize.height
        let pageStep = max(0, contentHeight - scrollView.verticalPageScroll)
        let documentHeight = scrollView.documentView?.bounds.height ?? 0
        let maxOriginY = max(0, documentHeight - contentHeight)
        var origin = clipView.bounds.origin
        switch action {
        case .pageDown: origin.y = min(origin.y + pageStep, maxOriginY)
        case .pageUp: origin.y = max(origin.y - pageStep, 0)
        case .home: origin.y = 0
        case .end: origin.y = maxOriginY
        }
        origin.y = min(max(0, origin.y), maxOriginY)
        clipView.scroll(to: origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    private func targetScrollView(in window: NSWindow, event: NSEvent) -> NSScrollView? {
        if window.firstResponder is NSTextView { return nil }
        if let firstView = window.firstResponder as? NSView {
            var current: NSView? = firstView
            while let view = current {
                if let scrollView = view as? NSScrollView { return scrollView }
                current = view.superview
            }
        }
        guard let contentView = window.contentView else { return nil }
        var visibleScrollViews: [NSScrollView] = []
        var deepestContaining: NSScrollView?
        func walk(_ view: NSView) {
            for subview in view.subviews { walk(subview) }
            guard let scrollView = view as? NSScrollView,
                  scrollView.window != nil, !scrollView.isHidden else { return }
            visibleScrollViews.append(scrollView)
            let inWindow = window.convertFromScreen(
                CGRect(origin: NSEvent.mouseLocation, size: .zero)
            ).origin
            let local = contentView.convert(inWindow, from: nil)
            if scrollView.convert(scrollView.bounds, to: contentView).contains(local) {
                deepestContaining = scrollView
            }
        }
        walk(contentView)
        if let deepestContaining { return deepestContaining }
        return visibleScrollViews.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }
}

struct SettingsView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var clip = ClipboardSyncManager.shared
    @ObservedObject private var tunnel = PinggyTunnelManager.shared
    @LocalState private var pairingTimeoutSeconds = 45.0

    var body: some View {
        TabView {
            Form {
                Toggle("Universal clipboard sync", isOn: $clip.isSyncEnabled)
                Toggle("Ignore concealed passwords from password managers", isOn: $clip.ignoreConcealedPasswords)
                Stepper(value: $pairingTimeoutSeconds, in: 15...120, step: 5) {
                    LabeledContent("Pairing request timeout", value: "\(Int(pairingTimeoutSeconds)) seconds")
                }
                .onChange(of: pairingTimeoutSeconds) { value in
                    UserDefaults.standard.set(value, forKey: "LinkToMacPairingRequestTimeout")
                }
                Text("Unknown devices are declined automatically after this delay.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Open Login Items Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            .padding(LS.xl)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                LabeledContent("Desktop alerts", value: notificationStatus)
                if conn.macNotificationAccess != .granted {
                    Button("Open Notification Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                if conn.mutedApps.isEmpty {
                    Text("No muted apps").foregroundStyle(.secondary)
                } else {
                    ForEach(conn.mutedApps.sorted(), id: \.self) { packageName in
                        HStack {
                            Text(packageName).lineLimit(1)
                            Spacer()
                            Button("Unmute") { conn.mutedApps.remove(packageName) }
                        }
                    }
                    Button("Unmute all apps") { conn.mutedApps.removeAll() }
                }
            }
            .padding(LS.xl)
            .tabItem { Label("Notifications", systemImage: "bell") }

            VStack(alignment: .leading, spacing: LS.l) {
                RelayStatusRow(tunnel: tunnel)
                Text("Use the relay only when your phone and Mac are on different networks. Traffic passes through Pinggy while it is enabled.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Open pairing QR") { DashboardNavigation.shared.openMainWindow(to: .pairSetup) }
            }
            .padding(LS.xl)
            .tabItem { Label("Remote", systemImage: "globe") }
        }
        .frame(width: 570, height: 420)
        .onAppear {
            let stored = UserDefaults.standard.double(forKey: "LinkToMacPairingRequestTimeout")
            pairingTimeoutSeconds = stored > 0 ? stored : 45
        }
    }

    private var notificationStatus: String {
        switch conn.macNotificationAccess {
        case .granted: return "Allowed"
        case .denied: return "Denied"
        case .unknown: return "Not determined"
        }
    }
}
