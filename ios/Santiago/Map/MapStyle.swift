import MapLibre
import UIKit

/// The ground of the map: swisstopo's in the web app's colours, or its photos (scripts/build-map-style.mjs makes the files).
enum MapStyle: String {
    case light, dark, satellite

    init(_ theme: MapTheme) { self = theme.satellite ? .satellite : theme.dark ? .dark : .light }

    var url: URL? { Bundle.main.url(forResource: "ground-\(rawValue)", withExtension: "json") }

    var json: String {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8)
        else { return Self.empty }
        return text
    }

    /// The layers that go while a journey is drawn as on a plan: names, rails, houses (`TRANSIT_HIDE` in the web's src/app/overlays.ts).
    var hides: Set<String> {
        if let hit = Self.hiding[self] { return hit }
        let file = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(File.self, from: $0) }
        let all = Set(file?.metadata.hides ?? [])
        Self.hiding[self] = all
        return all
    }
    private static var hiding: [MapStyle: Set<String>] = [:]
    private nonisolated struct File: Decodable {
        struct Metadata: Decodable {
            var hides: [String]
            enum CodingKeys: String, CodingKey { case hides = "journey-hides" }
        }
        var metadata: Metadata
    }

    static let empty = #"{"version":8,"sources":{},"layers":[]}"#

    /// What is seen before there is a map.
    var ground: UIColor {
        switch self {
        case .light: UIColor(hex: 0xFCFCFC)
        case .dark: UIColor(hex: 0x101319)
        case .satellite: UIColor(hex: 0xBBBBBB)
        }
    }

    /// The source of swisstopo's vector tiles in the files.
    static let base = "base_v1.0.0"
    /// The source of the satellite's pictures in its file.
    nonisolated static let pictures = "swissimage_wmts"

    /// The place in the file between the ground and its names: the layers' lines and areas lie right under it.
    static let shapes = "slot-shapes"
    /// A layer that begins at this zoom is never drawn.
    static let never: Float = 30

    /// The tiles seen lately stay on the phone, up to this much.
    static let kept: UInt = 300_000_000
}
