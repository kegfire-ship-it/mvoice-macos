import Foundation
import SwiftUI

// Live interface language.
//
// Foundation's `String(localized:)` picks the translation from the languages the process had at
// launch (AppleLanguages), and its `locale:` argument only formats numbers and dates. Looking a
// key up in the app's `<code>.lproj` bundle does choose the translation, as fast as the normal
// lookup and with plurals. These two initializers have the same signatures as Foundation's, so
// inside this module they shadow them: every `String(localized:)` call in the app resolves in
// `AppLanguage.current` without edits at the call sites, and Xcode still extracts the keys into
// Localizable.xcstrings. (A LocalizedStringResource with a locale also works, but costs ~0.5 ms
// a string against ~10 µs here.)

nonisolated enum LiveLocalization {
    private static let bundles: [AppLanguage: Bundle] = {
        var result: [AppLanguage: Bundle] = [:]
        for language in [AppLanguage.russian, .english] {
            if let path = Bundle.main.path(forResource: language.code, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                result[language] = bundle
            }
        }
        return result
    }()

    /// The bundle to look a key up in: the current language's `.lproj` for the app's own strings.
    static func bundle(for requested: Bundle?) -> Bundle {
        guard requested == nil || requested == Bundle.main else { return requested! }
        return self.bundles[AppLanguage.current] ?? .main
    }

    /// For tests: there Foundation's initializer is visible beside the app's, so a bare
    /// `String(localized:)` is ambiguous. These run the app's.
    static func string(_ value: String.LocalizationValue) -> String {
        String(localized: value)
    }

    static func string(_ key: StaticString, defaultValue: String.LocalizationValue) -> String {
        String(localized: key, defaultValue: defaultValue)
    }
}

extension String {
    nonisolated init(
        localized keyAndValue: String.LocalizationValue,
        table: String? = nil,
        bundle: Bundle? = nil,
        locale: Locale = .current,
        comment: StaticString? = nil
    ) {
        // `Foundation::` picks Foundation's own initializer, which this one shadows.
        self = String.Foundation::init(
            localized: keyAndValue,
            table: table,
            bundle: LiveLocalization.bundle(for: bundle),
            locale: AppLanguage.current.locale,
            comment: comment
        )
    }

    nonisolated init(
        localized key: StaticString,
        defaultValue: String.LocalizationValue,
        table: String? = nil,
        bundle: Bundle? = nil,
        locale: Locale = .current,
        comment: StaticString? = nil
    ) {
        // `Foundation::` picks Foundation's own initializer, which this one shadows.
        self = String.Foundation::init(
            localized: key,
            defaultValue: defaultValue,
            table: table,
            bundle: LiveLocalization.bundle(for: bundle),
            locale: AppLanguage.current.locale,
            comment: comment
        )
    }
}

/// Puts a SwiftUI tree into the live interface language. `Text`, `Button`, `Label` and other
/// views that take a `LocalizedStringKey` translate through `\.locale`. With `rebuild`, the tree
/// is also recreated on a switch, so strings computed in `body` or kept in `@State` are made again.
private struct LiveLanguageModifier: ViewModifier {
    @ObservedObject private var observer = AppLanguageObserver.shared
    let rebuild: Bool

    func body(content: Content) -> some View {
        if self.rebuild {
            content
                .environment(\.locale, self.observer.language.locale)
                .id(self.observer.language)
        } else {
            content
                .environment(\.locale, self.observer.language.locale)
        }
    }
}

extension View {
    func mvLiveLanguage(rebuild: Bool = false) -> some View {
        self.modifier(LiveLanguageModifier(rebuild: rebuild))
    }
}
