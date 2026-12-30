import SwiftUI

struct ConnectionStatusView: View {
    @ObservedObject private var conn = ConnectionManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: LS.s) {
            if conn.connectedDevices.count >= 2 {
                HStack(spacing: LS.xs) {
                    StatusDot(state: .connected)
                    Text("\(conn.connectedDevices.count) phones connected")
                        .font(.caption.weight(.semibold))
                    Spacer()
                }
                VStack(spacing: 4) {
                    ForEach(conn.connectedDevices) { device in
                        let isActive = device.id == conn.activeSessionId
                        Button {
                            conn.selectActiveDevice(device.id)
                        } label: {
                            HStack(spacing: LS.xs) {
                                Image(systemName: device.isRinging ? "phone.arrow.down.left.fill" : "iphone")
                                    .font(.caption)
                                    .foregroundStyle(isActive ? Color.white : (device.isRinging ? LinkTheme.success : LinkTheme.accent))
                                    .frame(width: 14)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(device.name)
                                        .font(.caption.weight(isActive ? .semibold : .medium))
                                        .foregroundStyle(isActive ? Color.white : LinkTheme.textPrimary)
                                        .lineLimit(1)
                                    Text("\(device.transport) · \(device.batteryLevel)%")
                                        .font(.caption2)
                                        .foregroundStyle(isActive ? Color.white.opacity(0.8) : LinkTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 2)
                                if device.notificationCount > 0 {
                                    Text("\(device.notificationCount)")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(isActive ? LinkTheme.accent : LinkTheme.textSecondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(isActive ? Color.white : LinkTheme.surface))
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                                    .fill(isActive ? LinkTheme.accent : LinkTheme.surface.opacity(0.6))
                            )
                            .contentShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !isActive {
                                Button("Switch to \(device.name)") {
                                    conn.selectActiveDevice(device.id)
                                }
                            }
                            Button("Disconnect", role: .destructive) {
                                conn.disconnectDevice(device.id)
                            }
                        }
                    }
                }
                Button {
                    DashboardNavigation.shared.openMainWindow(to: .pairSetup)
                } label: {
                    Label("Add phone", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                HStack(spacing: LS.s) {
                    StatusDot(state: conn.isConnected ? .connected : (conn.isAwaitingReconnect ? .waiting : .disconnected))
                    Text(conn.isConnected ? "Connected" : (conn.isAwaitingReconnect ? "Waiting to reconnect" : "Not connected"))
                        .font(.headline)
                    Spacer()
                }
                if conn.isConnected {
                    Text(conn.connectedDeviceName ?? "Android device")
                        .font(.subheadline)
                        .lineLimit(1)
                    Text("\(conn.connectionTransport) · \(conn.batteryLevel)% battery")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let error = conn.serverError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(LinkTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(conn.lastSeenDeviceName.map { "Last device: \($0)" } ?? "Pair your Android to get started")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: LS.xs) {
                    Button(conn.isConnected ? "Add phone" : "Pair a device") {
                        DashboardNavigation.shared.openMainWindow(to: .pairSetup)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}
