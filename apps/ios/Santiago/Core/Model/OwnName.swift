import Foundation

/// A name that is made of the app's own words, for a place that has none: a toilet, a platform, a pin. Kept is what it is made of, and
/// the text is looked up each time it is shown, so that a card, a saved place and a recent search are in the language of the app.
nonisolated enum OwnName: Hashable, Codable, Sendable {
    /// What it is: "Public toilet".
    case kind(word: String)
    /// What it is and whose: "Pharmacy (Amavita)".
    case kindOf(word: String, name: String)
    /// "Bern, platform 7", "Zytglogge, bay B"
    case platform(stop: String, ref: String, of: QuayText.Kind)
    /// "Dropped pin"
    case pin
    /// "Start of hike", "Start of Oeschinensee"
    case start(hike: String?)

    /// The name the engine gave a place, where it is only its kind; nil for a name of its own.
    init?(engine name: String, category: String) {
        guard !category.isEmpty else { return nil }
        if name == category { self = .kind(word: category); return }
        guard name.hasPrefix("\(category) ("), name.hasSuffix(")") else { return nil }
        self = .kindOf(word: category, name: String(name.dropFirst(category.count + 2).dropLast()))
    }

    // (the language is said here: the short `String(localized:)` that knows it is not part of what the logic tests compile)
    var shown: String {
        switch self {
        case .kind(let word): AppText.string(word)
        case .kindOf(let word, let name): "\(AppText.string(word)) (\(name))"
        case .platform(let stop, let ref, .platform): String(
                localized: "\(stop), platform \(ref)",
                bundle: AppText.bundle,
                locale: AppText.locale
            )
        case .platform(let stop, let ref, .bay): String(
                localized: "\(stop), bay \(ref)",
                bundle: AppText.bundle,
                locale: AppText.locale
            )
        case .platform(let stop, let ref, .pier): String(
                localized: "\(stop), pier \(ref)",
                bundle: AppText.bundle,
                locale: AppText.locale
            )
        case .pin: String(localized: "Dropped pin", bundle: AppText.bundle, locale: AppText.locale)
        case .start(let hike): if let hike { String(
                localized: "Start of \(hike)",
                bundle: AppText.bundle,
                locale: AppText.locale
            ) } else { String(localized: "Start of hike", bundle: AppText.bundle, locale: AppText.locale) }
        }
    }

    /// The same whatever the language: what is kept and compared.
    var english: String {
        switch self {
        case .kind(let word): word
        case .kindOf(let word, let name): "\(word) (\(name))"
        case .platform(let stop, let ref, let kind): "\(stop), \(kind.rawValue) \(ref)"
        case .pin: "Dropped pin"
        case .start(let hike): "Start of \(hike ?? "hike")"
        }
    }
}
