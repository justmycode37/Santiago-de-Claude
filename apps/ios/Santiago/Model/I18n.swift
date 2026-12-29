import Foundation

/// Supported UI languages backed by `shared/i18n/{de,fr,it}.json` with English source strings.
nonisolated enum AppLanguage: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case system
    case en
    case de
    case fr
    case it

    var id: String { rawValue }

    var nativeLabel: String {
        switch self {
        case .system: return "Auto"
        case .en: return "English"
        case .de: return "Deutsch"
        case .fr: return "Français"
        case .it: return "Italiano"
        }
    }

    /// Resolves `.system` against a preferred language list (e.g. `Locale.preferredLanguages`).
    func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        guard self == .system else { return self }
        for code in preferredLanguages {
            let prefix = code.prefix(2).lowercased()
            switch prefix {
            case "de": return .de
            case "fr": return .fr
            case "it": return .it
            case "en": return .en
            default: continue
            }
        }
        return .en
    }
}

/// Lightweight localization engine backed by `shared/i18n/{de,fr,it}.json`.
/// Falls back cleanly to English source keys and interpolates `{1}`, `{2}`, `{3}` placeholders.
nonisolated struct I18n: Sendable {
    var language: AppLanguage
    private let catalogs: [AppLanguage: [String: String]]
    private let preferredLanguages: [String]

    init(
        language: AppLanguage = .system,
        catalogs: [AppLanguage: [String: String]] = [:],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) {
        self.language = language
        self.catalogs = catalogs
        self.preferredLanguages = preferredLanguages
    }

    /// Loads `de.json`, `fr.json`, and `it.json` from the given bundle.
    static func loadFromBundle(
        _ bundle: Bundle = .main,
        language: AppLanguage = .system,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> I18n {
        var catalogs: [AppLanguage: [String: String]] = [:]
        for lang in [AppLanguage.de, .fr, .it] {
            if let url = bundle.url(forResource: lang.rawValue, withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let dict = try? JSONDecoder().decode([String: String].self, from: data)
            {
                catalogs[lang] = dict
            }
        }
        return I18n(language: language, catalogs: catalogs, preferredLanguages: preferredLanguages)
    }

    var effectiveLanguage: AppLanguage {
        language.resolved(preferredLanguages: preferredLanguages)
    }

    /// Translates `key` and substitutes positional placeholders `{1}`, `{2}`, ...
    func t(_ key: String, _ args: String...) -> String {
        t(key, args: args)
    }

    func t(_ key: String, args: [String]) -> String {
        let resolved = effectiveLanguage
        let template: String
        if resolved == .en {
            template = key
        } else {
            template = catalogs[resolved]?[key] ?? key
        }
        guard !args.isEmpty else { return template }
        var output = template
        for (index, arg) in args.enumerated() {
            output = output.replacingOccurrences(of: "{\(index + 1)}", with: arg)
        }
        return output
    }
}
