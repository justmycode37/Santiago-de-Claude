import Foundation

/// The layout of a station without a 3D model (`stations3d/layouts/<first five digits>.json`): platforms, tracks,
/// stairs and roofs as mapped, at schematic heights, with no walking graph. Its key is "rail-<uic>"
/// (station-route.ts `loadRailLayout`).
nonisolated enum StationLayout {
    static func isKey(_ key: String) -> Bool {
        key.range(of: #"^rail-85\d{5}$"#, options: .regularExpression) != nil
    }
    static func key(uic: String) -> String {
        "rail-\(uic)"
    }
    static func uic(ofKey key: String) -> String? {
        isKey(key) ? String(key.dropFirst(5)) : nil
    }
    /// The file a station's layout is in.
    static func pack(ofUic uic: String) -> String {
        "layouts/\(uic.prefix(5)).json"
    }

    /// What is said of how a layout is drawn. (Put into words when it is shown: the language can change while the layout is kept.)
    enum Note: String, Codable, Hashable, Sendable {
        case outline, kerb, axis, length, paving, none, swissTLM3D, heights, construction

        var text: String {
            switch self {
            case .outline: String(localized: "Mapped platform outlines")
            case .kerb: String(localized: "Platform edges shown at schematic width")
            case .axis: String(localized: "Mapped platform lines shown at schematic width")
            case .length: String(localized: "ATLAS platform length · Position and width schematic")
            case .paving: String(localized: "Trackside paving traced from aerial imagery · Platform boundary unknown")
            case .none: String(localized: "Platform outlines unavailable · Boarding locations shown")
            case .swissTLM3D: String(localized: "Includes swissTLM3D")
            case .heights: String(localized: "Heights are schematic")
            case .construction: String(localized: "Includes track mapped under construction")
            }
        }
    }

    static func decode(_ data: Data, uic: String) throws -> (Station3D.Model, Station3D.Solid) {
        struct Layout: Decodable {
            var model: Station3D.Model
            var solid: Station3D.Solid
        }
        let layout = try StationScriptPayload.decode(Layout.self, from: data, key: uic, kind: .layout)
        return (layout.model, layout.solid)
    }
}
