import MapLibre
import UIKit

/// The ground of the map: swisstopo's in the app's colours, or its photos (scripts/build-map-style.mjs makes the files).
enum MapStyle: String {
    case light, dark, satellite

    init(_ theme: MapTheme) { self = theme.satellite ? .satellite : theme.dark ? .dark : .light }

    var url: URL? { Bundle.main.url(forResource: "ground-\(rawValue)", withExtension: "json") }

    var json: String {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8)
        else { return Self.empty }
        return text
    }
    static let empty = #"{"version":8,"sources":{},"layers":[]}"#

    /// What is seen before there is a map.
    var ground: UIColor {
        switch self {
        case .light: UIColor(hex: 0xF8F8F8)
        case .dark: UIColor(hex: 0x151515)
        case .satellite: UIColor(hex: 0x5A6A54) // (BEYOND in scripts/build-map-style.mjs)
        }
    }

    /// The source of the satellite's pictures in its file.
    nonisolated static let pictures = "swissimage_wmts"

    /// The place in the file between the ground and its names: the layers' lines and areas lie right under it.
    static let shapes = "slot-shapes"
    /// The first layer that does not belong to the picture of the ground. The drawn map's has its roads and tracks in it, as the world's own pages do; over the photos they
    /// are lines, and the world draws its own.
    /// - Parameter ours: the layers' lines and areas
    static func overGround(_ layers: [MLNStyleLayer], ours: Set<String> = []) -> MLNStyleLayer? {
        let hasPhotos = layers.contains { $0 is MLNRasterStyleLayer }
        return layers.first { $0.identifier == shapes || ours.contains($0.identifier) || $0 is MLNSymbolStyleLayer || hasPhotos && $0 is MLNLineStyleLayer }
    }
    /// A layer that begins at this zoom is never drawn.
    static let never: Float = 30

    /// The tiles seen lately stay on the phone, up to this much.
    static let kept: UInt = 300_000_000
}

extension MapStyle {
    /// The style's own areas, lines and names over a land of three shapes, all at every zoom, with nothing to fetch. MapLibre makes a program for each set of
    /// properties that depend on what is drawn: who draws this has the ground's own ones made (`MapWarmUp`). Not those of its photos and patterns.
    nonisolated static func toPrepare(_ json: Data) -> Data? {
        guard var style = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any], let layers = style["layers"] as? [[String: Any]] else { return nil }
        style["layers"] = layers.compactMap { layer -> [String: Any]? in
            var layer = layer, layout = layer["layout"] as? [String: Any] ?? [:]
            let paint = layer["paint"] as? [String: Any] ?? [:]
            switch layer["type"] as? String {
            case "background": return layer
            case "fill", "line": guard paint["fill-pattern"] == nil, paint["line-pattern"] == nil else { return nil }
            case "symbol":
                guard layout["text-field"] != nil else { return nil }
                layout["icon-image"] = nil
                // (iOS draws this one itself; the letters of others would come from the network)
                layout["text-field"] = "\u{4E2D}"
                (layout["text-allow-overlap"], layout["text-ignore-placement"]) = (true, true)
            default: return nil
            }
            for k in ["source-layer", "filter", "minzoom", "maxzoom"] { layer[k] = nil }
            (layer["source"], layer["layout"]) = ("land", layout)
            return layer
        }
        func shape(_ type: String, _ at: [Any]) -> [String: Any] { ["type": "Feature", "properties": [String: Any](), "geometry": ["type": type, "coordinates": at] as [String: Any]] }
        let shapes = [shape("Polygon", [[[-1, -1], [1, -1], [1, 1], [-1, 1], [-1, -1]]]), shape("LineString", [[-1, 0], [1, 0]]), shape("Point", [0, 0])]
        style["sources"] = ["land": ["type": "geojson", "data": ["type": "FeatureCollection", "features": shapes] as [String: Any]] as [String: Any]]
        (style["sprite"], style["glyphs"]) = (nil, nil)
        return try? JSONSerialization.data(withJSONObject: style)
    }
}
