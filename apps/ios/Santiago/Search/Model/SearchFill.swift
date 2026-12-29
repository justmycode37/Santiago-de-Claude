import Foundation

/// The arrow at the end of a row fills its name into the search box, to type on from there (apps/web/src/places.ts, "Suggestion fill
/// helpers").
nonisolated enum SearchFill {
    private static let houseNumber = Rx(
        #"^(.*\S)\s+([0-9]+(?:\s?(?:bis|ter|quater)|[a-z])?(?:\s*[./,-]\s*[0-9]*[a-z]?)*)\z"#,
        ignoringCase: true
    )
    private static let digits = Rx("[0-9]+"), letter = Rx(#"\p{L}"#), postcodeTown = Rx(#"^[0-9]{4} \S"#),
                       numberOnly = Rx(
                           #"^ ?[0-9]+ ?[a-z]?\z"#,
                           ignoringCase: true
                       )

    private static func norm(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    private static func numbers(_ s: String) -> [String] {
        digits.all(s).compactMap { $0[0] }
    }

    /// What the arrow puts into the box: the name and a space; of an address only its street, for the number to be typed,
    /// unless a number was typed already.
    static func text(title: String, kind: SearchKind, typed: String) -> String {
        let name = norm(title)
        if name.isEmpty { return typed }
        if kind == .address, let street = houseNumber.exec(name)?[1], street.utf16.count >= 2, letter.test(street) {
            let inStreet = numbers(street), mine = numbers(typed)
            let hasOwn = mine.count > inStreet.count || zip(mine, inStreet).contains { !$1.hasPrefix($0) }
            if !hasOwn { return "\(street) " }
        }
        return "\(name) "
    }

    /// The postcode and town of an address row ("8001 Zürich"), remembered with a filled street so that a number typed after
    /// it is looked for there.
    static func place(kind: SearchKind, subtitle: String?) -> String? {
        let t = norm(subtitle ?? "")
        return kind == .address && postcodeTown.test(t) ? t : nil
    }

    static func isOn(_ text: String, street: String) -> Bool {
        let st = norm(street).lowercased()
        return !st.isEmpty && norm(text).lowercased().hasPrefix(st)
    }

    /// "Bahnhofstrasse 10" with the town of the street that was filled in: "Bahnhofstrasse 10 8001 Zürich".
    static func with(place: String, street: String, text: String) -> String {
        let t = norm(text), st = norm(street)
        guard t.count > st.count, isOn(t, street: st),
              numberOnly.test(String(t.dropFirst(st.count))) else { return text }
        return "\(t) \(place)"
    }
}

/// The street the arrow filled in last, and where it is.
nonisolated struct FilledStreet: Equatable, Sendable {
    var street: String
    var place: String
}
