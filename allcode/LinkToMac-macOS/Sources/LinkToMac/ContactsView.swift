import SwiftUI
import AppKit

struct ContactsWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @LocalState private var searchText = ""
    @LocalState private var showDialer = false
    @LocalState private var copiedContactId: String? = nil
    @LocalState private var copyResetTask: Task<Void, Never>? = nil

    private var filteredContacts: [AndroidContactItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return conn.contacts }
        let queryDigits = query.filter(\.isNumber)
        return conn.contacts.filter { contact in
            if contact.name.localizedCaseInsensitiveContains(query) { return true }
            if contact.phoneNumber.localizedCaseInsensitiveContains(query) { return true }
            if !queryDigits.isEmpty {
                let phoneDigits = contact.phoneNumber.filter(\.isNumber)
                if phoneDigits.contains(queryDigits) { return true }
            }
            return false
        }
    }

    private var headerSubtitle: String {
        if !conn.isConnected {
            return "Connect your phone to sync contacts and place calls."
        }
        let count = conn.contacts.count
        if count == 0 {
            return "No contacts synced yet."
        }
        return count == 1 ? "1 contact synced from your phone." : "\(count) contacts synced from your phone."
    }

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(title: "Contacts", subtitle: headerSubtitle) {
                HStack(spacing: LS.s) {
                    Button {
                        showDialer = true
                    } label: {
                        Label("Dialer", systemImage: "circle.grid.3x3.fill")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        conn.requestSmsAndContacts()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!conn.isConnected)
                    .accessibilityLabel("Refresh contacts")
                }
            }

            HStack(spacing: LS.s) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search contacts or phone numbers", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, LS.m)
            .padding(.vertical, LS.s)
            .background(LinkTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(LinkTheme.hairline.opacity(0.7), lineWidth: 1)
            )
            .padding(.horizontal, LS.xxl)
            .padding(.bottom, LS.l)

            Divider()

            if conn.contacts.isEmpty {
                EmptyStateView(
                    icon: "person.crop.circle",
                    title: conn.isConnected ? "No contacts synced" : "No contacts",
                    message: conn.isConnected
                        ? "Refresh to sync contacts from your phone, or open the dialer to place a call."
                        : "Connect your phone to sync contacts and place calls.",
                    actionTitle: conn.isConnected ? "Refresh" : nil,
                    action: conn.isConnected ? { conn.requestSmsAndContacts() } : nil
                )
            } else if filteredContacts.isEmpty {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "No matching contacts",
                    message: "No contacts match \"\(searchText)\".",
                    actionTitle: "Clear search",
                    action: { searchText = "" }
                )
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 290, maximum: 420), spacing: LS.m)],
                        spacing: LS.m
                    ) {
                        ForEach(filteredContacts) { contact in
                            contactCard(contact)
                        }
                    }
                    .padding(.horizontal, LS.xxl)
                    .padding(.vertical, LS.l)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinkTheme.canvas)
        .sheet(isPresented: $showDialer) {
            DialerKeypadSheet {
                showDialer = false
            }
        }
    }

    private func contactCard(_ contact: AndroidContactItem) -> some View {
        let displayName = contact.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? contact.phoneNumber
            : contact.name
        let isCopied = copiedContactId == contact.id
        let hasNumber = !contact.phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: LS.m) {
            HStack(spacing: LS.m) {
                AvatarView(name: displayName, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayName)
                        .font(.headline)
                        .foregroundStyle(LinkTheme.textPrimary)
                        .lineLimit(1)
                    Text(contact.phoneNumber)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(LinkTheme.textSecondary)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }

            Divider()

            HStack(spacing: LS.s) {
                Button {
                    conn.dialPhoneNumber(contact.phoneNumber)
                } label: {
                    Label("Call", systemImage: "phone.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!conn.isConnected || !hasNumber)

                Button {
                    DashboardNavigation.shared.openMainWindow(to: .messages)
                } label: {
                    Label("Message", systemImage: "message.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 0)

                Button {
                    copyNumber(contact.phoneNumber, contactId: contact.id)
                } label: {
                    Label(isCopied ? "Copied" : "Copy", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!hasNumber)
                .accessibilityLabel(isCopied ? "Copied phone number" : "Copy phone number")
            }
        }
        .padding(LS.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinkTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(LinkTheme.hairline.opacity(0.65), lineWidth: 1)
        )
    }

    private func copyNumber(_ number: String, contactId: String) {
        let trimmed = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trimmed, forType: .string)
        copiedContactId = contactId
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if copiedContactId == contactId {
                    copiedContactId = nil
                }
            }
        }
    }
}

private struct DialerKeypadSheet: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @LocalState private var dialNumber = ""
    let onClose: () -> Void

    private let rows: [[(key: String, sub: String)]] = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", ""), ("#", "")]
    ]

    private var trimmedNumber: String {
        dialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: LS.l) {
            HStack {
                Label("Dialer", systemImage: "phone.fill")
                    .font(.headline)
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: LS.s) {
                TextField("Phone number", text: $dialNumber)
                    .textFieldStyle(.plain)
                    .font(.title2.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .onSubmit(placeCall)

                if !dialNumber.isEmpty {
                    Button {
                        dialNumber = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear number")
                }
            }
            .padding(.horizontal, LS.m)
            .padding(.vertical, LS.s)
            .background(LinkTheme.surfaceAlt)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(LinkTheme.hairline.opacity(0.7), lineWidth: 1)
            )

            VStack(spacing: LS.s) {
                ForEach(rows.indices, id: \.self) { rowIndex in
                    HStack(spacing: LS.s) {
                        ForEach(rows[rowIndex], id: \.key) { item in
                            keypadButton(item.key, subtitle: item.sub)
                        }
                    }
                }

                HStack(spacing: LS.s) {
                    keypadButton("+", subtitle: "")

                    Button(action: placeCall) {
                        Label("Call", systemImage: "phone.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LinkTheme.success)
                    .disabled(!conn.isConnected || trimmedNumber.isEmpty)

                    Button(action: backspace) {
                        Image(systemName: "delete.left")
                            .font(.title3)
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(.bordered)
                    .disabled(dialNumber.isEmpty)
                    .accessibilityLabel("Backspace")
                }
            }

            Text(conn.isConnected ? "Call audio stays on your phone." : "Connect your phone to place a call.")
                .font(.caption)
                .foregroundStyle(LinkTheme.textSecondary)
        }
        .padding(LS.xl)
        .frame(width: 300)
        .background(LinkTheme.surface)
    }

    private func keypadButton(_ symbol: String, subtitle: String) -> some View {
        Button {
            dialNumber.append(symbol)
        } label: {
            VStack(spacing: 1) {
                Text(symbol)
                    .font(.title2.weight(.medium))
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(LinkTheme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 46)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(symbol)
    }

    private func backspace() {
        guard !dialNumber.isEmpty else { return }
        dialNumber.removeLast()
    }

    private func placeCall() {
        guard conn.isConnected, !trimmedNumber.isEmpty else { return }
        conn.dialPhoneNumber(trimmedNumber)
        onClose()
    }
}
