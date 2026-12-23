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
    static func line(_ s: String) -> String { s.components(separatedBy: " · ").map(part).joined(separator: " · ") }

    /// One part: "Closed", "Pharmacy", "Tram, Bus", "Restaurant, Italian", "Closes 18:30", "Opens Mon 08:00".
    static func part(_ s: String) -> String {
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
struct OpenText: View {
    let text: String
    let isOpen: Bool?

    static func text(_ text: String, isOpen: Bool?) -> Text {
        let parts = text.components(separatedBy: " · ")
        let state = Text(verbatim: SearchWords.string(parts[0])).fontWeight(.semibold)
            .foregroundStyle(isOpen.map { $0 ? AnyShapeStyle(Palette.live) : AnyShapeStyle(Palette.alert) } ?? AnyShapeStyle(.secondary))
        let rest = parts.dropFirst().map(SearchWords.part)
        return rest.isEmpty ? state : Text("\(state)\(Text(verbatim: " · " + rest.joined(separator: " · ")))")
    }

    var body: some View { Self.text(text, isOpen: isOpen) }
}

extension SavedRole {
    /// What is being set, as the head of the search and its field say it.
    var setTitle: LocalizedStringKey {
        switch self {
        case .home: "Set your home"
        case .work: "Set your work"
        case .fav: "Save a place"
        }
    }

    var searchPrompt: LocalizedStringKey {
        switch self {
        case .home: "Search for your home"
        case .work: "Search for your work"
        case .fav: "Search for a place to save"
        }
    }

    var icon: SearchIcon {
        switch self {
        case .home: SearchIcon(symbol: "house.fill", tint: .navy)
        case .work: SearchIcon(symbol: "briefcase.fill", tint: .navy)
        case .fav: SearchIcon(symbol: SavedIcon.star, tint: .sun)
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
    var searchIcon: SearchIcon { SearchIcon(symbol: role == .fav ? icon ?? SavedIcon.star : role.icon.symbol, tint: role.icon.tint) }

    /// "Home", "Work", or what you call it.
    var title: Text { role == .fav ? Text(verbatim: label) : Text(role.word) }

    /// What it really is, where the title does not say it: the place set as Home, the full name of one you named.
    var detail: String { role == .fav && name == nil ? p.sub : label == p.title || role == .fav ? p.title : label }
}
