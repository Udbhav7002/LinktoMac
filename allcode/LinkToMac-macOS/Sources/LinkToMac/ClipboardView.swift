import SwiftUI
import AppKit

private enum ClipboardShelfFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case favorites = "Favorites"
    case text = "Text"
    case links = "Links"
    case images = "Images"
    case files = "Files"

    var id: String { rawValue }

    var kindFilter: String? {
        switch self {
        case .all, .favorites: return nil
        case .text: return ClipboardItemKind.text
        case .links: return ClipboardItemKind.url
        case .images: return ClipboardItemKind.image
        case .files: return ClipboardItemKind.file
        }
    }
}

struct ClipboardWorkspaceView: View {
    @ObservedObject private var clip = ClipboardSyncManager.shared
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var hotKey = ClipboardHotKeyManager.shared
    @LocalState private var handoffURL = ""
    @LocalState private var searchQuery = ""
    @LocalState private var selectedFilter: ClipboardShelfFilter = .all

    private var filteredItems: [ClipboardHistoryItem] {
        clip.filteredHistory(
            query: searchQuery,
            favoritesOnly: selectedFilter == .favorites,
            kindFilter: selectedFilter.kindFilter
        )
    }

    private var nonFavoriteCount: Int {
        clip.history.filter { !$0.isFavorite }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LS.l) {
                SectionHeader(
                    title: "Clipboard",
                    subtitle: hotKey.isEnabled
                        ? "Universal shelf · Press \(hotKey.displayShortcut) from anywhere"
                        : "Copy on one device and paste on the other"
                ) {
                    Toggle("Sync clipboard", isOn: $clip.isSyncEnabled)
                        .toggleStyle(.switch)
                }

                VStack(alignment: .leading, spacing: LS.l) {
                    MacCard {
                        VStack(alignment: .leading, spacing: LS.m) {
                            Text("Open a link on your phone").font(.headline)
                            HStack {
                                TextField("https://example.com", text: $handoffURL)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit(sendHandoff)
                                Button("Open on phone", action: sendHandoff)
                                    .buttonStyle(.borderedProminent)
                                    .disabled(!conn.isConnected || validatedURL == nil)
                            }
                            if !handoffURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && validatedURL == nil {
                                Text("Enter a complete link beginning with http:// or https:// with a valid host.")
                                    .font(.caption)
                                    .foregroundStyle(LinkTheme.warning)
                            }
                        }
                    }

                    shelfControls

                    if !clip.isSyncEnabled {
                        MacCard {
                            HStack(spacing: LS.m) {
                                Image(systemName: "pause.circle")
                                    .foregroundStyle(LinkTheme.warning)
                                Text("Live clipboard sync is paused. Saved history stays available on this shelf.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Turn on sync") { clip.isSyncEnabled = true }
                                    .controlSize(.small)
                            }
                        }
                    }

                    if filteredItems.isEmpty {
                        if clip.history.isEmpty {
                            EmptyStateView(
                                icon: "doc.on.clipboard",
                                title: "Nothing copied yet",
                                message: "Copy text, links, images, or files on your Mac or Android and they will appear here."
                            )
                            .frame(minHeight: 240)
                        } else {
                            EmptyStateView(
                                icon: "magnifyingglass",
                                title: "No matching clips",
                                message: "Try a different filter or clear your search query.",
                                actionTitle: "Reset filters",
                                action: {
                                    searchQuery = ""
                                    selectedFilter = .all
                                }
                            )
                            .frame(minHeight: 200)
                        }
                    } else {
                        LazyVStack(spacing: LS.m) {
                            ForEach(filteredItems) { item in
                                ClipboardShelfCard(
                                    item: item,
                                    isConnected: conn.isConnected,
                                    onCopy: { clip.copyItemToPasteboard(item) },
                                    onSendToPhone: { clip.pushItemToPhone(item) },
                                    onOpenURLOnMac: { url in NSWorkspace.shared.open(url) },
                                    onHandoffURL: { clip.handoffURLToAndroid(item.content) },
                                    onSaveImage: { clip.saveImageToDisk(item) },
                                    onRevealFile: { url in NSWorkspace.shared.activateFileViewerSelecting([url]) },
                                    onToggleFavorite: { clip.toggleFavorite(item) },
                                    onDelete: { clip.deleteItem(item) }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, LS.xxl)
                .padding(.bottom, LS.xxl)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(LinkTheme.canvas)
    }

    private var shelfControls: some View {
        VStack(alignment: .leading, spacing: LS.m) {
            HStack(spacing: LS.s) {
                HStack(spacing: LS.s) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search clipboard…", text: $searchQuery)
                        .textFieldStyle(.plain)
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, LS.m)
                .padding(.vertical, 6)
                .background(LinkTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                        .strokeBorder(LinkTheme.hairline.opacity(0.65), lineWidth: 1)
                )

                Button("Clear") {
                    clip.clearHistory(keepFavorites: true)
                }
                .buttonStyle(.bordered)
                .disabled(nonFavoriteCount == 0)
                .help("Clear non-favorite clipboard history (favorites are preserved)")
            }

            HStack(spacing: LS.s) {
                ForEach(ClipboardShelfFilter.allCases) { filter in
                    filterPill(filter)
                }
                Spacer()
                Text("\(filteredItems.count) of \(clip.history.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func filterPill(_ filter: ClipboardShelfFilter) -> some View {
        let isSelected = selectedFilter == filter
        return Button {
            selectedFilter = filter
        } label: {
            Text(filter.rawValue)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, LS.m)
                .padding(.vertical, 5)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background(isSelected ? Color.accentColor : LinkTheme.surface)
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(isSelected ? Color.accentColor : LinkTheme.hairline.opacity(0.65), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private var validatedURL: URL? {
        let trimmed = handoffURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ClipboardSyncManager.isValidWebURL(trimmed) else { return nil }
        return URL(string: trimmed)
    }

    private func sendHandoff() {
        guard let validatedURL, conn.isConnected else { return }
        clip.handoffURLToAndroid(validatedURL.absoluteString)
        handoffURL = ""
    }
}

private struct ClipboardShelfCard: View {
    let item: ClipboardHistoryItem
    let isConnected: Bool
    let onCopy: () -> Void
    let onSendToPhone: () -> Void
    let onOpenURLOnMac: (URL) -> Void
    let onHandoffURL: () -> Void
    let onSaveImage: () -> Void
    let onRevealFile: (URL) -> Void
    let onToggleFavorite: () -> Void
    let onDelete: () -> Void

    private var isLink: Bool {
        item.kind == ClipboardItemKind.url || item.isUrl
    }

    private var fileURLIfExists: URL? {
        guard item.kind == ClipboardItemKind.file,
              let path = item.filePath,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    var body: some View {
        MacCard {
            VStack(alignment: .leading, spacing: LS.m) {
                headerRow
                contentBody
                actionRow
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: LS.s) {
            sourceAppIcon
            Text(item.sourceAppName ?? item.source)
                .font(.caption.weight(.semibold))
            Text("·")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(item.source)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("·")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(item.timestamp.formatted(.relative(presentation: .named)))
                .font(.caption)
                .foregroundStyle(.secondary)
            kindBadge
            Spacer()
            Button(action: onToggleFavorite) {
                Image(systemName: item.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(item.isFavorite ? LinkTheme.warning : .secondary)
            }
            .buttonStyle(.borderless)
            .help(item.isFavorite ? "Remove from favorites" : "Add to favorites")
            .accessibilityLabel(item.isFavorite ? "Unfavorite" : "Favorite")

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Delete clip")
            .accessibilityLabel("Delete")
        }
    }

    @ViewBuilder
    private var sourceAppIcon: some View {
        if let base64 = item.sourceAppIconBase64,
           let img = ClipboardImageCache.image(forKey: "icon:\(item.sourceAppName ?? ""):\(base64.count)", base64: base64) {
            Image(nsImage: img)
                .resizable()
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            Image(systemName: item.source == "Android" ? "iphone" : "laptopcomputer")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
        }
    }

    private var kindBadge: some View {
        let label: String
        let icon: String
        switch item.kind {
        case ClipboardItemKind.image:
            label = "Image"
            icon = "photo"
        case ClipboardItemKind.file:
            label = "File"
            icon = "doc"
        case _ where isLink:
            label = "Link"
            icon = "link"
        default:
            label = "Text"
            icon = "text.alignleft"
        }
        return Label(label, systemImage: icon)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(LinkTheme.surfaceAlt)
            .clipShape(Capsule())
    }

    @ViewBuilder
    private var contentBody: some View {
        switch item.kind {
        case ClipboardItemKind.image:
            VStack(alignment: .leading, spacing: LS.s) {
                if let base64 = item.imageBase64,
                   let image = ClipboardImageCache.image(forKey: "img:\(item.id.uuidString)", base64: base64) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 420, maxHeight: 160, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: LR.row, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: LR.row, style: .continuous)
                                .strokeBorder(LinkTheme.hairline.opacity(0.6), lineWidth: 1)
                        )
                } else if let path = item.filePath, let image = NSImage(contentsOfFile: path) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 420, maxHeight: 160, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: LR.row, style: .continuous))
                }
                Text(item.content)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case ClipboardItemKind.file:
            HStack(spacing: LS.m) {
                if let path = item.filePath, FileManager.default.fileExists(atPath: path) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                        .resizable()
                        .frame(width: 32, height: 32)
                } else {
                    Image(systemName: "doc")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.content)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if let path = item.filePath {
                        Text(path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }

        case _ where isLink:
            VStack(alignment: .leading, spacing: 2) {
                Text(item.content)
                    .font(.callout)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let host = URL(string: item.content.trimmingCharacters(in: .whitespacesAndNewlines))?.host {
                    Text(host)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        default:
            Text(item.content)
                .font(.body)
                .lineLimit(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionRow: some View {
        HStack(spacing: LS.s) {
            Button("Copy", action: onCopy)
                .buttonStyle(.bordered)
                .controlSize(.small)

            if item.kind == ClipboardItemKind.image {
                Button("Save Image…", action: onSaveImage)
                    .controlSize(.small)
                    .disabled(item.imageBase64 == nil && item.filePath == nil)
                Button("Send to phone", action: onSendToPhone)
                    .controlSize(.small)
                    .disabled(!isConnected)
            } else if item.kind == ClipboardItemKind.file {
                Button("Send to phone", action: onSendToPhone)
                    .controlSize(.small)
                    .disabled(!isConnected || fileURLIfExists == nil)
                Button("Reveal") {
                    if let url = fileURLIfExists { onRevealFile(url) }
                }
                .controlSize(.small)
                .disabled(fileURLIfExists == nil)
            } else if isLink {
                if let url = URL(string: item.content.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    Button("Open on Mac") { onOpenURLOnMac(url) }
                        .controlSize(.small)
                }
                Button("Open on phone", action: onHandoffURL)
                    .controlSize(.small)
                    .disabled(!isConnected)
            } else {
                Button("Send to phone", action: onSendToPhone)
                    .controlSize(.small)
                    .disabled(!isConnected)
            }
            Spacer()
        }
    }
}

private enum ClipboardImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 48
        return c
    }()

    static func image(forKey key: String, base64: String) -> NSImage? {
        let nsKey = key as NSString
        if let cached = cache.object(forKey: nsKey) {
            return cached
        }
        guard let data = ClipboardSyncManager.decodeBase64(base64),
              let image = NSImage(data: data) else { return nil }
        cache.setObject(image, forKey: nsKey)
        return image
    }
}
