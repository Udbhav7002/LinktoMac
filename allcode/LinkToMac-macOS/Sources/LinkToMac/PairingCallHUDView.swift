import SwiftUI
import CoreImage.CIFilterBuiltins

struct PairingQRSetupView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var tunnel = PinggyTunnelManager.shared
    @ObservedObject private var auth = AuthSessionManager.shared
    @LocalState private var qrImage: NSImage?
    @LocalState private var showHelp = false

    private static let qrContext = CIContext()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LS.l) {
                SectionHeader(
                    title: "Pair your Android",
                    subtitle: "Scan once using the same Google account — LinkToMac switches between Wi-Fi, USB, and mobile data automatically."
                )

                if !conn.connectedDevices.isEmpty {
                    MacCard(padding: 14) {
                        VStack(alignment: .leading, spacing: LS.s) {
                            HStack {
                                Text("Connected phones")
                                    .font(.subheadline.weight(.semibold))
                                Text("\(conn.connectedDevices.count)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(LinkTheme.textSecondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                                Spacer()
                            }
                            ForEach(conn.connectedDevices) { device in
                                let isActive = device.id == conn.activeSessionId
                                HStack(spacing: 12) {
                                    TintedIconBadge(
                                        icon: device.isRinging ? "phone.arrow.down.left.fill" : "iphone",
                                        color: isActive ? LinkTheme.success : LinkTheme.accent,
                                        size: 36, iconSize: 16
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(device.name).font(.callout.weight(.semibold))
                                            if isActive {
                                                HoverPill(icon: "checkmark", text: "Active", tint: LinkTheme.success)
                                            }
                                        }
                                        HStack(spacing: 6) {
                                            HoverPill(
                                                icon: device.transport == "USB" ? "cable.connector" : (device.transport == "Remote Relay" ? "globe" : "wifi"),
                                                text: device.transport
                                            )
                                            HoverPill(
                                                icon: device.isCharging ? "battery.100.bolt" : "battery.75",
                                                text: "\(device.batteryLevel)%"
                                            )
                                        }
                                    }
                                    Spacer()
                                    if !isActive {
                                        Button("Set Active") { conn.selectActiveDevice(device.id) }
                                            .controlSize(.small)
                                    }
                                    Button("Disconnect") { conn.disconnectDevice(device.id) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }
                        }
                    }
                }

                HStack(alignment: .top, spacing: LS.l) {
                    qrCard
                        .frame(maxHeight: .infinity, alignment: .top)
                    instructions
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showHelp.toggle()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "questionmark.circle")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("Connection help")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: showHelp ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(LinkTheme.textTertiary)
                        }
                        .padding(14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showHelp {
                        Divider().opacity(0.6)
                        VStack(alignment: .leading, spacing: LS.m) {
                            helpRow("person.badge.shield.checkmark", "Same Google account required", "Both your Mac and phone must be signed in to the same Google account to pair.")
                            helpRow("wifi", "Allow local network access", "In macOS Privacy & Security → Local Network, keep LinkToMac enabled for fastest Wi-Fi speeds.")
                            Button("Open Privacy & Security Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(14)
                    }
                }
                .background(LinkTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: LR.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.07), radius: 6, x: 0, y: 2)
            }
            .padding(.horizontal, LS.xxl)
            .padding(.bottom, LS.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(LinkTheme.canvas)
        .onAppear {
            conn.startServerIfNeeded()
        }
        .task(id: qrPayload) {
            qrImage = Self.makeQR(qrPayload)
        }
    }

    private var qrPayload: String {
        var object: [String: Any] = [
            "host": conn.localIPAddress,
            "port": Int(conn.listenPort),
            "token": conn.pairingToken,
            "macName": OnboardingStore.shared.effectiveMacName,
        ]
        if let uid = AuthSessionManager.shared.currentUser?.uid, !uid.isEmpty {
            object["accountUid"] = uid
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private var qrCard: some View {
        MacCard {
            VStack(spacing: 14) {
                if let qrImage {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 196, height: 196)
                        .padding(14)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 3)
                } else {
                    ProgressView()
                        .frame(width: 224, height: 224)
                }
                VStack(spacing: 6) {
                    Text("Scan with LinkToMac")
                        .font(.callout.weight(.semibold))
                    HoverPill(
                        icon: tunnel.isRunning ? "checkmark.shield.fill" : "clock",
                        text: tunnel.isRunning ? "Anywhere access active" : "Enabling anywhere access…",
                        tint: tunnel.isRunning ? LinkTheme.success : .secondary
                    )
                }
                if let error = conn.serverError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(LinkTheme.danger)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .frame(width: 288)
    }

    private var instructions: some View {
        MacCard(padding: 20) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text("How it works")
                        .font(.title3.weight(.bold))
                    Spacer(minLength: 0)
                    HoverPill(
                        icon: "lock.shield.fill",
                        text: "Same account only",
                        tint: LinkTheme.accent
                    )
                }
                .padding(.bottom, 18)

                VStack(alignment: .leading, spacing: 0) {
                    timelineStep(
                        "1",
                        icon: "iphone",
                        title: "Open LinkToMac on Android",
                        body: "Sign in with the same Google account as this Mac.",
                        isLast: false
                    )
                    timelineStep(
                        "2",
                        icon: "qrcode.viewfinder",
                        title: "Scan this QR code",
                        body: "Your phone links once and stays trusted across sessions.",
                        isLast: false
                    )
                    timelineStep(
                        "3",
                        icon: "arrow.triangle.2.circlepath",
                        title: "Switch networks freely",
                        body: "Move between home Wi-Fi, USB, and mobile data with zero setup.",
                        isLast: true
                    )
                }

                Spacer(minLength: 16)

                VStack(spacing: 0) {
                    Divider().opacity(0.6)
                    HStack(spacing: 12) {
                        statusMeta(
                            icon: "laptopcomputer",
                            label: "This Mac",
                            value: OnboardingStore.shared.effectiveMacName
                        )
                        if let email = auth.currentUser?.email, !email.isEmpty {
                            Divider().frame(height: 26).opacity(0.6)
                            statusMeta(
                                icon: "person.crop.circle",
                                label: "Google account",
                                value: email
                            )
                        }
                    }
                    .padding(.top, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func timelineStep(
        _ number: String,
        icon: String,
        title: String,
        body: String,
        isLast: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                Text(number)
                    .font(.caption.bold())
                    .foregroundStyle(LinkTheme.accent)
                    .frame(width: 26, height: 26)
                    .background(LinkTheme.accent.opacity(0.14))
                    .overlay(
                        Circle()
                            .strokeBorder(LinkTheme.accent.opacity(0.28), lineWidth: 0.75)
                    )
                    .clipShape(Circle())
                if !isLast {
                    Rectangle()
                        .fill(LinkTheme.accent.opacity(0.22))
                        .frame(width: 1.5)
                        .frame(maxHeight: .infinity)
                        .padding(.vertical, 4)
                }
            }
            .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(LinkTheme.accent)
                    Text(title)
                        .font(.callout.weight(.semibold))
                }
                Text(body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
            .padding(.bottom, isLast ? 0 : 18)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func statusMeta(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(LinkTheme.textSecondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(LinkTheme.textTertiary)
                Text(value)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(LinkTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func helpRow(_ icon: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LinkTheme.accent)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(body).font(.caption).foregroundStyle(.secondary)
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
        return NSImage(cgImage: image, size: NSSize(width: 220, height: 220))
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
