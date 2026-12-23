import MapLibre
import Synchronization
import UIKit

/// The ground of the map: swisstopo's in the app's colours, or its photos (scripts/build-map-style.mjs makes the files).
nonisolated enum MapStyle: String, Sendable {
    case light, dark, satellite

    init(dark: Bool, satellite: Bool) { self = satellite ? .satellite : dark ? .dark : .light }
    @MainActor init(_ theme: MapTheme) { self.init(dark: theme.dark, satellite: theme.satellite) }

    private static let cache = Mutex<[MapStyle: String]>([:])

    var url: URL? { Bundle.main.url(forResource: "ground-\(rawValue)", withExtension: "json") }

    static func cached(_ style: MapStyle) -> String? {
        cache.withLock { $0[style] }
    }

    func loadJSON() -> String {
        if let hit = Self.cache.withLock({ $0[self] }) { return hit }
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8)
        else { return Self.empty }
        Self.cache.withLock { $0[self] = text }
        return text
    }

    static func warm(_ style: MapStyle) {
        guard cached(style) == nil else { return }
        Task.detached(priority: .userInitiated) { _ = style.loadJSON() }
    }

    var json: String {
        if PerfFlags.useOld {
            guard let url, let text = try? String(contentsOf: url, encoding: .utf8)
            else { return Self.empty }
            return text
        }
        return loadJSON()
    }
    static let empty = #"{"version":8,"sources":{},"layers":[]}"#

    /// What is seen before there is a map.
    var ground: UIColor {
        switch self {
        case .light: UIColor(hex: 0xF8F8F8)
        case .dark: UIColor(hex: 0x151515)
        case .satellite: UIColor(hex: 0x515151)
        }
    }

    /// The place in the file between the ground and its names: the layers' lines and areas lie right under it.
    static let shapes = "slot-shapes"
    /// A layer that begins at this zoom is never drawn.
    static let never: Float = 30

    /// The tiles seen lately stay on the phone, up to this much.
    static let kept: UInt = 300_000_000
}
