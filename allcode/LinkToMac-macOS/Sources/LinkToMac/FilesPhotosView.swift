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

    private let bookmarks = [
        ("Downloads", "/sdcard/Download"),
        ("Camera", "/sdcard/DCIM/Camera"),
        ("Pictures", "/sdcard/Pictures"),
        ("Movies", "/sdcard/Movies"),
        ("Documents", "/sdcard/Documents"),
        ("Storage", "/sdcard"),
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
                VStack(alignment: .leading, spacing: LS.s) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: LS.s) {
                            ForEach(bookmarks, id: \.1) { name, path in
                                bookmarkButton(name: name, path: path)
                            }
                        }
                    }

                    HStack(spacing: LS.xs) {
                        Button(action: goBack) {
                            Image(systemName: "chevron.left")
                        }
                        .disabled(backStack.isEmpty)
                        .help("Back")
                        .accessibilityLabel("Back")

                        Button(action: goForward) {
                            Image(systemName: "chevron.right")
                        }
                        .disabled(forwardStack.isEmpty)
                        .help("Forward")
                        .accessibilityLabel("Forward")

                        Button(action: openParent) {
                            Image(systemName: "arrow.up")
                        }
                        .disabled(!canGoUp)
                        .help("Parent folder")
                        .accessibilityLabel("Parent folder")

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 2) {
                                ForEach(Array(breadcrumbs.enumerated()), id: \.element.id) { index, segment in
                                    if index > 0 {
                                        Image(systemName: "chevron.right")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    let isLast = index == breadcrumbs.count - 1
                                    Button {
                                        if !isLast {
                                            navigate(to: segment.path)
                                        }
                                    } label: {
                                        Text(segment.label)
                                            .font(.callout.weight(isLast ? .semibold : .regular))
                                            .foregroundStyle(isLast ? .primary : .secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                    }
                                    .buttonStyle(.plain)
                                    .background(isLast ? LinkTheme.surfaceAlt : Color.clear)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .help(segment.path)
                                }
                            }
                        }
                        .padding(.horizontal, LS.xs)
                        .padding(.vertical, 2)
                        .background(LinkTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                                .strokeBorder(LinkTheme.hairline.opacity(0.6), lineWidth: 1)
                        )

                        Button {
                            copyToPasteboard(normalizedCurrentPath)
                            showNotice("Copied path to clipboard.", isError: false)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy folder path")
                        .accessibilityLabel("Copy folder path")
                    }

                    HStack(spacing: LS.s) {
                        HStack(spacing: LS.xs) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.secondary)
                                .font(.caption)
                            TextField("Search folder…", text: $searchText)
                                .textFieldStyle(.plain)
                                .font(.callout)
                            if !searchText.isEmpty {
                                Button { searchText = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Clear search")
                            }
                        }
                        .padding(.horizontal, LS.s)
                        .padding(.vertical, 4)
                        .background(LinkTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                                .strokeBorder(LinkTheme.hairline.opacity(0.6), lineWidth: 1)
                        )
                        .frame(minWidth: 150, maxWidth: 250)

                        Picker("Sort", selection: $sortField) {
                            ForEach(FileSortField.allCases) { field in
                                Text(field.rawValue).tag(field)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 96)

                        Button {
                            sortAscending.toggle()
                        } label: {
                            Image(systemName: sortAscending ? "arrow.up" : "arrow.down")
                        }
                        .controlSize(.small)
                        .help(sortAscending ? "Ascending order" : "Descending order")
                        .accessibilityLabel(sortAscending ? "Sort ascending" : "Sort descending")

                        Toggle("Hidden", isOn: $showHiddenFiles)
                            .toggleStyle(.checkbox)
                            .font(.callout)
                            .help("Show dotfiles and hidden items")

                        Spacer(minLength: LS.s)

                        if !selectedPaths.isEmpty {
                            Button("Download Selected (\(selectedDownloadableFiles.count))") {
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

                            Button("Clear") {
                                selectedPaths.removeAll()
                            }
                            .controlSize(.small)
                        } else if !filteredFiles.isEmpty {
                            Text("\(filteredFiles.count) items")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Button("Select All") {
                                selectedPaths = Set(filteredFiles.map(\.path))
                            }
                            .controlSize(.small)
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

            Divider()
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
                    Divider()
                }
                fileColumnHeaders
                Divider()
                List(filteredFiles) { file in
                    fileRow(file)
                        .listRowInsets(EdgeInsets(top: 1, leading: LS.m, bottom: 1, trailing: LS.m))
                }
                .listStyle(.plain)
                Divider()
                HStack(spacing: LS.m) {
                    Text("\(filteredFiles.count) items\(selectedPaths.isEmpty ? "" : " · \(selectedPaths.count) selected")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    if !conn.isStorageAccessRestricted {
                        Label("Full storage access", systemImage: "checkmark.circle")
                            .font(.caption2)
                            .foregroundStyle(LinkTheme.success)
                    }
                }
                .padding(.horizontal, LS.xxl)
                .padding(.vertical, 6)
                .background(LinkTheme.surfaceAlt)
            }
        }
    }

    private var fileColumnHeaders: some View {
        HStack(spacing: LS.m) {
            Spacer().frame(width: 18)
            Spacer().frame(width: 20)
            columnSortButton("Name", field: .name)
                .frame(maxWidth: .infinity, alignment: .leading)
            columnSortButton("Size", field: .size)
                .frame(width: 82, alignment: .trailing)
            columnSortButton("Modified", field: .date)
                .frame(width: 138, alignment: .trailing)
            Text("Action")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .trailing)
        }
        .padding(.horizontal, LS.m + LS.xs)
        .padding(.vertical, 6)
        .background(LinkTheme.surfaceAlt)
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

    @ViewBuilder
    private func bookmarkButton(name: String, path: String) -> some View {
        let isActive = normalizedCurrentPath == normalizePath(path)
        if isActive {
            Button(name) { navigate(to: path) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else {
            Button(name) { navigate(to: path) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private func fileRow(_ file: RemoteFileItem) -> some View {
        let isSelected = selectedPaths.contains(file.path)
        HStack(spacing: LS.m) {
            Button {
                toggleSelection(for: file.path)
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isSelected ? "Deselect \(file.name)" : "Select \(file.name)")

            Image(systemName: fileSymbolName(for: file))
                .foregroundStyle(fileSymbolColor(for: file))
                .frame(width: 20)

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
                    .foregroundStyle(LinkTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Text(file.isDirectory ? "—" : formatByteCount(file.sizeBytes))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 82, alignment: .trailing)

            Text(formatEpochMillis(file.lastModified))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 138, alignment: .trailing)

            Group {
                if file.isDirectory {
                    Button("Open") { navigate(to: file.path) }
                } else {
                    Button("Download") {
                        conn.pullRemoteFileToMac(remotePath: file.path, fileName: file.name, revealInFinder: true)
                    }
                }
            }
            .controlSize(.small)
            .frame(width: 78, alignment: .trailing)
        }
        .padding(.horizontal, LS.xs)
        .padding(.vertical, 5)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: LR.row, style: .continuous))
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

            VStack(spacing: LS.s) {
                HStack(spacing: LS.m) {
                    Picker("Media type", selection: $mediaFilter) {
                        ForEach(MediaFilter.allCases) { filter in
                            Text(filter.label).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)

                    HStack(spacing: LS.xs) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                        TextField("Search photos & videos…", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.callout)
                        if !searchText.isEmpty {
                            Button { searchText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Clear search")
                        }
                    }
                    .padding(.horizontal, LS.s)
                    .padding(.vertical, 4)
                    .background(LinkTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                            .strokeBorder(LinkTheme.hairline.opacity(0.6), lineWidth: 1)
                    )
                    .frame(minWidth: 160, maxWidth: 260)

                    Spacer(minLength: LS.s)

                    if !selectedPhotoIds.isEmpty {
                        Button("Save Selected (\(selectedMediaItems.count))") {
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

            Divider()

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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 165, maximum: 220), spacing: LS.m)], spacing: LS.m) {
                        ForEach(filteredMedia) { item in
                            photoCard(item)
                        }
                    }
                    .padding(.horizontal, LS.xxl)
                    .padding(.top, LS.l)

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
                                    loadMorePhotos()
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

    @ViewBuilder
    private func photoCard(_ item: RemotePhotoItem) -> some View {
        let isSelected = selectedPhotoIds.contains(item.id)
        VStack(alignment: .leading, spacing: LS.s) {
            ZStack(alignment: .topLeading) {
                Button {
                    previewItem = item
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        CachedPhotoThumbnailView(photo: item)
                            .frame(height: 150)
                            .frame(maxWidth: .infinity)
                            .background(LinkTheme.surfaceAlt)
                            .clipShape(RoundedRectangle(cornerRadius: LR.row, style: .continuous))
                        if item.isVideo {
                            Label("Video", systemImage: "play.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.65))
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .padding(6)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help("Preview \(item.name)")

                Button {
                    togglePhotoSelection(item.id)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                        .background(
                            Circle()
                                .fill(isSelected ? Color.white : Color.black.opacity(0.45))
                                .padding(2)
                        )
                }
                .buttonStyle(.plain)
                .padding(6)
                .accessibilityLabel(isSelected ? "Deselect \(item.name)" : "Select \(item.name)")
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: LS.xs) {
                    Text(formatEpochMillis(item.dateTaken))
                        .lineLimit(1)
                    if item.sizeBytes > 0 {
                        Text("·")
                        Text(formatByteCount(item.sizeBytes))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                previewItem = item
            }

            HStack {
                Text(item.isVideo ? "Video" : "Photo")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save") {
                    conn.pullRemoteFileToMac(remotePath: item.path, fileName: item.name, revealInFinder: true)
                }
                .controlSize(.small)
                .disabled(!conn.isConnected)
            }
        }
        .padding(LS.m)
        .background(LinkTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: LR.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : LinkTheme.hairline, lineWidth: isSelected ? 2 : 1)
        )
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

private struct CachedPhotoThumbnailView: View {
    let photo: RemotePhotoItem
    var contentMode: ContentMode = .fill

    @LocalState private var decodedImage: NSImage? = nil
    @LocalState private var decodedKey: String = ""

    private var cacheKey: String {
        photo.id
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
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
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
