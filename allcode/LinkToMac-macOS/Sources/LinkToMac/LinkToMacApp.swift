import SwiftUI

@main
struct LinkToMacApp: App {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var clip = ClipboardSyncManager.shared
    @ObservedObject private var hotKey = ClipboardHotKeyManager.shared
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
                Button(conn.nowPlayingIsPlaying ? "Pause Android Media" : "Play Android Media") { conn.sendMediaAction("PLAY_PAUSE") }
                    .disabled(!conn.isConnected)
                Button("Previous Track") { conn.sendMediaAction("PREV") }
                    .disabled(!conn.isConnected)
                Button("Next Track") { conn.sendMediaAction("NEXT") }
                    .disabled(!conn.isConnected)
                Button("Volume Up") { conn.sendMediaAction("VOL_UP") }
                    .disabled(!conn.isConnected)
                Button("Volume Down") { conn.sendMediaAction("VOL_DOWN") }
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
                if conn.connectedDevices.count >= 2 {
                    Divider()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connected phones")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(conn.connectedDevices) { device in
                            let isActive = device.id == conn.activeSessionId
                            Button {
                                conn.selectActiveDevice(device.id)
                            } label: {
                                HStack(spacing: LS.xs) {
                                    Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                                        .font(.caption)
                                        .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                                    Text(device.name)
                                        .font(.caption)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(device.batteryLevel)%")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 1)
                        }
                    }
                }
                if conn.nowPlayingTitle != "Nothing Playing" {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(conn.nowPlayingTitle).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(conn.nowPlayingArtist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Divider()
                Toggle("Universal Clipboard Sync", isOn: $clip.isSyncEnabled)
                Divider()
                VStack(alignment: .leading, spacing: LS.xs) {
                    HStack {
                        Text("Recent clipboard")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if hotKey.isEnabled {
                            Text(hotKey.displayShortcut)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    if clip.history.isEmpty {
                        Text("No clipboard items yet")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 2)
                    } else {
                        ForEach(Array(clip.history.prefix(5))) { item in
                            Button {
                                clip.copyItemToPasteboard(item, pushToPhone: true)
                            } label: {
                                HStack(spacing: LS.s) {
                                    Image(systemName: menuClipboardIcon(for: item))
                                        .font(.caption)
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 14)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.content.replacingOccurrences(of: "\n", with: " "))
                                            .font(.caption)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Text("\(item.source) · \(item.timestamp.formatted(.relative(presentation: .named)))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 2)
                        }
                    }
                    Button("Open Clipboard Shelf…") {
                        DashboardNavigation.shared.openMainWindow(to: .clipboard)
                    }
                    .controlSize(.small)
                }
                Divider()
                if !conn.isConnected {
                    Button("Pair a device…") { DashboardNavigation.shared.openMainWindow(to: .pairSetup) }
                }
                HStack(spacing: LS.s) {
                    Button { conn.sendMediaAction("PREV") } label: { Image(systemName: "backward.fill") }
                        .buttonStyle(.borderless)
                        .help("Previous track")
                    Button { conn.sendMediaAction("PLAY_PAUSE") } label: {
                        Image(systemName: conn.nowPlayingIsPlaying ? "pause.fill" : "play.fill")
                    }
                        .buttonStyle(.borderless)
                        .help(conn.nowPlayingIsPlaying ? "Pause" : "Play")
                    Button { conn.sendMediaAction("NEXT") } label: { Image(systemName: "forward.fill") }
                        .buttonStyle(.borderless)
                        .help("Next track")
                    Divider().frame(height: 14)
                    Button { conn.sendMediaAction("VOL_DOWN") } label: { Image(systemName: "speaker.minus.fill") }
                        .buttonStyle(.borderless)
                        .help("Volume down")
                    Button { conn.sendMediaAction("VOL_UP") } label: { Image(systemName: "speaker.plus.fill") }
                        .buttonStyle(.borderless)
                        .help("Volume up")
                    Spacer()
                }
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
            .frame(width: 300)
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

    private func menuClipboardIcon(for item: ClipboardHistoryItem) -> String {
        switch item.kind {
        case ClipboardItemKind.image: return "photo"
        case ClipboardItemKind.file: return "doc"
        case _ where item.kind == ClipboardItemKind.url || item.isUrl: return "link"
        default: return "doc.on.clipboard"
        }
    }
}

// MARK: - Keyboard page scrolling
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var scrollKeyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        ClipboardHotKeyManager.shared.onHotKeyPressed = {
            DashboardNavigation.shared.openMainWindow(to: .clipboard)
        }
        ClipboardHotKeyManager.shared.registerHotKey()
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

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
        guard !files.isEmpty else { return }
        DashboardNavigation.shared.openMainWindow(to: .files)
        for fileURL in files {
            ConnectionManager.shared.sendFileToAndroid(fileURL: fileURL)
        }
    }

    private enum ScrollAction { case pageUp, pageDown, home, end }

    private func routeScrollKeys(_ event: NSEvent) -> NSEvent? {
        #if LTM_M7_SELFTEST
        print("[M7] keyDown keyCode=\(event.keyCode) keyWindow=\(NSApp.keyWindow != nil) isKey=\(NSApp.keyWindow?.isKeyWindow ?? false)")
        #endif
        guard let window = NSApp.keyWindow, window.isKeyWindow else { return event }
        // Let the live remote screen canvas receive Space/Page/Home/End keys directly.
        if window.firstResponder is RemoteScreenInteractiveView {
            return event
        }
        let rawMods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let mods = rawMods.subtracting([.function, .numericPad, .shift])
        if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
            return event
        }
        switch event.keyCode {
        case 121: return scroll(window, .pageDown, event)
        case 116: return scroll(window, .pageUp, event)
        case 119: return scroll(window, .end, event)
        case 115: return scroll(window, .home, event)
        case 49:
            // Preserve Space activation for focused buttons/controls.
            if window.firstResponder is NSControl { return event }
            return scroll(window, rawMods.contains(.shift) ? .pageUp : .pageDown, event)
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
        let isFlipped = scrollView.documentView?.isFlipped ?? true
        let minOriginY = isFlipped ? -scrollView.contentInsets.top : -scrollView.contentInsets.bottom
        let extraInset = scrollView.contentInsets.top + scrollView.contentInsets.bottom
        let maxOriginY = max(minOriginY, documentHeight - contentHeight + extraInset + minOriginY)
        var origin = clipView.bounds.origin
        switch action {
        case .pageDown: origin.y = min(origin.y + pageStep, maxOriginY)
        case .pageUp: origin.y = max(origin.y - pageStep, minOriginY)
        case .home: origin.y = minOriginY
        case .end: origin.y = maxOriginY
        }
        origin.y = min(max(minOriginY, origin.y), maxOriginY)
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
    @ObservedObject private var hotKey = ClipboardHotKeyManager.shared
    @ObservedObject private var tunnel = PinggyTunnelManager.shared
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var onboarding = OnboardingStore.shared
    @ObservedObject private var auth = AuthSessionManager.shared
    @LocalState private var pairingTimeoutSeconds = 45.0
    @LocalState private var isRecordingShortcut = false
    @LocalState private var shortcutMonitor: Any? = nil
    @LocalState private var feedbackRating = 5
    @LocalState private var feedbackCategory = "review"
    @LocalState private var feedbackMessage = ""
    @LocalState private var feedbackStatus = ""
    @LocalState private var showDeleteConfirm = false
    @LocalState private var deleteStatus = ""

    var body: some View {
        TabView {
            Form {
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
                TextField("Mac display name", text: Binding(
                    get: { onboarding.deviceDisplayName },
                    set: { onboarding.setDeviceName($0) }
                ))
                Button("Run setup guide again") {
                    onboarding.reopen()
                    DashboardNavigation.shared.openMainWindow(to: .overview)
                }
                Divider()
                Picker(loc.tr("settings.language", fallback: "Language"), selection: $loc.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.nativeName).tag(lang)
                    }
                }
                Text(loc.tr("settings.language.note", fallback: "Changes apply immediately across supported views."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(loc.tr("settings.restartNote", fallback: "Some system menus and dialogs update after restarting LinkToMac."))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(LS.xl)
            .tabItem { Label(loc.tr("settings.tab.general", fallback: "General"), systemImage: "gearshape") }

            Form {
                Toggle("Universal clipboard sync", isOn: $clip.isSyncEnabled)
                Toggle("Ignore concealed passwords from password managers", isOn: $clip.ignoreConcealedPasswords)
                Toggle("Sync images", isOn: $clip.syncImages)

                Divider()

                Toggle("Global clipboard shelf shortcut", isOn: $hotKey.isEnabled)
                if hotKey.isEnabled {
                    Picker("Shortcut preset", selection: presetSelectionBinding) {
                        ForEach(ClipboardHotKeyPreset.allCases) { preset in
                            Text(preset.label).tag(Optional(preset))
                        }
                        if hotKey.selectedPreset == nil {
                            Text("Custom (\(hotKey.displayShortcut))").tag(Optional<ClipboardHotKeyPreset>.none)
                        }
                    }

                    HStack {
                        LabeledContent("Current shortcut", value: hotKey.displayShortcut)
                        Spacer()
                        if isRecordingShortcut {
                            Text("Press keys…")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            Button("Cancel") { stopRecordingShortcut() }
                                .controlSize(.small)
                        } else {
                            Button("Record Shortcut…") { startRecordingShortcut() }
                                .controlSize(.small)
                        }
                    }
                    Text("Uses Carbon global hotkeys — no Accessibility permission required.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                HStack {
                    Text("\(clip.history.count) saved items (\(clip.history.filter(\.isFavorite).count) favorites)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear Non-Favorites") { clip.clearHistory(keepFavorites: true) }
                        .disabled(clip.history.allSatisfy(\.isFavorite))
                    Button("Clear All") { clip.clearHistory(keepFavorites: false) }
                        .disabled(clip.history.isEmpty)
                }
            }
            .padding(LS.xl)
            .tabItem { Label(loc.tr("settings.tab.clipboard", fallback: "Clipboard"), systemImage: "doc.on.clipboard") }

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
            .tabItem { Label(loc.tr("settings.tab.notifications", fallback: "Notifications"), systemImage: "bell") }

            VStack(alignment: .leading, spacing: LS.l) {
                HStack(spacing: LS.s) {
                    StatusDot(state: tunnel.isRunning ? .connected : .waiting)
                    Text(tunnel.isRunning ? "Anywhere access is active" : "Connecting anywhere access…")
                        .font(.headline)
                }
                Text("LinkToMac automatically keeps your signed-in devices connected across home Wi-Fi, USB, and mobile data — no manual relay setup needed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Open pairing QR") { DashboardNavigation.shared.openMainWindow(to: .pairSetup) }
            }
            .padding(LS.xl)
            .tabItem { Label(loc.tr("settings.tab.remote", fallback: "Remote"), systemImage: "globe") }

            Form {
                if let user = auth.currentUser {
                    LabeledContent("Account", value: user.email ?? user.uid)
                    if let name = user.displayName, !name.isEmpty {
                        LabeledContent("Name", value: name)
                    }
                    HStack {
                        Button("Sign out") { auth.signOut() }
                        Spacer()
                        Button("Delete account", role: .destructive) { showDeleteConfirm = true }
                    }
                    if !deleteStatus.isEmpty {
                        Text(deleteStatus).font(.caption).foregroundStyle(.red)
                    }
                } else {
                    Text("Not signed in. Sign in is required to use LinkToMac.")
                        .foregroundStyle(.secondary)
                    Button("Sign in with Google") { auth.signInWithGoogle() }
                }

                Divider()

                Section("Send review or feedback") {
                    Picker("Rating", selection: $feedbackRating) {
                        ForEach(1...5, id: \.self) { star in
                            Text("\(star) ★").tag(star)
                        }
                    }
                    .pickerStyle(.segmented)
                    Picker("Category", selection: $feedbackCategory) {
                        Text("Review").tag("review")
                        Text("Bug").tag("bug")
                        Text("Idea").tag("feature")
                    }
                    .pickerStyle(.segmented)
                    TextEditor(text: $feedbackMessage)
                        .frame(height: 80)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    HStack {
                        if !feedbackStatus.isEmpty {
                            Text(feedbackStatus).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Submit feedback") {
                            Task {
                                let err = await auth.submitFeedback(
                                    rating: feedbackRating,
                                    category: feedbackCategory,
                                    message: feedbackMessage
                                )
                                if let err {
                                    feedbackStatus = err
                                } else {
                                    feedbackMessage = ""
                                    feedbackStatus = "Thanks! Feedback sent."
                                }
                            }
                        }
                        .disabled(!auth.isSignedIn || feedbackMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .padding(LS.xl)
            .tabItem { Label(loc.tr("settings.tab.account", fallback: "Account"), systemImage: "person.crop.circle") }
        }
        .alert("Delete account?", isPresented: $showDeleteConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Delete account", role: .destructive) {
                Task {
                    if let err = await auth.deleteAccount() {
                        deleteStatus = err
                    }
                }
            }
        } message: {
            Text("This permanently deletes your LinkToMac profile, device record, and sign-in account.")
        }
        .frame(width: 590, height: 460)
        .onAppear {
            let stored = UserDefaults.standard.double(forKey: "LinkToMacPairingRequestTimeout")
            pairingTimeoutSeconds = stored > 0 ? stored : 45
        }
        .onDisappear {
            stopRecordingShortcut()
        }
    }

    private var presetSelectionBinding: Binding<ClipboardHotKeyPreset?> {
        Binding(
            get: { hotKey.selectedPreset },
            set: { preset in
                if let preset { hotKey.applyPreset(preset) }
            }
        )
    }

    private func startRecordingShortcut() {
        stopRecordingShortcut()
        isRecordingShortcut = true
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Escape cancels recording
                stopRecordingShortcut()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard flags.contains(.command) || flags.contains(.control) || flags.contains(.option) else {
                return nil
            }
            let carbonMods = ClipboardHotKeyManager.carbonModifiers(from: flags)
            hotKey.setCustomShortcut(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
            stopRecordingShortcut()
            return nil
        }
    }

    private func stopRecordingShortcut() {
        if let monitor = shortcutMonitor {
            NSEvent.removeMonitor(monitor)
            shortcutMonitor = nil
        }
        isRecordingShortcut = false
    }

    private var notificationStatus: String {
        switch conn.macNotificationAccess {
        case .granted: return "Allowed"
        case .denied: return "Denied"
        case .unknown: return "Not determined"
        }
    }
}
