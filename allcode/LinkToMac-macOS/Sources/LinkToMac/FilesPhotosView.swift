import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared Helpers

let photoThumbnailCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 120
    return cache
}()

private func formatByteCount(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
}

private func formatEpochMillis(_ millis: Int64) -> String {
    guard millis > 0 else { return "—" }
    let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
    return date.formatted(date: .abbreviated, time: .shortened)
}

private func localDownloadedFileURL(for fileName: String) -> URL? {
    guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
        return nil
    }
    let safeName = (fileName as NSString).lastPathComponent
    guard !safeName.isEmpty, safeName != ".", safeName != ".." else { return nil }
    let url = downloads
        .appendingPathComponent("LinkToMac", isDirectory: true)
        .appendingPathComponent(safeName)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
}

private func copyToPasteboard(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
}

private func validateEntryName(_ raw: String) -> String? {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { return "Enter a name." }
    if name == "." || name == ".." { return "Name cannot be '.' or '..'." }
    if name.contains("/") || name.contains("\\") { return "Name cannot contain '/' or '\\'." }
    return nil
}

private func fileSymbolName(for item: RemoteFileItem) -> String {
    if item.isDirectory { return "folder.fill" }
    let ext = (item.name as NSString).pathExtension.lowercased()
    switch ext {
    case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "svg":
        return "photo"
    case "mp4", "mov", "mkv", "avi", "webm", "m4v", "3gp":
        return "film"
    case "mp3", "m4a", "wav", "flac", "ogg", "opus", "aac":
        return "music.note"
    case "pdf":
        return "doc.richtext"
    case "zip", "tar", "gz", "7z", "rar":
        return "doc.zipper"
    case "txt", "md", "log", "json", "xml", "csv":
        return "doc.text"
    case "apk":
        return "shippingbox"
    default:
        return "doc"
    }
}

private func fileSymbolColor(for item: RemoteFileItem) -> Color {
    if item.isDirectory { return LinkTheme.accent }
    let ext = (item.name as NSString).pathExtension.lowercased()
    switch ext {
    case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "svg":
        return Color(nsColor: .systemPurple)
    case "mp4", "mov", "mkv", "avi", "webm", "m4v", "3gp":
        return Color(nsColor: .systemPink)
    case "mp3", "m4a", "wav", "flac", "ogg", "opus", "aac":
        return Color(nsColor: .systemGreen)
    case "pdf":
        return Color(nsColor: .systemRed)
    case "zip", "tar", "gz", "7z", "rar":
        return Color(nsColor: .systemOrange)
    case "apk":
        return Color(nsColor: .systemTeal)
    default:
        return Color.secondary
    }
}

private struct InlineNotice: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
}

private struct InlineNoticeBanner: View {
    let notice: InlineNotice
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: LS.s) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(notice.isError ? LinkTheme.danger : Color.accentColor)
            Text(notice.message)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: LS.s)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss message")
        }
        .padding(.horizontal, LS.m)
        .padding(.vertical, LS.s)
        .background((notice.isError ? LinkTheme.danger : Color.accentColor).opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                .strokeBorder((notice.isError ? LinkTheme.danger : Color.accentColor).opacity(0.30), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
    }
}

// MARK: - Transfer Drawer

struct FilesTransferDrawer: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @LocalState private var dismissedTransferIds: Set<String> = []

    private var visibleTransfers: [ActiveTransferItem] {
        conn.transfers.filter { !dismissedTransferIds.contains($0.id) }
    }

    private var hasFinishedTransfers: Bool {
        visibleTransfers.contains { $0.isCompleted || $0.isFailed }
    }

    var body: some View {
        if !visibleTransfers.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: LS.s) {
                HStack(spacing: LS.m) {
                    Text("Transfers (\(visibleTransfers.count))")
                        .font(.headline)
                    Spacer()
                    if hasFinishedTransfers {
                        Button("Clear Completed") {
                            for item in visibleTransfers where item.isCompleted || item.isFailed {
                                dismissedTransferIds.insert(item.id)
                            }
                        }
                        .controlSize(.small)
                        .help("Hide completed and failed transfers")
                    }
                }
                ScrollView {
                    LazyVStack(spacing: LS.s) {
                        ForEach(visibleTransfers) { item in
                            transferRow(item)
                        }
                    }
                }
            }
            .padding(LS.l)
            .frame(maxHeight: 220)
            .background(LinkTheme.surface)
        }
    }

    @ViewBuilder
    private func transferRow(_ item: ActiveTransferItem) -> some View {
        let isReceiving = item.direction.contains("Receiving")
        let revealURL = (item.isCompleted && isReceiving) ? localDownloadedFileURL(for: item.fileName) : nil

        HStack(spacing: LS.m) {
            Image(systemName: isReceiving ? "arrow.down.circle" : "arrow.up.circle")
                .foregroundStyle(item.isFailed ? LinkTheme.danger : (item.isCompleted ? LinkTheme.success : Color.accentColor))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: LS.xs) {
                HStack(spacing: LS.s) {
                    Text(item.fileName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: LS.s)
                    Text(transferDetailText(item))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                ProgressView(value: item.isCompleted ? 1.0 : item.progress)
            }
            Text(transferStatusText(item))
                .font(.caption.weight(.medium))
                .foregroundStyle(item.isFailed ? LinkTheme.danger : (item.isCompleted ? LinkTheme.success : Color.secondary))
                .frame(minWidth: 60, alignment: .trailing)
                .monospacedDigit()
            if let revealURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([revealURL])
                } label: {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.body)
                }
                .buttonStyle(.borderless)
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal \(item.fileName) in Finder")
            }
        }
    }

    private func transferStatusText(_ item: ActiveTransferItem) -> String {
        if item.isFailed { return "Failed" }
        if item.isCompleted { return "Complete" }
        return item.totalBytes > 0 ? "\(Int(item.progress * 100))%" : "Starting…"
    }

    private func transferDetailText(_ item: ActiveTransferItem) -> String {
        if item.isCompleted {
            return "\(formatByteCount(item.totalBytes)) · \(item.transport)"
        }
        if item.totalBytes > 0 {
            return "\(formatByteCount(item.transferredBytes)) / \(formatByteCount(item.totalBytes))"
        }
        return item.transport
    }
}

