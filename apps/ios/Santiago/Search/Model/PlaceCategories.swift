import Foundation

/// The shared catalogue resolves aliases to a canonical label.
nonisolated struct PlaceCategory: Decodable, Sendable {
    var label: String

    static func strippingNearPhrase(_ text: String) -> String {
        struct Near: Decodable { var text: String }
        let near: Near? = Rules.ask(.searchIntent, ["near": text])
        return near?.text ?? text
    }

    static func withoutNearPhrase(_ text: String) -> String {
        let stripped = strippingNearPhrase(text)
        return stripped.isEmpty ? text : stripped
    }

    static func match(_ text: String, whole: Bool = false) -> PlaceCategory? {
        struct Query: Encodable { var text: String, whole: Bool }
        let query = Query(text: text, whole: whole)
        return Rules.ask(.searchIntent, ["category": query])
    }
}
