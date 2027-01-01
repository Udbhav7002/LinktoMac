import Foundation

@MainActor
final class ADBBridge: ObservableObject {
    static let shared = ADBBridge()

    @Published var isUSBDeviceConnected: Bool = false
    @Published var usbSerial: String = ""
    @Published var isWirelessDebugConnected: Bool = false
    @Published var wirelessDebugAddress: String = "" {
        didSet {
            UserDefaults.standard.set(wirelessDebugAddress, forKey: Self.wirelessAddressKey)
        }
    }
    @Published var adbLastResult: String = ""
    @Published var isScrcpyAvailable: Bool = false
    /// False when the adb binary isn't installed at all — without this, USB
    /// polling silently no-ops and both UIs blame the cable instead of the
    /// missing platform-tools (T24).
    @Published var isAdbAvailable: Bool = false
    @Published var deviceScreenWidth: Int = 1080
    @Published var deviceScreenHeight: Int = 2400

    private static let wirelessAddressKey = "LinkToMac.WirelessDebugAddress"
    private static let wirelessSerialKey = "LinkToMac.WirelessSerial"

    private var wirelessSerial: String = "" {
        didSet {
            UserDefaults.standard.set(wirelessSerial, forKey: Self.wirelessSerialKey)
        }
    }
    private var timer: Timer?
    private var isPolling = false
    private var pendingImmediatePoll = false
    private var configuredSerial = ""
    private var lastBridgeConfiguration = Date.distantPast

