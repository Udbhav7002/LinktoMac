import Foundation
import Combine

enum OnboardingStep: String, CaseIterable {
    case welcome = "welcome"
    case account = "account"
    case deviceName = "device_name"
    case permissions = "permissions"
    case pairing = "pairing"
    case ready = "ready"
    case completed = "completed"

    static let currentVersion = 1
    static let flowOrder: [OnboardingStep] = [
        .welcome, .account, .deviceName, .permissions, .pairing, .ready
    ]

    static func fromId(_ raw: String?) -> OnboardingStep {
        guard let raw else { return .welcome }
        return OnboardingStep(rawValue: raw) ?? .welcome
    }

    var stepNumber: Int {
        guard let idx = Self.flowOrder.firstIndex(of: self) else { return Self.flowOrder.count }
        return idx + 1
    }

    var progressFraction: Double {
        guard let idx = Self.flowOrder.firstIndex(of: self) else { return 1.0 }
        return Double(idx + 1) / Double(Self.flowOrder.count)
    }

    func next(isSignedIn: Bool) -> OnboardingStep {
        switch self {
        case .welcome: return .account
        case .account: return isSignedIn ? .deviceName : .account
        case .deviceName: return .permissions
        case .permissions: return .pairing
        case .pairing: return .ready
        case .ready: return .completed
        case .completed: return .completed
        }
    }

    var previous: OnboardingStep {
        switch self {
        case .welcome: return .welcome
        case .account: return .welcome
        case .deviceName: return .account
        case .permissions: return .deviceName
        case .pairing: return .permissions
        case .ready: return .pairing
        case .completed: return .ready
        }
    }
}

enum OnboardingMode {
    case firstLaunch
    case reopen
}

@MainActor
final class OnboardingStore: ObservableObject {
    static let shared = OnboardingStore()

    private enum Keys {
        static let version = "LinkToMac.OnboardingVersion"
        static let completed = "LinkToMac.OnboardingCompleted"
        static let step = "LinkToMac.OnboardingStep"
        static let deviceName = "LinkToMac.DeviceDisplayName"
        static let deviceId = "LinkToMac.DeviceId"
    }

    @Published var version: Int
    @Published var completed: Bool
    @Published var step: OnboardingStep
    @Published var deviceDisplayName: String
    @Published var mode: OnboardingMode = .firstLaunch
    @Published var forceShowOnboarding = false

    let deviceId: String

    private init() {
        let ud = UserDefaults.standard
        if let existingId = ud.string(forKey: Keys.deviceId), !existingId.isEmpty {
            self.deviceId = existingId
        } else {
            let fresh = UUID().uuidString
            ud.set(fresh, forKey: Keys.deviceId)
            self.deviceId = fresh
        }
        self.version = ud.integer(forKey: Keys.version)
        self.completed = ud.bool(forKey: Keys.completed)
        self.step = OnboardingStep.fromId(ud.string(forKey: Keys.step))
        let fallback = Host.current().localizedName ?? "Mac"
        self.deviceDisplayName = Self.sanitizeDeviceName(ud.string(forKey: Keys.deviceName), fallback: fallback)
    }

    var defaultMacName: String {
        Host.current().localizedName ?? "Mac"
    }

    var effectiveMacName: String {
        Self.sanitizeDeviceName(deviceDisplayName, fallback: defaultMacName)
    }

    nonisolated static func sanitizeDeviceName(_ raw: String?, fallback: String) -> String {
        let base = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[\\r\\n\\t]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        let clipped = String(base.prefix(40)).trimmingCharacters(in: .whitespaces)
        if !clipped.isEmpty { return clipped }
        let fb = String(fallback.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        return fb.isEmpty ? "Mac" : fb
    }

    nonisolated static func mustShowOnboarding(
        completed: Bool,
        version: Int,
        isSignedIn: Bool,
        forceShow: Bool = false
    ) -> Bool {
        if forceShow { return true }
        if !isSignedIn { return true }
        if !completed { return true }
        if version < OnboardingStep.currentVersion { return true }
        return false
    }

    func mustShowOnboarding(isSignedIn: Bool) -> Bool {
        Self.mustShowOnboarding(
            completed: completed,
            version: version,
            isSignedIn: isSignedIn,
            forceShow: forceShowOnboarding
        )
    }

    func setStep(_ newStep: OnboardingStep) {
        step = newStep
        UserDefaults.standard.set(newStep.rawValue, forKey: Keys.step)
        AuthSessionManager.shared.syncUserAndDevice(isNewLogin: false)
    }

    private var deviceNameSyncTask: Task<Void, Never>?

    func setDeviceName(_ raw: String) {
        deviceDisplayName = String(raw.prefix(40))
        UserDefaults.standard.set(effectiveMacName, forKey: Keys.deviceName)
        deviceNameSyncTask?.cancel()
        deviceNameSyncTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            AuthSessionManager.shared.syncUserAndDevice(isNewLogin: false)
        }
    }

    func markCompleted() {
        completed = true
        version = OnboardingStep.currentVersion
        step = .completed
        forceShowOnboarding = false
        mode = .firstLaunch
        let ud = UserDefaults.standard
        ud.set(true, forKey: Keys.completed)
        ud.set(OnboardingStep.currentVersion, forKey: Keys.version)
        ud.set(OnboardingStep.completed.rawValue, forKey: Keys.step)
        AuthSessionManager.shared.syncUserAndDevice(isNewLogin: false)
        AuthSessionManager.shared.logEvent("onboarding_complete")
    }

    func resetForSignOut() {
        completed = false
        step = .account
        forceShowOnboarding = false
        mode = .firstLaunch
        let ud = UserDefaults.standard
        ud.set(false, forKey: Keys.completed)
        ud.set(OnboardingStep.account.rawValue, forKey: Keys.step)
    }

    func reopen() {
        mode = .reopen
        step = .welcome
        forceShowOnboarding = true
    }

    func cancelReopen() {
        forceShowOnboarding = false
        mode = .firstLaunch
    }
}
