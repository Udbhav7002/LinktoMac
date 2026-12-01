import Foundation

@MainActor
final class ADBBridge: ObservableObject {
    static let shared = ADBBridge()

    @Published var isUSBDeviceConnected: Bool = false
    @Published var usbSerial: String = ""
    @Published var isScrcpyAvailable: Bool = false
    /// False when the adb binary isn't installed at all — without this, USB
    /// polling silently no-ops and both UIs blame the cable instead of the
    /// missing platform-tools (T24).
    @Published var isAdbAvailable: Bool = false
    @Published var deviceScreenWidth: Int = 1080
    @Published var deviceScreenHeight: Int = 2400

    private var timer: Timer?
    private var isPolling = false
    private var configuredSerial = ""
    private var lastBridgeConfiguration = Date.distantPast

    private init() {
        checkScrcpyInstalled()
        startPolling()
    }

    func startPolling() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollUSBDevices()
            }
        }
        pollUSBDevices()
    }

    private func findBinary(_ name: String) -> String? {
        var candidates = [
            Bundle.main.bundlePath + "/Contents/MacOS/\(name)",
            Bundle.main.bundlePath + "/Contents/Resources/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(NSHomeDirectory())/Library/Android/sdk/platform-tools/\(name)",
            "/usr/bin/\(name)"
        ]
        if let res = Bundle.main.resourcePath {
            candidates.append("\(res)/\(name)")
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func checkScrcpyInstalled() {
        isScrcpyAvailable = (findBinary("scrcpy") != nil)
    }

    func pollUSBDevices() {
        guard let adbPath = findBinary("adb") else {
            isAdbAvailable = false
            isUSBDeviceConnected = false
            usbSerial = ""
            configuredSerial = ""
            return
        }
        // Slow adb servers must not accumulate overlapping polls. This also
        // guarantees isPolling is reset on the MainActor below.
        guard !isPolling else { return }
        isPolling = true
        isAdbAvailable = true
        Task.detached {
            let output = Self.runCommand(adbPath, args: ["devices"])
            let lines = output.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("List of devices") && $0.hasSuffix("\tdevice") }
                // Emulators are not phones: auto-bridging one made the app claim
                // "Phone detected" when nothing was plugged in. Only REAL devices
                // drive the USB-bridge state.
                .filter { line in
                    let serial = line.components(separatedBy: "\t").first ?? ""
                    return !serial.hasPrefix("emulator-") && !serial.hasPrefix("127.0.0.1")
                }

            if let firstLine = lines.first,
               let serial = firstLine.components(separatedBy: "\t").first {
                // A stable cable does not need three adb invocations every
                // 3 seconds. Reconfigure on device change and periodically as
                // a hedge against an adb-server restart dropping the reverse.
                let shouldConfigure = await MainActor.run {
                    ADBBridge.shared.configuredSerial != serial ||
                        Date().timeIntervalSince(ADBBridge.shared.lastBridgeConfiguration) > 15
                }
                var detectedW = 0
                var detectedH = 0
                if shouldConfigure {
                    _ = Self.runCommand(adbPath, args: ["-s", serial, "reverse", "tcp:54921", "tcp:54921"])
                    let wmOutput = Self.runCommand(adbPath, args: ["-s", serial, "shell", "wm", "size"])
                    for line in wmOutput.components(separatedBy: .newlines) {
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        if trimmed.contains("size:") {
                            let parts = trimmed.components(separatedBy: "size:")
                            if parts.count > 1 {
                                let dims = parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: "x")
                                if dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]) {
                                    detectedW = w
                                    detectedH = h
                                }
                            }
                        }
                    }
                }

                let finalW = detectedW
                let finalH = detectedH

                await MainActor.run {
                    ADBBridge.shared.isPolling = false
                    if shouldConfigure {
                        ADBBridge.shared.configuredSerial = serial
                        ADBBridge.shared.lastBridgeConfiguration = Date()
                    }
                    // C1: this poll runs every 3 s. Writing a @Published var
                    // fires objectWillChange even when the value is identical,
                    // so every adb-observing view re-rendered — and rendered
                    // churn accumulated in runtime caches until the process
                    // hit the jetsam limit. Only publish real transitions.
                    let wasConnected = ADBBridge.shared.isUSBDeviceConnected
                    if !wasConnected || ADBBridge.shared.usbSerial != serial {
                        ADBBridge.shared.isUSBDeviceConnected = true
                        ADBBridge.shared.usbSerial = serial
                    }
                    if !wasConnected {
                        ADBBridge.shared.unlockBackgroundClipboardViaADB()
                    }
                    if finalW > 0 && finalH > 0
                        && (ADBBridge.shared.deviceScreenWidth != finalW
                            || ADBBridge.shared.deviceScreenHeight != finalH) {
                        ADBBridge.shared.deviceScreenWidth = finalW
                        ADBBridge.shared.deviceScreenHeight = finalH
                        ConnectionManager.shared.androidScreenWidth = Double(finalW)
                        ConnectionManager.shared.androidScreenHeight = Double(finalH)
                        ConnectionManager.shared.deviceScreenWidth = finalW
                        ConnectionManager.shared.deviceScreenHeight = finalH
                    }
                    if ConnectionManager.shared.isConnected
                        && ConnectionManager.shared.connectionTransport != "USB" {
                        ConnectionManager.shared.connectionTransport = "USB"
                    }
                }
            } else {
                await MainActor.run {
                    ADBBridge.shared.isPolling = false
                    ADBBridge.shared.configuredSerial = ""
                    if ADBBridge.shared.isUSBDeviceConnected || !ADBBridge.shared.usbSerial.isEmpty {
                        ADBBridge.shared.isUSBDeviceConnected = false
                        ADBBridge.shared.usbSerial = ""
                    }
                    if ConnectionManager.shared.isConnected && ConnectionManager.shared.connectionTransport == "USB" {
                        ConnectionManager.shared.connectionTransport = "Local Wi-Fi"
                    }
                }
            }
        }
    }

    func launchNativeScrcpy(screenOff: Bool, stayAwake: Bool) {
        guard let scrcpyPath = findBinary("scrcpy") else { return }
        // T16: no sentinel name leaks into the window title — an unconnected
        // launch is titled plain "LinkToMac".
        var windowTitle = "LinkToMac"
        if let deviceName = ConnectionManager.shared.connectedDeviceName {
            windowTitle = "LinkToMac — \(deviceName)"
        }
        var args = ["--window-title", windowTitle]
        if screenOff {
            args.append("--turn-screen-off")
        }
        if stayAwake {
            args.append("--stay-awake")
        }
        Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: scrcpyPath)
            proc.arguments = args
            try? proc.run()
        }
    }

    func unlockBackgroundClipboardViaADB() {
        guard isUSBDeviceConnected, let adbPath = findBinary("adb") else { return }
        let deviceArgs = deviceSelectionArgs()
        Task.detached {
            _ = Self.runCommand(adbPath, args: deviceArgs + ["shell", "cmd", "appops", "set", "com.linktomac.android", "SYSTEM_ALERT_WINDOW", "allow"])
            _ = Self.runCommand(adbPath, args: deviceArgs + ["shell", "pm", "grant", "com.linktomac.android", "android.permission.READ_LOGS"])
        }
    }

    /// Targets the polled USB device explicitly; without `-s`, adb fails with
    /// "more than one device" whenever a second device (e.g. an emulator) is
    /// attached — the command would silently no-op.
    private func deviceSelectionArgs() -> [String] {
        usbSerial.isEmpty ? [] : ["-s", usbSerial]
    }

    nonisolated private static func runCommand(_ executable: String, args: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }
}
