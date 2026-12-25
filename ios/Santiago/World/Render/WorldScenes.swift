#if DEBUG
import CoreLocation
import MapLibre
import QuartzCore
import SwiftUI

/// The world in the app's own map, for `dev.sh shot`: `world:46.5935,7.9091,14.2,60,180` (latitude, longitude, zoom, tilt, direction),
/// `world-moved:…` and `world-back:…` see below, `world-meter:…` turns the map round once from there in 8 s and says what the frames took (take the picture after 25 s). It alone writes
/// numbers on the map.
enum WorldScenes {
    static let all: [String: DebugScene.Run] = [
        "world": { app, at in await show(app, at) },
        "world-satellite": { app, at in await show(app, at, .satellite) },
        // The map 30 m further after it has come to rest: whether the names are there without a movement and with one (picture after 70 s).
        "world-moved": { app, at in
            await show(app, at)
            try? await Task.sleep(for: .seconds(60))
            let c = app.map.hostView().frame.center
            app.map.setCamera(center: CLLocationCoordinate2D(latitude: c.latitude + 0.00027, longitude: c.longitude), duration: 0.5)
        },
        // The first moment after another page was in front of the map and it slept (`MapModel.isAsleep`). It stays on the screen, as the app
        // stands still then for two minutes (picture after 100 s).
        "world-back": { app, at in
            await show(app, at)
            try? await Task.sleep(for: .seconds(60))
            app.map.isAway = true
            while !app.map.isAsleep { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(4))
            guard let ring = renderer(app)?.gpu.ring else { return }
            let slept = ring.frame
            app.map.isAway = false
            while ring.frame < slept + 1 { try? await Task.sleep(for: .milliseconds(1)) }
            DispatchQueue.main.async { CATransaction.flush(); Thread.sleep(forTimeInterval: 120) }
        },
        // 3D is left in the two ways there are, once all of it is there: `world-leave:46.948,7.447,15.5,50,0`. Zoomed out until the map hardly tilts any more, back again, and then by the button.
        "world-leave": { app, at in
            app.homeDetent = .low
            app.settings.settings.liveVehicles = false
            let c = camera(at)
            app.map.setCamera(center: c.center, zoom: c.zoom, heading: c.heading, pitch: c.pitch, duration: 0)
            for _ in 0..<300 where renderer(app).map({ !$0.isWhole || $0.blend < 1 }) ?? true { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(1))
            WorldStages.reach("zooming out")
            app.map.setCamera(zoom: 12, duration: 1.5)
            try? await Task.sleep(for: .seconds(3.5))
            WorldStages.reach("zooming in")
            app.map.setCamera(zoom: c.zoom, duration: 1.5)
            try? await Task.sleep(for: .seconds(3.5))
            WorldStages.reach("3D off")
            app.map.toggle3D()
        },
        "world-meter": { app, at in await meter(app, at) },
        // (the same without the map's names, to see what they cost)
        "world-meter-bare": { app, at in
            NamePart.isOff = true
            await meter(app, at)
        },
        // The live vehicles there; and what they cost while the map turns round and while it stands, drawn by the map and by the world (picture after 60 s): a sixth number says how many there are.
        "world-traffic": { app, at in await show(app, at, isLive: true) },
        // The same for a film: from 10 s on it is pushed quickly to and fro four times, then laid flat and tilted again twice.
        "world-traffic-pan": { app, at in
            await show(app, at, isLive: true)
            try? await Task.sleep(for: .seconds(8))
            let c = camera(at)
            for i in 1...8 {
                app.map.setCamera(center: LiveGeo.offset(c.center, east: i % 2 == 1 ? 250 : 0, north: i % 2 == 1 ? 60 : 0), duration: 0.7)
                try? await Task.sleep(for: .seconds(0.9))
            }
            for i in 1...4 {
                app.map.setCamera(pitch: i % 2 == 1 ? 0 : c.pitch, duration: 0.8)
                try? await Task.sleep(for: .seconds(2))
            }
        },
        "world-traffic-meter": { app, at in await trafficMeter(app, at) },
        // Whether MapLibre keeps its tiles while the world covers them: hides the flat map for 2 s and shows it again, by the zoom its
        // layers begin at as the app does, then by their visibility. What it loads and parses anew for that (picture after 20 s).
        "world-hide": { app, at in
            app.homeDetent = .low
            app.map.style = .standard
            let host = app.map.hostView()
            let c = camera(at)
            app.map.setCamera(center: c.center, zoom: c.zoom, heading: 0, pitch: 0, duration: 0)
            try? await Task.sleep(for: .seconds(8))
            func tried(_ hide: (Bool) -> Void) async -> String {
                _ = TileLog.take()
                hide(true)
                try? await Task.sleep(for: .seconds(2))
                let gone = TileLog.take()
                hide(false)
                try? await Task.sleep(for: .seconds(3))
                return "hiding \(gone.text)\nshowing \(TileLog.take().text)"
            }
            let first = TileLog.take().text
            let byZoom = await tried { (host.showsFlat, host.showsFlatNames) = (!$0, !$0) }
            let layers = host.view.map.style?.layers ?? [], were = layers.map(\.isVisible)
            let bySight = await tried { hides in
                for (l, was) in zip(layers, were) { l.isVisible = was && !hides }
            }
            label(host)
            note.text = "at first \(first)\nBY ZOOM \(byZoom)\nBY VISIBILITY \(bySight)"
        },
    ]

