import SwiftUI
import CoreImage.CIFilterBuiltins

enum PairingMode: String, CaseIterable, Identifiable {
    case local = "Local network"
    case remote = "Remote relay"
    var id: String { rawValue }
}

struct PairingQRSetupView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var tunnel = PinggyTunnelManager.shared
    @ObservedObject private var adb = ADBBridge.shared
    @LocalState private var mode: PairingMode = .local
    @LocalState private var qrImage: NSImage?
    @LocalState private var showHelp = false

    private static let qrContext = CIContext()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LS.xl) {
                SectionHeader(title: "Pair your Android", subtitle: "Install LinkToMac on any Android phone, choose a connection method, then scan the QR code. Multiple phones can stay connected at once.")

                if !conn.connectedDevices.isEmpty {
                    MacCard {
                        VStack(alignment: .leading, spacing: LS.s) {
                            Text("Connected phones (\(conn.connectedDevices.count))")
                                .font(.headline)
                            ForEach(conn.connectedDevices) { device in
                                let isActive = device.id == conn.activeSessionId
                                HStack(spacing: LS.s) {
                                    StatusDot(state: .connected)
                                    Text(device.name).font(.callout.weight(.medium))
                                    Text("\(device.transport) · \(device.batteryLevel)%")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if isActive {
                                        Text("Active")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Color.white)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(LinkTheme.accent))
                                    }
                                    Spacer()
                                    if !isActive {
                                        Button("Set Active") { conn.selectActiveDevice(device.id) }
                                            .controlSize(.small)
                                    }
                                    Button("Disconnect") { conn.disconnectDevice(device.id) }
                                        .controlSize(.small)
                                }
                            }
                        }
                    }
                }

                Picker("Connection method", selection: $mode) {
                    ForEach(PairingMode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 430)
                .onChange(of: mode) { newMode in
                    if newMode == .remote && !tunnel.isRunning && !tunnel.isConnecting {
                        tunnel.startTunnel()
                    } else if newMode == .local {
                        tunnel.stopTunnel()
                    }
                }

                HStack(alignment: .top, spacing: LS.xl) {
                    qrCard
                    instructions
                }

                if mode == .remote {
                    MacCard { RelayStatusRow(tunnel: tunnel) }
                }

                MacCard {
                    HStack(spacing: LS.m) {
                        Image(systemName: "cable.connector")
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: LS.xs) {
                            Text("Prefer USB?").font(.headline)
                            Text(usbStatus)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("Check again") {
                            conn.localIPAddress = ConnectionManager.detectLocalIPAddress() ?? "127.0.0.1"
                            conn.startServer()
                            adb.pollUSBDevices()
                        }
                    }
                }

                DisclosureGroup("Connection help", isExpanded: $showHelp) {
                    VStack(alignment: .leading, spacing: LS.m) {
                        helpRow("1", "Allow local network access", "On macOS, open Privacy & Security → Local Network and enable LinkToMac.")
                        Button("Open Privacy & Security Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        helpRow("2", "Use the same Wi-Fi", "Guest networks and access-point isolation can block device-to-device connections.")
                        helpRow("3", "Check your firewall", "Allow incoming LinkToMac connections on port \(conn.listenPort), or use USB instead.")
                    }
                    .padding(.top, LS.m)
                }
                .linkCard()
            }
            .padding(.horizontal, LS.xxl)
            .padding(.bottom, LS.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(LinkTheme.canvas)
        .task(id: qrPayload) {
            qrImage = canShowQR ? Self.makeQR(qrPayload) : nil
        }
    }

    private var isRemoteReady: Bool {
        tunnel.isRunning && !(tunnel.publicHost ?? "").isEmpty && (tunnel.publicPort ?? 0) > 0
    }

    private var canShowQR: Bool {
        mode == .local || isRemoteReady
    }

    private var qrPayload: String {
        let host = mode == .local ? conn.localIPAddress : (tunnel.publicHost ?? "")
        let port = mode == .local ? Int(conn.listenPort) : (tunnel.publicPort ?? 0)
        var object: [String: Any] = [
            "host": host,
            "port": port,
            "token": conn.pairingToken,
            "macName": Host.current().localizedName ?? "Mac",
        ]
        if mode == .remote { object["mode"] = "remote" }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private var qrCard: some View {
        MacCard {
            VStack(spacing: LS.m) {
                if let qrImage, canShowQR {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 230, height: 230)
                        .padding(LS.m)
                        .background(.white)
                        .clipShape(RoundedRectangle(cornerRadius: LR.row))
                    Text(mode == .local ? "Scan on this Wi-Fi network" : "Scan from any network")
                        .font(.callout.weight(.medium))
                } else {
                    VStack(spacing: LS.m) {
                        if tunnel.isConnecting {
                            ProgressView()
                        } else {
                            Image(systemName: "globe")
                                .font(.system(size: 34))
                                .foregroundStyle(.secondary)
                        }
                        Text(tunnel.isConnecting ? "Starting remote relay…" : "Start the remote relay to create a QR code")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if !tunnel.isConnecting {
                            Button("Start remote relay") { tunnel.startTunnel() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .frame(width: 230, height: 230)
                }
                if let error = conn.serverError, mode == .local {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(LinkTheme.danger)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(width: 310)
    }

    private var instructions: some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.l) {
                Text(mode == .local ? "Connect locally" : "Connect over the internet")
                    .font(.title3.bold())
                instruction("1", "Open LinkToMac on Android", "Tap Connect to Mac, then choose Scan QR code.")
                instruction("2", "Scan and approve", "Point the phone camera at this code. Accept the pairing request if macOS asks.")
                instruction("3", "Keep permissions focused", "Enable only the Android features you want to use on this Mac.")
                Divider()
                LabeledContent("Mac IP", value: mode == .local ? conn.localIPAddress : (tunnel.publicHost ?? "Starting…"))
                    .font(.caption)
                LabeledContent("Port", value: portDisplayValue)
                    .font(.caption)
                if mode == .remote {
                    Text("Remote traffic passes through Pinggy. Turn off the relay when you no longer need it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var portDisplayValue: String {
        if mode == .local {
            return "\(conn.listenPort)"
        }
        if let port = tunnel.publicPort, port > 0 {
            return "\(port)"
        }
        return "Starting…"
    }

    private var usbStatus: String {
        if adb.isUSBDeviceConnected {
            return "\(adb.usbSerial) is connected. Open LinkToMac on the phone and choose Connect over USB."
        }
        if !adb.isAdbAvailable {
            return "Android platform-tools (adb) is not installed. Install it to enable USB pairing."
        }
        return "Connect your phone with a data cable and enable USB debugging in Android Developer options."
    }

    private func instruction(_ number: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: LS.m) {
            Text(number)
                .font(.caption.bold())
                .frame(width: 24, height: 24)
                .background(Color.accentColor.opacity(0.12))
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(body).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func helpRow(_ number: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: LS.m) {
            Text(number).font(.caption.bold()).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(body).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private static func makeQR(_ string: String) -> NSImage? {
        guard !string.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let image = qrContext.createCGImage(transformed, from: transformed.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: 230, height: 230))
    }
}

struct IncomingCallHUDView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @LocalState private var selectedPresetIndex = 0
    @LocalState private var customSmsReply = ""

    private static let presetIndexKey = "LinkToMac.CallDeclinePresetIndex"
    private static let customMessageKey = "LinkToMac.CallDeclineCustomMessage"
    private static let smsPresets = [
        "I’m at my desk right now — I’ll call you back shortly.",
        "I’m in a meeting. I’ll call you back soon.",
        "Can’t talk right now. Please send a text."
    ]
    private static let customPresetIndex = smsPresets.count

    private var isRinging: Bool {
        conn.callState.state == "RINGING"
    }

    private var trimmedPhoneNumber: String {
        conn.callState.phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canDeclineWithSms: Bool {
        guard !trimmedPhoneNumber.isEmpty else { return false }
        let lowered = trimmedPhoneNumber.lowercased()
        return lowered != "unknown" && lowered != "cellular call"
    }

    private var activeSmsReply: String {
        let raw = selectedPresetIndex < Self.smsPresets.count
            ? Self.smsPresets[selectedPresetIndex]
            : customSmsReply
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayCallerName: String {
        let name = conn.callState.contactName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        return trimmedPhoneNumber.isEmpty ? "Unknown caller" : trimmedPhoneNumber
    }

    private var declineSmsTooltip: String {
        if !canDeclineWithSms {
            return "Unavailable — caller phone number is missing or reported as Unknown/Cellular Call."
        }
        if activeSmsReply.isEmpty {
            return "Enter a quick reply message to decline with SMS."
        }
        return "Decline this call and send the selected SMS reply."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LS.l) {
            HStack {
                Label(
                    isRinging
                        ? (conn.activeCallDeviceName.map { "Incoming call on \($0)" } ?? "Incoming call")
                        : (conn.activeCallDeviceName.map { "Call in progress on \($0)" } ?? "Call in progress"),
                    systemImage: isRinging ? "phone.arrow.down.left.fill" : "phone.fill"
                )
                .font(.title2.bold())
                Spacer()
                if !isRinging {
                    Label(
                        conn.callState.isMuted ? "Mic muted" : "Mic on",
                        systemImage: conn.callState.isMuted ? "mic.slash.fill" : "mic.fill"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(conn.callState.isMuted ? LinkTheme.warning : Color.secondary)
                }
            }

            VStack(alignment: .leading, spacing: LS.xs) {
                Text(displayCallerName).font(.title3)
                if !trimmedPhoneNumber.isEmpty && trimmedPhoneNumber != displayCallerName {
                    Text(trimmedPhoneNumber).foregroundStyle(.secondary)
                }
                Text("Call audio stays on your phone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if isRinging {
                VStack(alignment: .leading, spacing: LS.s) {
                    Picker("Quick reply", selection: $selectedPresetIndex) {
                        ForEach(Array(Self.smsPresets.enumerated()), id: \.offset) { index, preset in
                            Text(preset).tag(index)
                        }
                        Text("Custom message…").tag(Self.customPresetIndex)
                    }
                    .pickerStyle(.menu)
                    .disabled(!canDeclineWithSms)

                    if selectedPresetIndex == Self.customPresetIndex {
                        TextField("Type a custom SMS reply…", text: $customSmsReply)
                            .textFieldStyle(.roundedBorder)
                            .disabled(!canDeclineWithSms)
                    }

                    if !canDeclineWithSms {
                        Text("Caller number unavailable — Decline with SMS is disabled.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(LS.m)
                .background(LinkTheme.surfaceAlt)
                .clipShape(RoundedRectangle(cornerRadius: LR.row, style: .continuous))
            }

            HStack(spacing: LS.s) {
                if isRinging {
                    Button("Decline", role: .destructive) { conn.sendCallAction("DECLINE") }
                    Button("Decline with SMS") {
                        conn.sendCallAction("DECLINE_WITH_SMS", smsReply: activeSmsReply)
                    }
                    .disabled(!canDeclineWithSms || activeSmsReply.isEmpty)
                    .help(declineSmsTooltip)
                    Spacer()
                    Button("Answer") { conn.sendCallAction("ANSWER") }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        conn.sendCallAction("MUTE")
                    } label: {
                        Label(
                            conn.callState.isMuted ? "Mic muted" : "Mute mic",
                            systemImage: conn.callState.isMuted ? "mic.slash.fill" : "mic.fill"
                        )
                    }
                    .buttonStyle(.bordered)
                    .tint(conn.callState.isMuted ? LinkTheme.warning : nil)
                    .help(conn.callState.isMuted ? "Click to unmute phone microphone" : "Click to mute phone microphone")
                    Spacer()
                    Button("End call", role: .destructive) { conn.sendCallAction("END") }
                }
            }
        }
        .padding(LS.xxl)
        .frame(width: 480)
        .onAppear {
            let storedIndex = UserDefaults.standard.integer(forKey: Self.presetIndexKey)
            selectedPresetIndex = min(max(storedIndex, 0), Self.customPresetIndex)
            customSmsReply = UserDefaults.standard.string(forKey: Self.customMessageKey) ?? ""
        }
        .onChange(of: selectedPresetIndex) { newValue in
            UserDefaults.standard.set(newValue, forKey: Self.presetIndexKey)
        }
        .onChange(of: customSmsReply) { newValue in
            UserDefaults.standard.set(newValue, forKey: Self.customMessageKey)
        }
    }
}