// MARK: - Files Browser

private enum FileSortField: String, CaseIterable, Identifiable {
    case name = "Name"
    case size = "Size"
    case date = "Date"

    var id: String { rawValue }
}

private struct BreadcrumbSegment: Identifiable, Hashable {
    let id: String
    let label: String
    let path: String
}

struct FilesWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared

    @LocalState private var isDropTargeted = false
    @LocalState private var backStack: [String] = []
    @LocalState private var forwardStack: [String] = []
    @LocalState private var activePath: String = ""

    @LocalState private var searchText: String = ""
    @LocalState private var sortField: FileSortField = .name
    @LocalState private var sortAscending: Bool = true
    @LocalState private var showHiddenFiles: Bool = false

    @LocalState private var selectedPaths: Set<String> = []
    @LocalState private var isLoadingFiles: Bool = false
    @LocalState private var loadingTask: Task<Void, Never>? = nil
    @LocalState private var inlineNotice: InlineNotice? = nil
    @LocalState private var noticeDismissTask: Task<Void, Never>? = nil

    @LocalState private var showNewFolderSheet: Bool = false
    @LocalState private var newFolderName: String = ""
    @LocalState private var renameTarget: RemoteFileItem? = nil
    @LocalState private var renameText: String = ""
    @LocalState private var deleteTargets: [RemoteFileItem] = []
    @LocalState private var showDeleteConfirmation: Bool = false

    private let bookmarks: [(String, String, String)] = [
        ("Downloads", "/sdcard/Download", "arrow.down.circle"),
        ("Camera", "/sdcard/DCIM/Camera", "camera"),
        ("Pictures", "/sdcard/Pictures", "photo"),
        ("Movies", "/sdcard/Movies", "film"),
        ("Documents", "/sdcard/Documents", "doc.text"),
        ("Storage", "/sdcard", "internaldrive"),
    ]

    private var normalizedCurrentPath: String {
        normalizePath(conn.currentDirectoryPath)
    }

    private var canGoUp: Bool {
        !normalizedCurrentPath.isEmpty && normalizedCurrentPath != "/"
    }

    private var breadcrumbs: [BreadcrumbSegment] {
        breadcrumbSegments(for: normalizedCurrentPath)
    }

    private var filteredFiles: [RemoteFileItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = conn.remoteFiles.filter { item in
            if !showHiddenFiles && item.name.hasPrefix(".") {
                return false
            }
            if !query.isEmpty && !item.name.localizedCaseInsensitiveContains(query) {
                return false
            }
            return true
        }
        return base.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let result: ComparisonResult
            switch sortField {
            case .name:
                result = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                if lhs.sizeBytes == rhs.sizeBytes {
                    result = lhs.name.localizedStandardCompare(rhs.name)
                    return result == .orderedAscending
                }
                result = lhs.sizeBytes < rhs.sizeBytes ? .orderedAscending : .orderedDescending
            case .date:
                if lhs.lastModified == rhs.lastModified {
                    result = lhs.name.localizedStandardCompare(rhs.name)
                    return result == .orderedAscending
                }
                result = lhs.lastModified < rhs.lastModified ? .orderedAscending : .orderedDescending
            }
            if result == .orderedSame {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return sortAscending ? (result == .orderedAscending) : (result == .orderedDescending)
        }
    }

    private var selectedItems: [RemoteFileItem] {
        conn.remoteFiles.filter { selectedPaths.contains($0.path) }
    }

    private var selectedDownloadableFiles: [RemoteFileItem] {
        selectedItems.filter { !$0.isDirectory }
    }

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(title: "Files", subtitle: "Browse Android storage and transfer files in either direction") {
                if isLoadingFiles && !conn.remoteFiles.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .help("Refreshing folder…")
                }
                Button {
                    newFolderName = ""
                    showNewFolderSheet = true
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .disabled(!conn.isConnected || normalizedCurrentPath.isEmpty)
                Button("Send files", action: pickFiles)
                    .buttonStyle(.borderedProminent)
                    .disabled(!conn.isConnected)
                Button(action: refreshCurrentFolder) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(!conn.isConnected)
                .help("Refresh folder")
                .accessibilityLabel("Refresh folder")
            }

            if conn.isConnected {
                VStack(alignment: .leading, spacing: 10) {
                    // Row 1: Navigation + Breadcrumb + Search + Options
                    HStack(spacing: LS.s) {
                        HStack(spacing: 1) {
                            Button(action: goBack) {
                                Image(systemName: "chevron.left")
                                    .frame(width: 26, height: 26)
                            }
                            .buttonStyle(.borderless)
                            .disabled(backStack.isEmpty)
                            .help("Back")

                            Button(action: goForward) {
                                Image(systemName: "chevron.right")
                                    .frame(width: 26, height: 26)
                            }
                            .buttonStyle(.borderless)
                            .disabled(forwardStack.isEmpty)
                            .help("Forward")

                            Button(action: openParent) {
                                Image(systemName: "arrow.up")
                                    .frame(width: 26, height: 26)
                            }
                            .buttonStyle(.borderless)
                            .disabled(!canGoUp)
                            .help("Parent folder")
                        }
                        .padding(.horizontal, 2)
                        .background(LinkTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )

                        // Breadcrumb pill with inline copy
                        HStack(spacing: 4) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 2) {
                                    ForEach(Array(breadcrumbs.enumerated()), id: \.element.id) { index, segment in
                                        if index > 0 {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(LinkTheme.textTertiary)
                                        }
                                        let isLast = index == breadcrumbs.count - 1
                                        Button {
                                            if !isLast { navigate(to: segment.path) }
                                        } label: {
                                            Text(segment.label)
                                                .font(.system(size: 12, weight: isLast ? .semibold : .regular))
                                                .foregroundStyle(isLast ? Color.primary : Color.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 3)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                        .fill(isLast ? Color.primary.opacity(0.07) : Color.clear)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                        .help(segment.path)
                                    }
                                }
                            }
                            Button {
                                copyToPasteboard(normalizedCurrentPath)
                                showNotice("Copied path to clipboard.", isError: false)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Copy folder path")
                            .padding(.trailing, 4)
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 28)
                        .background(LinkTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )

                        // Compact Search
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.secondary)
                                .font(.system(size: 11))
                            TextField("Search…", text: $searchText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                            if !searchText.isEmpty {
                                Button { searchText = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(width: 190, height: 28)
                        .background(LinkTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )

                        // Clean options menu (replaces duplicate sort bar & checkbox noise)
                        Menu {
                            Button(showHiddenFiles ? "Hide Dotfiles" : "Show Hidden Files") {
                                showHiddenFiles.toggle()
                            }
                            Button("Select All") {
                                selectedPaths = Set(filteredFiles.map(\.path))
                            }
                            .disabled(filteredFiles.isEmpty)
                            Divider()
                            ForEach(FileSortField.allCases) { field in
                                Button {
                                    if sortField == field {
                                        sortAscending.toggle()
                                    } else {
                                        sortField = field
                                        sortAscending = field == .name
                                    }
                                } label: {
                                    if sortField == field {
                                        Label("Sort by \(field.rawValue) (\(sortAscending ? "↑" : "↓"))", systemImage: "checkmark")
                                    } else {
                                        Text("Sort by \(field.rawValue)")
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 14))
                                .frame(width: 28, height: 28)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 28)
                        .help("Folder options")
                    }

                    // Row 2: Clean capsule quick-places strip
                    HStack(spacing: 8) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(bookmarks, id: \.1) { name, path, icon in
                                    bookmarkButton(name: name, path: path, icon: icon)
                                }
                            }
                        }
                        if !selectedPaths.isEmpty {
                            HStack(spacing: 6) {
                                Button("Download (\(selectedDownloadableFiles.count))") {
                                    downloadSelectedFiles()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(selectedDownloadableFiles.isEmpty)

                                Button("Delete (\(selectedItems.count))", role: .destructive) {
                                    deleteTargets = selectedItems
                                    showDeleteConfirmation = true
                                }
                                .controlSize(.small)

                                Button("Clear") { selectedPaths.removeAll() }
                                    .controlSize(.small)
                            }
                        }
                    }

                    if let notice = inlineNotice {
                        InlineNoticeBanner(notice: notice) {
                            noticeDismissTask?.cancel()
                            inlineNotice = nil
                        }
                    }
                }
                .padding(.horizontal, LS.xxl)
                .padding(.bottom, LS.m)
            } else if let notice = inlineNotice {
                InlineNoticeBanner(notice: notice) {
                    noticeDismissTask?.cancel()
                    inlineNotice = nil
                }
                .padding(.horizontal, LS.xxl)
                .padding(.bottom, LS.m)
            }

            fileListContent
            FilesTransferDrawer()
        }
        .background(LinkTheme.canvas)
        .onAppear {
            activePath = normalizedCurrentPath
        }
        .onChange(of: conn.currentDirectoryPath) { newValue in
            let normalized = normalizePath(newValue)
            if normalized != activePath {
                activePath = normalized
                selectedPaths.removeAll()
            }
            finishLoading()
        }
        .onChange(of: conn.remoteFiles) { _ in
            let validPaths = Set(conn.remoteFiles.map(\.path))
            selectedPaths = selectedPaths.intersection(validPaths)
            finishLoading()
        }
        .onChange(of: conn.isConnected) { connected in
            if !connected {
                finishLoading()
                selectedPaths.removeAll()
            } else {
                activePath = normalizedCurrentPath
            }
        }
        .onChange(of: showHiddenFiles) { _ in
            if conn.isConnected && !normalizedCurrentPath.isEmpty {
                requestDirectory(path: normalizedCurrentPath)
            }
        }
        .onDisappear {
            loadingTask?.cancel()
            noticeDismissTask?.cancel()
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard conn.isConnected else { return false }
            dropFiles(providers)
            return true
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: LR.card)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.06))
                    .overlay(
                        Label("Drop files to send to \(normalizedCurrentPath.isEmpty ? "Android" : normalizedCurrentPath)", systemImage: "arrow.down.doc")
                            .font(.headline)
                            .padding(LS.l)
                            .background(.regularMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                    )
                    .padding(LS.xxl)
            }
        }
        .sheet(isPresented: $showNewFolderSheet) {
            newFolderSheet
        }
        .sheet(item: $renameTarget) { target in
            renameSheet(for: target)
        }
        .confirmationDialog(
            deleteDialogTitle,
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(deleteButtonTitle, role: .destructive) {
                performDelete(deleteTargets)
            }
            Button("Cancel", role: .cancel) {
                deleteTargets = []
            }
        } message: {
            Text(deleteDialogMessage)
        }
    }

    @ViewBuilder
    private var fileListContent: some View {
        if !conn.isConnected {
            EmptyStateView(
                icon: "iphone.and.arrow.forward",
                title: "Connect your phone",
                message: "Your Android files will be available here after pairing."
            )
        } else if isLoadingFiles && conn.remoteFiles.isEmpty {
            VStack(spacing: LS.m) {
                ProgressView()
                Text("Loading folder…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(LS.xxl)
        } else if conn.remoteFiles.isEmpty {
            if conn.isStorageAccessRestricted {
                VStack(spacing: LS.m) {
                    Image(systemName: "lock.doc")
                        .font(.system(size: 34, weight: .regular))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("All files access needed").font(.title3.weight(.semibold))
                    Text("Android hides Quick Share downloads and non-media files from other apps until All files access is enabled for LinkToMac.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                    HStack(spacing: LS.s) {
                        Button("Open Phone Settings") {
                            conn.sendEnvelope(LinkEnvelope(type: "OPEN_STORAGE_SETTINGS", payload: [:]))
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Refresh Folder", action: refreshCurrentFolder)
                            .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(LS.xxl)
            } else if let error = conn.remoteFilesError, !error.isEmpty {
                EmptyStateView(
                    icon: "exclamationmark.triangle",
                    title: "Cannot open folder",
                    message: error,
                    actionTitle: "Refresh Folder",
                    action: refreshCurrentFolder
                )
            } else {
                EmptyStateView(
                    icon: "folder",
                    title: "No items in this folder",
                    message: "This folder is empty or access is restricted on your phone. Choose another folder or send files from your Mac.",
                    actionTitle: "Refresh Folder",
                    action: refreshCurrentFolder
                )
            }
        } else if filteredFiles.isEmpty {
            let hasHiddenOnly = !showHiddenFiles && conn.remoteFiles.allSatisfy { $0.name.hasPrefix(".") }
            EmptyStateView(
                icon: "magnifyingglass",
                title: "No matching items",
                message: hasHiddenOnly
                    ? "Only hidden files are in this folder. Enable Hidden to view them."
                    : "Try a different search term or clear your filters.",
                actionTitle: searchText.isEmpty ? "Show Hidden Files" : "Clear Search"
            ) {
                if !searchText.isEmpty {
                    searchText = ""
                } else {
                    showHiddenFiles = true
                }
            }
        } else {
            VStack(spacing: 0) {
                if conn.isStorageAccessRestricted {
                    HStack(spacing: LS.s) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(LinkTheme.warning)
                        Text("Some non-media files (Quick Share, PDFs, ZIPs, APKs) may be hidden until All files access is enabled on your phone.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Enable") {
                            conn.sendEnvelope(LinkEnvelope(type: "OPEN_STORAGE_SETTINGS", payload: [:]))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, LS.xxl)
                    .padding(.vertical, LS.s)
                    .background(LinkTheme.warning.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                    .padding(.horizontal, LS.xxl)
                    .padding(.bottom, LS.s)
                }

                VStack(spacing: 0) {
                    fileColumnHeaders
                    Divider().opacity(0.6)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filteredFiles.enumerated()), id: \.element.id) { index, file in
                                fileRow(file, isAlternate: index % 2 == 1)
                            }
                        }
                    }
                    Divider().opacity(0.6)
                    HStack(spacing: LS.m) {
                        Text("\(filteredFiles.count) items\(selectedPaths.isEmpty ? "" : " · \(selectedPaths.count) selected")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Spacer()
                        if !conn.isStorageAccessRestricted {
                            HoverPill(icon: "checkmark.circle.fill", text: "Full storage access", tint: LinkTheme.success)
                        }
                    }
                    .padding(.horizontal, LS.l)
                    .padding(.vertical, 8)
                    .background(LinkTheme.surfaceAlt.opacity(0.6))
                }
                .background(LinkTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: LR.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.07), radius: 6, x: 0, y: 2)
                .padding(.horizontal, LS.xxl)
                .padding(.bottom, LS.l)
            }
        }
    }

    private var fileColumnHeaders: some View {
        HStack(spacing: LS.m) {
            if !selectedPaths.isEmpty {
                Spacer().frame(width: 18)
            }
            Spacer().frame(width: 24)
            columnSortButton("Name", field: .name)
                .frame(maxWidth: .infinity, alignment: .leading)
            columnSortButton("Size", field: .size)
                .frame(width: 82, alignment: .trailing)
            columnSortButton("Modified", field: .date)
                .frame(width: 150, alignment: .trailing)
            Spacer().frame(width: 34)
        }
        .padding(.horizontal, LS.l)
        .padding(.vertical, 9)
        .background(LinkTheme.surfaceAlt.opacity(0.6))
    }

    private func columnSortButton(_ title: String, field: FileSortField) -> some View {
        Button {
            if sortField == field {
                sortAscending.toggle()
            } else {
                sortField = field
                sortAscending = field == .name
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                    .font(.caption.weight(.semibold))
                if sortField == field {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .foregroundStyle(sortField == field ? LinkTheme.textPrimary : LinkTheme.textSecondary)
        }
        .buttonStyle(.plain)
    }

    private func bookmarkButton(name: String, path: String, icon: String) -> some View {
        let isActive = normalizedCurrentPath == normalizePath(path)
        return Button {
            navigate(to: path)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(name)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
            }
            .foregroundStyle(isActive ? LinkTheme.accent : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(isActive ? LinkTheme.accent.opacity(0.15) : Color.primary.opacity(0.05))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(isActive ? LinkTheme.accent.opacity(0.28) : Color.clear, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func fileRow(_ file: RemoteFileItem, isAlternate: Bool = false) -> some View {
        let isSelected = selectedPaths.contains(file.path)
        HStack(spacing: LS.m) {
            if !selectedPaths.isEmpty {
                Button {
                    toggleSelection(for: file.path)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(isSelected ? LinkTheme.accent : LinkTheme.textTertiary)
                }
                .buttonStyle(.borderless)
                .frame(width: 18)
                .accessibilityLabel(isSelected ? "Deselect \(file.name)" : "Select \(file.name)")
            }

            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(fileSymbolColor(for: file).opacity(0.14))
                    .frame(width: 24, height: 24)
                Image(systemName: fileSymbolName(for: file))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(fileSymbolColor(for: file))
            }

            Button {
                if file.isDirectory {
                    navigate(to: file.path)
                } else {
                    let flags = NSEvent.modifierFlags
                    if flags.contains(.command) || flags.contains(.shift) {
                        toggleSelection(for: file.path)
                    } else {
                        selectedPaths = [file.path]
                    }
                }
            } label: {
                Text(file.name)
                    .font(.system(size: 13, weight: file.isDirectory ? .medium : .regular))
                    .foregroundStyle(LinkTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Text(file.isDirectory ? "—" : formatByteCount(file.sizeBytes))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 82, alignment: .trailing)

            Text(formatEpochMillis(file.lastModified))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 150, alignment: .trailing)

            Group {
                if file.isDirectory {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LinkTheme.textTertiary)
                        .frame(width: 28, height: 28)
                } else {
                    Button {
                        conn.pullRemoteFileToMac(remotePath: file.path, fileName: file.name, revealInFinder: true)
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LinkTheme.accent)
                            .frame(width: 28, height: 28)
                            .background(
                                Circle().fill(LinkTheme.accent.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Download \(file.name)")
                }
            }
            .frame(width: 34, alignment: .trailing)
        }
        .padding(.horizontal, LS.l)
        .padding(.vertical, 7)
        .background(
            isSelected
                ? LinkTheme.accent.opacity(0.15)
                : (isAlternate ? Color.primary.opacity(0.025) : Color.clear)
        )
        .contentShape(Rectangle())
        .contextMenu {
            if file.isDirectory {
                Button("Open") { navigate(to: file.path) }
            } else {
                Button("Download") {
                    conn.pullRemoteFileToMac(remotePath: file.path, fileName: file.name, revealInFinder: true)
                }
            }
            if selectedDownloadableFiles.count > 1 && isSelected {
                Button("Download Selected (\(selectedDownloadableFiles.count))") {
                    downloadSelectedFiles()
                }
            }
            Divider()
            Button("Copy Path") {
                copyToPasteboard(file.path)
                showNotice("Copied path to clipboard.", isError: false)
            }
            Button("Rename…") {
                renameText = file.name
                renameTarget = file
            }
            Divider()
            Button("Delete…", role: .destructive) {
                if isSelected && selectedItems.count > 1 {
                    deleteTargets = selectedItems
                } else {
                    deleteTargets = [file]
                }
                showDeleteConfirmation = true
            }
        }
    }

    // MARK: - Sheets

    private var newFolderSheet: some View {
        let validationError = newFolderName.isEmpty ? nil : validateEntryName(newFolderName)
        return VStack(alignment: .leading, spacing: LS.l) {
            Label("New Folder", systemImage: "folder.badge.plus")
                .font(.title3.bold())
            Text("Create a folder inside \(normalizedCurrentPath)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            TextField("Folder name", text: $newFolderName)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if validateEntryName(newFolderName) == nil {
                        submitNewFolder()
                    }
                }
            if let validationError {
                Text(validationError)
                    .font(.caption)
                    .foregroundStyle(LinkTheme.danger)
            }
            HStack {
                Button("Cancel", role: .cancel) { showNewFolderSheet = false }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Create", action: submitNewFolder)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validateEntryName(newFolderName) != nil)
            }
        }
        .padding(LS.xl)
        .frame(width: 380)
    }

    private func renameSheet(for target: RemoteFileItem) -> some View {
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        let validationError = renameText.isEmpty ? nil : validateEntryName(renameText)
        return VStack(alignment: .leading, spacing: LS.l) {
            Label("Rename", systemImage: "pencil")
                .font(.title3.bold())
            Text("Enter a new name for \"\(target.name)\"")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            TextField("New name", text: $renameText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if validateEntryName(renameText) == nil && trimmed != target.name {
                        submitRename(target)
                    }
                }
            if let validationError {
                Text(validationError)
                    .font(.caption)
                    .foregroundStyle(LinkTheme.danger)
            }
            HStack {
                Button("Cancel", role: .cancel) { renameTarget = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Rename") { submitRename(target) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validateEntryName(renameText) != nil || trimmed == target.name)
            }
        }
        .padding(LS.xl)
        .frame(width: 380)
    }

    private var deleteDialogTitle: String {
        if deleteTargets.count == 1, let first = deleteTargets.first {
            return "Delete \"\(first.name)\" on Android?"
        }
        return "Delete \(deleteTargets.count) items on Android?"
    }

    private var deleteButtonTitle: String {
        deleteTargets.count == 1 ? "Delete" : "Delete \(deleteTargets.count) Items"
    }

    private var deleteDialogMessage: String {
        let hasFolder = deleteTargets.contains(where: \.isDirectory)
        return hasFolder
            ? "Selected files and folders (including their contents) will be permanently removed from your phone."
            : "Selected files will be permanently removed from your phone."
    }

    // MARK: - Navigation & Actions

    private func normalizePath(_ raw: String) -> String {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return "" }
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    private func breadcrumbSegments(for rawPath: String) -> [BreadcrumbSegment] {
        let path = normalizePath(rawPath)
        guard !path.isEmpty else { return [] }

        let rootAlias: (prefix: String, label: String)?
        if path == "/storage/emulated/0" || path.hasPrefix("/storage/emulated/0/") {
            rootAlias = ("/storage/emulated/0", "Storage")
        } else if path == "/sdcard" || path.hasPrefix("/sdcard/") {
            rootAlias = ("/sdcard", "Storage")
        } else {
            rootAlias = nil
        }

        if let alias = rootAlias {
            var segments = [BreadcrumbSegment(id: alias.prefix, label: alias.label, path: alias.prefix)]
            let remainder = String(path.dropFirst(alias.prefix.count))
            var cursor = alias.prefix
            for part in remainder.split(separator: "/") {
                cursor += "/\(part)"
                segments.append(BreadcrumbSegment(id: cursor, label: String(part), path: cursor))
            }
            return segments
        }

        var segments = [BreadcrumbSegment(id: "/", label: "/", path: "/")]
        var cursor = ""
        for part in path.split(separator: "/") {
            cursor += "/\(part)"
            segments.append(BreadcrumbSegment(id: cursor, label: String(part), path: cursor))
        }
        return segments
    }

    private func navigate(to rawTarget: String) {
        let target = normalizePath(rawTarget)
        guard !target.isEmpty else { return }
        let current = normalizePath(activePath.isEmpty ? conn.currentDirectoryPath : activePath)
        if !current.isEmpty && current != target {
            backStack.append(current)
            forwardStack.removeAll()
        }
        activePath = target
        selectedPaths.removeAll()
        requestDirectory(path: target)
    }

    private func goBack() {
        guard let previous = backStack.popLast() else { return }
        let current = normalizePath(activePath.isEmpty ? conn.currentDirectoryPath : activePath)
        if !current.isEmpty && current != previous {
            forwardStack.append(current)
        }
        activePath = previous
        selectedPaths.removeAll()
        requestDirectory(path: previous)
    }

    private func goForward() {
        guard let next = forwardStack.popLast() else { return }
        let current = normalizePath(activePath.isEmpty ? conn.currentDirectoryPath : activePath)
        if !current.isEmpty && current != next {
            backStack.append(current)
        }
        activePath = next
        selectedPaths.removeAll()
        requestDirectory(path: next)
    }

    private func openParent() {
        guard canGoUp else { return }
        let parent = normalizePath((normalizedCurrentPath as NSString).deletingLastPathComponent)
        if !parent.isEmpty && parent != normalizedCurrentPath {
            navigate(to: parent)
        }
    }

    private func refreshCurrentFolder() {
        let path = normalizedCurrentPath
        guard !path.isEmpty else { return }
        requestDirectory(path: path)
    }

    private func requestDirectory(path: String) {
        let normalized = normalizePath(path)
        if let cached = conn.directoryCache[normalized] {
            conn.currentDirectoryPath = normalized
            conn.remoteFiles = cached
            conn.remoteFilesError = nil
        }
        isLoadingFiles = true
        loadingTask?.cancel()
        loadingTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                isLoadingFiles = false
            }
        }
        conn.sendEnvelope(LinkEnvelope(
            type: "FILE_LIST_REQ",
            payload: [
                "path": path,
                "includeHidden": showHiddenFiles ? "true" : "false"
            ]
        ))
    }

    private func finishLoading() {
        loadingTask?.cancel()
        loadingTask = nil
        isLoadingFiles = false
    }

    private func toggleSelection(for path: String) {
        if selectedPaths.contains(path) {
            selectedPaths.remove(path)
        } else {
            selectedPaths.insert(path)
        }
    }

    private func downloadSelectedFiles() {
        let files = selectedDownloadableFiles
        guard !files.isEmpty else { return }
        let reveal = files.count == 1
        for file in files {
            conn.pullRemoteFileToMac(remotePath: file.path, fileName: file.name, revealInFinder: reveal)
        }
        showNotice("Started downloading \(files.count) \(files.count == 1 ? "file" : "files").", isError: false)
    }

    private func submitNewFolder() {
        let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validateEntryName(trimmed) == nil, !normalizedCurrentPath.isEmpty else { return }
        conn.sendEnvelope(LinkEnvelope(
            type: "FILE_MKDIR",
            payload: [
                "parentPath": normalizedCurrentPath,
                "name": trimmed
            ]
        ))
        showNewFolderSheet = false
        scheduleDelayedRefresh()
    }

    private func submitRename(_ target: RemoteFileItem) {
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validateEntryName(trimmed) == nil, trimmed != target.name else { return }
        conn.sendEnvelope(LinkEnvelope(
            type: "FILE_RENAME",
            payload: [
                "path": target.path,
                "newName": trimmed
            ]
        ))
        selectedPaths.remove(target.path)
        renameTarget = nil
        scheduleDelayedRefresh()
    }

    private func performDelete(_ targets: [RemoteFileItem]) {
        guard !targets.isEmpty else { return }
        for item in targets {
            conn.sendEnvelope(LinkEnvelope(
                type: "FILE_DELETE",
                payload: ["path": item.path]
            ))
            selectedPaths.remove(item.path)
        }
        deleteTargets = []
        scheduleDelayedRefresh()
    }

    private func scheduleDelayedRefresh() {
        let path = normalizedCurrentPath
        guard !path.isEmpty else { return }
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await MainActor.run {
                guard conn.isConnected, normalizedCurrentPath == path else { return }
                requestDirectory(path: path)
            }
        }
    }

    private func showNotice(_ message: String, isError: Bool) {
        noticeDismissTask?.cancel()
        let notice = InlineNotice(message: message, isError: isError)
        inlineNotice = notice
        noticeDismissTask = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if inlineNotice?.id == notice.id {
                    inlineNotice = nil
                }
            }
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            conn.sendFileToAndroid(fileURL: url, destinationFolder: conn.currentDirectoryPath)
        }
    }

    private func dropFiles(_ providers: [NSItemProvider]) {
        let destination = conn.currentDirectoryPath
        let group = DispatchGroup()
        let lock = NSLock()
        var resolvedURLs: [URL] = []

        for provider in providers {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let directURL = item as? URL {
                    url = directURL
                } else if let nsURL = item as? NSURL {
                    url = nsURL as URL
                } else {
                    url = nil
                }
                if let url {
                    lock.lock()
                    resolvedURLs.append(url)
                    lock.unlock()
                }
            }
        }

        group.notify(queue: .main) {
            var skippedFolders: [String] = []
            for url in resolvedURLs {
                var isDir: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                let resourceIsDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                if isDir.boolValue || resourceIsDir {
                    skippedFolders.append(url.lastPathComponent)
                    continue
                }
                guard exists else { continue }
                ConnectionManager.shared.sendFileToAndroid(fileURL: url, destinationFolder: destination)
            }
            if !skippedFolders.isEmpty {
                let names = skippedFolders.prefix(3).map { "\"\($0)\"" }.joined(separator: ", ")
                let suffix = skippedFolders.count > 3 ? " and \(skippedFolders.count - 3) more" : ""
                showNotice(
                    "Folders can't be sent directly (\(names)\(suffix)). Zip the folder or drop individual files.",
                    isError: true
                )
            }
        }
    }
}

