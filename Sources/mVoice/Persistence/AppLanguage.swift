import Foundation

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

nonisolated enum AppLanguage {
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

    static let current = AppLanguage.launchLanguage.map(AppLanguage.language(forPreferredIdentifier:))
        ?? AppLanguage.resolve(AppLanguagePreference.current)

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
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        var arguments = defaults.volatileDomain(forName: domain)
        arguments["AppleLanguages"] = [Self.current.code]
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
