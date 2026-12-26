import CoreLocation
import MapLibre
import os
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

    // MARK: Cold-start off-main shader prewarm (100% offline, zero network)

    private final class ColdWarmDelegate: NSObject, MLNMapSnapshotterDelegate {
        func mapSnapshotter(_ snapshotter: MLNMapSnapshotter, didFinishLoading style: MLNStyle) {
            let img = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { ctx in
                UIColor.gray.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            }
            style.setImage(img, forName: "p")
        }
    }

    /// 100% in-app GeoJSON style with zero network URLs: exercises background, solid/data-driven/pattern fill,
    /// solid/data-driven/dashed-SDF line, circle, and symbol-icon Metal shaders on MapLibre's background render thread.
    nonisolated static let offlineStyleJSON = """
    {"version":8,"sources":{"w":{"type":"geojson","data":{"type":"FeatureCollection","features":[\
    {"type":"Feature","properties":{"c":"#E9EFE6","o":0.4},"geometry":{"type":"Polygon","coordinates":[[[-1,-1],[1,-1],[1,1],[-1,1],[-1,-1]]]}},\
    {"type":"Feature","properties":{"c":"#C6C6C6","w":2.0},"geometry":{"type":"LineString","coordinates":[[-1,0],[1,0]]}},\
    {"type":"Feature","properties":{"c":"#176B87"},"geometry":{"type":"Point","coordinates":[0,0]}}]}}},\
    "layers":[\
    {"id":"bg","type":"background","paint":{"background-color":"#F8F8F8"}},\
    {"id":"f1","type":"fill","source":"w","paint":{"fill-color":"#E9EFE6","fill-antialias":true}},\
    {"id":"f2","type":"fill","source":"w","paint":{"fill-color":["get","c"],"fill-opacity":["get","o"]}},\
    {"id":"fp","type":"fill","source":"w","paint":{"fill-pattern":"p","fill-opacity":0.5}},\
    {"id":"l1","type":"line","source":"w","paint":{"line-color":"#C6C6C6","line-width":2,"line-blur":0.4}},\
    {"id":"l2","type":"line","source":"w","paint":{"line-color":["get","c"],"line-width":["get","w"],"line-blur":0.4}},\
    {"id":"l3","type":"line","source":"w","paint":{"line-color":"#7A7A7A","line-width":2,"line-dasharray":[2,2]}},\
    {"id":"c1","type":"circle","source":"w","paint":{"circle-color":["get","c"],"circle-radius":4}},\
    {"id":"s1","type":"symbol","source":"w","layout":{"icon-image":"p","icon-allow-overlap":true}}]}
    """

    private static var coldTask: Task<Void, Never>?
    private static var coldShot: MLNMapSnapshotter?
    private static var coldDelegate: ColdWarmDelegate?
    private static var coldDone = false
    static var isPrewarming: Bool { coldTask != nil }

    /// On a fresh install / cleared Metal cache (`isDue`), renders a single 64×64 @1x off-screen snapshot from the
    /// bundled offline GeoJSON style on MapLibre's background render thread so Metal compiles MapLibre's shaders off
    /// the main thread before `MLNMapView` draws. Uses zero network, skips Low Power Mode / serious thermal states,
    /// and cancels immediately if the user taps Map early.
    static func startColdPrewarm(pitch: Double) {
        let p = ProcessInfo.processInfo
        guard isDue, !coldDone, coldTask == nil,
              !p.isLowPowerModeEnabled,
              p.thermalState != .serious, p.thermalState != .critical else { return }
        coldTask = Task {
            defer {
                coldShot = nil
                coldDelegate = nil
                coldTask = nil
                coldDone = true
            }
            let url = URL.temporaryDirectory.appending(path: "santiago-shader-warm.json")
            let wrote: Bool = await Task.detached(priority: .utility) {
                if !FileManager.default.fileExists(atPath: url.path) {
                    guard (try? Data(Self.offlineStyleJSON.utf8).write(to: url, options: .atomic)) != nil else { return false }
                }
                return true
            }.value
            guard wrote, !Task.isCancelled else { return }
            await StartBench.spanAsync("map_cold_prewarm") {
                let size = CGSize(width: 64, height: 64)
                let origin = CLLocationCoordinate2D(latitude: 0, longitude: 0)
                let camera = MLNMapCamera(lookingAtCenter: origin, altitude: MLNAltitudeForZoomLevel(8, pitch, 0, size), pitch: pitch, heading: 0)
                let options = MLNMapSnapshotOptions(styleURL: url, camera: camera, size: size)
                options.scale = 1
                options.showsLogo = false
                options.showsAttribution = false
                let s = StartBench.span("map_cold_prewarm_init") { MLNMapSnapshotter(options: options) }
                let del = ColdWarmDelegate()
                s.delegate = del
                coldDelegate = del
                coldShot = s
                let gate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
                let finished = OSAllocatedUnfairLock<Bool>(initialState: false)
                let resumeOnce: @Sendable () -> Void = {
                    let cont = gate.withLock { c -> CheckedContinuation<Void, Never>? in
                        let already = finished.withLock { f -> Bool in
                            let was = f
                            f = true
                            return was
                        }
                        if already { return nil }
                        let out = c
                        c = nil
                        return out
                    }
                    cont?.resume()
                }
                await withTaskCancellationHandler {
                    await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in
                        let alreadyDone = gate.withLock { c -> Bool in
                            if finished.withLock({ $0 }) { return true }
                            c = go
                            return false
                        }
                        if alreadyDone {
                            go.resume()
                            return
                        }
                        let timeout = Task {
                            try? await Task.sleep(for: .seconds(3))
                            s.cancel()
                            resumeOnce()
                        }
                        StartBench.span("map_cold_prewarm_start") {
                            s.start { _, _ in
                                timeout.cancel()
                                resumeOnce()
                            }
                        }
                    }
                } onCancel: {
                    resumeOnce()
                    Task { @MainActor in
                        coldShot?.cancel()
                        coldShot = nil
                        coldDelegate = nil
                    }
                }
            }
        }
    }

    static func awaitColdPrewarm() async {
        await coldTask?.value
    }

    static func cancelColdPrewarm() {
        coldShot?.cancel()
        coldShot = nil
        coldDelegate = nil
        coldTask?.cancel()
        coldTask = nil
    }

    func run(_ style: MapStyle, round c: CLLocationCoordinate2D) async {
        // (its pictures fetch tiles nobody has asked for: not with little data to use)
        guard Self.isDue, let url = style.url, await !MapKeep.isDear() else { return }
        for zoom in Self.zooms {
            let size = CGSize(width: 200, height: 200)
            let camera = MLNMapCamera(lookingAtCenter: c, altitude: MLNAltitudeForZoomLevel(zoom, 0, c.latitude, size), pitch: 0, heading: 0)
            let options = MLNMapSnapshotOptions(styleURL: url, camera: camera, size: size)
            options.scale = 1
            options.showsLogo = false
            options.showsAttribution = false
            let s = StartBench.span("map_warmup_snapshotter_init") { MLNMapSnapshotter(options: options) }
            shot = s
            let done = await withCheckedContinuation { (go: CheckedContinuation<Bool, Never>) in
                StartBench.span("map_warmup_snapshotter_start") {
                    s.start { picture, _ in go.resume(returning: picture != nil) }
                }
            }
            guard done else { return } // (no network, or the app went to the background: next time)
        }
        shot = nil
        UserDefaults.standard.set(Self.version, forKey: Self.key)
    }

    #if DEBUG
    /// As on a new installation, for the meter.
    static func forget() {
        cancelColdPrewarm()
        coldDone = false
        UserDefaults.standard.removeObject(forKey: key)
        for d in [FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]] {
            for f in (try? FileManager.default.subpathsOfDirectory(atPath: d.path)) ?? [] where f.hasSuffix("com.apple.metal") { try? FileManager.default.removeItem(at: d.appending(path: f)) }
        }
    }
    #endif
}
