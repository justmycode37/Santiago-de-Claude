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
    static var version: String {
        "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "")|\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    static var isDue: Bool { UserDefaults.standard.string(forKey: key) != version }

    /// As sharp as the map itself, which MapLibre draws at the screen's own scale: it has that number written into its programs, and iOS keeps each by all it was made with.
    static var scale: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.nativeScale }.max() ?? 3
    }

    func run(_ style: MapStyle, round c: CLLocationCoordinate2D) async {
        // (its pictures fetch tiles nobody has asked for: not with little data to use)
        guard Self.isDue, let url = style.url, await !MapKeep.isDear() else { return }
        for zoom in Self.zooms {
            let size = CGSize(width: 200, height: 200)
            let camera = MLNMapCamera(
                lookingAtCenter: c,
                altitude: MLNAltitudeForZoomLevel(zoom, 0, c.latitude, size),
                pitch: 0,
                heading: 0
            )
            let options = MLNMapSnapshotOptions(styleURL: url, camera: camera, size: size)
            options.scale = Self.scale
            options.showsLogo = false
            options.showsAttribution = false
            let s = MLNMapSnapshotter(options: options)
            shot = s
            let done = await withCheckedContinuation { (go: CheckedContinuation<Bool, Never>) in s.start { picture, _ in
                go.resume(returning: picture != nil)
            } }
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
                for f in (try? FileManager.default.subpathsOfDirectory(atPath: d.path)) ?? []
                    where f
                    .hasSuffix("com.apple.metal") { try? FileManager.default.removeItem(at: d.appending(path: f)) }
            }
        }
    #endif
}
