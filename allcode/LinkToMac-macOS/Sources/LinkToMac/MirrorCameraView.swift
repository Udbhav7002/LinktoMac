import SwiftUI

struct MirrorAndCameraWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var adb = ADBBridge.shared
    @LocalState private var dragActive = false
    @LocalState private var dragMoved = false
    @LocalState private var lastTouchSend = Date.distantPast

    var body: some View {
        HStack(spacing: 0) {
            controls
                .frame(width: 285)
                .background(LinkTheme.surface)
                .overlay(alignment: .trailing) { Divider() }
            videoCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
        }
    }

    private var controls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LS.xl) {
                VStack(alignment: .leading, spacing: LS.xs) {
                    Text("Mirror & Camera").font(.title2.bold())
                    Text("Choose a source, then control the phone directly in the preview.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                controlSection("Screen") {
                    Button(conn.activeStreamMode == "MIRROR" ? "Restart screen mirror" : "Start screen mirror") {
                        conn.setStreamMode("MIRROR")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!conn.isConnected)
                    Button("Open low-latency USB mirror") {
                        adb.launchNativeScrcpy(screenOff: conn.isScreenOffMirror, stayAwake: true)
                    }
                    .disabled(!adb.isUSBDeviceConnected || !adb.isScrcpyAvailable)
                    .help(adb.isScrcpyAvailable ? "Requires a USB-connected phone" : "Install scrcpy to use the native USB mirror")
                    if adb.isUSBDeviceConnected {
                        Toggle("Turn phone screen off for USB mirror", isOn: $conn.isScreenOffMirror)
                            .font(.caption)
                    }
                }

                controlSection("Camera and microphone") {
                    streamButton("Rear camera", "camera", "WEBCAM_BACK")
                    streamButton("Front camera", "person.crop.circle", "WEBCAM_FRONT")
                    streamButton("Microphone", "mic", "MIC_STREAM")
                }

                controlSection("Phone navigation") {
                    HStack {
                        keyButton("Home", 3)
                        keyButton("Back", 4)
                    }
                    HStack {
                        keyButton("Apps", 187)
                        keyButton("Lock", 26)
                    }
                    Text("Click the preview to tap, drag to swipe, and use the trackpad to scroll.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if conn.isConnected && !conn.isPhoneAccessibilityEnabled {
                    Label("Enable LinkToMac Remote Control & Mirror in Android Accessibility settings to use taps and navigation.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(LinkTheme.warning)
                }

                Button("Stop all streams") { conn.setStreamMode("NONE") }
                    .disabled(conn.activeStreamMode == "NONE")
                    .foregroundStyle(LinkTheme.danger)
            }
            .padding(LS.l)
        }
    }

    private func controlSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: LS.m) {
            Text(title).font(.headline)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func streamButton(_ title: String, _ icon: String, _ mode: String) -> some View {
        Button {
            conn.setStreamMode(mode)
        } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                if conn.activeStreamMode == mode {
                    Image(systemName: "checkmark")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .tint(conn.activeStreamMode == mode ? Color.accentColor : Color.secondary)
        .disabled(!conn.isConnected)
    }

    private func keyButton(_ title: String, _ keyCode: Int) -> some View {
        Button(title) { conn.sendRemoteKeyEvent(keyCode) }
            .buttonStyle(.bordered)
            .disabled(!conn.isConnected || !conn.isPhoneAccessibilityEnabled)
            .frame(maxWidth: .infinity)
    }

    private var videoCanvas: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let frame = conn.liveVideoFrame {
                    Image(nsImage: frame)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let now = Date()
                                    if !dragActive {
                                        dragActive = true
                                        dragMoved = false
                                        let point = normalized(value.startLocation, in: geometry.size)
                                        conn.sendRemoteTouch(phase: "began", normalizedX: point.x, normalizedY: point.y)
                                        lastTouchSend = now
                                    } else {
                                        let distance = hypot(value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
                                        if distance > 8 { dragMoved = true }
                                        guard dragMoved, now.timeIntervalSince(lastTouchSend) > 0.03 else { return }
                                        lastTouchSend = now
                                        let point = normalized(value.location, in: geometry.size)
                                        conn.sendRemoteTouch(phase: "moved", normalizedX: point.x, normalizedY: point.y)
                                    }
                                }
                                .onEnded { value in
                                    defer { dragActive = false; dragMoved = false }
                                    if dragMoved {
                                        let point = normalized(value.location, in: geometry.size)
                                        conn.sendRemoteTouch(phase: "ended", normalizedX: point.x, normalizedY: point.y)
                                    } else {
                                        conn.sendRemoteTouch(phase: "cancelled", normalizedX: 0.5, normalizedY: 0.5)
                                        let point = normalized(value.location, in: geometry.size)
                                        conn.sendRemoteTap(normalizedX: point.x, normalizedY: point.y)
                                    }
                                }
                        )
                        .background(
                            ScrollWheelCatcher { point, deltaY, _ in
                                let normalizedPoint = normalized(point, in: geometry.size)
                                conn.sendRemoteScroll(
                                    normalizedX: normalizedPoint.x,
                                    normalizedY: normalizedPoint.y,
                                    deltaY: deltaY / max(1, geometry.size.height)
                                )
                            }
                        )
                    VStack {
                        HStack {
                            Label(streamLabel, systemImage: "circle.fill")
                                .font(.caption.weight(.medium))
                                .labelStyle(.titleAndIcon)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.black.opacity(0.65))
                                .clipShape(Capsule())
                            Spacer()
                        }
                        .padding(LS.m)
                        Spacer()
                    }
                } else {
                    VStack(spacing: LS.m) {
                        Image(systemName: "display")
                            .font(.system(size: 42))
                            .foregroundStyle(.white.opacity(0.65))
                        Text("No live preview")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Start the screen mirror, camera, or microphone from the controls.")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.70))
                            .multilineTextAlignment(.center)
                        Button("Start screen mirror") { conn.setStreamMode("MIRROR") }
                            .buttonStyle(.borderedProminent)
                            .disabled(!conn.isConnected)
                    }
                    .padding(LS.xxl)
                }
            }
        }
    }

    private var streamLabel: String {
        switch conn.activeStreamMode {
        case "MIRROR": return "Screen mirror"
        case "WEBCAM_BACK": return "Rear camera"
        case "WEBCAM_FRONT": return "Front camera"
        case "MIC_STREAM": return "Microphone"
        default: return "Live stream"
        }
    }

    private func normalized(_ point: CGPoint, in size: CGSize) -> (x: Double, y: Double) {
        let frame = conn.liveVideoFrame
        let videoAspect = conn.androidScreenWidth > 0 && conn.androidScreenHeight > 0
            ? conn.androidScreenWidth / conn.androidScreenHeight
            : (frame.map { $0.size.width / max(1, $0.size.height) } ?? 1)
        let containerAspect = size.width / max(1, size.height)
        var width = size.width
        var height = size.height
        if videoAspect > containerAspect {
            height = size.width / videoAspect
        } else {
            width = size.height * videoAspect
        }
        let offsetX = (size.width - width) / 2
        let offsetY = (size.height - height) / 2
        return (
            max(0, min(1, (point.x - offsetX) / max(1, width))),
            max(0, min(1, (point.y - offsetY) / max(1, height)))
        )
    }
}

private struct ScrollWheelCatcher: NSViewRepresentable {
    let onScroll: (CGPoint, CGFloat, CGFloat) -> Void

    func makeNSView(context: Context) -> WheelView {
        let view = WheelView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: WheelView, context: Context) {
        view.onScroll = onScroll
    }

    final class WheelView: NSView {
        var onScroll: ((CGPoint, CGFloat, CGFloat) -> Void)?
        override func scrollWheel(with event: NSEvent) {
            onScroll?(convert(event.locationInWindow, from: nil), event.scrollingDeltaY, event.scrollingDeltaX)
        }
    }
}
