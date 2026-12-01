import SwiftUI

struct ConnectionStatusView: View {
    @ObservedObject private var conn = ConnectionManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: LS.s) {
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
            Button(conn.isConnected ? "Connection details" : "Pair a device") {
                DashboardNavigation.shared.openMainWindow(to: .pairSetup)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .accessibilityElement(children: .contain)
    }
}
