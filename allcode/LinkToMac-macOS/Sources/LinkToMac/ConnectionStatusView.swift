import SwiftUI

struct ConnectionStatusView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var auth = AuthSessionManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if conn.connectedDevices.count >= 2 {
                HStack(spacing: 6) {
                    StatusDot(state: .connected)
                    Text("\(conn.connectedDevices.count) phones online")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button {
                        DashboardNavigation.shared.openMainWindow(to: .pairSetup)
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(LinkTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Pair another phone")
                }
                VStack(spacing: 4) {
                    ForEach(conn.connectedDevices) { device in
                        let isActive = device.id == conn.activeSessionId
                        Button {
                            conn.selectActiveDevice(device.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: device.isRinging ? "phone.arrow.down.left.fill" : "iphone")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(isActive ? LinkTheme.accent : LinkTheme.textSecondary)
                                    .frame(width: 14)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(device.name)
                                        .font(.caption.weight(isActive ? .semibold : .medium))
                                        .foregroundStyle(LinkTheme.textPrimary)
                                        .lineLimit(1)
                                    Text("\(device.transport) · \(device.batteryLevel)%")
                                        .font(.caption2)
                                        .foregroundStyle(LinkTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 2)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                                    .fill(isActive ? LinkTheme.accent.opacity(0.14) : Color.primary.opacity(0.04))
                            )
                            .contentShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !isActive {
                                Button("Switch to \(device.name)") { conn.selectActiveDevice(device.id) }
                            }
                            Button("Disconnect", role: .destructive) { conn.disconnectDevice(device.id) }
                        }
                    }
                }
            } else {
                Button {
                    if !conn.isConnected {
                        DashboardNavigation.shared.openMainWindow(to: .pairSetup)
                    }
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill((conn.isConnected ? LinkTheme.success : LinkTheme.accent).opacity(0.15))
                                .frame(width: 30, height: 30)
                            Image(systemName: conn.isConnected ? "iphone" : "iphone.slash")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(conn.isConnected ? LinkTheme.success : LinkTheme.textSecondary)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                StatusDot(state: conn.isConnected ? .connected : (conn.isAwaitingReconnect ? .waiting : .disconnected))
                                Text(conn.isConnected ? (conn.connectedDeviceName ?? "Android") : "No phone")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(LinkTheme.textPrimary)
                                    .lineLimit(1)
                            }
                            Text(conn.isConnected
                                 ? "\(conn.connectionTransport) · \(conn.batteryLevel)%"
                                 : (conn.serverError ?? "Click to pair"))
                                .font(.caption2)
                                .foregroundStyle(conn.serverError != nil ? LinkTheme.danger : LinkTheme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: LR.row, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: LR.row, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            if let email = auth.currentUser?.email, !email.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(LinkTheme.textTertiary)
                    Text(email)
                        .font(.caption2)
                        .foregroundStyle(LinkTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 4)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
