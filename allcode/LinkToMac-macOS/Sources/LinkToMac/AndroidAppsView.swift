import AppKit
import SwiftUI

struct AndroidAppItem: Identifiable, Codable, Hashable {
    var id: String { packageName }
    var packageName: String
    var name: String
    var iconBase64: String? = nil
}

private enum AndroidAppIconCache {
    static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 160
        return cache
    }()

    static func image(for app: AndroidAppItem) -> NSImage? {
        guard let base64 = app.iconBase64, !base64.isEmpty else { return nil }
        let key = "\(app.packageName):\(base64.count)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              let image = NSImage(data: data) else {
            return nil
        }
        cache.setObject(image, forKey: key)
        return image
    }
}

@MainActor
final class AndroidAppsStore: ObservableObject {
    static let shared = AndroidAppsStore()

    @Published var apps: [AndroidAppItem] = []
    @Published var isLoading = false
    @Published var lastMessage: String? = nil

    private var loadingTimeoutTask: Task<Void, Never>? = nil
    private var messageClearTask: Task<Void, Never>? = nil
    private var refreshFrameTask: Task<Void, Never>? = nil

    private init() {}

    func reset() {
        loadingTimeoutTask?.cancel()
        loadingTimeoutTask = nil
        messageClearTask?.cancel()
        messageClearTask = nil
        refreshFrameTask?.cancel()
        refreshFrameTask = nil
        apps = []
        isLoading = false
        lastMessage = nil
    }

    func requestApps() {
        let conn = ConnectionManager.shared
        guard conn.isConnected else {
            isLoading = false
            showMessage("Connect your phone to load apps")
            return
        }
        isLoading = true
        conn.sendEnvelope(LinkEnvelope(type: "APP_LIST_REQ"))

        loadingTimeoutTask?.cancel()
        loadingTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.isLoading {
                self.isLoading = false
                if self.apps.isEmpty {
                    self.showMessage("Timed out loading apps")
                }
            }
        }
    }

    func launchApp(_ app: AndroidAppItem) {
        let conn = ConnectionManager.shared
        guard conn.isConnected else {
            showMessage("Phone is disconnected")
            return
        }

        conn.sendEnvelope(LinkEnvelope(
            type: "APP_LAUNCH",
            payload: ["packageName": app.packageName]
        ))
        showMessage("Launching \(app.name)…")

        refreshFrameTask?.cancel()
        refreshFrameTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard self != nil, !Task.isCancelled else { return }
            guard ConnectionManager.shared.isConnected else { return }
            ConnectionManager.shared.sendEnvelope(LinkEnvelope(
                type: "STREAM_CONTROL",
                payload: ["mode": "REFRESH_FRAME"]
            ))
        }
    }

    func handleAppListResponse(_ apps: [AndroidAppItem]) {
        loadingTimeoutTask?.cancel()
        loadingTimeoutTask = nil
        self.apps = apps.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            if order != .orderedSame { return order == .orderedAscending }
            return $0.packageName.localizedCaseInsensitiveCompare($1.packageName) == .orderedAscending
        }
        isLoading = false
    }

    private func showMessage(_ text: String) {
        lastMessage = text
        messageClearTask?.cancel()
        messageClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.lastMessage == text {
                self.lastMessage = nil
            }
        }
    }
}

struct AndroidAppsPopoverView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var store = AndroidAppsStore.shared
    @LocalState private var searchText = ""

    private let columns = [GridItem(.adaptive(minimum: 74, maximum: 92), spacing: LS.s)]

    private var filteredApps: [AndroidAppItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.apps }
        return store.apps.filter {
            $0.name.localizedCaseInsensitiveContains(query) ||
                $0.packageName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchBar
            if let message = store.lastMessage {
                statusBanner(message)
            }
            Divider()
                .background(Color.white.opacity(0.08))
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 340, height: 420)
        .background(Color(white: 0.12))
        .preferredColorScheme(.dark)
        .onAppear {
            if conn.isConnected && store.apps.isEmpty && !store.isLoading {
                store.requestApps()
            }
        }
    }

    private var header: some View {
        HStack(spacing: LS.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Android Apps")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                Text(headerSubtitle)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }

            Spacer()

            if store.isLoading && !store.apps.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
            }

            Button {
                store.requestApps()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(conn.isConnected ? 0.85 : 0.35))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!conn.isConnected || store.isLoading)
            .help("Refresh app list")
            .accessibilityLabel("Refresh app list")
        }
        .padding(.horizontal, LS.m)
        .padding(.top, LS.m)
        .padding(.bottom, LS.s)
    }

    private var headerSubtitle: String {
        if !conn.isConnected { return "Disconnected" }
        if store.isLoading && store.apps.isEmpty { return "Loading…" }
        if store.apps.isEmpty { return "Launcher apps" }
        let count = filteredApps.count
        if count != store.apps.count {
            return "\(count) of \(store.apps.count) apps"
        }
        return "\(store.apps.count) apps"
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))

            TextField("Search apps…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.caption)
                .foregroundStyle(.white)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(white: 0.18))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
        )
        .padding(.horizontal, LS.m)
        .padding(.bottom, LS.s)
    }

    private func statusBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.accentColor)
                .frame(width: 6, height: 6)
            Text(message)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.16))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.horizontal, LS.m)
        .padding(.bottom, LS.s)
    }

    @ViewBuilder
    private var content: some View {
        if !conn.isConnected {
            emptyState(
                icon: "iphone.slash",
                title: "Phone disconnected",
                subtitle: "Connect your Android device to browse and launch apps."
            )
        } else if store.isLoading && store.apps.isEmpty {
            VStack(spacing: LS.s) {
                ProgressView()
                    .controlSize(.regular)
                Text("Loading installed apps…")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
            }
        } else if store.apps.isEmpty {
            emptyState(
                icon: "square.grid.2x2",
                title: "No apps loaded",
                subtitle: "Fetch launcher apps from your phone.",
                actionTitle: "Refresh",
                action: { store.requestApps() }
            )
        } else if filteredApps.isEmpty {
            emptyState(
                icon: "magnifyingglass",
                title: "No matching apps",
                subtitle: "Try a different app name or package."
            )
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: LS.s) {
                    ForEach(filteredApps) { app in
                        AndroidAppTile(app: app) {
                            store.launchApp(app)
                        }
                    }
                }
                .padding(LS.m)
            }
        }
    }

    private func emptyState(
        icon: String,
        title: String,
        subtitle: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: LS.s) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.white.opacity(0.45))
            Text(title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .padding(.top, 4)
            }
        }
        .padding(LS.xl)
    }
}

private struct AndroidAppTile: View {
    let app: AndroidAppItem
    let onLaunch: () -> Void
    @LocalState private var isHovered = false

    var body: some View {
        Button(action: onLaunch) {
            VStack(spacing: 6) {
                appIcon
                    .frame(width: 40, height: 40)

                Text(app.name)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(height: 26, alignment: .top)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHovered ? Color.white.opacity(0.10) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isHovered ? Color.white.opacity(0.14) : Color.clear, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help("\(app.name)\n\(app.packageName)")
        .accessibilityLabel("Launch \(app.name)")
    }

    @ViewBuilder
    private var appIcon: some View {
        if let image = AndroidAppIconCache.image(for: app) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(white: 0.22))
                Image(systemName: "app")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
    }
}
