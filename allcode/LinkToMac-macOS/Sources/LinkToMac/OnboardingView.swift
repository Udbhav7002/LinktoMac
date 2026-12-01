import SwiftUI

struct OnboardingView: View {
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: LS.xxl) {
            Spacer()
            VStack(alignment: .leading, spacing: LS.m) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 46, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text("Your Android, on your Mac")
                    .font(.largeTitle.bold())
                Text("Connect once to bring notifications, messages, files, clipboard, and screen control into one private workspace.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: LS.l) {
                feature("qrcode", "Simple pairing", "Scan a QR code, use nearby Wi-Fi, or connect a USB cable.")
                feature("lock.shield", "You stay in control", "Local connections need no account. Approve each new device on your Mac.")
                feature("arrow.left.arrow.right", "Everything works together", "Move content and control your phone without switching between tools.")
            }
            HStack {
                Spacer()
                Button("Get started", action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            Spacer()
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinkTheme.canvas)
    }

    private func feature(_ icon: String, _ title: String, _ description: String) -> some View {
        HStack(alignment: .top, spacing: LS.m) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 570, alignment: .leading)
    }
}
