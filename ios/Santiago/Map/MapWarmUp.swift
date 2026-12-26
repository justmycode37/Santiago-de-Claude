import CoreLocation
import MapLibre
import UIKit

/// MapLibre makes the programs for the graphics chip from their source when it first needs them, on the main thread: on a new
/// installation the first zoom out would stand still for up to a second. iOS keeps what was made once, whoever asked for it:
/// so right after the first map a few small pictures at other zooms are drawn, on a thread of their own, and thrown away.
final class MapWarmUp {
    private static let key = "santiago.map.warm", zooms = [12.5, 9.5, 14.5, 16.5, 6.5]
    private var shot: MLNMapSnapshotter?

    /// Another build of the app or of iOS starts with nothing.
    private static var version: String {
        "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "")|\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    static var isDue: Bool { UserDefaults.standard.string(forKey: key) != version }

    /// As sharp as the map itself: MapLibre has the screen's scale written into its programs, and iOS keeps each by all it was made with.
    private static var scale: CGFloat { max(1, UITraitCollection.current.displayScale) }

    // MARK: Before the first map

    /// The first map cannot show anything without them. On a new installation they are made while another page is on show, by one small picture of the ground's
    /// own layers with nothing to fetch (`MapStyle.toPrepare`). The map behind that page waits for it (`MapHost.makeInSteps`); one that is asked for does not.
    /// - Returns: whether they are being made now
    static func prepare(_ style: MapStyle, zoom: Double, pitch: Double) -> Bool {
        if isPreparing { return true }
        guard isDue, UserDefaults.standard.string(forKey: preparedKey) != version, !MapModel.isSparing, let url = style.url else { return false }
        isPreparing = true
        Task {
            defer { isPreparing = false }
            guard let file = await written(url) else { return }
            if await draws(file, zoom: zoom, pitch: pitch) { UserDefaults.standard.set(version, forKey: preparedKey) }
        }
        return true
    }
    private(set) static var isPreparing = false
    private static let preparedKey = "santiago.map.prepared"
    /// (nobody cancels it, nor lets go of it before it is done: MapLibre would have the main thread wait for its own until then)
    private static var first: MLNMapSnapshotter?

    /// Draws the style in this file once, where its land is.
    static func draws(_ file: URL, zoom: Double, pitch: Double) async -> Bool {
        let size = CGSize(width: 64, height: 64)
        let camera = MLNMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: 0, longitude: 0), altitude: MLNAltitudeForZoomLevel(zoom, pitch, 0, size), pitch: pitch, heading: 0)
        let options = MLNMapSnapshotOptions(styleURL: file, camera: camera, size: size)
        options.scale = scale
        options.showsLogo = false
        options.showsAttribution = false
        let s = MLNMapSnapshotter(options: options)
        first = s
        defer { first = nil }
        return await withCheckedContinuation { (go: CheckedContinuation<Bool, Never>) in s.start { picture, _ in go.resume(returning: picture != nil) } }
    }

    @concurrent nonisolated static func written(_ style: URL) async -> URL? {
        guard let json = try? Data(contentsOf: style), let land = MapStyle.toPrepare(json) else { return nil }
        let file = URL.temporaryDirectory.appending(path: "santiago-\(style.lastPathComponent)")
        do { try land.write(to: file, options: .atomic) } catch { return nil }
        return file
    }

    // MARK: After it

    func run(_ style: MapStyle, round c: CLLocationCoordinate2D) async {
        // (its pictures fetch tiles nobody has asked for: not with little data to use)
        guard Self.isDue, let url = style.url, await !MapKeep.isDear() else { return }
        for zoom in Self.zooms {
            let size = CGSize(width: 200, height: 200)
            let camera = MLNMapCamera(lookingAtCenter: c, altitude: MLNAltitudeForZoomLevel(zoom, 0, c.latitude, size), pitch: 0, heading: 0)
            let options = MLNMapSnapshotOptions(styleURL: url, camera: camera, size: size)
            options.scale = Self.scale
            options.showsLogo = false
            options.showsAttribution = false
            let s = MLNMapSnapshotter(options: options)
            shot = s
            let done = await withCheckedContinuation { (go: CheckedContinuation<Bool, Never>) in s.start { picture, _ in go.resume(returning: picture != nil) } }
            guard done else { return } // (no network, or the app went to the background: next time)
        }
        shot = nil
        UserDefaults.standard.set(Self.version, forKey: Self.key)
    }

    #if DEBUG
    /// As on a new installation, for the meter.
    static func forget() {
        for k in [key, preparedKey] { UserDefaults.standard.removeObject(forKey: k) }
        for d in [FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]] {
            for f in (try? FileManager.default.subpathsOfDirectory(atPath: d.path)) ?? [] where f.hasSuffix("com.apple.metal") { try? FileManager.default.removeItem(at: d.appending(path: f)) }
        }
    }
    #endif
}
