import SwiftUI

struct MessagesWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @LocalState private var selectedThreadId: String?
    @LocalState private var draft = ""
    @LocalState private var recipient = ""
    @LocalState private var composerAddress: String?

    var body: some View {
        HSplitView {
            threadList
                .frame(minWidth: 240, idealWidth: 280, maxWidth: 330)
            conversation
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LinkTheme.canvas)
        .onChange(of: conn.lastFailedSms) { failed in
            guard let failed else { return }
            if failed.address == composerAddress || failed.address == selectedThreadId {
                draft = failed.body
            }
            conn.lastFailedSms = nil
        }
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

            HStack(spacing: LS.s) {
                TextField("Phone number", text: $recipient)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(startConversation)
                Button("New chat", action: startConversation)
                    .disabled(recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, LS.m)
            .padding(.bottom, LS.m)

            Divider()
            if conn.smsThreads.isEmpty {
                EmptyStateView(
                    icon: "message",
                    title: "No conversations",
                    message: conn.isConnected ? "Refresh to sync SMS threads from your phone, or start a new chat." : "Connect your phone to sync conversations."
                )
            } else {
                List(conn.smsThreads, selection: $selectedThreadId) { thread in
                    HStack(spacing: LS.m) {
                        AvatarView(name: thread.contactName)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(thread.contactName).font(.headline).lineLimit(1)
                                Spacer()
                                Text(thread.timestamp.dateFromMilliseconds.relativeShort)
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
                messageList(thread.messages)
                composer(for: thread.address)
            } else if let address = composerAddress {
                conversationHeader("New conversation", address: address)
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

    private func messageList(_ messages: [SmsMessageItem]) -> some View {
        ScrollView {
            LazyVStack(spacing: LS.s) {
                ForEach(messages) { message in
                    MessageBubble(message: message)
                }
            }
            .padding(LS.l)
        }
    }

    private func composer(for address: String) -> some View {
        HStack(spacing: LS.s) {
            TextField("Message", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .onSubmit { send(to: address) }
            Button("Send") { send(to: address) }
                .buttonStyle(.borderedProminent)
                .disabled(!conn.isConnected || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
    }

    private func send(to address: String) {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, conn.isConnected else { return }
        conn.sendSms(address: address, body: body)
        selectedThreadId = address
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
                Text(message.body)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(message.isIncoming ? LinkTheme.surfaceAlt : Color.accentColor)
                    .foregroundStyle(message.isIncoming ? Color.primary : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .textSelection(.enabled)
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
        case "failed": return "Failed to send"
        default: return message.date.dateFromMilliseconds.shortTime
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