    private init() {
        self.wirelessDebugAddress = UserDefaults.standard.string(forKey: Self.wirelessAddressKey) ?? ""
        self.wirelessSerial = UserDefaults.standard.string(forKey: Self.wirelessSerialKey) ?? ""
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
        // Slow adb servers must not accumulate overlapping polls. Queue one
        // immediate follow-up when a caller (e.g. wireless connect) asked for
        // a fresh read while a poll was already in flight.
        guard !isPolling else {
            pendingImmediatePoll = true
            return
        }
        isPolling = true
        isAdbAvailable = true
        let trackedWireless = self.wirelessSerial
        Task.detached {
            let output = Self.runCommand(adbPath, args: ["devices"])
            let lines = output.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("List of devices") && $0.hasSuffix("\tdevice") }
                // Emulators are not phones: auto-bridging one made the app claim
                // "Phone detected" when nothing was plugged in. Only REAL USB
                // devices and an explicitly tracked wireless debugging serial
                // drive adb mode.
                .filter { line in
                    let serial = line.components(separatedBy: "\t").first ?? ""
                    if serial.hasPrefix("emulator-") || serial.hasPrefix("127.0.0.1") {
                        return false
                    }
                    if !trackedWireless.isEmpty && serial == trackedWireless {
                        return true
                    }
                    if serial.contains(":") {
                        return false
                    }
                    return true
                }

            // Prefer a physical USB cable over a wireless adb target when both exist.
            let selectedLine = lines.first(where: { line in
                let serial = line.components(separatedBy: "\t").first ?? ""
                return !serial.contains(":")
            }) ?? lines.first

            if let firstLine = selectedLine,
               let serial = firstLine.components(separatedBy: "\t").first {
                let isWirelessTarget = (!trackedWireless.isEmpty && serial == trackedWireless) || serial.contains(":")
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
                    if ADBBridge.shared.isWirelessDebugConnected != isWirelessTarget {
                        ADBBridge.shared.isWirelessDebugConnected = isWirelessTarget
                    }
                    if !wasConnected {
                        ADBBridge.shared.unlockBackgroundClipboardViaADB()
                    }
                    if !isWirelessTarget
                        && finalW > 0 && finalH > 0
                        && (ADBBridge.shared.deviceScreenWidth != finalW
                            || ADBBridge.shared.deviceScreenHeight != finalH) {
                        ADBBridge.shared.deviceScreenWidth = finalW
                        ADBBridge.shared.deviceScreenHeight = finalH
                        if ConnectionManager.shared.connectionTransport == "USB" {
                            ConnectionManager.shared.androidScreenWidth = Double(finalW)
                            ConnectionManager.shared.androidScreenHeight = Double(finalH)
                            ConnectionManager.shared.deviceScreenWidth = finalW
                            ConnectionManager.shared.deviceScreenHeight = finalH
                        }
                    }
                    if !isWirelessTarget
                        && ConnectionManager.shared.isConnected
                        && ConnectionManager.shared.isActiveConnectionLoopback
                        && !ConnectionManager.shared.isActiveConnectionRelay
                        && ConnectionManager.shared.connectionTransport != "USB" {
                        ConnectionManager.shared.connectionTransport = "USB"
                    }
                    if ADBBridge.shared.pendingImmediatePoll {
                        ADBBridge.shared.pendingImmediatePoll = false
                        ADBBridge.shared.pollUSBDevices()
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
                    if ADBBridge.shared.isWirelessDebugConnected {
                        ADBBridge.shared.isWirelessDebugConnected = false
                    }
                    if ADBBridge.shared.pendingImmediatePoll {
                        ADBBridge.shared.pendingImmediatePoll = false
                        ADBBridge.shared.pollUSBDevices()
                    }
                }
            }
        }
    }

    // MARK: - Wireless Debugging (Android 11+)

    func pairWirelessDebugging(address: String, pairingCode: String) {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCode = pairingCode.trimmingCharacters(in: .whitespacesAndNewlines)

        guard Self.isValidHostPort(trimmedAddress) else {
            adbLastResult = "Enter a valid host:port pairing address."
            return
        }
        guard trimmedCode.count == 6 && trimmedCode.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            adbLastResult = "Enter the 6-digit wireless pairing code."
            return
        }
        guard let adbPath = findBinary("adb") else {
            isAdbAvailable = false
            adbLastResult = "adb not found. Install Android platform-tools."
            return
        }

        adbLastResult = "Pairing with \(trimmedAddress)…"
        Task.detached {
            let (status, output) = Self.runCommandWithStatus(adbPath, args: ["pair", trimmedAddress, trimmedCode])
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            let succeeded = status == 0 && !lower.contains("failed") && !lower.contains("error")
            await MainActor.run {
                if !trimmed.isEmpty {
                    ADBBridge.shared.adbLastResult = trimmed
                } else {
                    ADBBridge.shared.adbLastResult = succeeded
                        ? "Paired with \(trimmedAddress)."
                        : "Wireless pairing failed."
                }
            }
        }
    }

    func connectWirelessDebugging(address: String) {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidHostPort(trimmedAddress) else {
            adbLastResult = "Enter a valid host:port address."
            return
        }
        guard let adbPath = findBinary("adb") else {
            isAdbAvailable = false
            adbLastResult = "adb not found. Install Android platform-tools."
            return
        }

        wirelessDebugAddress = trimmedAddress
        adbLastResult = "Connecting to \(trimmedAddress)…"
        Task.detached {
            let (status, output) = Self.runCommandWithStatus(adbPath, args: ["connect", trimmedAddress])
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            let failed = status != 0
                || lower.contains("failed to connect")
                || lower.contains("cannot connect")
                || lower.contains("unable to connect")
            let succeeded = !failed && (lower.contains("connected to ") || lower.contains("already connected to "))

            await MainActor.run {
                if succeeded {
                    ADBBridge.shared.wirelessSerial = trimmedAddress
                    ADBBridge.shared.adbLastResult = trimmed.isEmpty ? "Connected to \(trimmedAddress)." : trimmed
                    ADBBridge.shared.pollUSBDevices()
                } else {
                    if ADBBridge.shared.wirelessSerial == trimmedAddress {
                        ADBBridge.shared.wirelessSerial = ""
                    }
                    ADBBridge.shared.adbLastResult = trimmed.isEmpty ? "Failed to connect to \(trimmedAddress)." : trimmed
                }
            }
        }
    }

    func disconnectWirelessDebugging() {
        let target = wirelessSerial.isEmpty
            ? wirelessDebugAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            : wirelessSerial
        guard !target.isEmpty, Self.isValidHostPort(target) else {
            adbLastResult = "No valid wireless debugging device connected."
            return
        }
        guard let adbPath = findBinary("adb") else {
            isAdbAvailable = false
            adbLastResult = "adb not found. Install Android platform-tools."
            return
        }

        wirelessSerial = ""
        if configuredSerial == target {
            configuredSerial = ""
        }
        isWirelessDebugConnected = false
        Task.detached {
            let (status, output) = Self.runCommandWithStatus(adbPath, args: ["disconnect", target])
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            await MainActor.run {
                if !trimmed.isEmpty {
                    ADBBridge.shared.adbLastResult = trimmed
                } else {
                    ADBBridge.shared.adbLastResult = status == 0
                        ? "Disconnected \(target)."
                        : "Failed to disconnect \(target)."
                }
                ADBBridge.shared.pollUSBDevices()
            }
        }
    }

    func triggerScreenRefresh() {
        ConnectionManager.shared.sendEnvelope(
            LinkEnvelope(type: "STREAM_CONTROL", payload: ["mode": "REFRESH_FRAME"])
        )
    }

    /// Validates a `host:port` (or `[ipv6]:port`) wireless debugging address.
    private static func isValidHostPort(_ input: String) -> Bool {
        guard !input.isEmpty,
              !input.hasPrefix("-"),
              input.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let colonIndex = input.lastIndex(of: ":") else {
            return false
        }
        let host = String(input[..<colonIndex])
        let portString = String(input[input.index(after: colonIndex)...])
        guard !host.isEmpty, let port = Int(portString), (1...65535).contains(port) else {
            return false
        }
        if host.hasPrefix("[") || host.hasSuffix("]") {
            return host.hasPrefix("[") && host.hasSuffix("]") && host.count > 2
        }
        return !host.contains(":")
    }

    func launchNativeScrcpy(screenOff: Bool, stayAwake: Bool) {
        guard let scrcpyPath = findBinary("scrcpy") else { return }
        // T16: no sentinel name leaks into the window title — an unconnected
        // launch is titled plain "LinkToMac".
        var windowTitle = "LinkToMac"
        if let deviceName = ConnectionManager.shared.connectedDeviceName {
            windowTitle = "LinkToMac — \(deviceName)"
        }
        var args = deviceSelectionArgs() + ["--window-title", windowTitle]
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

    /// Targets the polled USB or wireless debugging device explicitly; without
    /// `-s`, adb fails with "more than one device" whenever a second device
    /// (e.g. an emulator) is attached — the command would silently no-op.
    private func deviceSelectionArgs() -> [String] {
        let targetSerial = !usbSerial.isEmpty ? usbSerial : wirelessSerial
        return targetSerial.isEmpty ? [] : ["-s", targetSerial]
    }

    nonisolated private static func runCommand(_ executable: String, args: [String]) -> String {
        runCommandWithStatus(executable, args: args).output
    }

    nonisolated private static func runCommandWithStatus(_ executable: String, args: [String], timeoutSeconds: Double = 8.0) -> (status: Int32, output: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        let sema = DispatchSemaphore(value: 0)
        var collected = Data()
        let dataLock = NSLock()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            dataLock.lock()
            if collected.count < 262_144 {
                collected.append(chunk)
            }
            dataLock.unlock()
        }
        process.terminationHandler = { _ in
            sema.signal()
        }
        do {
            try process.run()
            let waitResult = sema.wait(timeout: .now() + timeoutSeconds)
            pipe.fileHandleForReading.readabilityHandler = nil
            if waitResult == .timedOut {
                if process.isRunning {
                    process.terminate()
                    kill(process.processIdentifier, SIGKILL)
                }
                try? pipe.fileHandleForReading.close()
                return (-1, "")
            }
            let remaining = pipe.fileHandleForReading.readDataToEndOfFile()
            try? pipe.fileHandleForReading.close()
            dataLock.lock()
            if collected.count < 262_144 && !remaining.isEmpty {
                collected.append(remaining)
            }
            let finalData = collected
            dataLock.unlock()
            return (process.terminationStatus, String(decoding: finalData, as: UTF8.self))
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
            return (-1, "")
        }
    }
}
