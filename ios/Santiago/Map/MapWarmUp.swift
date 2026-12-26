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

    // MARK: Cold-start off-main shader prewarm (before MLNMapView draws on main)

    private static var coldTask: Task<Void, Never>?
    private static var coldShot: MLNMapSnapshotter?
    private static var coldDone = false
    static var isPrewarming: Bool { coldTask != nil }

    /// On a fresh install / cleared Metal cache (`isDue`), renders a single tiny off-screen snapshot at the starting
    /// camera on MapLibre's background render thread so Metal compiles MapLibre's shaders off the main thread before
    /// `MLNMapView` draws its first frame. Immediately cancellable if the user taps Map early.
    static func startColdPrewarm(_ style: MapStyle, round c: CLLocationCoordinate2D, zoom: Double, pitch: Double) {
        guard isDue, !coldDone, coldTask == nil, let url = style.url else { return }
        coldTask = Task {
            defer {
                coldShot = nil
                coldTask = nil
                coldDone = true
            }
            guard !Task.isCancelled, await !MapKeep.isDear(), !Task.isCancelled else { return }
            await StartBench.spanAsync("map_cold_prewarm") {
                let size = CGSize(width: 128, height: 128)
                let camera = MLNMapCamera(lookingAtCenter: c, altitude: MLNAltitudeForZoomLevel(zoom, pitch, c.latitude, size), pitch: pitch, heading: 0)
                let options = MLNMapSnapshotOptions(styleURL: url, camera: camera, size: size)
                options.scale = 1
                options.showsLogo = false
                options.showsAttribution = false
                let s = StartBench.span("map_cold_prewarm_init") { MLNMapSnapshotter(options: options) }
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
