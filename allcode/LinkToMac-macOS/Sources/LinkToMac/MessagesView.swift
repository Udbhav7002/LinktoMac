import SwiftUI
import WebKit

private enum MessagesMode: String, CaseIterable, Identifiable {
    case sms = "SMS"
    case googleMessages = "Google Messages"
    case whatsApp = "WhatsApp"

    var id: String { rawValue }

    var webURL: URL? {
        switch self {
        case .sms: return nil
        case .googleMessages: return URL(string: "https://messages.google.com/web")
        case .whatsApp: return URL(string: "https://web.whatsapp.com")
        }
    }
}

struct MessagesWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var nav = DashboardNavigation.shared
    @LocalState private var mode: MessagesMode = .sms
    @LocalState private var selectedThreadId: String?
    @LocalState private var draft = ""
    @LocalState private var recipient = ""
    @LocalState private var suppressedRecipient: String?
    @LocalState private var composerAddress: String?
    @LocalState private var searchQuery = ""
    @LocalState private var pendingFailedDraft: ConnectionManager.FailedSms?
    @LocalState private var webReloadToken = 0
    @LocalState private var isWebLoading = false
    @LocalState private var webLoadError: String?

    private static let bottomAnchorId = "messages-bottom-anchor"

    var body: some View {
        VStack(spacing: 0) {
            modeBar
            Group {
                if let url = mode.webURL {
                    providerWebPane(title: mode.rawValue, url: url)
                } else {
                    HSplitView {
                        threadList
                            .frame(minWidth: 240, idealWidth: 280, maxWidth: 330)
                        conversation
                            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LinkTheme.canvas)
        .onChange(of: conn.activeSessionId) { _ in
            selectedThreadId = nil
            composerAddress = ""
            pendingFailedDraft = nil
        }
        .onChange(of: conn.lastFailedSms) { failed in
            guard let failed else { return }
            let activeAddress = currentThread?.address ?? composerAddress
            let matchesActive = (failed.address == activeAddress || failed.address == selectedThreadId)
            if matchesActive && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft = failed.body
                if pendingFailedDraft?.address == failed.address {
                    pendingFailedDraft = nil
                }
            } else {
                pendingFailedDraft = failed
            }
            conn.lastFailedSms = nil
        }
        .onChange(of: mode) { _ in
            webLoadError = nil
        }
        .onAppear {
            consumePendingRecipient()
            if let failed = conn.lastFailedSms {
                pendingFailedDraft = failed
                conn.lastFailedSms = nil
            }
        }
        .onChange(of: nav.pendingMessageRecipient) { _ in
            consumePendingRecipient()
        }
    }

    private func consumePendingRecipient() {
        guard let address = nav.pendingMessageRecipient?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.isEmpty else { return }
        nav.pendingMessageRecipient = nil
        mode = .sms
        let digits = address.filter(\.isNumber)
        let suffix = digits.count > 10 ? String(digits.suffix(10)) : digits
        if let existing = conn.smsThreads.first(where: { thread in
            if thread.address == address { return true }
            guard suffix.count >= 7 else { return false }
            let threadDigits = thread.address.filter(\.isNumber)
            let threadSuffix = threadDigits.count > 10 ? String(threadDigits.suffix(10)) : threadDigits
            return threadSuffix == suffix
        }) {
            selectedThreadId = existing.id
            composerAddress = nil
        } else {
            selectedThreadId = nil
            composerAddress = address
        }
        recipient = ""
        suppressedRecipient = nil
    }

    private var modeBar: some View {
        HStack {
            Picker("Messages source", selection: $mode) {
                ForEach(MessagesMode.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)
            Spacer()
        }
        .padding(.horizontal, LS.l)
        .padding(.vertical, LS.s)
        .background(LinkTheme.surface)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func providerWebPane(title: String, url: URL) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: LS.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text("Provider web view — uses its own login and internet connection, separate from LinkToMac local SMS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer()
                if isWebLoading {
                    ProgressView()
                        .controlSize(.small)
                }
                Button {
                    webLoadError = nil
                    webReloadToken += 1
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, LS.l)
            .padding(.vertical, LS.s)
            .background(LinkTheme.surfaceAlt)
            .overlay(alignment: .bottom) { Divider() }

            if let webLoadError {
                HStack(spacing: LS.s) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(LinkTheme.warning)
                    Text(webLoadError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("Retry") {
                        self.webLoadError = nil
                        webReloadToken += 1
                    }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.medium))
                }
                .padding(.horizontal, LS.l)
                .padding(.vertical, LS.s)
                .background(LinkTheme.surface)
                .overlay(alignment: .bottom) { Divider() }
            }

            ProviderWebView(
                url: url,
                reloadToken: webReloadToken,
                isLoading: $isWebLoading,
                loadError: $webLoadError
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sortedThreads: [SmsThreadItem] {
        conn.smsThreads.sorted { effectiveTimestamp(for: $0) > effectiveTimestamp(for: $1) }
    }

    private var filteredThreads: [SmsThreadItem] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sortedThreads }
        return sortedThreads.filter { thread in
            thread.contactName.localizedCaseInsensitiveContains(query) ||
            thread.address.localizedCaseInsensitiveContains(query) ||
            thread.lastMessage.localizedCaseInsensitiveContains(query)
        }
    }

    private var contactSuggestions: [AndroidContactItem] {
        let trimmed = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != suppressedRecipient else { return [] }
        let queryDigits = trimmed.filter(\.isNumber)
        var seenNumbers = Set<String>()
        return conn.contacts.filter { contact in
            let phone = contact.phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phone.isEmpty, seenNumbers.insert(phone).inserted else { return false }
            if contact.name.localizedCaseInsensitiveContains(trimmed) ||
                phone.localizedCaseInsensitiveContains(trimmed) {
                return true
            }
            if !queryDigits.isEmpty {
                return phone.filter(\.isNumber).contains(queryDigits)
            }
            return false
        }
        .prefix(6)
        .map { $0 }
    }

    private func effectiveTimestamp(for thread: SmsThreadItem) -> Int64 {
        max(thread.timestamp, thread.messages.map(\.date).max() ?? 0)
    }

    private var threadList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Messages").font(.title2.bold())
                Spacer()
                Button(action: { conn.requestSmsAndContacts() }) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(!conn.isConnected)
                .accessibilityLabel("Refresh messages")
            }
            .padding(LS.l)

            VStack(spacing: LS.s) {
                HStack(spacing: LS.s) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search conversations", text: $searchQuery)
                        .textFieldStyle(.plain)
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, LS.s)
                .padding(.vertical, 6)
                .background(LinkTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                        .strokeBorder(LinkTheme.hairline.opacity(0.65), lineWidth: 1)
                )

                HStack(spacing: LS.s) {
                    TextField("Phone number or contact", text: $recipient)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(startConversation)
                    Button("New chat", action: startConversation)
                        .disabled(recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                let suggestions = contactSuggestions
                if !suggestions.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(suggestions) { contact in
                            Button {
                                recipient = contact.phoneNumber
                                suppressedRecipient = contact.phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
                            } label: {
                                HStack(spacing: LS.s) {
                                    AvatarView(name: contact.name, size: 22)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(contact.name)
                                            .font(.callout.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(contact.phoneNumber)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, LS.s)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if contact.id != suggestions.last?.id {
                                Divider()
                            }
                        }
                    }
                    .background(LinkTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: LR.control, style: .continuous)
                            .strokeBorder(LinkTheme.hairline.opacity(0.65), lineWidth: 1)
                    )
                }
            }
            .padding(.horizontal, LS.m)
            .padding(.bottom, LS.m)

            Divider()
            if sortedThreads.isEmpty {
                EmptyStateView(
                    icon: "message",
                    title: "No conversations",
                    message: conn.isConnected ? "Refresh to sync SMS threads from your phone, or start a new chat." : "Connect your phone to sync conversations."
                )
            } else if filteredThreads.isEmpty {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "No matching conversations",
                    message: "No threads match \"\(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines))\".",
                    actionTitle: "Clear search",
                    action: { searchQuery = "" }
                )
            } else {
                List(filteredThreads, selection: $selectedThreadId) { thread in
                    HStack(spacing: LS.m) {
                        AvatarView(name: thread.contactName)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(thread.contactName).font(.headline).lineLimit(1)
                                Spacer()
                                Text(effectiveTimestamp(for: thread).dateFromMilliseconds.relativeShort)
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(thread.lastMessage).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.vertical, LS.xs)
                    .tag(thread.id)
                    .contextMenu {
                        Button("Call on phone") { conn.dialPhoneNumber(thread.address) }
                            .disabled(!conn.isConnected)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            if let thread = currentThread {
                conversationHeader(thread.contactName, address: thread.address)
                messageList(thread.messages, threadKey: thread.id)
                composer(for: thread.address)
            } else if let address = composerAddress {
                let contactName = conn.contacts.first(where: { $0.phoneNumber == address })?.name ?? "New conversation"
                conversationHeader(contactName, address: address)
                Spacer()
                Text("Send the first message to start this conversation.")
                    .foregroundStyle(.secondary)
                Spacer()
                composer(for: address)
            } else {
                EmptyStateView(
                    icon: "message",
                    title: "Select a conversation",
                    message: "Choose a thread or enter a phone number to start a new message."
                )
            }
        }
    }

    private var currentThread: SmsThreadItem? {
        guard let selectedThreadId else { return nil }
        return conn.smsThreads.first { $0.id == selectedThreadId || $0.address == selectedThreadId }
    }

    private func conversationHeader(_ name: String, address: String) -> some View {
        HStack(spacing: LS.m) {
            AvatarView(name: name, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text(address).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Call on phone") { conn.dialPhoneNumber(address) }
                .buttonStyle(.bordered)
                .disabled(!conn.isConnected)
        }
        .padding(LS.l)
        .background(LinkTheme.surface)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func messageList(_ messages: [SmsMessageItem], threadKey: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: LS.s) {
                    ForEach(messages) { message in
                        MessageBubble(message: message)
                            .id(message.id)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchorId)
                }
                .padding(LS.l)
            }
            .onAppear {
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: threadKey) { _ in
                scrollToBottom(proxy, animated: !interfaceReduceMotion)
            }
            .onChange(of: messages.last?.id) { _ in
                scrollToBottom(proxy, animated: !interfaceReduceMotion)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(Self.bottomAnchorId, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(Self.bottomAnchorId, anchor: .bottom)
            }
        }
    }

    private func composer(for address: String) -> some View {
        VStack(spacing: LS.s) {
            if let failed = pendingFailedDraft, failed.address == address {
                HStack(spacing: LS.s) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(LinkTheme.danger)
                    Text("A previous message failed to send.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Restore failed draft") {
                        draft = failed.body
                        pendingFailedDraft = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer()
                    Button {
                        pendingFailedDraft = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Dismiss failed draft")
                }
                .padding(.horizontal, LS.s)
                .padding(.vertical, 6)
                .background(LinkTheme.danger.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: LR.control, style: .continuous))
            }

            HStack(spacing: LS.s) {
                TextField("Message", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .onSubmit { send(to: address) }
                Button("Send") { send(to: address) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!conn.isConnected || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(LS.l)
        .background(LinkTheme.surface)
        .overlay(alignment: .top) { Divider() }
    }

    private func startConversation() {
        let address = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return }
        if let existing = conn.smsThreads.first(where: { $0.address == address }) {
            selectedThreadId = existing.id
            composerAddress = nil
        } else {
            selectedThreadId = nil
            composerAddress = address
        }
        recipient = ""
        suppressedRecipient = nil
    }

    private func send(to address: String) {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, conn.isConnected else { return }
        conn.sendSms(address: address, body: body)
        selectedThreadId = conn.smsThreads.first(where: { $0.address == address })?.id ?? address
        composerAddress = nil
        draft = ""
    }
}

private struct MessageBubble: View {
    let message: SmsMessageItem

    var body: some View {
        HStack {
            if !message.isIncoming { Spacer(minLength: 40) }
            VStack(alignment: message.isIncoming ? .leading : .trailing, spacing: 3) {
                if let b64 = message.imageBase64, !b64.isEmpty,
                   let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                   let img = NSImage(data: data) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 240, maxHeight: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                if !message.body.isEmpty || message.imageBase64 == nil {
                    Text(message.body.isEmpty ? (message.isMms == true ? "MMS attachment" : "") : message.body)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(message.isIncoming ? LinkTheme.surfaceAlt : Color.accentColor)
                        .foregroundStyle(message.isIncoming ? Color.primary : Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .textSelection(.enabled)
                }
                Text(deliveryLabel)
                    .font(.caption2)
                    .foregroundStyle(message.deliveryState == "failed" ? LinkTheme.danger : Color.secondary)
            }
            if message.isIncoming { Spacer(minLength: 40) }
        }
    }

    private var deliveryLabel: String {
        if message.isIncoming { return message.date.dateFromMilliseconds.shortTime }
        switch message.deliveryState {
        case "pending": return "Sending…"
        case "sent": return "Sent"
        case "failed": return "Failed to send"
        default: return message.date.dateFromMilliseconds.shortTime
        }
    }
}

private struct ProviderWebView: NSViewRepresentable {
    let url: URL
    let reloadToken: Int
    @Binding var isLoading: Bool
    @Binding var loadError: String?

    private static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = Self.safariUserAgent
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        context.coordinator.currentURL = url
        context.coordinator.lastReloadToken = reloadToken
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.currentURL != url {
            context.coordinator.currentURL = url
            context.coordinator.lastReloadToken = reloadToken
            webView.load(URLRequest(url: url))
        } else if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            webView.reload()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: ProviderWebView
        var currentURL: URL?
        var lastReloadToken: Int = 0

        init(parent: ProviderWebView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = true
                self.parent.loadError = nil
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.loadError = nil
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleFailure(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleFailure(error)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let targetURL = navigationAction.request.url,
               let scheme = targetURL.scheme?.lowercased(),
               scheme == "https" || scheme == "http" {
                NSWorkspace.shared.open(targetURL)
            }
            return nil
        }

        private func handleFailure(_ error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.loadError = error.localizedDescription
            }
        }
    }
}

private extension Int64 {
    var dateFromMilliseconds: Date { Date(timeIntervalSince1970: Double(self) / 1000) }
}

private extension Date {
    var shortTime: String { formatted(date: .omitted, time: .shortened) }
    var relativeShort: String {
        if Calendar.current.isDateInToday(self) { return shortTime }
        return formatted(date: .abbreviated, time: .omitted)
    }
}
