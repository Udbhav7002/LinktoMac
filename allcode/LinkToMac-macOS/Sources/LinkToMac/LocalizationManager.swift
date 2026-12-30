import Foundation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case en
    case fr
    case es
    case de
    case nl
    case it
    case ko

    var id: String { rawValue }

    var nativeName: String {
        switch self {
        case .system: return "System default"
        case .en: return "English"
        case .fr: return "Français"
        case .es: return "Español"
        case .de: return "Deutsch"
        case .nl: return "Nederlands"
        case .it: return "Italiano"
        case .ko: return "한국어"
        }
    }
}

@MainActor
final class LocalizationManager: ObservableObject {
    static let shared = LocalizationManager()

    private static let storageKey = "LinkToMac.Language"
    private static let appleLanguagesKey = "AppleLanguages"
    private static let supportedCodes: Set<String> = ["en", "fr", "es", "de", "nl", "it", "ko"]

    @Published var language: AppLanguage {
        didSet {
            guard language != oldValue else { return }
            UserDefaults.standard.set(language.rawValue, forKey: Self.storageKey)
            if language == .system {
                UserDefaults.standard.removeObject(forKey: Self.appleLanguagesKey)
            } else {
                UserDefaults.standard.set([language.rawValue], forKey: Self.appleLanguagesKey)
            }
            _ = table(for: resolvedCode)
        }
    }

    private var cache: [String: [String: String]] = [:]

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.storageKey) ?? AppLanguage.system.rawValue
        self.language = AppLanguage(rawValue: saved) ?? .system
        _ = table(for: "en")
        _ = table(for: resolvedCode)
    }

    var resolvedCode: String {
        if language != .system {
            return language.rawValue
        }
        let preferred: [String]
        if let globalLanguages = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?[Self.appleLanguagesKey] as? [String],
           !globalLanguages.isEmpty {
            preferred = globalLanguages
        } else {
            preferred = Locale.preferredLanguages
        }
        return Self.matchSupportedCode(from: preferred)
    }

    func tr(_ key: String, fallback: String? = nil) -> String {
        let code = resolvedCode
        if let value = table(for: code)[key] {
            return value
        }
        if code != "en", let englishValue = table(for: "en")[key] {
            return englishValue
        }
        return fallback ?? key
    }

    private func table(for code: String) -> [String: String] {
        if let cached = cache[code] {
            return cached
        }
        let path = Bundle.main.path(
            forResource: "Localizable",
            ofType: "strings",
            inDirectory: nil,
            forLocalization: code
        ) ?? Bundle.main.path(
            forResource: "Localizable",
            ofType: "strings",
            inDirectory: "\(code).lproj"
        )
        let loaded: [String: String]
        if let path, let dict = NSDictionary(contentsOfFile: path) as? [String: String] {
            loaded = dict
        } else {
            loaded = [:]
        }
        cache[code] = loaded
        return loaded
    }

    private static func matchSupportedCode(from preferred: [String]) -> String {
        for tag in preferred {
            let lower = tag.lowercased()
            if supportedCodes.contains(lower) {
                return lower
            }
            let base = lower.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
            if supportedCodes.contains(base) {
                return base
            }
        }
        return "en"
    }
}

@MainActor
func L(_ key: String, _ fallback: String) -> String {
    LocalizationManager.shared.tr(key, fallback: fallback)
}
