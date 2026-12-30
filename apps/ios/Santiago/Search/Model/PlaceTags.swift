import Foundation

nonisolated enum PlaceTags {
    static func kind(for types: [String?]) -> SearchKind {
        let rows = types.compactMap { $0 }.map { SearchFlow.Feature(tag: "amenity:" + $0) }
        let facts: [SearchFlow.Description]? = SearchFlow.ask("features", rows)
        return facts?.first { $0.tagKind != .other }?.tagKind ?? .other
    }

    static func humanize(_ value: String) -> String {
        let facts: [SearchFlow.Description]? = SearchFlow.ask("features", [SearchFlow.Feature(tag: "amenity:" + value)])
        return facts?.first?.category ?? ""
    }

    static var skipKeys: [String] { SearchFlow.ask("skipKeys", true) ?? [] }
}
