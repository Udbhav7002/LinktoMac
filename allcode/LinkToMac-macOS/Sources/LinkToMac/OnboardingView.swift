import SwiftUI

struct OnboardingView: View {
    @ObservedObject private var store = OnboardingStore.shared
    @ObservedObject private var auth = AuthSessionManager.shared
    @ObservedObject private var conn = ConnectionManager.shared
    @ObservedObject private var loc = LocalizationManager.shared

    @LocalState private var showEmailForm = false
    @LocalState private var showPassword = false
    @LocalState private var isCreatingAccount = false
    @LocalState private var emailInput = ""
    @LocalState private var passwordInput = ""

    private var activeStep: OnboardingStep {
        if !auth.isSignedIn && store.step != .welcome && store.step != .account {
            return .account
        }
        return store.step == .completed ? .ready : store.step
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header + progress bar
            VStack(alignment: .leading, spacing: LS.xs) {
                HStack {
                    Text(String(format: loc.tr("onboarding.stepOf", fallback: "Step %d of %d"), activeStep.stepNumber, OnboardingStep.flowOrder.count))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if store.mode == .reopen && auth.isSignedIn {
                        Button(loc.tr("common.close", fallback: "Close")) {
                            store.cancelReopen()
                        }
                        .controlSize(.small)
                    }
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
                    }
                }
                ProgressView(value: activeStep.progressFraction)
                    .progressViewStyle(.linear)
            }
            .padding(.horizontal, 36)
            .padding(.top, 24)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: LS.xl) {
                    switch activeStep {
                    case .welcome: welcomeStep
                    case .account: accountStep
                    case .deviceName: deviceNameStep
                    case .permissions: permissionsStep
                    case .pairing: pairingStep
                    case .ready, .completed: readyStep
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 28)
                .frame(maxWidth: activeStep == .pairing ? 820 : 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }

            Divider()

            // Sticky footer
            HStack(spacing: LS.m) {
                if activeStep != .welcome {
                    Button(loc.tr("common.back", fallback: "Back")) {
                        store.setStep(activeStep.previous)
                    }
                    .controlSize(.large)
                }
                Spacer()
                switch activeStep {
                case .welcome:
                    Button(loc.tr("onboarding.getStarted", fallback: "Get started")) {
                        store.setStep(.account)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)

                case .account:
                    if auth.isSignedIn {
                        Button(loc.tr("common.continue", fallback: "Continue")) {
                            store.setStep(.deviceName)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                    } else {
                        Text(loc.tr("onboarding.account.footerHint", fallback: "Sign in above to continue"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                case .deviceName:
                    Button(loc.tr("common.continue", fallback: "Continue")) {
                        store.setStep(.permissions)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)

                case .permissions:
                    Button(loc.tr("common.skipForNow", fallback: "Skip for now")) {
                        conn.startServerIfNeeded()
                        store.setStep(.pairing)
                    }
                    .controlSize(.large)
                    Button(loc.tr("common.continue", fallback: "Continue")) {
                        conn.startServerIfNeeded()
                        store.setStep(.pairing)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)

                case .pairing:
                    Button(conn.connectedDevices.isEmpty
                           ? loc.tr("onboarding.pairing.later", fallback: "Pair later")
                           : loc.tr("common.continue", fallback: "Continue")) {
                        store.setStep(.ready)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)

                case .ready, .completed:
                    Button(loc.tr("onboarding.ready.open", fallback: "Open Dashboard")) {
                        conn.startServerIfNeeded()
                        store.markCompleted()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!auth.isSignedIn)
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 16)
            .background(LinkTheme.surfaceAlt)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinkTheme.canvas)
    }

    // MARK: - Step 1: Welcome
    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: LS.xl) {
            VStack(alignment: .leading, spacing: LS.m) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text(loc.tr("onboarding.title", fallback: "Your Android, on your Mac"))
                    .font(.largeTitle.bold())
                Text(loc.tr("onboarding.subtitle", fallback: "Connect once to bring notifications, messages, files, clipboard, and screen control into one workspace."))
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: LS.l) {
                feature("qrcode", loc.tr("onboarding.step1.title", fallback: "Simple pairing"),
                        loc.tr("onboarding.step1.body", fallback: "Scan a QR code, use nearby Wi-Fi, connect a USB cable, or use remote relay."))
                feature("person.badge.shield.checkmark", loc.tr("onboarding.step2.title", fallback: "Required account sync"),
                        loc.tr("onboarding.step2.body", fallback: "Sign in once so your devices, onboarding status, and health statistics stay linked."))
                feature("arrow.left.arrow.right", loc.tr("onboarding.step3.title", fallback: "Everything works together"),
                        loc.tr("onboarding.step3.body", fallback: "Move content and control multiple phones without switching between tools."))
            }
            Label(loc.tr("onboarding.privacy", fallback: "Local media and files travel directly between your devices. Account login is required for device sync, diagnostics, and feedback."),
                  systemImage: "lock.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Step 2: Mandatory Account / Login (Modern Centered Card)
    private var accountStep: some View {
        VStack(spacing: LS.l) {
            VStack(spacing: LS.s) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                        .frame(width: 56, height: 56)
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Text(loc.tr("onboarding.account.title", fallback: "Sign in to LinkToMac"))
                    .font(.system(size: 28, weight: .bold))
                Text("Use the same Google account on your Mac and Android phone so only your devices can pair.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
            }

            VStack(alignment: .leading, spacing: 14) {
                if auth.isSignedIn, let user = auth.currentUser {
                    HStack(spacing: LS.m) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title)
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user.displayName ?? "Signed in").font(.headline)
                            Text(user.email ?? user.uid).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Sign out") { auth.signOut() }
                            .controlSize(.small)
                    }
                    Text("Verified. Click Continue below to name this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    // Official Google Sign-In branding (#FFFFFF, 1px #747775, #1F1F1F, multi-color G)
                    Button {
                        auth.signInWithGoogle()
                    } label: {
                        HStack(spacing: 10) {
                            if auth.isBusy {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Color(red: 0.12, green: 0.12, blue: 0.12))
                                Text("Waiting for browser…")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(Color(red: 0.12, green: 0.12, blue: 0.12))
                            } else {
                                GoogleGLogo().frame(width: 18, height: 18)
                                Text("Sign in with Google")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(Color(red: 0.12, green: 0.12, blue: 0.12))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Color.white)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke(Color(red: 0.455, green: 0.467, blue: 0.459), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(auth.isBusy)

                    if auth.isBusy {
                        Button("Cancel waiting") { auth.cancelGoogleSignIn() }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }

                    HStack(spacing: 10) {
                        Rectangle().frame(height: 1).foregroundStyle(Color.secondary.opacity(0.25))
                        Text("or").font(.caption).foregroundStyle(.secondary)
                        Rectangle().frame(height: 1).foregroundStyle(Color.secondary.opacity(0.25))
                    }
                    .padding(.vertical, 2)

                    if !showEmailForm {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showEmailForm = true
                            }
                        } label: {
                            Text("Continue with email")
                                .font(.system(size: 14, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                                .background(LinkTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("Mode", selection: $isCreatingAccount) {
                                Text("Sign in").tag(false)
                                Text("Create account").tag(true)
                            }
                            .pickerStyle(.segmented)

                            TextField("Email address", text: $emailInput)
                                .textFieldStyle(.roundedBorder)

                            HStack(spacing: 6) {
                                Group {
                                    if showPassword {
                                        TextField("Password (6+ characters)", text: $passwordInput)
                                    } else {
                                        SecureField("Password (6+ characters)", text: $passwordInput)
                                    }
                                }
                                .textFieldStyle(.roundedBorder)
                                .onSubmit {
                                    guard !auth.isBusy, !emailInput.isEmpty, passwordInput.count >= 6 else { return }
                                    Task {
                                        await auth.signInWithEmail(
                                            email: emailInput,
                                            password: passwordInput,
                                            createAccount: isCreatingAccount
                                        )
                                    }
                                }
                                Button {
                                    showPassword.toggle()
                                } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(showPassword ? "Hide password" : "Show password")
                            }

                            Button {
                                Task {
                                    await auth.signInWithEmail(
                                        email: emailInput,
                                        password: passwordInput,
                                        createAccount: isCreatingAccount
                                    )
                                }
                            } label: {
                                HStack {
                                    Spacer()
                                    if auth.isBusy {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text(isCreatingAccount ? "Create account" : "Sign in")
                                            .fontWeight(.semibold)
                                    }
                                    Spacer()
                                }
                                .frame(height: 36)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(auth.isBusy || emailInput.trimmingCharacters(in: .whitespaces).isEmpty || passwordInput.count < 6)
                        }
                    }
                }

                if !auth.errorMessage.isEmpty {
                    Text(auth.errorMessage)
                        .font(.caption)
                        .foregroundStyle(Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)
            .frame(maxWidth: 420)
            .background(LinkTheme.surfaceAlt)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
            )

            Text("We store your email, device model, app version, setup status, and health stats. Delete your account anytime in Settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Step 3: Mac Name
    private var deviceNameStep: some View {
        VStack(alignment: .leading, spacing: LS.l) {
            Text(loc.tr("onboarding.deviceName.title", fallback: "Name this Mac"))
                .font(.largeTitle.bold())
            Text("Shown on your Android phone during pairing and inside your connected devices list.")
                .font(.body)
                .foregroundStyle(.secondary)
            MacCard {
                VStack(alignment: .leading, spacing: LS.s) {
                    TextField("Mac name", text: Binding(
                        get: { store.deviceDisplayName },
                        set: { store.setDeviceName($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                    Text("\(store.deviceDisplayName.count)/40 characters · Role: Mac host")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Step 4: Permissions (Deferred Prompts)
    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: LS.l) {
            Text(loc.tr("onboarding.permissions.title", fallback: "Mac readiness"))
                .font(.largeTitle.bold())
            Text("LinkToMac asks for macOS permissions only when you click Enable below.")
                .font(.body)
                .foregroundStyle(.secondary)

            MacCard {
                HStack(alignment: .center, spacing: LS.m) {
                    Image(systemName: "bell.badge")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Desktop notifications").font(.headline)
                        Text("Display incoming Android alerts and quick-reply banners on your Mac.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if conn.macNotificationAccess == .granted {
                        Label("Allowed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else if conn.macNotificationAccess == .denied {
                        Button("Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    } else {
                        Button("Enable") {
                            NotificationCenterBridge.shared.requestAuthorization()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            MacCard {
                HStack(alignment: .center, spacing: LS.m) {
                    Image(systemName: "wifi")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Local network discovery").font(.headline)
                        Text(conn.serverError ?? "Lets nearby Android phones find and connect to this Mac over Wi-Fi.")
                            .font(.callout)
                            .foregroundStyle(conn.serverError == nil ? Color.secondary : Color.red)
                    }
                    Spacer()
                    Button("Start & Allow") {
                        conn.startServerIfNeeded()
                    }
                    .buttonStyle(.bordered)
                    Button("Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Step 5: Pairing
    private var pairingStep: some View {
        VStack(alignment: .leading, spacing: LS.m) {
            if !conn.connectedDevices.isEmpty {
                MacCard {
                    HStack(spacing: LS.s) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Paired with \(conn.connectedDevices.map(\.name).joined(separator: ", "))")
                            .font(.headline)
                        Spacer()
                    }
                }
            }
            PairingQRSetupView()
                .frame(minHeight: 420)
        }
        .onAppear { conn.startServerIfNeeded() }
    }

    // MARK: - Step 6: Ready Checklist
    private var readyStep: some View {
        VStack(alignment: .leading, spacing: LS.l) {
            Text(loc.tr("onboarding.ready.title", fallback: "Ready to go"))
                .font(.largeTitle.bold())
            Text("Here's your setup summary. You can adjust any option, send a review, or re-run setup anytime in Settings.")
                .font(.body)
                .foregroundStyle(.secondary)

            MacCard {
                VStack(alignment: .leading, spacing: LS.m) {
                    summaryRow("person.crop.circle.fill", "Account", auth.currentUser?.email ?? "Signed in")
                    Divider()
                    summaryRow("desktopcomputer", "Mac name", store.effectiveMacName)
                    Divider()
                    summaryRow("bell.fill", "Notifications",
                               conn.macNotificationAccess == .granted ? "Allowed" : "Skipped — enable in Settings")
                    Divider()
                    summaryRow("iphone", "Paired phones",
                               conn.connectedDevices.isEmpty ? "None yet — pair anytime from sidebar" : "\(conn.connectedDevices.count) connected")
                }
            }

            Button("Open Login Items Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    private func summaryRow(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(Color.accentColor).frame(width: 24)
            Text(title).font(.headline)
            Spacer()
            Text(value).font(.callout).foregroundStyle(.secondary)
        }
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
    }
}

private struct GoogleGLogo: View {
    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = s * 0.40
            let lineWidth = s * 0.18

            func arc(_ startDeg: Double, _ endDeg: Double, color: Color) {
                var p = Path()
                p.addArc(center: center, radius: radius,
                         startAngle: .degrees(startDeg), endAngle: .degrees(endDeg),
                         clockwise: false)
                context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
            }

            // Red (top), Yellow (left), Green (bottom), Blue (right + crossbar)
            arc(-140, -40, color: Color(red: 0.918, green: 0.263, blue: 0.208))
            arc(140, 220, color: Color(red: 0.984, green: 0.737, blue: 0.020))
            arc(40, 140, color: Color(red: 0.204, green: 0.659, blue: 0.325))
            arc(-10, 42, color: Color(red: 0.259, green: 0.522, blue: 0.957))

            var bar = Path()
            bar.move(to: CGPoint(x: center.x, y: center.y))
            bar.addLine(to: CGPoint(x: center.x + radius + lineWidth * 0.42, y: center.y))
            context.stroke(bar, with: .color(Color(red: 0.259, green: 0.522, blue: 0.957)),
                           style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
        }
    }
}
