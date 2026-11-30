import Foundation

enum HotkeyActivationMode: String, Codable, CaseIterable, Identifiable {
    case toggle, hold, automatic

    var id: String { self.rawValue }

    var displayName: String {
        switch self {
        case .toggle: return String(localized: "Нажатие", locale: AppLanguage.current.locale)
        case .hold: return String(localized: "Удержание", locale: AppLanguage.current.locale)
        case .automatic: return String(localized: "Удержание + двойное нажатие", locale: AppLanguage.current.locale)
        }
    }

    var description: String {
        switch self {
        case .toggle: return String(localized: "Нажмите, чтобы начать, и ещё раз, чтобы закончить.", locale: AppLanguage.current.locale)
        case .hold: return String(localized: "Запись идёт, пока вы удерживаете сочетание.", locale: AppLanguage.current.locale)
        case .automatic: return String(localized: "Удерживайте или нажмите дважды, чтобы говорить без рук.", locale: AppLanguage.current.locale)
        }
    }
}
