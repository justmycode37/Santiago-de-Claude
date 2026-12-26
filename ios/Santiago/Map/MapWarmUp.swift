import CoreLocation
import MapLibre
import os
import UIKit

/// MapLibre makes the programs for the graphics chip from their source when it first needs them, on the main thread: on a new
/// installation the first zoom out would stand still for up to a second. iOS keeps what was made once, whoever asked for it:
/// so right after the first map a few small pictures at other zooms are drawn, on a thread of their own, and thrown away.
final class MapWarmUp {
    private static let key = "santiago.map.warm", coldKey = "santiago.map.cold-warm", zooms = [12.5, 9.5, 14.5, 16.5, 6.5]
    private var shot: MLNMapSnapshotter?

    /// Another build of the app or of iOS starts with nothing.
    private static var version: String {
        "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "")|\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    static var isDue: Bool { UserDefaults.standard.string(forKey: key) != version }
    static var isColdDue: Bool { isDue && UserDefaults.standard.string(forKey: coldKey) != version }

    // MARK: Cold-start off-main shader prewarm (100% offline, zero network)

    private nonisolated final class ColdWarmDelegate: NSObject, MLNMapSnapshotterDelegate, @unchecked Sendable {
        private let image: UIImage
        init(image: UIImage) { self.image = image }

        func mapSnapshotter(_ snapshotter: MLNMapSnapshotter, didFinishLoading style: MLNStyle) {
            style.setImage(image, forName: "p")
        }
    }

    private nonisolated struct ColdWaitState: Sendable {
        var cont: CheckedContinuation<Bool, Never>?
        var result: Bool?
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
    private static var coldGeneration = 0
    static var isPrewarming: Bool { coldTask != nil }

    /// Foreground launch (`.inactive`) and `.active` may prewarm; `.background` wakes, Low Power Mode, and serious heat skip it.
    static func mayPrewarm(
        state: UIApplication.State = UIApplication.shared.applicationState,
        lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
        thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) -> Bool {
        state != .background && !lowPower && thermal != .serious && thermal != .critical
    }

    /// On a fresh install / cleared Metal cache (`isColdDue`), renders a single 64×64 @1x off-screen snapshot from the
    /// bundled offline GeoJSON style on MapLibre's background render thread so Metal compiles MapLibre's shaders off
    /// the main thread before `MLNMapView` draws. Uses zero network, requires non-background foreground, skips Low Power Mode
    /// and serious thermal states, cancels immediately on resign-active/background or an early tap, and records its own
    /// per-build+iOS key only once the snapshot actually completes.
    static func startColdPrewarm(pitch: Double) {
        guard isColdDue, !coldDone, coldTask == nil, mayPrewarm() else { return }
        coldGeneration &+= 1
        let token = coldGeneration
        let swatch = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        coldTask = Task {
            let resign = NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { Self.cancelColdPrewarm() } }
            let behind = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { Self.cancelColdPrewarm() } }
            defer {
                NotificationCenter.default.removeObserver(resign)
                NotificationCenter.default.removeObserver(behind)
                if Self.coldGeneration == token {
                    Self.coldShot = nil
                    Self.coldDelegate = nil
                    Self.coldTask = nil
                }
            }
            let url = URL.temporaryDirectory.appending(path: "santiago-shader-warm.json")
            let wrote: Bool = await Task.detached(priority: .utility) {
                (try? Data(Self.offlineStyleJSON.utf8).write(to: url, options: .atomic)) != nil
            }.value
            guard wrote, !Task.isCancelled, UIApplication.shared.applicationState != .background else { return }
            let completed: Bool = await StartBench.spanAsync("map_cold_prewarm") {
                let size = CGSize(width: 64, height: 64)
                let origin = CLLocationCoordinate2D(latitude: 0, longitude: 0)
                let camera = MLNMapCamera(lookingAtCenter: origin, altitude: MLNAltitudeForZoomLevel(8, pitch, 0, size), pitch: pitch, heading: 0)
                let options = MLNMapSnapshotOptions(styleURL: url, camera: camera, size: size)
                options.scale = 1
                options.showsLogo = false
                options.showsAttribution = false
                let s = StartBench.span("map_cold_prewarm_init") { MLNMapSnapshotter(options: options) }
                let del = ColdWarmDelegate(image: swatch)
                s.delegate = del
                Self.coldDelegate = del
                Self.coldShot = s
                let wait = OSAllocatedUnfairLock<ColdWaitState>(initialState: ColdWaitState())
                let timeoutLock = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
                let resumeOnce: @Sendable (Bool) -> Void = { ok in
                    let cont = wait.withLock { state -> CheckedContinuation<Bool, Never>? in
                        if state.result != nil { return nil }
                        state.result = ok
                        let c = state.cont
                        state.cont = nil
                        return c
                    }
                    cont?.resume(returning: ok)
                }
                return await withTaskCancellationHandler {
                    await withCheckedContinuation { (go: CheckedContinuation<Bool, Never>) in
                        let early = wait.withLock { state -> Bool? in
                            if let r = state.result { return r }
                            state.cont = go
                            return nil
                        }
                        if let early {
                            go.resume(returning: early)
                            return
                        }
                        let timeout = Task {
                            try? await Task.sleep(for: .seconds(3))
                            guard !Task.isCancelled else { return }
                            s.cancel()
                            resumeOnce(false)
                        }
                        timeoutLock.withLock { $0 = timeout }
                        StartBench.span("map_cold_prewarm_start") {
                            s.start { picture, _ in
                                timeoutLock.withLock { $0?.cancel(); $0 = nil }
                                resumeOnce(picture != nil)
                            }
                        }
                    }
                } onCancel: {
                    timeoutLock.withLock { $0?.cancel(); $0 = nil }
                    resumeOnce(false)
                    Task { @MainActor in
                        if Self.coldGeneration == token {
                            Self.coldShot?.cancel()
                            Self.coldShot = nil
                            Self.coldDelegate = nil
                        }
                    }
                }
            }
            if completed, !Task.isCancelled {
                Self.coldDone = true
                UserDefaults.standard.set(Self.version, forKey: Self.coldKey)
            }
        }
    }

    static func awaitColdPrewarm() async {
        await coldTask?.value
    }

    static func cancelColdPrewarm() {
        coldGeneration &+= 1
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
        UserDefaults.standard.removeObject(forKey: coldKey)
        for d in [FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]] {
            for f in (try? FileManager.default.subpathsOfDirectory(atPath: d.path)) ?? [] where f.hasSuffix("com.apple.metal") { try? FileManager.default.removeItem(at: d.appending(path: f)) }
        }
    }
    #endif
}
