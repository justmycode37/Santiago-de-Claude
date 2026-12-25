import MapLibre
import os
import UIKit

/// The ground of the map: swisstopo's in the app's colours, or its photos (scripts/build-map-style.mjs makes the files).
enum MapStyle: String {
    case light, dark, satellite

    private nonisolated static let jsonCache = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    init(_ theme: MapTheme) { self = theme.satellite ? .satellite : theme.dark ? .dark : .light }

    nonisolated var url: URL? { Bundle.main.url(forResource: "ground-\(rawValue)", withExtension: "json") }

    /// Reads the style JSON from the in-memory cache (populated off-main at launch) or falls back to disk.
    nonisolated var json: String {
        if let cached = Self.jsonCache.withLock({ $0[rawValue] }) { return cached }
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8)
        else { return Self.empty }
        Self.jsonCache.withLock { $0[rawValue] = text }
        return text
    }

    /// Pre-reads the active style JSON off the main thread so opening the Map page does zero file I/O on the main thread.
    static func preload(_ style: MapStyle) {
        if Self.jsonCache.withLock({ $0[style.rawValue] != nil }) { return }
        Task.detached(priority: .utility) { _ = style.json }
    }
    nonisolated static let empty = #"{"version":8,"sources":{},"layers":[]}"#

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
