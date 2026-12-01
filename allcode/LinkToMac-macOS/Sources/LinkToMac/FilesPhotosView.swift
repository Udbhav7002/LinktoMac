import SwiftUI
import UniformTypeIdentifiers

struct FilesWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @LocalState private var isDropTargeted = false

    private let bookmarks = [
        ("Downloads", "/sdcard/Download"),
        ("Camera", "/sdcard/DCIM/Camera"),
        ("Pictures", "/sdcard/Pictures"),
        ("Movies", "/sdcard/Movies"),
        ("Documents", "/sdcard/Documents"),
        ("Storage", "/sdcard"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(title: "Files", subtitle: "Browse Android storage and transfer files in either direction") {
                Button("Send files", action: pickFiles)
                    .buttonStyle(.borderedProminent)
                    .disabled(!conn.isConnected)
                Button(action: { conn.requestDirectoryListing(path: conn.currentDirectoryPath) }) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(!conn.isConnected)
                .accessibilityLabel("Refresh folder")
            }

            VStack(alignment: .leading, spacing: LS.m) {
                if conn.isConnected {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(bookmarks, id: \.1) { name, path in
                                Button(name) { conn.requestDirectoryListing(path: path) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }
                    HStack {
                        Button(action: openParent) {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel("Parent folder")
                        Text(conn.currentDirectoryPath)
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .textSelection(.enabled)
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, LS.xxl)
            .padding(.bottom, LS.m)

            Divider()
            if !conn.isConnected {
                EmptyStateView(icon: "iphone.and.arrow.forward", title: "Connect your phone", message: "Your Android files will be available here after pairing.")
            } else if conn.remoteFiles.isEmpty {
                EmptyStateView(icon: "folder", title: "No items in this folder", message: "Choose another folder or send files from your Mac.")
            } else {
                List(conn.remoteFiles) { file in
                    HStack(spacing: LS.m) {
                        Image(systemName: file.isDirectory ? "folder" : "doc")
                            .foregroundStyle(file.isDirectory ? Color.accentColor : Color.secondary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name).lineLimit(1)
                            if !file.isDirectory {
                                Text(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if file.isDirectory {
                            Button("Open") { conn.requestDirectoryListing(path: file.path) }
                        } else {
                            Button("Download") {
                                conn.pullRemoteFileToMac(remotePath: file.path, fileName: file.name, revealInFinder: true)
                            }
                        }
                    }
                    .padding(.vertical, LS.xs)
                    .contextMenu {
                        if file.isDirectory {
                            Button("Open") { conn.requestDirectoryListing(path: file.path) }
                        } else {
                            Button("Download") {
                                conn.pullRemoteFileToMac(remotePath: file.path, fileName: file.name, revealInFinder: true)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }

            if !conn.transfers.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: LS.s) {
                    Text("Transfers").font(.headline)
                    ScrollView {
                        LazyVStack(spacing: LS.s) {
                            ForEach(conn.transfers) { item in
                                HStack(spacing: LS.m) {
                                    Image(systemName: item.direction.contains("Sending") ? "arrow.up.circle" : "arrow.down.circle")
                                    VStack(alignment: .leading, spacing: LS.xs) {
                                        Text(item.fileName).lineLimit(1).truncationMode(.middle)
                                        ProgressView(value: item.progress)
                                    }
                                    Text(item.isFailed ? "Failed" : (item.isCompleted ? "Complete" : "\(Int(item.progress * 100))%"))
                                        .font(.caption)
                                        .foregroundStyle(item.isFailed ? LinkTheme.danger : Color.secondary)
                                }
                            }
                        }
                    }
                }
                .padding(LS.l)
                .frame(maxHeight: 210)
                .background(LinkTheme.surface)
            }
        }
        .background(LinkTheme.canvas)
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
                    .overlay(Label("Drop to send files", systemImage: "arrow.down.doc"))
                    .padding(LS.xxl)
            }
        }
    }

    private func openParent() {
        let parent = (conn.currentDirectoryPath as NSString).deletingLastPathComponent
        if !parent.isEmpty { conn.requestDirectoryListing(path: parent) }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { conn.sendFileToAndroid(fileURL: $0, destinationFolder: conn.currentDirectoryPath) }
    }

    private func dropFiles(_ providers: [NSItemProvider]) {
        providers.forEach { provider in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    ConnectionManager.shared.sendFileToAndroid(fileURL: url, destinationFolder: ConnectionManager.shared.currentDirectoryPath)
                }
            }
        }
    }
}

struct PhotosWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(title: "Photos", subtitle: "\(conn.remotePhotos.count) recent items from your Android gallery") {
                Button("Refresh") { conn.requestPhotosList() }
                    .disabled(!conn.isConnected)
            }
            if conn.remotePhotos.isEmpty {
                EmptyStateView(
                    icon: "photo.on.rectangle.angled",
                    title: "No photos loaded",
                    message: conn.isConnected ? "Select Refresh to load recent photos from your phone." : "Connect your phone to browse its recent photos."
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: LS.l)], spacing: LS.l) {
                        ForEach(conn.remotePhotos) { photo in
                            VStack(alignment: .leading, spacing: LS.s) {
                                photoImage(photo)
                                    .frame(height: 150)
                                    .frame(maxWidth: .infinity)
                                    .background(LinkTheme.surfaceAlt)
                                    .clipShape(RoundedRectangle(cornerRadius: LR.row))
                                Text(photo.name).font(.caption).lineLimit(1)
                                HStack {
                                    Text(photo.isVideo ? "Video" : "Photo")
                                        .font(.caption2).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Save") {
                                        conn.pullRemoteFileToMac(remotePath: photo.path, fileName: photo.name, revealInFinder: true)
                                    }
                                    .controlSize(.small)
                                }
                            }
                            .padding(LS.m)
                            .background(LinkTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: LR.card))
                            .overlay(RoundedRectangle(cornerRadius: LR.card).strokeBorder(LinkTheme.hairline))
                        }
                    }
                    .padding(.horizontal, LS.xxl)
                    .padding(.bottom, LS.xxl)
                }
            }
        }
        .background(LinkTheme.canvas)
    }

    @ViewBuilder
    private func photoImage(_ photo: RemotePhotoItem) -> some View {
        if let encoded = photo.thumbnailBase64,
           let data = Data(base64Encoded: encoded),
           let image = NSImage(data: data) {
            Image(nsImage: image).resizable().scaledToFill().clipped()
        } else {
            Image(systemName: photo.isVideo ? "video" : "photo")
                .font(.largeTitle).foregroundStyle(.secondary)
        }
    }
}