    private static func meter(_ app: AppModel, _ at: String) async {
        await show(app, at)
        count(app)
        try? await Task.sleep(for: .seconds(6))
        guard let r = renderer(app) else { return }
        r.numbers.on = true
        _ = MapCost.take()
        NameCost.begin()
        let c = camera(at)
        for i in 1...4 {
            app.map.setCamera(heading: c.heading + Double(i) * 90, duration: 2, curve: .linear)
            try? await Task.sleep(for: .seconds(2))
        }
        let n = r.numbers
        r.numbers.on = false
        clock?.invalidate()
        let names = NameCost.end()
        // (the map's own part on the main thread, a frame: names laid out, which are behind the land, signs moved)
        let own = MapCost.take(), frames = Double(max(1, n.cpu.count))
        func said(_ v: [Double]) -> String { [0.5, 0.95, 0.99].map { String(format: "%.3f", WorldNumbers.share(v, $0) * 1000) }.joined(separator: " / ") + String(format: " ms, mean %.3f", v.reduce(0, +) / Double(max(1, v.count)) * 1000) }
        let written = "names " + said(names.map(\.busy)) + "\n  by the clock " + said(names.map(\.wall))
        note.text = text(n) + "\n" + written + "\n" + own.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key) " + String(format: "%.2f", $0.value / frames * 1000) }.joined(separator: ", ")
    }

    private static func trafficMeter(_ app: AppModel, _ at: String) async {
        LiveVehiclesStore.crowd = at.split(separator: ",").dropFirst(5).first.flatMap { Int($0) }
        await show(app, at, isLive: true)
        label(app.map.hostView())
        note.frame.size.height = 300
        for _ in 0..<40 where LiveScenes.vehicles?.vehicles.isEmpty != false { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .seconds(12))
        guard let r = renderer(app) else { return }
        let c = camera(at)
        var lines: [String] = []
        for isOff in [true, false] {
            TrafficPart.isOff = isOff
            app.map.hostView().heightsChanged()
            try? await Task.sleep(for: .seconds(1.5))
            for isTurning in [true, false] {
                r.numbers = WorldNumbers()
                r.numbers.on = true
                _ = MapCost.take()
                let busy = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), began = CACurrentMediaTime()
                for i in 1...2 {
                    if isTurning { app.map.setCamera(heading: c.heading + Double(i) * 180, duration: 3, curve: .linear) }
                    try? await Task.sleep(for: .seconds(3))
                }
                let n = r.numbers, took = CACurrentMediaTime() - began, own = MapCost.take(), frames = Double(max(1, n.cpu.count))
                r.numbers.on = false
                let all = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - busy) / 1e6
                func share(_ v: [Double]) -> String { [0.5, 0.95].map { String(format: "%.1f", WorldNumbers.share(v, $0) * 1000) }.joined(separator: "/") }
                lines.append("\(isOff ? "MAP" : "WORLD") \(isTurning ? "turning" : "at rest") \(n.cpu.count) frames, at most \(n.calls) draws and \(n.triangles / 1000)k triangles, in " + String(format: "%.1f s, main %.0f ms a second", took, all / took)
                    + (isTurning ? String(format: ", %.2f a frame", all / frames) : "") + "\n  gpu \(share(n.gpu)) world cpu \(share(n.cpu)) ms, "
                    + own.filter { $0.key.hasPrefix("v ") || $0.key == "render" }.sorted { $0.key < $1.key }.map { "\($0.key) " + String(format: "%.0f", $0.value * 1000 / took) }.joined(separator: ", ") + " ms/s")
            }
        }
        note.text = "\(LiveScenes.vehicles?.vehicles.count ?? 0) vehicles known\n" + lines.joined(separator: "\n")
    }

    private static func text(_ n: WorldNumbers) -> String {
        func ms(_ v: [Double], _ p: Double) -> String { String(format: "%.1f", WorldNumbers.share(v, p) * 1000) }
        func three(_ v: [Double]) -> String { [0.5, 0.95, 0.99].map { ms(v, $0) }.joined(separator: " / ") }
        let late = Double(n.intervals.count { $0 > 1.5 / 60 }) / Double(max(1, n.intervals.count)) * 100
        let lines = ["\(n.cpu.count) frames, " + String(format: "%.1f", late) + " % late (half, 95 %, 99 % under …)", "interval " + three(n.intervals) + " ms", "world on main " + three(n.cpu) + " ms",
                     "gpu, map and world " + three(n.gpu) + " ms", "at most \(n.calls) draws, \(n.triangles / 1000)k triangles"]
        return lines.joined(separator: "\n")
    }

    private static func label(_ host: MapHost) {
        note.frame = CGRect(x: 12, y: 114, width: 330, height: 150)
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

    private static func renderer(_ app: AppModel) -> WorldRenderer? { (app.map.hostView().world as? WorldMap)?.renderer }

    private static let note = UILabel()
    private static var clock: Timer?

    private static func show(_ app: AppModel, _ at: String, _ style: MapStyleChoice = .standard, isLive: Bool = false) async {
        app.homeDetent = .low
        app.settings.settings.liveVehicles = isLive
        app.map.style = style
        let host = app.map.hostView()
        let c = camera(at)
        if host.world == nil { host.world = WorldMap(host, device: MTLCreateSystemDefaultDevice()) }
        app.map.setCamera(center: c.center, zoom: c.zoom, heading: c.heading, pitch: 0, duration: 0)
        try? await Task.sleep(for: .seconds(1.5))
        app.map.setCamera(pitch: c.pitch, duration: 0.8)
    }

    /// What the world does, twice a second, written on the map.
    private static func count(_ app: AppModel) {
        label(app.map.hostView())
        clock = .scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated {
            guard let r = renderer(app) else { note.text = "no renderer"; return }
            guard let f = r.frame else {
                note.text = "no frame yet: \(r.camera == nil ? "not asked for one" : "asked, tilt \(Int(r.camera?.pitch ?? 0))"), \(r.isBuilt ? "built" : "building")\n" + r.troubles.joined(separator: "\n").prefix(400)
                return
            }
            let c = r.context, counts = c.feed.counts
            var lines = [String(format: "blend %.2f  z %.2f  %.0f°  plane %.0f m  raised %.0f", r.blend, f.zoom, f.pitch, f.shift, r.raised)]
            lines.append(String(format: "%d k triangles  main %.2f ms  gpu %.1f ms", c.triangles / 1000, r.cpu * 1000, r.gpu.ring.gpuTime * 1000))
            lines.append("step \(r.budget.step)  lost \(r.gpu.ring.failures)  tiles \(counts.disk) + \(counts.network)")
            lines += r.troubles.map { String($0.prefix(200)) }
            note.text = lines.joined(separator: "\n")
        } }
    }
}
#endif
