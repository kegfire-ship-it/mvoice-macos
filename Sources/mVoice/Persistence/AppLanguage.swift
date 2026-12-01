import Combine
import Foundation
import os

nonisolated enum AppLanguagePreference: String, CaseIterable {
    case system
    case russian = "ru"
    case english = "en"

    private static let defaultsKey = "AppInterfaceLanguage"

    static var current: Self {
        get {
            UserDefaults.standard.string(forKey: self.defaultsKey).flatMap(Self.init(rawValue:)) ?? .system
        }
        set {
            if newValue == .system {
                UserDefaults.standard.removeObject(forKey: self.defaultsKey)
            } else {
                UserDefaults.standard.set(newValue.rawValue, forKey: self.defaultsKey)
            }
        }
    }
}

nonisolated enum AppLanguage: Hashable, Sendable {
    case russian
    case english

    // Capture launch arguments before applyAtLaunch replaces AppleLanguages.
    private static let launchLanguage = (
        UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["AppleLanguages"] as? [String]
    )?.first

    private static let systemLanguage: String? = {
        let globalDefaults = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
        return (globalDefaults?["AppleLanguages"] as? [String])?.first ?? Locale.preferredLanguages.first
    }()

    private static let storage = OSAllocatedUnfairLock(
        initialState: AppLanguage.launchLanguage.map(AppLanguage.language(forPreferredIdentifier:))
            ?? AppLanguage.resolve(AppLanguagePreference.current)
    )

    /// The interface language. It changes live: `switchTo(_:)` updates it, every
    /// `String(localized:)` in the app follows it (see LiveLocalization.swift), and SwiftUI
    /// windows pick it up through `.mvLiveLanguage()`.
    static var current: AppLanguage { self.storage.withLock { $0 } }

    /// Saves the preference and switches the interface right away, without a restart.
    @MainActor
    static func switchTo(_ preference: AppLanguagePreference) {
        AppLanguagePreference.current = preference
        let language = Self.resolve(preference)
        guard language != Self.current else { return }
        self.storage.withLock { $0 = language }
        // AppKit's own panels read AppleLanguages; keep it in step for anything created from now on.
        Self.writeAppleLanguages(language)
        AppLanguageObserver.shared.language = language
        NotificationCenter.default.post(name: .mvAppLanguageDidChange, object: nil)
        DebugLogger.shared.info("Interface language switched live to \(language.code)", source: "AppLanguage")
    }

    var code: String {
        switch self {
        case .russian: "ru"
        case .english: "en"
        }
    }

    var locale: Locale { Locale(identifier: self.code) }

    static func resolve(_ preference: AppLanguagePreference) -> Self {
        switch preference {
        case .russian:
            return .russian
        case .english:
            return .english
        case .system:
            return Self.language(forPreferredIdentifier: self.launchLanguage ?? self.systemLanguage)
        }
    }

    private static func language(forPreferredIdentifier identifier: String?) -> Self {
        identifier?.lowercased().hasPrefix("ru") == true ? .russian : .english
    }

    static func applyAtLaunch() {
        _ = Self.systemLanguage
        Self.writeAppleLanguages(Self.current)
    }

    private static func writeAppleLanguages(_ language: Self) {
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        var arguments = defaults.volatileDomain(forName: domain)
        arguments["AppleLanguages"] = [language.code]
        defaults.setVolatileDomain(arguments, forName: domain)
    }

    @MainActor
    static func applyDictationLanguage(_ language: Self, to settings: SettingsStore) {
        let model = settings.selectedSpeechModel
        let route = VoiceEngineLanguageCatalog.route(forLanguageID: language.code, keeping: model)
            ?? VoiceEngineLanguageCatalog.routes(forLanguageID: language.code).first
            ?? VoiceEngineLanguageCatalog.route(forLanguageID: language.code, keeping: .defaultModel)
        if let route {
            VoiceEngineLanguageCatalog.apply(route, to: settings)
        }
    }
}

extension Notification.Name {
    static let mvAppLanguageDidChange = Notification.Name("mvAppLanguageDidChange")
}

/// SwiftUI's view of the interface language: views that observe it redraw when it changes.
@MainActor
final class AppLanguageObserver: ObservableObject {
    static let shared = AppLanguageObserver()
    @Published fileprivate(set) var language: AppLanguage = AppLanguage.current
}
