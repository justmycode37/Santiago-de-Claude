import Foundation

/// The interface languages the app is translated into. The web app offers every language Google Translate has; the native
/// app ships a String Catalog (Resources/Localizable.xcstrings) in English, German, French and Italian instead, so the
/// text stays on the device. `Settings.language` keeps one of these codes; nil follows the device.
nonisolated enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case en, de, fr, it

    var id: String { rawValue }

    /// The language's own name, as it is listed.
    var nativeName: String {
        switch self {
        case .en: return "English"
        case .de: return "Deutsch"
        case .fr: return "Français"
        case .it: return "Italiano"
        }
    }

    /// The language a saved code stands for; nil for none or one the app does not have (the device's is used).
    static func of(_ code: String?) -> AppLanguage? {
        guard let code else { return nil }
        return AppLanguage(rawValue: String(code.lowercased().prefix(2)))
    }

    /// The language the interface is in for these settings: the chosen one, else the device's if it is one of ours.
    static func effective(_ code: String?, preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        if let l = of(code) { return l }
        for p in preferred { if let l = of(p) { return l } }
        return .en
    }

    /// What to put in the environment's locale: the chosen language, or the device's own.
    static func locale(_ code: String?) -> Locale {
        of(code).map { Locale(identifier: $0.rawValue) } ?? Locale.autoupdatingCurrent
    }

    /// The bundle with the translations of a language, for text that is not in a SwiftUI view (`String(localized:)`).
    static func bundle(_ code: String?) -> Bundle {
        let language = effective(code)
        guard let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"), let bundle = Bundle(path: path) else { return .main }
        return bundle
    }
}

extension SettingsStore {
    /// A string of the catalog in the chosen language, for text that is not a SwiftUI `Text` literal (those follow the
    /// environment's locale by themselves).
    func t(_ key: String) -> String {
        String(localized: String.LocalizationValue(key), bundle: AppLanguage.bundle(settings.language))
    }
}
