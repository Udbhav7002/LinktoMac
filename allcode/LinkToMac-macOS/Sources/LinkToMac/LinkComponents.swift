import SwiftUI
import AppKit

struct SectionHeader<Actions: View>: View {
    let title: String
    let subtitle: String
    private let actions: Actions

    init(title: String, subtitle: String = "", @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.subtitle = subtitle
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .top, spacing: LS.l) {
            VStack(alignment: .leading, spacing: LS.xs) {
                Text(title).font(.largeTitle.bold())
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: LS.l)
            actions
        }
        .padding(.horizontal, LS.xxl)
        .padding(.top, LS.xxl)
        .padding(.bottom, LS.l)
    }
}

extension SectionHeader where Actions == EmptyView {
    init(title: String, subtitle: String = "") {
        self.title = title
        self.subtitle = subtitle
        self.actions = EmptyView()
    }
}

struct MacCard<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    init(padding: CGFloat = LS.l, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                    .fill(LinkTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)
    }
}

struct TintedIconBadge: View {
    let icon: String
    let color: Color
    var size: CGFloat = 34
    var iconSize: CGFloat = 15

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(color.opacity(0.16))
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(color.opacity(0.26), lineWidth: 0.75)
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct HoverPill: View {
    let icon: String
    let text: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule(style: .continuous)
                .fill(tint == .secondary ? Color.primary.opacity(0.06) : tint.opacity(0.14))
        )
    }
}

struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: LS.m) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(LS.xxl)
    }
}

struct StatusDot: View {
    enum State { case connected, waiting, disconnected }
    let state: State

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(label)
    }

    private var color: Color {
        switch state {
        case .connected: return LinkTheme.success
        case .waiting: return LinkTheme.warning
        case .disconnected: return LinkTheme.textTertiary
        }
    }

    private var label: String {
        switch state {
        case .connected: return "Connected"
        case .waiting: return "Waiting"
        case .disconnected: return "Disconnected"
        }
    }
}

struct AvatarView: View {
    let name: String
    var size: CGFloat = 32

    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.36, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .frame(width: size, height: size)
            .background(Color.accentColor.opacity(0.12))
            .clipShape(Circle())
            .accessibilityHidden(true)
    }

    private var initials: String {
        let words = name.split(separator: " ")
        let value = words.prefix(2).compactMap { $0.first }.map(String.init).joined()
        return value.isEmpty ? "?" : value.uppercased()
    }
}

struct RelayStatusRow: View {
    @ObservedObject var tunnel: PinggyTunnelManager

    var body: some View {
        VStack(alignment: .leading, spacing: LS.m) {
            HStack(alignment: .center, spacing: LS.m) {
                StatusDot(state: tunnel.isRunning ? .connected : (tunnel.isConnecting ? .waiting : .disconnected))
                VStack(alignment: .leading, spacing: 2) {
                    Text(tunnel.isRunning ? "Remote relay is on" : (tunnel.isConnecting ? "Starting remote relay…" : "Remote relay is off"))
                        .font(.headline)
                    Text(tunnel.statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(tunnel.isRunning || tunnel.isConnecting ? "Stop" : "Start") {
                    tunnel.toggleTunnel()
                }
                .buttonStyle(.bordered)
            }
            if tunnel.isRunning || tunnel.isConnecting {
                ProgressView()
                    .progressViewStyle(.linear)
                    .opacity(tunnel.isConnecting ? 1 : 0)
            }
            if let error = tunnel.lastError, !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(LinkTheme.danger)
            }
        }
    }
}

extension View {
    func linkCard(padding: CGFloat = LS.l) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                    .fill(LinkTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)
    }
}
