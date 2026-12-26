import SwiftUI

/// Words the code knows only while it runs (a kind of place, a state such as "Open"), in the app's language.
nonisolated enum SearchWords {
    static func string(_ word: String) -> String {
        switch word {
        // (those of the tables the catalog does not find by itself, scripts/build-string-catalog.mjs)
        case "Monday": String(localized: "Monday")
        case "tomorrow": String(localized: "tomorrow")
        case "Trip": String(localized: "Trip")
        default: AppText.string(word)
        }
    }

    /// A grey line of parts ("Pharmacy · 120 m · Neuengasse 15"): each part that is one of the app's words in its language, the
    /// names and numbers between them as they are.
    static func line(_ s: String, stacked: Bool = false) -> String { join(parts(s), stacked: stacked) }

    /// The parts of such a line in the app's language. The one text with a " · " of its own stays whole.
    static func parts(_ s: String) -> [String] {
        let holiday = "Public holiday · hours may differ", held = "\u{1}"
        return s.replacingOccurrences(of: holiday, with: held).components(separatedBy: " · ").map { $0 == held ? string(holiday) : part($0) }
    }

    /// No line starts with a "·"; in very large text (`stacked`) each part has a line of its own.
    static func join(_ parts: [String], stacked: Bool = false) -> String { parts.joined(separator: stacked ? "\n" : "\u{A0}· ") }

    /// A day of the opening hours, "Monday: 08:00–12:00, 13:30–18:00".
    static func hours(_ line: String) -> (day: String, times: String) {
        let parts = line.split(separator: ": ", maxSplits: 1).map(String.init)
        return (string(parts[0]), parts.count > 1 ? parts[1].components(separatedBy: ", ").map(string).joined(separator: ", ") : "")
    }

    /// The short facts of a place on the map, "Fee CHF 1.00 · Eurokey" (the price is the data's own).
    static func facts(_ facts: [String]) -> String {
        join(facts.map { $0.hasPrefix("Fee ") ? String(localized: "Fee \(String($0.dropFirst(4)))") : string($0) })
    }

    /// One part: "Closed", "Pharmacy", "Tram, Bus", "Restaurant, Italian", "Closes 18:30", "Opens Mon 08:00".
    static func part(_ s: String) -> String {
        if s.first?.isNumber == true, s.hasSuffix(" m") || s.hasSuffix(" km") { return Distance.shown(kept: s) ?? s.replacingOccurrences(of: " ", with: "\u{A0}") } // (a number stays with its unit)
        if s.hasPrefix("Postcode ") { return String(localized: "Postcode \(String(s.dropFirst(9)))") }
        if s.hasPrefix("Closes ") { return String(localized: "Closes \(time(s.dropFirst(7)))") }
        if s.hasPrefix("Opens ") { return String(localized: "Opens \(time(s.dropFirst(6)))") }
        let several = s.components(separatedBy: ", ")
        if several.count > 1, several.allSatisfy({ PlaceKindWords.all.contains($0) || vehicles.contains($0) }) { return several.map(string).joined(separator: ", ") }
        return string(s)
    }
    private static let vehicles = Set(KanteSearch.modeWord.values)

    /// "18:30", "Mon 08:00", "tomorrow 08:00"
    private static func time(_ s: Substring) -> String { s.split(separator: " ").map { string(String($0)) }.joined(separator: " ") }
}

/// "Open · Closes 18:30": the state in its colour, the rest as the line it stands in.
enum OpenText {
    static func text(_ text: String, isOpen: Bool?, stacked: Bool = false) -> Text {
        let parts = SearchWords.parts(text).flatMap { $0.components(separatedBy: " · ") }, word = Text(verbatim: parts[0])
        // (nobody knows on a public holiday: the word is strong in the line's own colour)
        let state = isOpen.map { word.fontWeight(.semibold).foregroundStyle($0 ? Palette.open : Palette.alarm) } ?? word.fontWeight(.bold)
        return parts.count == 1 ? state : Text("\(state)\(Text(verbatim: SearchWords.join([""] + parts.dropFirst(), stacked: stacked)))")
    }
}

extension SavedRole {
    /// What is being set, as the search field says it.
    var searchPrompt: LocalizedStringKey {
        switch self {
        case .home: "Search for your home"
        case .work: "Search for your work"
        case .fav: "Search for a place to save"
        }
    }

    var icon: SearchIcon {
        switch self {
        case .home: .home
        case .work: .work
        case .fav: .star(symbol: nil)
        }
    }

    var word: LocalizedStringKey {
        switch self {
        case .home: "Home"
        case .work: "Work"
        case .fav: "Saved"
        }
    }
}

extension SavedPlace {
    /// Home and Work have theirs; a starred place the one you gave it.
    var searchIcon: SearchIcon { role == .fav ? .star(symbol: icon == SavedIcon.star ? nil : icon.map(SavedIcon.outline)) : role.icon }
    /// The system's symbol for it, for a widget.
    var symbol: String {
        switch role {
        case .home: AppSymbol.house
        case .work: "briefcase"
        case .fav: SavedIcon.outline(icon ?? SavedIcon.star)
        }
    }

    /// "Home", "Work", or what you call it.
    var title: Text { role == .fav ? Text(verbatim: label) : Text(role.word) }

    /// What it really is, where the title does not say it: the place set as Home, the full name of one you named.
    var detail: String { role == .fav && name == nil ? p.sub : label == p.title || role == .fav ? p.title : label }
}
