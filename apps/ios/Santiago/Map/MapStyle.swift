import MapLibre
import UIKit

/// The ground of the map: swisstopo's in the app's colours, or its photos (scripts/build-map-style.mjs makes the files).
enum MapStyle: String {
    case light, dark, satellite

    init(_ theme: MapTheme) {
        self = theme.satellite ? .satellite : theme.dark ? .dark : .light
    }

    var url: URL? { Bundle.main.url(forResource: "ground-\(rawValue)", withExtension: "json") }

    var json: String {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8)
        else { return Self.empty }
        return text
    }
    static let empty = #"{"version":8,"sources":{},"layers":[]}"#

    /// Anchor for custom shapes and the 3D world. No ground source or paint.
    static let overlays = #"{"version":8,"sources":{},"layers":[{"id":"slot-shapes","type":"background","layout":{"visibility":"none"}}]}"#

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
    /// A layer that begins at this zoom is never drawn.
    static let never: Float = 30

    /// The tiles seen lately stay on the phone, up to this much.
    static let kept: UInt = 300_000_000
}
