import SwiftUI

struct OnboardingView: View {
    @ObservedObject private var loc = LocalizationManager.shared
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: LS.xxl) {
            HStack {
                Spacer()
                HStack(spacing: LS.xs) {
                    Image(systemName: "globe")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Picker(loc.tr("onboarding.language", fallback: "Language"), selection: $loc.language) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.nativeName).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .accessibilityLabel(loc.tr("onboarding.language", fallback: "Language"))
                }
            }
            Spacer()
            VStack(alignment: .leading, spacing: LS.m) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 46, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text(loc.tr("onboarding.title", fallback: "Your Android, on your Mac"))
                    .font(.largeTitle.bold())
                Text(loc.tr("onboarding.subtitle", fallback: "Connect once to bring notifications, messages, files, clipboard, and screen control into one private workspace."))
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: LS.l) {
                feature(
                    "qrcode",
                    loc.tr("onboarding.step1.title", fallback: "Simple pairing"),
                    loc.tr("onboarding.step1.body", fallback: "Scan a QR code, use nearby Wi-Fi, or connect a USB cable.")
                )
                feature(
                    "lock.shield",
                    loc.tr("onboarding.step2.title", fallback: "You stay in control"),
                    loc.tr("onboarding.step2.body", fallback: "Local connections need no account. Approve each new device on your Mac.")
                )
                feature(
                    "arrow.left.arrow.right",
                    loc.tr("onboarding.step3.title", fallback: "Everything works together"),
                    loc.tr("onboarding.step3.body", fallback: "Move content and control your phone without switching between tools.")
                )
            }
            HStack(alignment: .center, spacing: LS.m) {
                Label(
                    loc.tr("onboarding.privacy", fallback: "Connections stay on your local network. No cloud account or tracking."),
                    systemImage: "lock.fill"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button(loc.tr("onboarding.getStarted", fallback: "Get started"), action: action)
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
