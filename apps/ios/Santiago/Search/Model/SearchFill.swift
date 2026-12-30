import Foundation

/// The arrow at the end of a row fills its name into the search box, to type on from there (apps/web/src/places.ts, "Suggestion fill
/// helpers").
nonisolated enum SearchFill {
    static func text(title: String, kind: SearchKind, typed: String) -> String {
        struct Fill: Encodable { var title: String, address: Bool, typed: String }
        let fill = Fill(title: title, address: kind == .address, typed: typed)
        return Rules.ask(.searchIntent, ["fill": fill]) ?? typed
    }

    static func place(kind: SearchKind, subtitle: String?) -> String? {
        guard kind == .address, let subtitle else { return nil }
        return Rules.ask(.searchIntent, ["town": subtitle])
    }

    static func isOn(_ text: String, street: String) -> Bool {
        Rules.ask(.searchIntent, ["street": ["text": text, "street": street]]) ?? false
    }

    static func with(place: String, street: String, text: String) -> String {
        Rules.ask(.searchIntent, ["street": ["text": text, "street": street, "place": place]]) ?? text
    }
}

/// The street the arrow filled in last, and where it is.
nonisolated struct FilledStreet: Equatable, Sendable {
    var street: String
    var place: String
}
