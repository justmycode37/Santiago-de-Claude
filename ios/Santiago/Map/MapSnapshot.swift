import CoreLocation
import Foundation
import os
import UIKit

/// Keeps a lightweight JPEG of the last rendered map per style (`light`, `dark`, `satellite`) in `Library/Caches`,
/// preloaded and pre-decoded off the main thread after launch. Shown on opening the Map page ONLY if its full camera,
/// 2D/3D mode, style, view size, and insets match the opening live map exactly (zero jump, zero main-thread disk I/O).
/// Protected with first-unlock file protection, excluded from backups, generation-guarded against races with `forgetAll()`,
/// and deleted whenever location permission is revoked or search history is cleared/disabled.
enum MapSnapshot {
    private nonisolated struct Entry: @unchecked Sendable {
        var meta: MapSnapshotMeta
        var image: UIImage
    }

    private nonisolated struct StoreState: @unchecked Sendable {
        var generation = 0
        var entries: [String: Entry] = [:]
    }

    private nonisolated static let state = OSAllocatedUnfairLock<StoreState>(initialState: StoreState())
    /// Serializes disk writes and deletes off the main thread so `forgetAll()` cannot race with a detached capture write.
    private nonisolated static let ioLock = NSLock()

    private nonisolated static var defaultFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "map-snapshots", directoryHint: .isDirectory)
    }

    private nonisolated static func imageURL(for style: String, in folder: URL) -> URL { folder.appending(path: "\(style).jpg") }
    private nonisolated static func metaURL(for style: String, in folder: URL) -> URL { folder.appending(path: "\(style).json") }

    nonisolated static var currentGeneration: Int { state.withLock { $0.generation } }

    /// Preloads and pre-decodes the snapshot for `style` off the main thread so `cached(...)` does zero main-thread I/O.
    static func preload(style: MapStyle) {
        let key = style.rawValue
        let gen = currentGeneration
        let dir = defaultFolder
        Task.detached(priority: .userInitiated) {
            if state.withLock({ $0.entries[key] != nil }) { return }
            let loaded: (MapSnapshotMeta, Data)? = Self.withIOLock {
                guard state.withLock({ $0.generation == gen }) else { return nil }
                guard let metaData = try? Data(contentsOf: metaURL(for: key, in: dir)),
                      let meta = try? JSONDecoder().decode(MapSnapshotMeta.self, from: metaData),
                      let imgData = try? Data(contentsOf: imageURL(for: key, in: dir)) else { return nil }
                return (meta, imgData)
            }
            guard let (meta, imgData) = loaded, let raw = UIImage(data: imgData) else { return }
            let decoded = raw.preparingForDisplay() ?? raw
            state.withLock { s in
                guard s.generation == gen else { return }
                s.entries[key] = Entry(meta: meta, image: decoded)
            }
        }
    }

    /// Returns the preloaded in-memory snapshot if and only if it matches the exact opening camera, style, 2D/3D mode,
    /// view size, and insets. Performs zero main-thread disk I/O: if preload is not finished yet, returns `nil`.
    static func cached(style: MapStyle, in3D: Bool, center: CLLocationCoordinate2D, zoom: Double, heading: Double, pitch: Double,
                       size: CGSize, insets: UIEdgeInsets) -> UIImage? {
        let key = style.rawValue
        let now = Date().timeIntervalSince1970
        guard let hit = state.withLock({ $0.entries[key] }) else {
            StartBench.noteMapSnapshot("miss:not_loaded(\(key))")
            return nil
        }
        if let reason = hit.meta.mismatchReason(
            style: key, in3D: in3D, center: center, zoom: zoom, heading: heading, pitch: pitch,
            width: size.width, height: size.height,
            insetTop: insets.top, insetLeft: insets.left, insetBottom: insets.bottom, insetRight: insets.right,
            now: now
        ) {
            StartBench.noteMapSnapshot("miss:\(reason)")
            return nil
        }
        StartBench.noteMapSnapshot("hit")
        return hit.image
    }

    /// Captures the rendered map view when idle/backgrounding, then writes JPEG + metadata off-main with file protection,
    /// backup exclusion, and a generation check right before writing.
    static func capture(from view: UIView, style: MapStyle, in3D: Bool, center: CLLocationCoordinate2D, zoom: Double,
                        heading: Double, pitch: Double, insets: UIEdgeInsets) {
        let bounds = view.bounds
        guard bounds.width > 32, bounds.height > 32, view.window != nil else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(view.traitCollection.displayScale, 2.0)
        format.opaque = true
        var drew = false
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            drew = view.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        guard drew else { return }
        let key = style.rawValue
        let meta = MapSnapshotMeta(
            style: key, in3D: in3D, lat: center.latitude, lon: center.longitude, zoom: zoom,
            heading: heading, pitch: pitch, width: bounds.width, height: bounds.height,
            insetTop: insets.top, insetLeft: insets.left, insetBottom: insets.bottom, insetRight: insets.right,
            savedAt: Date().timeIntervalSince1970
        )
        let gen: Int = state.withLock { s in
            s.entries[key] = Entry(meta: meta, image: image)
            return s.generation
        }
        let dir = defaultFolder
        Task.detached(priority: .utility) {
            guard let jpeg = image.jpegData(compressionQuality: 0.82),
                  let metaBytes = try? JSONEncoder().encode(meta) else { return }
            _ = Self.writeFilesIfCurrent(jpeg: jpeg, metaBytes: metaBytes, styleKey: key, generation: gen, in: dir)
        }
    }

    /// Writes snapshot bytes only if `generation` is still current, applying first-unlock file protection and backup exclusion.
    @discardableResult
    nonisolated static func writeFilesIfCurrent(jpeg: Data, metaBytes: Data, styleKey: String, generation: Int, in folder: URL? = nil) -> Bool {
        let dir = folder ?? defaultFolder
        return Self.withIOLock {
            guard state.withLock({ $0.generation == generation }) else { return false }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            Self.excludeFromBackup(dir)
            let imgURL = imageURL(for: styleKey, in: dir)
            let mURL = metaURL(for: styleKey, in: dir)
            let opts: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            do {
                try jpeg.write(to: imgURL, options: opts)
                try metaBytes.write(to: mURL, options: opts)
                Self.excludeFromBackup(imgURL)
                Self.excludeFromBackup(mURL)
                return true
            } catch {
                return false
            }
        }
    }

    /// Removes all saved snapshots from memory immediately and from disk off-main, bumping generation to cancel in-flight writes.
    static func forgetAll(in folder: URL? = nil) {
        state.withLock { s in
            s.generation += 1
            s.entries.removeAll()
        }
        let dir = folder ?? defaultFolder
        Task.detached(priority: .utility) {
            Self.withIOLock {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    private nonisolated static func withIOLock<T>(_ body: () -> T) -> T {
        ioLock.lock()
        defer { ioLock.unlock() }
        return body()
    }

    private nonisolated static func excludeFromBackup(_ url: URL) {
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
    }
}
