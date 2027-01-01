import SwiftUI
import AppKit

struct ContactsWorkspaceView: View {
    @ObservedObject private var conn = ConnectionManager.shared
    @LocalState private var searchText = ""
    @LocalState private var hoveredContactId: String? = nil
    @LocalState private var showDialer = false
    @LocalState private var copiedContactId: String? = nil
    @LocalState private var copyResetTask: Task<Void, Never>? = nil

    private static let twoColumnGrid: [GridItem] = [
        GridItem(.flexible(minimum: 0), spacing: LS.m, alignment: .top),
        GridItem(.flexible(minimum: 0), spacing: LS.m, alignment: .top)
    ]

    private var sortedContacts: [AndroidContactItem] {
        conn.contacts.sorted { lhs, rhs in
            displayName(for: lhs).localizedCaseInsensitiveCompare(displayName(for: rhs)) == .orderedAscending
        }
    }

    private var filteredContacts: [AndroidContactItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sortedContacts }
        let queryDigits = query.filter(\.isNumber)
        return sortedContacts.filter { contact in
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
        let shown = filteredContacts.count
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Showing \(shown) of \(count) contacts."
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
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search contacts or phone numbers", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, LS.m)
            .padding(.vertical, 8)
            .background(LinkTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .padding(.horizontal, LS.xxl)
            .padding(.bottom, LS.l)

            Divider().opacity(0.6)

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
                    LazyVGrid(columns: Self.twoColumnGrid, spacing: LS.m) {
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
        let name = displayName(for: contact)
        let tint = Self.avatarTint(for: name)
        let trimmedNumber = contact.phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasNumber = !trimmedNumber.isEmpty
        let isCopied = copiedContactId == contact.id
        let isHovered = hoveredContactId == contact.id

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ContactMonogramAvatar(name: name, tint: tint, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(LinkTheme.textPrimary)
                        .lineLimit(1)
                    Text(hasNumber ? contact.phoneNumber : "No phone number")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(hasNumber ? LinkTheme.textSecondary : LinkTheme.textTertiary)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }

            Divider().opacity(0.5)

            HStack(spacing: 6) {
                Button {
                    conn.dialPhoneNumber(contact.phoneNumber)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "phone.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Call")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(conn.isConnected && hasNumber ? LinkTheme.accent : LinkTheme.accent.opacity(0.35))
                    )
                }
                .buttonStyle(CardPressStyle())
                .fixedSize()
                .disabled(!conn.isConnected || !hasNumber)

                Button {
                    DashboardNavigation.shared.openMessage(to: contact.phoneNumber)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "message.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Message")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(hasNumber ? LinkTheme.textPrimary : LinkTheme.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(0.07))
                    )
                }
                .buttonStyle(CardPressStyle())
                .fixedSize()
                .disabled(!hasNumber)

                Spacer(minLength: 0)

                Button {
                    copyNumber(contact.phoneNumber, contactId: contact.id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(isCopied ? "Copied" : "Copy")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isCopied ? LinkTheme.success : LinkTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isCopied ? LinkTheme.success.opacity(0.14) : Color.primary.opacity(0.05))
                    )
                }
                .buttonStyle(CardPressStyle())
                .fixedSize()
                .disabled(!hasNumber)
                .accessibilityLabel(isCopied ? "Copied phone number" : "Copy phone number")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                .fill(LinkTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LR.card, style: .continuous)
                .strokeBorder(isHovered ? tint.opacity(0.32) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(isHovered ? 0.14 : 0.07), radius: isHovered ? 8 : 5, x: 0, y: 2)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                if hovering {
                    hoveredContactId = contact.id
                } else if hoveredContactId == contact.id {
                    hoveredContactId = nil
                }
            }
        }
    }

    private func displayName(for contact: AndroidContactItem) -> String {
        let trimmed = contact.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? contact.phoneNumber : trimmed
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

    private static let palette: [Color] = [
        .init(nsColor: .systemBlue),
        .init(nsColor: .systemIndigo),
        .init(nsColor: .systemTeal),
        .init(nsColor: .systemPurple),
        .init(nsColor: .systemOrange),
        .init(nsColor: .systemPink),
        .init(nsColor: .systemCyan),
        .init(nsColor: .systemGreen),
    ]

    private static func avatarTint(for seed: String) -> Color {
        var hash: UInt64 = 5381
        for byte in seed.lowercased().utf8 {
            hash = ((hash &<< 5) &+ hash) &+ UInt64(byte)
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

private struct ContactMonogramAvatar: View {
    let name: String
    let tint: Color
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(0.18))
            Circle()
                .strokeBorder(tint.opacity(0.24), lineWidth: 0.75)
            Text(initials)
                .font(.system(size: size * 0.36, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var initials: String {
        let words = name.split(whereSeparator: { $0.isWhitespace })
        let value = words.prefix(2).compactMap { $0.first }.map(String.init).joined()
        return value.isEmpty ? "?" : value.uppercased()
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
        [("*", ""), ("0", "+"), ("#", "")]
    ]

    private var trimmedNumber: String {
        dialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                HStack(spacing: 8) {
                    TintedIconBadge(icon: "phone.fill", color: LinkTheme.success, size: 26, iconSize: 12)
                    Text("Dialer")
                        .font(.headline)
                }
                Spacer()
                Button("Done", action: onClose)
                    .buttonStyle(.plain)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(LinkTheme.accent)
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 8) {
                TextField("Phone number", text: $dialNumber)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .medium, design: .rounded).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .onSubmit(placeCall)

                if !dialNumber.isEmpty {
                    Button {
                        dialNumber = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear number")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(LinkTheme.surfaceAlt.opacity(0.8))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )

            VStack(spacing: 10) {
                ForEach(rows.indices, id: \.self) { rowIndex in
                    HStack(spacing: 10) {
                        ForEach(rows[rowIndex], id: \.key) { item in
                            keypadButton(item.key, subtitle: item.sub)
                        }
                    }
                }

                HStack(spacing: 10) {
                    keypadButton("+", subtitle: "")

                    Button(action: placeCall) {
                        Image(systemName: "phone.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(conn.isConnected && !trimmedNumber.isEmpty ? LinkTheme.success : LinkTheme.success.opacity(0.35))
                            )
                    }
                    .buttonStyle(CardPressStyle())
                    .disabled(!conn.isConnected || trimmedNumber.isEmpty)
                    .accessibilityLabel("Call")

                    Button(action: backspace) {
                        Image(systemName: "delete.left")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(dialNumber.isEmpty ? LinkTheme.textTertiary : LinkTheme.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(CardPressStyle())
                    .disabled(dialNumber.isEmpty)
                    .accessibilityLabel("Backspace")
                }
            }

            Text(conn.isConnected ? "Call audio stays on your phone." : "Connect your phone to place a call.")
                .font(.caption)
                .foregroundStyle(LinkTheme.textTertiary)
        }
        .padding(20)
        .frame(width: 292)
        .background(LinkTheme.surface)
    }

    private func keypadButton(_ symbol: String, subtitle: String) -> some View {
        Button {
            dialNumber.append(symbol)
        } label: {
            VStack(spacing: 1) {
                Text(symbol)
                    .font(.system(size: 20, weight: .medium, design: .rounded))
                    .foregroundStyle(LinkTheme.textPrimary)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 8.5, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(LinkTheme.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
            )
        }
        .buttonStyle(CardPressStyle())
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
