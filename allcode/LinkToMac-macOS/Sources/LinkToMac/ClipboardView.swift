import SwiftUI
import AppKit

struct ClipboardWorkspaceView: View {
    @ObservedObject private var clip = ClipboardSyncManager.shared
    @ObservedObject private var conn = ConnectionManager.shared
    @LocalState private var handoffURL = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LS.l) {
                SectionHeader(title: "Clipboard", subtitle: "Copy on one device and paste on the other") {
                    Toggle("Sync clipboard", isOn: $clip.isSyncEnabled)
                        .toggleStyle(.switch)
                }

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
                        if !handoffURL.trimmingCharacters(in: .whitespaces).isEmpty && validatedURL == nil {
                            Text("Enter a complete link beginning with http:// or https://")
                                .font(.caption)
                                .foregroundStyle(LinkTheme.warning)
                        }
                    }
                }

                MacCard {
                    Toggle("Ignore password managers", isOn: $clip.ignoreConcealedPasswords)
                    Text("Concealed items from supported password managers are never synchronized.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("Recent items").font(.title3.bold())
                    Spacer()
                    Text("\(clip.history.count) items").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, LS.s)

                if !clip.isSyncEnabled {
                    EmptyStateView(
                        icon: "doc.on.clipboard",
                        title: "Clipboard sync is off",
                        message: "Turn on Sync clipboard to exchange text and links with your phone.",
                        actionTitle: "Turn on sync",
                        action: { clip.isSyncEnabled = true }
                    )
                    .frame(minHeight: 260)
                } else if clip.history.isEmpty {
                    EmptyStateView(
                        icon: "doc.on.clipboard",
                        title: "Nothing copied yet",
                        message: "Copy text or a link on your Mac or Android and it will appear here."
                    )
                    .frame(minHeight: 260)
                } else {
                    LazyVStack(spacing: LS.m) {
                        ForEach(clip.history) { item in
                            clipboardRow(item)
                        }
                    }
                }
            }
            .padding(.horizontal, LS.xxl)
            .padding(.bottom, LS.xxl)
            .frame(maxWidth: 1000)
        }
        .background(LinkTheme.canvas)
    }

    private var validatedURL: URL? {
        guard let url = URL(string: handoffURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    private func sendHandoff() {
        guard let validatedURL, conn.isConnected else { return }
        clip.handoffURLToAndroid(validatedURL.absoluteString)
        handoffURL = ""
    }

    private func clipboardRow(_ item: ClipboardHistoryItem) -> some View {
        MacCard {
            HStack(alignment: .top, spacing: LS.m) {
                Image(systemName: item.isUrl ? "link" : "doc.on.clipboard")
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: LS.s) {
                    Text(item.content)
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(item.source) · \(item.timestamp.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack {
                    Button("Copy") { clip.copyItemToMac(item) }
                    if item.isUrl, let url = URL(string: item.content) {
                        Button("Open on Mac") { NSWorkspace.shared.open(url) }
                        Button("Open on phone") { clip.handoffURLToAndroid(item.content) }
                            .disabled(!conn.isConnected)
                    }
                }
                .controlSize(.small)
            }
        }
    }
}
