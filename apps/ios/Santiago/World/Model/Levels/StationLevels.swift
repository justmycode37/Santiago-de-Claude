import Foundation

/// Which stations have levels to look at on the map.
nonisolated enum StationLevels {
    /// Stations that have a plan but no model (`StationLayout`), and whose floors' heights are known all the same (`measured` in engine/rust/crates/ways/src/file/derived.rs).
    static let measured: Set<String> = ["rail-8503016"]

    /// The model or the plan whose levels the map shows for a station, by its number; nil: neither, or nobody knows how high they lie.
    static func key(uic: String?) -> String? {
        uic.flatMap { u in
            Station3DCatalog.modelKey(for: u) ?? Station3DCatalog.uic(of: u).map(StationLayout.key)
                .flatMap { measured.contains($0) ? $0 : nil }
        }
    }
}
