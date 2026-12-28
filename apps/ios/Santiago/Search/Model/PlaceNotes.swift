import Foundation
import NaturalLanguage

/// What is said of a place on the map in whole sentences, on its card: some are the app's own (tools/build-toilets.mts, build-osm.mts and
/// build-map-places.mts write them in English), the others were written by a city or by people who map, in their language.
nonisolated enum PlaceNotes {
    /// The app's own: the string catalog has them from here.
    static let all: Set<String> = [
        "The toilet of this place, in or by the building.",
        "Staffed mountain hut: a toilet for guests is assumed, it is not mapped.",
        "Anyone may use this toilet without buying anything while the business is open.",
        "Shown at the middle of the station, the exact spot is not recorded.",
        "Free for customers.",
        "Drinking water of this shelter.",
        "Drinking water of this watering trough.",
        "Drinking water of this water point.",
        "Drinking water of this campsite.",
        "Drinking water of this caravan site.",
        "Drinking water of this picnic site.",
        "Drinking water of this well.",
        "Drinking water of this spring.",
        "Drinking water of this rest area.",
        "Showers of this toilet.",
        "Showers of this public bath.",
        "Showers of this mountain hut.",
        "Showers of this unstaffed hut.",
        "Showers of this campsite.",
        "Showers of this caravan site.",
        "Showers of this marina.",
        "Showers of this sports centre.",
        "Showers of this bathing place.",
        "Showers of this lido.",
    ]

    /// The app's own sentences in its language, the others as they were written; "" where nothing is said ("-"). What ends with a full stop
    /// has its own line.
    static func shown(_ s: String) -> String {
        guard s.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return s.components(separatedBy: " · ").reduce("") { said, part in
            said + (said.isEmpty ? "" : said.last.map(".!?…".contains) == true ? "\n" : " · ") +
                (all.contains(part) ? AppText.string(part) : part)
        }
    }

    /// "-1;0" → "−1, 0": floors as OpenStreetMap has them, with the sign the app writes everywhere (`QuayText.level`).
    static func floors(_ s: String, isRightToLeft: Bool = AppText.language.isRightToLeft) -> String {
        s.split(separator: ";").map { part in
            let floor = part.trimmingCharacters(in: .whitespaces)
            return SignedNumber.kept(
                floor.hasPrefix("-") ? "−\(floor.dropFirst())" : floor,
                isRightToLeft: isRightToLeft
            )
        }.joined(separator: ", ")
    }

    /// `about` without what is nothing but opening hours ("Mo. - Fr. 08:00 - 17:00 Uhr"), for a place whose hours have their own row.
    static func withoutHours(_ about: String) -> String {
        about.components(separatedBy: " · ").filter { !isOnlyHours($0) }.joined(separator: " · ")
    }

    private static let hourWords: Set<String> = [
        "öffnungszeiten", "geöffnet", "offen", "täglich", "uhr", "mo", "di", "mi", "do", "fr", "sa", "so",
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag",
        "horaire", "horaires", "ouvert", "lu", "ma", "me", "je", "ve", "lundi", "mardi", "mercredi", "jeudi",
        "vendredi",
        "samedi", "dimanche",
        "orari", "orario", "aperto", "gi", "lunedì", "martedì", "mercoledì", "giovedì", "venerdì", "sabato", "domenica",
    ]
    private static let between: Set<String> = ["von", "bis", "und", "de", "à", "au", "et", "dalle", "alle", "e", "h"]

    private static func isOnlyHours(_ s: String) -> Bool {
        let words = Set(s.lowercased().split { !$0.isLetter }.map(String.init))
        return s.contains(#/\d{1,2}[.:]\d{2}/#) && !words.isDisjoint(with: hourWords) && words
            .isSubset(of: hourWords.union(between))
    }

    /// The others, where they are surely in another language than the app: these can be translated. A few words ("Marktplatz") say too little
    /// to be sure. (Off the main actor: the first time iOS loads what it knows of the languages.)
    @concurrent
    static func foreign(_ notes: [String], language: String = AppText.language.tag) async -> String? {
        let own = notes.flatMap { $0.components(separatedBy: " · ") }
            .filter { !all.contains($0) && $0.contains(where: \.isLetter) }.joined(separator: "\n")
        guard !own.isEmpty else { return nil }
        let r = NLLanguageRecognizer()
        r.processString(own)
        guard let (found, sure) = r.languageHypotheses(withMaximum: 1).first, sure >= 0.8 else { return nil }
        return Locale.Language(identifier: found.rawValue).languageCode == Locale.Language(identifier: language)
            .languageCode ? nil : own
    }
}
