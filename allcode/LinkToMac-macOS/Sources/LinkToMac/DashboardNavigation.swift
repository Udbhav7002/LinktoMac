import SwiftUI

/// Shared dashboard navigation so the menu bar popover and in-window affordances
/// (status pill, pairing prompts) can route the user to the right section —
/// e.g. "Pair a device…" from the menu bar jumps straight to the pairing QR.
@MainActor
final class DashboardNavigation: ObservableObject {
    static let shared = DashboardNavigation()

    @Published var section: DashboardSection = .overview
    @Published var pendingMessageRecipient: String?

    private init() {}

    func openMainWindow(to section: DashboardSection) {
        self.section = section
        bringMainWindowToFront()
    }

    func openMessage(to address: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            openMainWindow(to: .messages)
            return
        }
        pendingMessageRecipient = trimmed
        openMainWindow(to: .messages)
    }

    func bringMainWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.canBecomeMain {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }
}