// MARK: - Photos & Videos Browser

private enum MediaFilter: String, CaseIterable, Identifiable {
    case all = "ALL"
    case photos = "PHOTOS"
    case videos = "VIDEOS"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .photos: return "Photos"
        case .videos: return "Videos"
        }
    }
}

struct PhotosWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared

    @LocalState private var mediaFilter: MediaFilter = .all
    @LocalState private var searchText: String = ""
    @LocalState private var selectedPhotoIds: Set<String> = []
    @LocalState private var previewItem: RemotePhotoItem? = nil

    @LocalState private var isLoadingMore: Bool = false
    @LocalState private var loadMoreCountSnapshot: Int = 0
    @LocalState private var loadMoreTask: Task<Void, Never>? = nil
    @LocalState private var noMoreItemsHint: Bool = false

    private var uniqueRemotePhotos: [RemotePhotoItem] {
        var seen = Set<String>()
        return conn.remotePhotos.filter { seen.insert($0.id).inserted }
    }

    private var filteredMedia: [RemotePhotoItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return uniqueRemotePhotos.filter { item in
            switch mediaFilter {
            case .all: break
            case .photos: if item.isVideo { return false }
            case .videos: if !item.isVideo { return false }
            }
            if !query.isEmpty && !item.name.localizedCaseInsensitiveContains(query) {
                return false
            }
            return true
        }
    }

    private var selectedMediaItems: [RemotePhotoItem] {
        uniqueRemotePhotos.filter { selectedPhotoIds.contains($0.id) }
    }

    private var subtitleText: String {
        let total = max(conn.remotePhotosTotalCount, uniqueRemotePhotos.count)
        if filteredMedia.count != uniqueRemotePhotos.count {
            return "Showing \(filteredMedia.count) of \(uniqueRemotePhotos.count) loaded (\(total) total on phone)"
        }
        if total > uniqueRemotePhotos.count {
            return "Showing \(uniqueRemotePhotos.count) of \(total) items from your Android gallery"
        }
        return "\(uniqueRemotePhotos.count) items from your Android gallery"
    }

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(title: "Photos & Videos", subtitle: subtitleText) {
                Button("Refresh") {
                    noMoreItemsHint = false
                    requestPhotos(offset: 0)
                }
                .disabled(!conn.isConnected)
            }

            VStack(spacing: 0) {
                HStack(spacing: LS.m) {
                    Picker("Media type", selection: $mediaFilter) {
                        ForEach(MediaFilter.allCases) { filter in
                            Text(filter.label).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .font(.system(size: 11))
                        TextField("Search…", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                        if !searchText.isEmpty {
                            Button { searchText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Clear search")
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(width: 210, height: 28)
                    .background(LinkTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )

                    Spacer(minLength: LS.s)

                    if !selectedPhotoIds.isEmpty {
                        Text("\(selectedMediaItems.count) selected")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Button("Save Selected") {
                            saveSelectedMedia()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!conn.isConnected || selectedMediaItems.isEmpty)

                        Button("Clear") {
                            selectedPhotoIds.removeAll()
                        }
                        .controlSize(.small)
                    } else if !filteredMedia.isEmpty {
                        Button("Select All") {
                            selectedPhotoIds = Set(filteredMedia.map(\.id))
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(.horizontal, LS.xxl)
            .padding(.bottom, LS.m)

            if uniqueRemotePhotos.isEmpty {
                if let error = conn.remotePhotosError, !error.isEmpty {
                    EmptyStateView(
                        icon: "photo.badge.exclamationmark",
                        title: "Photos permission needed",
                        message: error,
                        actionTitle: conn.isConnected ? "Refresh" : nil,
                        action: conn.isConnected ? {
                            noMoreItemsHint = false
                            requestPhotos(offset: 0)
                        } : nil
                    )
                } else {
                    EmptyStateView(
                        icon: "photo.on.rectangle.angled",
                        title: "No photos loaded",
                        message: conn.isConnected
                            ? "Select Refresh to load recent photos and videos from your phone."
                            : "Connect your phone to browse its recent photos and videos."
                    )
                }
            } else if filteredMedia.isEmpty {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "No matching items",
                    message: "No items match your current filter or search term.",
                    actionTitle: "Reset Filters"
                ) {
                    mediaFilter = .all
                    searchText = ""
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 220), spacing: 3)], spacing: 3) {
                        ForEach(filteredMedia) { item in
                            PhotoGridTile(
                                item: item,
                                isSelected: selectedPhotoIds.contains(item.id),
                                selectionMode: !selectedPhotoIds.isEmpty,
                                isConnected: conn.isConnected,
                                onOpen: {
                                    let flags = NSEvent.modifierFlags
                                    if flags.contains(.command) || flags.contains(.shift) || !selectedPhotoIds.isEmpty {
                                        togglePhotoSelection(item.id)
                                    } else {
                                        previewItem = item
                                    }
                                },
                                onToggleSelect: { togglePhotoSelection(item.id) },
                                onSave: {
                                    conn.pullRemoteFileToMac(remotePath: item.path, fileName: item.name, revealInFinder: true)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, LS.l)
                    .padding(.top, LS.xs)

                    if conn.isConnected {
                        VStack(spacing: LS.xs) {
                            if isLoadingMore {
                                HStack(spacing: LS.s) {
                                    ProgressView().controlSize(.small)
                                    Text("Loading more photos…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else if conn.remotePhotosHasMore {
                                let remaining = max(0, conn.remotePhotosTotalCount - uniqueRemotePhotos.count)
                                Button(remaining > 0 ? "Load more (\(remaining) left)" : "Load more") {
                                    loadMorePhotos()
                                }
                                .onAppear {
                                    if !noMoreItemsHint {
                                        loadMorePhotos()
                                    }
                                }
                            } else if noMoreItemsHint || !uniqueRemotePhotos.isEmpty {
                                Text("All \(uniqueRemotePhotos.count) loaded items shown.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, LS.xl)
                    }
                }
            }

            FilesTransferDrawer()
        }
        .background(LinkTheme.canvas)
        .onAppear {
            if conn.isConnected && conn.remotePhotos.isEmpty {
                requestPhotos(offset: 0)
            }
        }
        .onChange(of: mediaFilter) { _ in
            loadMoreTask?.cancel()
            loadMoreTask = nil
            isLoadingMore = false
            selectedPhotoIds.removeAll()
            noMoreItemsHint = false
            if conn.isConnected {
                requestPhotos(offset: 0)
            }
        }
        .onChange(of: conn.remotePhotos) { updated in
            let validIds = Set(updated.map(\.id))
            selectedPhotoIds = selectedPhotoIds.intersection(validIds)
            if isLoadingMore && updated.count > loadMoreCountSnapshot {
                loadMoreTask?.cancel()
                loadMoreTask = nil
                isLoadingMore = false
                noMoreItemsHint = false
            }
        }
        .onDisappear {
            loadMoreTask?.cancel()
        }
        .sheet(item: $previewItem) { item in
            PhotoPreviewSheet(
                item: item,
                onDownload: {
                    conn.pullRemoteFileToMac(remotePath: item.path, fileName: item.name, revealInFinder: true)
                },
                onCopyPath: {
                    copyToPasteboard(item.path)
                }
            )
        }
    }

    private func togglePhotoSelection(_ id: String) {
        if selectedPhotoIds.contains(id) {
            selectedPhotoIds.remove(id)
        } else {
            selectedPhotoIds.insert(id)
        }
    }

    private func saveSelectedMedia() {
        let items = selectedMediaItems
        guard !items.isEmpty else { return }
        let reveal = items.count == 1
        for item in items {
            conn.pullRemoteFileToMac(remotePath: item.path, fileName: item.name, revealInFinder: reveal)
        }
    }

    private func requestPhotos(offset: Int) {
        conn.sendEnvelope(LinkEnvelope(
            type: "PHOTOS_LIST_REQ",
            payload: [
                "offset": "\(offset)",
                "limit": "60",
                "mediaFilter": mediaFilter.rawValue
            ]
        ))
    }

    private func loadMorePhotos() {
        guard !isLoadingMore else { return }
        isLoadingMore = true
        noMoreItemsHint = false
        loadMoreCountSnapshot = conn.remotePhotos.count
        requestPhotos(offset: conn.remotePhotos.count)

        loadMoreTask?.cancel()
        loadMoreTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if isLoadingMore {
                    isLoadingMore = false
                    if conn.remotePhotos.count <= loadMoreCountSnapshot {
                        noMoreItemsHint = true
                    }
                }
            }
        }
    }
}

// MARK: - Cached Thumbnail & Preview Sheet

private struct PhotoGridTile: View {
    let item: RemotePhotoItem
    let isSelected: Bool
    let selectionMode: Bool
    let isConnected: Bool
    let onOpen: () -> Void
    let onToggleSelect: () -> Void
    let onSave: () -> Void

    @LocalState private var isHovering = false

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .background(LinkTheme.surfaceAlt)
            .overlay(
                CachedPhotoThumbnailView(photo: item)
            )
            .clipped()
            .overlay(
                ZStack {
                    if isHovering || isSelected {
                        LinearGradient(
                            colors: [Color.black.opacity(0.32), Color.clear, Color.black.opacity(0.42)],
                            startPoint: .top, endPoint: .bottom
                        )
                        .allowsHitTesting(false)
                    }

                    // Top-left selection badge (hidden until hover or selection mode)
                    if isHovering || isSelected || selectionMode {
                        VStack {
                            HStack {
                                Button(action: onToggleSelect) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundStyle(isSelected ? LinkTheme.accent : Color.white)
                                        .background(
                                            Circle()
                                                .fill(isSelected ? Color.white : Color.black.opacity(0.35))
                                                .padding(2)
                                        )
                                }
                                .buttonStyle(.plain)
                                .padding(6)
                                .accessibilityLabel(isSelected ? "Deselect \(item.name)" : "Select \(item.name)")
                                Spacer()
                            }
                            Spacer()
                        }
                    }

                    // Bottom bar: compact Save button on hover + Video badge
                    VStack {
                        Spacer()
                        HStack(alignment: .bottom) {
                            if isHovering && isConnected {
                                Button(action: onSave) {
                                    Image(systemName: "arrow.down.to.line")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 26, height: 26)
                                        .background(Circle().fill(Color.black.opacity(0.6)))
                                }
                                .buttonStyle(.plain)
                                .help("Save \(item.name)")
                            }
                            Spacer()
                            if item.isVideo {
                                HStack(spacing: 3) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 8, weight: .bold))
                                    Text("VIDEO")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.black.opacity(0.6)))
                            }
                        }
                        .padding(6)
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        isSelected ? LinkTheme.accent : Color.clear,
                        lineWidth: isSelected ? 2.5 : 0
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .onTapGesture(perform: onOpen)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovering = hovering
                }
            }
            .help("\(item.name) · \(formatEpochMillis(item.dateTaken))\(item.sizeBytes > 0 ? " · \(formatByteCount(item.sizeBytes))" : "")")
    }
}

private struct CachedPhotoThumbnailView: View {
    let photo: RemotePhotoItem
    var contentMode: ContentMode = .fill

    @LocalState private var decodedImage: NSImage? = nil
    @LocalState private var decodedKey: String = ""

    private var cacheKey: String {
        "\(ConnectionManager.shared.activeSessionId?.uuidString ?? "none"):\(photo.id)"
    }

    private var displayedImage: NSImage? {
        if let cached = photoThumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }
        return decodedKey == cacheKey ? decodedImage : nil
    }

    var body: some View {
        Group {
            if let image = displayedImage {
                if contentMode == .fill {
                    Color.clear
                        .overlay(
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        )
                        .clipped()
                } else {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                }
            } else {
                Image(systemName: photo.isVideo ? "video" : "photo")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: cacheKey) {
            guard photoThumbnailCache.object(forKey: cacheKey as NSString) == nil,
                  let encoded = photo.thumbnailBase64,
                  !encoded.isEmpty else {
                return
            }
            let key = cacheKey
            let decoded: NSImage? = await Task.detached(priority: .utility) {
                guard let data = Data(base64Encoded: encoded),
                      let image = NSImage(data: data) else {
                    return nil
                }
                photoThumbnailCache.setObject(image, forKey: key as NSString)
                return image
            }.value
            guard !Task.isCancelled else { return }
            if let decoded {
                decodedKey = key
                decodedImage = decoded
            }
        }
    }
}

private struct PhotoPreviewSheet: View {
    let item: RemotePhotoItem
    let onDownload: () -> Void
    let onCopyPath: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var localURL: URL? {
        localDownloadedFileURL(for: item.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LS.l) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.title3.bold())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: LS.s) {
                        Text(item.isVideo ? "Video" : "Photo")
                        Text("·")
                        Text(formatEpochMillis(item.dateTaken))
                        if item.sizeBytes > 0 {
                            Text("·")
                            Text(formatByteCount(item.sizeBytes))
                                .monospacedDigit()
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            ZStack {
                RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                    .fill(LinkTheme.surfaceAlt)
                CachedPhotoThumbnailView(photo: item, contentMode: .fit)
                    .padding(LS.s)
                if item.isVideo {
                    VStack {
                        Spacer()
                        Label("Video thumbnail preview — download original to play", systemImage: "play.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, LS.m)
                            .padding(.vertical, LS.xs)
                            .background(Color.black.opacity(0.65))
                            .clipShape(Capsule())
                            .padding(LS.m)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 280, maxHeight: 420)

            HStack(spacing: LS.s) {
                Text(item.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .textSelection(.enabled)
                Button {
                    onCopyPath()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy Android path")
                Spacer()
                if let localURL {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([localURL])
                    }
                }
                Button("Download Original") {
                    onDownload()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(LS.xl)
        .frame(minWidth: 540, idealWidth: 640, minHeight: 420, idealHeight: 540)
    }
}
