import SwiftUI
import AppKit

/// Refined semantic token layer supporting both Dark and Light appearances
/// with crisp surface separation, hairline highlights, and tinted accents.
enum LinkTheme {
    static let accent = Color.accentColor
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let surfaceAlt = Color(nsColor: .underPageBackgroundColor)
    static let surfaceElevated = Color(nsColor: .textBackgroundColor).opacity(0.45)
    static let textPrimary = Color.primary
    static let textSecondary = Color.secondary
    static let textTertiary = Color(nsColor: .tertiaryLabelColor)
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)
    static let danger = Color(nsColor: .systemRed)
    static let hairline = Color(nsColor: .separatorColor)

    static let messagesTint = Color(nsColor: .systemBlue)
    static let contactsTint = Color(nsColor: .systemIndigo)
    static let filesTint = Color(nsColor: .systemOrange)
    static let mirrorTint = Color(nsColor: .systemPurple)
    static let photosTint = Color(nsColor: .systemTeal)
    static let clipboardTint = Color(nsColor: .systemCyan)
    static let notificationsTint = Color(nsColor: .systemPink)
}

enum LS {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
}

enum LR {
    static let control: CGFloat = 8
    static let row: CGFloat = 8
    static let card: CGFloat = 14
}

@MainActor
var interfaceReduceMotion: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
}
