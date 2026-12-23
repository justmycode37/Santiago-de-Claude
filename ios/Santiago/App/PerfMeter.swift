#if DEBUG
import CoreLocation
import Darwin
import OSLog
import SwiftUI
import UIKit

/// In-app launch, search, connections, scrolling and memory meter for `DebugScene` (`perf-*`).
/// Writes structured key=value metrics to `tmp/perf-result.txt` and OSLog category "Perf".
final class PerfMeter: NSObject {
    private static let log = Logger(subsystem: "app.omniroute.santiago", category: "Perf")

    private struct Stamp {
        var wall: Double
        var procCpu: Double
        var cpu: Double
        var inst: UInt64
        var rss: UInt64
    }

    private static var t0: Stamp?
    private static var tInitEnd: Stamp?
    private static var tHomeAppear: Stamp?
    private static var tFirstFrame: Stamp?
    private static var tUsableCached: Stamp?
    private static var tUsableLive: Stamp?
    private static var tMapReady: Stamp?
    private static var cachedInfo = ""
    private static var liveInfo = ""

    private nonisolated static let pidRusage: (@convention(c) (Int32, Int32, UnsafeMutableRawPointer?) -> Int32)? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_pid_rusage") else { return nil }
        return unsafeBitCast(sym, to: (@convention(c) (Int32, Int32, UnsafeMutableRawPointer?) -> Int32).self)
    }()

    private nonisolated static func snap() -> Stamp {
        var inst: UInt64 = 0
        var rss: UInt64 = 0
        // rusage_info_v4 layout (macOS / iOS Simulator arm64): ri_phys_footprint at byte 72, ri_instructions at byte 248 (total 296 bytes)
        var raw = [UInt64](repeating: 0, count: 40)
        if let fn = pidRusage, raw.withUnsafeMutableBytes({ fn(getpid(), 4, $0.baseAddress) }) == 0 {
            rss = raw[9]      // offset 72: ri_phys_footprint
            inst = raw[31]    // offset 248: ri_instructions
        } else {
            var vm = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
            let kr = withUnsafeMutablePointer(to: &vm) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            if kr == KERN_SUCCESS { rss = vm.phys_footprint }
        }
        let wall = CACurrentMediaTime()
        let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
        var ru = rusage()
        var procCpu = cpu
        if getrusage(RUSAGE_SELF, &ru) == 0 {
            procCpu = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1e6
                + Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1e6
        }
        return Stamp(wall: wall, procCpu: procCpu, cpu: cpu, inst: inst, rss: rss)
    }

    static func appInitStart() {
        if t0 == nil { t0 = snap() }
    }

    static func appInitEnd() {
        if tInitEnd == nil { tInitEnd = snap() }
    }

    static func homeAppeared() {
        guard tHomeAppear == nil else { return }
        tHomeAppear = snap()
        // Record the very next display refresh after the home sheet appears.
        let watcher = FirstFrameWatcher {
            if tFirstFrame == nil { tFirstFrame = snap() }
        }
        watcher.start()
    }

    static func mapReady() {
        if tMapReady == nil { tMapReady = snap() }
    }

    static func departuresShown(stops: Int, services: Int, stale: Bool) {
        guard stops > 0, services > 0 else { return }
        if stale {
            guard tUsableCached == nil else { return }
            tUsableCached = snap()
            cachedInfo = "stops=\(stops) services=\(services) stale=1"
        } else {
            guard tUsableLive == nil else { return }
            tUsableLive = snap()
            liveInfo = "stops=\(stops) services=\(services) stale=0"
        }
    }

    // MARK: Scenes

    static let scenes: [String: DebugScene.Run] = [
        "perf-launch": { app, _ in
            // Wait up to 8s for departures + map to settle.
            let deadline = ContinuousClock.now + .seconds(8)
            while ContinuousClock.now < deadline {
                if tUsableLive != nil && (tMapReady != nil || app.map.viewport != nil) { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if tMapReady == nil, app.map.viewport != nil { tMapReady = snap() }
            try? await Task.sleep(for: .milliseconds(500))
            let end = snap()
            let base = t0 ?? end
            var out = ["SCENE=perf-launch"]
            func add(_ tag: String, _ s: Stamp?, extra: String = "") {
                guard let s else { out.append("\(tag)=missing"); return }
                let row = String(format: "%@ wall_ms=%.1f proc_cpu_ms=%.1f cpu_ms=%.1f inst_M=%.3f rss_MB=%.1f",
                                 tag, (s.wall - base.wall) * 1000, (s.procCpu - base.procCpu) * 1000,
                                 (s.cpu - base.cpu) * 1000, Double(s.inst &- base.inst) / 1e6,
                                 Double(s.rss) / (1024 * 1024))
                out.append(extra.isEmpty ? row : "\(row) \(extra)")
            }
            add("init_end", tInitEnd)
            add("home_appear", tHomeAppear)
            add("first_frame", tFirstFrame)
            add("usable_cached", tUsableCached, extra: cachedInfo)
            add("usable_live", tUsableLive, extra: liveInfo)
            add("map_ready", tMapReady)
            add("settled", end)
            write(out)
        },

        "perf-pages": { app, _ in
            // Measure page changes (Home -> Search -> Journeys -> Detail -> Board -> Events) + scroll frames in one run.
            func nextFrame() async {
                await withCheckedContinuation { cont in
                    let w = FirstFrameWatcher { cont.resume() }
                    w.start()
                }
            }
            func record(_ name: String, from s0: Stamp, to s1: Stamp, extra: String = "") -> String {
                let row = String(format: "%@ wall_ms=%.2f proc_cpu_ms=%.2f cpu_ms=%.2f inst_M=%.3f rss_MB=%.1f",
                                 name, (s1.wall - s0.wall) * 1000, (s1.procCpu - s0.procCpu) * 1000,
                                 (s1.cpu - s0.cpu) * 1000, Double(s1.inst &- s0.inst) / 1e6,
                                 Double(s1.rss) / (1024 * 1024))
                return extra.isEmpty ? row : "\(row) \(extra)"
            }

            // Let initial home settle briefly before measuring transitions.
            try? await Task.sleep(for: .milliseconds(300))
            var lines = ["SCENE=perf-pages"]

            // 1. Home -> Search sheet open
            let sOpen0 = snap()
            app.searching = true
            app.detent = .large
            await nextFrame()
            lines.append(record("page_search_open", from: sOpen0, to: snap()))

            // 2. Typing keystrokes in Search (offline/bundled + live)
            if let store = SearchScenes.store {
                SearchScenes.fill(store)
                let keystrokes = ["B", "Be", "Ber", "Bern", "pharma"]
                var keyTotalInst: UInt64 = 0
                var keyTotalProcCpu = 0.0
                var keyTotalCpu = 0.0
                var keyTotalWall = 0.0
                var lastRows = 0
                for q in keystrokes {
                    let k0 = snap()
                    store.setQuery(q)
                    await nextFrame()
                    let k1 = snap()
                    keyTotalInst &+= (k1.inst &- k0.inst)
                    keyTotalProcCpu += (k1.procCpu - k0.procCpu)
                    keyTotalCpu += (k1.cpu - k0.cpu)
                    keyTotalWall += (k1.wall - k0.wall)
                    if q == "Bern" || q == "pharma" {
                        let deadline = ContinuousClock.now + .seconds(2)
                        while ContinuousClock.now < deadline {
                            if !store.session.results.isEmpty || store.typedCategory != nil { break }
                            try? await Task.sleep(for: .milliseconds(10))
                        }
                        lastRows = store.session.results.count
                    }
                }
                lines.append(String(format: "search_type_5keys wall_ms=%.2f proc_cpu_ms=%.2f cpu_ms=%.2f inst_M=%.3f rows=%d",
                                    keyTotalWall * 1000, keyTotalProcCpu * 1000, keyTotalCpu * 1000, Double(keyTotalInst) / 1e6, lastRows))
                store.setQuery("")
            }
            app.searching = false
            await nextFrame()

            // 3. Home -> Journeys (Bern -> Zürich HB) cold & repeat
            let a = AppPlace(id: "perf:Bern", name: "Bern", coordinate: .init(latitude: 46.9488, longitude: 7.4391), kind: .pin)
            let b = AppPlace(id: "perf:Zurich", name: "Zürich HB", coordinate: .init(latitude: 47.3779, longitude: 8.5403), kind: .pin)
            for pass in ["cold", "repeat"] {
                app.from = a; app.to = b
                let j0 = snap()
                app.open(.journeys)
                app.detent = .large
                var firstShown: Stamp?
                let deadline = ContinuousClock.now + .seconds(6)
                while ContinuousClock.now < deadline {
                    if !app.journeys.journeys.isEmpty, firstShown == nil {
                        await nextFrame()
                        firstShown = snap()
                    }
                    if app.journeys.phase == .loaded { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                await nextFrame()
                let jEnd = snap()
                lines.append(record("page_journeys_\(pass)_first", from: j0, to: firstShown ?? jEnd, extra: "count=\(app.journeys.journeys.count)"))
                lines.append(record("page_journeys_\(pass)_loaded", from: j0, to: jEnd, extra: "count=\(app.journeys.journeys.count)"))
                if pass == "cold" {
                    // Scroll journeys list
                    let jScroll = await ScrollMeter().run(label: "journeys", seconds: 1.5)
                    lines.append(contentsOf: jScroll.map { "journeys_\($0)" })
                    // 4. Journeys -> Journey Detail
                    if let first = app.journeys.journeys.first {
                        let d0 = snap()
                        app.open(.journeyDetail(first.id))
                        await nextFrame()
                        lines.append(record("page_journey_detail", from: d0, to: snap()))
                    }
                    app.popToRoot()
                    app.journeys.clear()
                    await nextFrame()
                }
            }
            app.popToRoot()
            await nextFrame()

            // 5. Home -> Departures Board
            let bern = AppPlace(id: "stop:8507000", name: "Bern", coordinate: .init(latitude: 46.9488, longitude: 7.4391), kind: .stop, kanteID: Station.id(uic: "8507000"))
            let b0 = snap()
            app.open(.departures(bern))
            app.detent = .large
            await nextFrame()
            lines.append(record("page_board_open", from: b0, to: snap()))
            try? await Task.sleep(for: .milliseconds(800))
            let bScroll = await ScrollMeter().run(label: "board", seconds: 1.5)
            lines.append(contentsOf: bScroll.map { "board_\($0)" })
            app.popToRoot()
            await nextFrame()

            // 6. Home -> Events
            let e0 = snap()
            app.open(.events)
            app.detent = .large
            await nextFrame()
            lines.append(record("page_events_open", from: e0, to: snap()))
            try? await Task.sleep(for: .milliseconds(800))
            let eScroll = await ScrollMeter().run(label: "events", seconds: 1.5)
            lines.append(contentsOf: eScroll.map { "events_\($0)" })

            let end = snap()
            lines.append(String(format: "final_rss_MB=%.1f", Double(end.rss) / (1024 * 1024)))
            write(lines)
        },

        "perf-scroll": { app, which in
            let mode = which.isEmpty ? "journeys" : which
            switch mode {
            case "board":
                if let run = JourneyScenes.all["board-full"] { await run(app, "8507000") }
            case "events":
                app.open(.events)
                app.detent = .large
                try? await Task.sleep(for: .seconds(2))
            case "detail":
                if let run = JourneyScenes.all["journey-open"] { await run(app, "Bern>Zürich HB") }
            default:
                if let run = JourneyScenes.all["journeys-full"] { await run(app, "Bern>Zürich HB") }
            }
            try? await Task.sleep(for: .seconds(1))
            let meter = ScrollMeter()
            let lines = await meter.run(label: mode, seconds: 4.0)
            write(["SCENE=perf-scroll:\(mode)"] + lines)
        },

        "perf-search": { app, _ in
            app.searching = true
            app.detent = .large
            try? await Task.sleep(for: .milliseconds(600))
            guard let store = SearchScenes.store else { write(["SCENE=perf-search", "error=no_store"]); return }
            SearchScenes.fill(store)
            let steps = ["B", "Be", "Ber", "Bern", "pharma"]
            var lines = ["SCENE=perf-search"]
            for q in steps {
                let s0 = snap()
                store.setQuery(q)
                let sKey = snap()
                var firstResult: Stamp?
                if q.count >= 2 {
                    let deadline = ContinuousClock.now + .seconds(3)
                    while ContinuousClock.now < deadline {
                        if !store.session.results.isEmpty || store.typedCategory != nil {
                            firstResult = snap()
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                }
                let fWall = firstResult.map { ($0.wall - s0.wall) * 1000 } ?? -1
                let fProc = firstResult.map { ($0.procCpu - s0.procCpu) * 1000 } ?? -1
                let fInst = firstResult.map { Double($0.inst &- s0.inst) / 1e6 } ?? -1
                lines.append(String(format: "q=%@ key_proc_cpu_ms=%.2f key_cpu_ms=%.2f key_inst_M=%.3f first_wall_ms=%.1f first_proc_cpu_ms=%.1f first_inst_M=%.3f rows=%d",
                                    q, (sKey.procCpu - s0.procCpu) * 1000, (sKey.cpu - s0.cpu) * 1000,
                                    Double(sKey.inst &- s0.inst) / 1e6, fWall, fProc, fInst, store.session.results.count))
                try? await Task.sleep(for: .milliseconds(150))
            }
            let end = snap()
            lines.append(String(format: "rss_MB=%.1f", Double(end.rss) / (1024 * 1024)))
            write(lines)
        },

        "perf-journeys": { app, trip in
            let pair = trip.isEmpty ? "46.9488,7.4391>47.3779,8.5403" : trip
            let ends = pair.split(separator: ">").map(String.init)
            func coord(_ s: String, _ name: String) -> AppPlace {
                let n = s.split(separator: ",").compactMap(Double.init)
                return AppPlace(id: "perf:\(name)", name: name, coordinate: .init(latitude: n[0], longitude: n[1]), kind: .pin)
            }
            let a = coord(ends[0], "Bern"), b = coord(ends[1], "Zürich HB")
            var lines = ["SCENE=perf-journeys"]
            for pass in ["cold", "repeat"] {
                app.from = a; app.to = b
                let s0 = snap()
                if pass == "cold" { app.open(.journeys); app.detent = .large } else { app.journeys.plan() }
                var firstShown: Stamp?
                let deadline = ContinuousClock.now + .seconds(8)
                while ContinuousClock.now < deadline {
                    if !app.journeys.journeys.isEmpty, firstShown == nil { firstShown = snap() }
                    if app.journeys.phase == .loaded { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                let sEnd = snap()
                let f = firstShown ?? sEnd
                lines.append(String(format: "%@ first_wall_ms=%.1f first_proc_cpu_ms=%.1f first_cpu_ms=%.1f first_inst_M=%.3f loaded_wall_ms=%.1f loaded_proc_cpu_ms=%.1f loaded_inst_M=%.3f count=%d rss_MB=%.1f",
                                    pass, (f.wall - s0.wall) * 1000, (f.procCpu - s0.procCpu) * 1000, (f.cpu - s0.cpu) * 1000,
                                    Double(f.inst &- s0.inst) / 1e6, (sEnd.wall - s0.wall) * 1000,
                                    (sEnd.procCpu - s0.procCpu) * 1000, Double(sEnd.inst &- s0.inst) / 1e6,
                                    app.journeys.journeys.count, Double(sEnd.rss) / (1024 * 1024)))
                try? await Task.sleep(for: .milliseconds(400))
                if pass == "cold" {
                    // Leave and come back to simulate re-opening the same trip.
                    app.popToRoot()
                    app.journeys.clear()
                    try? await Task.sleep(for: .milliseconds(300))
                    app.open(.journeys)
                    app.detent = .large
                }
            }
            write(lines)
        },
    ]

    private static func write(_ lines: [String]) {
        let text = lines.joined(separator: "\n") + "\n"
        for l in lines { log.notice("\(l, privacy: .public)") }
        let file = URL.temporaryDirectory.appending(path: "perf-result.txt")
        try? Data(text.utf8).write(to: file, options: .atomic)
    }

    // MARK: First frame watcher

    private final class FirstFrameWatcher: NSObject {
        private var link: CADisplayLink?
        private var ticks = 0
        private let done: () -> Void
        init(_ done: @escaping () -> Void) { self.done = done }
        func start() {
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
        }
        @objc private func tick() {
            ticks += 1
            if ticks >= 1 {
                link?.invalidate()
                link = nil
                done()
            }
        }
    }

    // MARK: Scroll frame meter

    private final class ScrollMeter: NSObject {
        private struct Frame { var dt: Double; var busy: Double; var procCpu: Double; var cpu: Double; var inst: UInt64 }
        private var link: CADisplayLink?
        private var observer: CFRunLoopObserver?
        private var frames: [Frame] = []
        private var lastTs: CFTimeInterval?
        private var every: Double = 1.0 / 60.0
        private var busy: Double = 0
        private var awake: CFTimeInterval?
        private var lastProcCpu: Double = 0
        private var lastCpu: Double = 0
        private var lastInst: UInt64 = 0
        private weak var scrollView: UIScrollView?
        private var startTime: CFTimeInterval = 0
        private var duration: Double = 4.0
        private var maxOffset: CGFloat = 0
        private var done: CheckedContinuation<[String], Never>?
        private var label = ""

        func run(label: String, seconds: Double) async -> [String] {
            self.label = label
            self.duration = seconds
            self.scrollView = Self.findScrollView()
            if let sv = scrollView {
                maxOffset = max(0, sv.contentSize.height - sv.bounds.height)
            }
            return await withCheckedContinuation { cont in
                self.done = cont
                let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { [weak self] _, what in
                    MainActor.assumeIsolated { self?.turned(what) }
                }
                self.observer = obs
                CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
                let s = PerfMeter.snap()
                self.startTime = s.wall
                self.lastProcCpu = s.procCpu
                self.lastCpu = s.cpu
                self.lastInst = s.inst
                let l = CADisplayLink(target: self, selector: #selector(tick))
                l.add(to: .main, forMode: .common)
                self.link = l
            }
        }

        private func turned(_ what: CFRunLoopActivity) {
            let now = CACurrentMediaTime()
            if what == .afterWaiting { awake = now } else if let a = awake { busy += now - a; awake = nil }
        }

        @objc private func tick(_ l: CADisplayLink) {
            let s = PerfMeter.snap()
            if let a = awake { busy += s.wall - a; awake = s.wall }
            if let last = lastTs {
                frames.append(Frame(dt: l.timestamp - last, busy: busy, procCpu: s.procCpu - lastProcCpu, cpu: s.cpu - lastCpu, inst: s.inst &- lastInst))
            }
            lastTs = l.timestamp
            every = l.duration
            busy = 0
            lastProcCpu = s.procCpu
            lastCpu = s.cpu
            lastInst = s.inst

            let elapsed = s.wall - startTime
            if let sv = scrollView {
                let range = max(maxOffset, max(0, sv.contentSize.height - sv.bounds.height))
                if range > 10 {
                    let phase = (elapsed / duration) * 2.0
                    let t = phase <= 1.0 ? phase : max(0, 2.0 - phase)
                    let y = -sv.adjustedContentInset.top + CGFloat(t) * range
                    sv.contentOffset = CGPoint(x: sv.contentOffset.x, y: y)
                }
            }

            if elapsed >= duration {
                link?.invalidate(); link = nil
                if let obs = observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), obs, .commonModes); observer = nil }
                let late = frames.filter { $0.dt > every * 1.5 }.count
                let busyLate = frames.filter { $0.busy > every * 0.9 }.count
                let dts = frames.map { $0.dt * 1000 }.sorted()
                let procCpus = frames.map { $0.procCpu * 1000 }.sorted()
                let cpus = frames.map { $0.cpu * 1000 }.sorted()
                let busys = frames.map { $0.busy * 1000 }.sorted()
                let insts = frames.map { Double($0.inst) / 1e6 }.sorted()
                func p95(_ a: [Double]) -> Double { a.isEmpty ? 0 : a[Int(Double(a.count - 1) * 0.95)] }
                func avg(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
                let rss = Double(s.rss) / (1024 * 1024)
                let summary = [
                    String(format: "scroll_%@ frames=%d late=%d main_over=%d max_offset=%.0f rss_MB=%.1f",
                           label, frames.count, late, busyLate, Double(maxOffset), rss),
                    String(format: "dt_ms avg=%.2f p95=%.2f worst=%.2f", avg(dts), p95(dts), dts.last ?? 0),
                    String(format: "busy_ms avg=%.2f p95=%.2f worst=%.2f", avg(busys), p95(busys), busys.last ?? 0),
                    String(format: "proc_cpu_ms avg=%.2f p95=%.2f worst=%.2f", avg(procCpus), p95(procCpus), procCpus.last ?? 0),
                    String(format: "cpu_ms avg=%.2f p95=%.2f worst=%.2f", avg(cpus), p95(cpus), cpus.last ?? 0),
                    String(format: "inst_M avg=%.3f p95=%.3f worst=%.3f", avg(insts), p95(insts), insts.last ?? 0),
                ]
                done?.resume(returning: summary)
                done = nil
            }
        }

        private static func findScrollView() -> UIScrollView? {
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .filter { !$0.isHidden }
            var best: UIScrollView?
            var bestArea: CGFloat = 0
            func walk(_ v: UIView) {
                if v.isHidden || v.alpha < 0.01 { return }
                if let sv = v as? UIScrollView, sv.isScrollEnabled, sv.contentSize.height > sv.bounds.height + 20 {
                    let area = sv.bounds.width * sv.bounds.height
                    if area > bestArea { bestArea = area; best = sv }
                }
                for sub in v.subviews { walk(sub) }
            }
            for w in windows { walk(w) }
            return best
        }
    }
}
#endif
