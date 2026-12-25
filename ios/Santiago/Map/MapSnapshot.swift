import CoreLocation
import Foundation
import os
import UIKit

/// Keeps a lightweight JPEG of the last rendered map per style (`light`, `dark`, `satellite`) in `Library/Caches`,
/// preloaded off the main thread after launch so opening the Map page shows real land on its very first frame
/// while MapLibre and 3D settle behind it. Deleted whenever `MapModel.forgetPlace()` runs.
enum MapSnapshot {
    private nonisolated struct Entry: @unchecked Sendable {
        var meta: MapSnapshotMeta
        var image: UIImage
    }

    private nonisolated static let state = OSAllocatedUnfairLock<[String: Entry]>(initialState: [:])

    private nonisolated static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "map-snapshots", directoryHint: .isDirectory)
    }

    private nonisolated static func imageURL(for style: String) -> URL { folder.appending(path: "\(style).jpg") }
    private nonisolated static func metaURL(for style: String) -> URL { folder.appending(path: "\(style).json") }

    /// Preloads and pre-decodes the snapshot for `style` off the main thread so it is ready in RAM before the user taps Map.
    static func preload(style: MapStyle, near center: CLLocationCoordinate2D, zoom: Double) {
        let key = style.rawValue
        let now = Date().timeIntervalSince1970
        Task.detached(priority: .utility) {
            if let existing = state.withLock({ $0[key] }),
               existing.meta.matches(style: key, center: center, zoom: zoom, now: now) { return }
            guard let metaData = try? Data(contentsOf: metaURL(for: key)),
                  let meta = try? JSONDecoder().decode(MapSnapshotMeta.self, from: metaData),
                  meta.matches(style: key, center: center, zoom: zoom, now: now),
                  let imgData = try? Data(contentsOf: imageURL(for: key)),
                  let raw = UIImage(data: imgData) else { return }
            let decoded = raw.preparingForDisplay() ?? raw
            state.withLock { $0[key] = Entry(meta: meta, image: decoded) }
        }
    }

    /// Returns the matching in-memory (or fast disk fallback) snapshot image for the opening map curtain, else nil.
    static func cached(style: MapStyle, near center: CLLocationCoordinate2D, zoom: Double) -> UIImage? {
        let key = style.rawValue
        let now = Date().timeIntervalSince1970
        if let hit = state.withLock({ $0[key] }) {
            return hit.meta.matches(style: key, center: center, zoom: zoom, now: now) ? hit.image : nil
        }
        guard let metaData = try? Data(contentsOf: metaURL(for: key)),
              let meta = try? JSONDecoder().decode(MapSnapshotMeta.self, from: metaData),
              meta.matches(style: key, center: center, zoom: zoom, now: now),
              let imgData = try? Data(contentsOf: imageURL(for: key)),
              let img = UIImage(data: imgData) else { return nil }
        state.withLock { $0[key] = Entry(meta: meta, image: img) }
        return img
    }

    /// Captures the rendered map view quickly on the main thread, then JPEG-encodes and writes to disk off the main thread.
    static func capture(from view: UIView, style: MapStyle, center: CLLocationCoordinate2D, zoom: Double, in3D: Bool) {
        let bounds = view.bounds
        guard bounds.width > 32, bounds.height > 32, view.window != nil else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(view.traitCollection.displayScale, 2.0)
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            view.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        let key = style.rawValue
        let meta = MapSnapshotMeta(style: key, lat: center.latitude, lon: center.longitude, zoom: zoom, in3D: in3D, savedAt: Date().timeIntervalSince1970)
        state.withLock { $0[key] = Entry(meta: meta, image: image) }
        Task.detached(priority: .utility) {
            guard let jpeg = image.jpegData(compressionQuality: 0.82),
                  let metaBytes = try? JSONEncoder().encode(meta) else { return }
            let dir = folder
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? jpeg.write(to: imageURL(for: key), options: .atomic)
            try? metaBytes.write(to: metaURL(for: key), options: .atomic)
        }
    }

    /// Removes all saved snapshots from memory and disk (called when location permission is revoked).
    static func forgetAll() {
        state.withLock { $0.removeAll() }
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
