#if DEBUG
import CoreLocation
import MapLibre
import os
import QuartzCore
import SwiftUI

/// The world in the app's own map, for `dev.sh shot`: `world:46.5935,7.9091,14.2,60,180` (latitude, longitude, zoom, tilt, direction),
/// `world-meter:…` turns the map round once from there in 8 s and says what the frames took (take the picture after 25 s).
enum WorldScenes {
    static let all: [String: DebugScene.Run] = [
        "world": { app, at in await show(app, at) },
        "world-meter": { app, at in
            await show(app, at)
            try? await Task.sleep(for: .seconds(6))
            guard let r = renderer(app) else { return }
            r.numbers.on = true
            let c = camera(at)
            for i in 1...4 {
                app.map.move(center: nil, zoom: nil, heading: c.heading + Double(i) * 90, pitch: nil, duration: 2, curve: .linear)
                try? await Task.sleep(for: .seconds(2))
            }
            let n = r.numbers
            r.numbers.on = false
            func ms(_ v: [Double], _ p: Double) -> String { String(format: "%.1f", WorldNumbers.share(v, p) * 1000) }
            let late = n.intervals.count { $0 > 1.5 / 60 }
            note.text = "\(n.cpu.count) frames, \(String(format: "%.1f", Double(late) / Double(max(1, n.intervals.count)) * 100)) % late\ninterval \(ms(n.intervals, 0.5)) / \(ms(n.intervals, 0.95)) / \(ms(n.intervals, 0.99)) ms"
                + "\nmain \(ms(n.cpu, 0.5)) / \(ms(n.cpu, 0.95)) / \(ms(n.cpu, 0.99)) ms\ngpu, map and world \(ms(n.gpu, 0.5)) / \(ms(n.gpu, 0.95)) ms"
            clock?.invalidate()
        },
        // Whether MapLibre keeps its tiles while the world covers them: hides the flat map for 2 s and shows it again, by the zoom its
        // layers begin at as the app does, then by their visibility. What it loads and parses anew for that (picture after 20 s).
        "world-hide": { app, at in
            app.detent = .peek
            guard let host = app.map.host else { return }
            let c = camera(at)
            app.map.move(center: c.center, zoom: c.zoom, heading: 0, pitch: 0, duration: 0)
            try? await Task.sleep(for: .seconds(8))
            func tried(_ hide: (Bool) -> Void) async -> String {
                TileCount.now.withLock { $0 = [:] }
                hide(true)
                try? await Task.sleep(for: .seconds(2))
                let gone = TileCount.now.withLock { n in defer { n = [:] }; return n }
                hide(false)
                try? await Task.sleep(for: .seconds(3))
                return "hiding \(TileCount.text(gone))\nshowing \(TileCount.text(TileCount.now.withLock { $0 }))"
            }
            let first = TileCount.text(TileCount.now.withLock { $0 })
            let byZoom = await tried { host.showsFlat = !$0 }
            let layers = host.view.map.style?.layers ?? [], were = layers.map(\.isVisible)
            let bySight = await tried { hides in for (l, was) in zip(layers, were) { l.isVisible = was && !hides } }
            label(host)
            note.text = "at first \(first)\nBY ZOOM \(byZoom)\nBY VISIBILITY \(bySight)"
        },
    ]

    private static func label(_ host: MapHost) {
        note.frame = CGRect(x: 12, y: 60, width: 370, height: 90)
        note.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        note.numberOfLines = 0
        note.textColor = .label
        note.backgroundColor = .systemBackground.withAlphaComponent(0.7)
        host.view.addSubview(note)
    }

    private static func camera(_ s: String) -> (center: CLLocationCoordinate2D, zoom: Double, pitch: Double, heading: Double) {
        let n = s.split(separator: ",").compactMap { Double($0) }
        func at(_ i: Int, _ other: Double) -> Double { n.indices.contains(i) ? n[i] : other }
        return (CLLocationCoordinate2D(latitude: at(0, 46.5935), longitude: at(1, 7.9091)), at(2, 14.2), at(3, 60), at(4, 180))
    }

    private static func renderer(_ app: AppModel) -> WorldRenderer? { (app.map.host?.world as? WorldMap)?.renderer }

    private static let note = UILabel()
    private static var clock: Timer?

    private static func show(_ app: AppModel, _ at: String) async {
        app.detent = .peek
        app.settings.settings.liveVehicles = false
        app.map.style = .standard
        guard let host = app.map.host else { return }
        let c = camera(at)
        if host.world == nil { host.world = WorldMap(host, device: MTLCreateSystemDefaultDevice()) }
        app.map.move(center: c.center, zoom: c.zoom, heading: c.heading, pitch: 0, duration: 0)
        try? await Task.sleep(for: .seconds(1.5))
        app.map.move(center: nil, zoom: nil, heading: nil, pitch: c.pitch, duration: 0.8)
        label(host)
        clock = .scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated {
            guard let r = renderer(app), let f = r.frame else { note.text = "no frame"; return }
            note.text = String(format: "blend %.2f  z %.2f  %.0f°  plane %.0f m  raised %.0f\n%d k triangles  main %.2f ms  gpu %.1f ms\nstep %d  lost %d  tiles %d + %d", r.blend, f.zoom, f.pitch, f.shift, r.raised,
                               r.context.triangles / 1000, r.cpu * 1000, r.gpu.ring.gpuTime * 1000, r.budget.step, r.gpu.ring.failures, r.context.feed.counts.disk, r.context.feed.counts.network)
                + r.troubles.map { "\n" + $0.prefix(200) }.joined()
        } }
    }
}

/// What MapLibre does with its tiles.
nonisolated enum TileCount {
    static let now = OSAllocatedUnfairLock(initialState: [Int: Int]())
    static func text(_ n: [Int: Int]) -> String {
        func of(_ o: MLNTileOperation...) -> Int { o.reduce(0) { $0 + (n[$1.rawValue] ?? 0) } }
        return "asked \(of(.requestedFromCache, .requestedFromNetwork)) loaded \(of(.loadFromCache, .loadFromNetwork)) parsed \(of(.endParse)) cancelled \(of(.cancelled))"
    }
}

extension MapHost {
    /// (from whichever thread works on the tile)
    @objc(mapView:tileDidTriggerAction:x:y:z:wrap:overscaledZ:sourceID:)
    nonisolated func tileDid(_ map: MLNMapView, _ operation: MLNTileOperation, _ x: Int, _ y: Int, _ z: Int, _ wrap: Int, _ over: Int, _ source: String) {
        TileCount.now.withLock { $0[operation.rawValue, default: 0] += 1 }
    }
}
#endif
