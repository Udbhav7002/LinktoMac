import SwiftUI
import AppKit

/// Small semantic token layer over native macOS colors. Both appearances are
/// supported; workspaces use SwiftUI controls and solid surfaces, never glass.
enum LinkTheme {
    static let accent = Color.accentColor
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let surfaceAlt = Color(nsColor: .underPageBackgroundColor)
    static let textPrimary = Color.primary
    static let textSecondary = Color.secondary
    static let textTertiary = Color(nsColor: .tertiaryLabelColor)
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)
    static let danger = Color(nsColor: .systemRed)
    static let hairline = Color(nsColor: .separatorColor)
}

enum LS {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 28
}

enum LR {
    static let control: CGFloat = 7
    static let row: CGFloat = 8
    static let card: CGFloat = 10
}

@MainActor
var interfaceReduceMotion: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
}
