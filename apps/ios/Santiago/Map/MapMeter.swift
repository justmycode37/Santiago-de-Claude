#if DEBUG
    import CoreLocation
    import OSLog
    import UIKit

    /// Vehicles that are always the same, for pictures and for the frame meter, as the engine tells of them: each between two
    /// stops of a way of its own round a point, or standing at one, with the hop it came by and the one it goes on to, how it
    /// speeds up and brakes, and marks where the trams halt.
    final class VehicleFleet: VehicleSource {
        let vehicles: [MapVehicle]
        let layout = VehicleLayout()
        var isStale = false, focusedVehicle: String?, openVehicle: String?, showsAtAnyZoom = false
        private var began = Date()
        /// All of them where they were at first.
        func restart() {
            began = Date()
        }

        /// One of each formation (their names in `fleet.json`), side by side, 12 m apart, the first the northernmost: to look at them.
        init(round middle: CLLocationCoordinate2D, each names: [String]) {
            vehicles = names.enumerated().compactMap { n, name in
                guard let make = VehicleRoster.shared?.make(name) else { return nil }
                let c = LiveGeo.offset(middle, east: 0, north: (Double(names.count - 1) / 2 - Double(n)) * 12),
                    a = LiveGeo.offset(c, east: -400, north: 0), b = LiveGeo.offset(c, east: 400, north: 0)
                return MapVehicle(
                    id: name,
                    hop: VehicleHop(
                        from: a,
                        to: b,
                        dep: -5e8,
                        arr: 5e8,
                        nextSeq: 2,
                        way: HopWayData(path: Polyline.encode([a, c, b], precision: Polyline.hopPrecision)),
                        mode: .rail
                    ),
                    make: make,
                    line: ShownLine(category: "S", number: "\(n + 1)"),
                    headsign: ""
                )
            }
        }

        /// - Parameter isReal: rail and trams as the models there are of them, else as plain ones
        init(round middle: CLLocationCoordinate2D, count: Int, isReal: Bool = false) {
            var seed: UInt64 = 7
            func random(_ from: Double, _ to: Double) -> Double {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return from + (to - from) * Double(seed >> 11) / Double(1 << 53)
            }
            let lines: [(Kante_V1_Mode, String, String, String)] = [
                (.tram, "T", "11", "Verkehrsbetriebe Zürich"), (.bus, "B", "31", "Verkehrsbetriebe Zürich"), (
                    .tram,
                    "T",
                    "4",
                    "Verkehrsbetriebe Zürich"
                ),
                (.rail, "S", "S 12", "SBB"), (.bus, "B", "46", "Verkehrsbetriebe Zürich"), (.rail, "IC", "IC 8", "SBB"),
            ]
            vehicles = (0 ..< count).map { n in
                let (mode, category, name, owner) = lines[n % lines.count], speed = mode == .rail ? 22.0 : 11.0,
                    stops = mode == .rail ? 1500.0 : 380.0
                var line = Kante_V1_Line()
                (line.mode, line.category, line.name, line.operator) = (mode, category, name, owner)
                // three hops through the middle part, turning a little now and then
                var heading = random(0, 2 * .pi), p = LiveGeo.offset(
                    middle,
                    east: random(-700, 700),
                    north: random(-900, 900)
                )
                p = LiveGeo.offset(p, east: -sin(heading) * stops * 1.5, north: -cos(heading) * stops * 1.5)
                let hops = (0 ..< 3).map { _ in
                    var way = [p], metres = 0.0
                    while metres < stops {
                        let step = random(8, 40)
                        p = LiveGeo.offset(p, east: sin(heading) * step, north: cos(heading) * step)
                        way.append(p)
                        metres += step
                        heading += random(-0.09, 0.09)
                    }
                    let motion = HopMotion(accel: 1, brake: 1, cruise: speed, lenM: metres)
                    return (
                        from: way[0],
                        to: p,
                        seconds: metres / speed + speed,
                        way: HopWayData(path: Polyline.encode(way, precision: 5), motion: motion)
                    )
                }
                let now = hops[1], next = hops[2], stands = n % 5 == 4, share = random(0, 1)
                let dep = stands ? Self.start + random(4, 25) : Self.start - share * now.seconds,
                    leaves = stands ? dep : dep + now.seconds + 20
                let onward = OnwardHop(nextSeq: 3, to: next.to, dep: leaves, arr: leaves + next.seconds, way: next.way)
                var hop = VehicleHop(
                    from: now.from,
                    to: stands ? now.from : now.to,
                    dep: dep,
                    arr: stands ? Self.start : dep + now.seconds,
                    nextSeq: 2,
                    frac: stands ? 0 : share,
                    t: Self.start,
                    way: stands ? nil : now.way,
                    point: stands ? now.from : nil,
                    onward: onward,
                    mode: mode
                )
                if stands { hop.onward = OnwardHop(
                    nextSeq: 3,
                    to: now.to,
                    dep: dep,
                    arr: dep + now.seconds,
                    way: now.way
                ) }
                hop.behind = hops[0].way
                hop.lineName = name
                let plain = VehicleMake.of(mode: mode, category: category, operator: owner, name: name)
                return MapVehicle(
                    id: "fleet\(n)",
                    hop: hop,
                    make: isReal ? Self.real(mode, n) ?? plain : plain,
                    line: ShownLine(line, to: "Zürich"),
                    headsign: "Zürich, Bahnhof",
                    live: n % 9 != 0,
                    extra: n % 23 == 0
                )
            }
            layout.bodies.stopMark = { quay, _ in LiveGeo.offset(quay, east: 2, north: 2) }
            Task { [layout] in layout.tunnels = await RailTunnels.load() }
        }

        private static func real(_ mode: Kante_V1_Mode, _ n: Int) -> VehicleMake? {
            let names = mode == .rail ? ["dpz", "rabe511-6", "rabe514-4", "sbb-icn", "sbb-ic2000-8"] : mode == .tram
                ? ["vbz-flexity", "vbz-cobra", "vbz-tram2000"] : []
            return names.isEmpty ? nil : VehicleRoster.shared?.make(names[n % names.count])
        }
        private static let start = 120.0
        func engineNow() -> Double {
            Self.start + Date().timeIntervalSince(began)
        }
        func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] {
            []
        }
        func vehicleTapped(_ id: String) {
            openVehicle = id
        }
    }

    /// How long the frames take while the map is moved with everything on it: drives the camera, counts the display's frames
    /// and writes the result on the map (and to the log, category "Meter"): `cpu` is what the main thread worked, `main thread` how long it took over it (on a busy Mac that is
    /// more). For the late frames it tells how long the main
    /// thread was at work, and with which part of the map: what is late without that is MapLibre's own drawing, or a busy Mac.
    final class MapMeter: NSObject {
        private struct Frame { var time: Double, busy: Double, cpu: Double, parts: [String: Double] }

        private let map: MapModel
        private var last: CFTimeInterval?, every = 1 / 60.0
        private var frames: [Frame] = []
        private var busy = 0.0, awake: CFTimeInterval?
        private var worked = 0.0, commits = 0.0
        /// Seconds this thread has worked so far.
        private static func work() -> Double {
            Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
        }

        init(_ map: MapModel) {
            self.map = map
        }

        func run(round c: CLLocationCoordinate2D) async {
            map.setCamera(center: c, zoom: 16.5, heading: 0, pitch: 0, duration: 0)
            try? await Task.sleep(for: .seconds(4)) // (tiles, stops, places)
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            let watch = CFRunLoopObserverCreateWithHandler(
                nil,
                CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue,
                true,
                .max
            ) { _, what in
                MainActor.assumeIsolated { self.turned(what) }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
            // `render`: MapLibre's drawing, from its call for a frame to the end of it. `commit`: Core Animation's (it comes at 2,000,000 before the loop waits).
            let all = CFRunLoopActivity.beforeTimers.rawValue | CFRunLoopActivity.beforeSources
                .rawValue | CFRunLoopActivity.beforeWaiting.rawValue
            let drawn = CFRunLoopObserverCreateWithHandler(nil, all, true, .min) { _, _ in
                MainActor.assumeIsolated { if let t = MapCost.drawingSince { MapCost.add(
                    "render",
                    CACurrentMediaTime() - t
                ); MapCost.drawingSince = nil } }
            }
            let before = CFRunLoopObserverCreateWithHandler(
                nil,
                CFRunLoopActivity.beforeWaiting.rawValue,
                true,
                1_999_999
            ) { _, _ in MainActor.assumeIsolated { self.commits = CACurrentMediaTime() } }
            let after = CFRunLoopObserverCreateWithHandler(
                nil,
                CFRunLoopActivity.beforeWaiting.rawValue,
                true,
                2_000_001
            ) { _, _ in MainActor.assumeIsolated { MapCost.add("commit", CACurrentMediaTime() - self.commits) } }
            for o in [drawn, before, after] { CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes) }
            defer { for o in [drawn, before, after] { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) } }
            var lines: [String] = []
            let legs: [(String, [(CLLocationCoordinate2D, Double, Double, Double)])] = [
                (
                    "pan",
                    [
                        (LiveGeo.offset(c, east: 500, north: 0), 16.5, 0, 0),
                        (LiveGeo.offset(c, east: 0, north: -500), 16.5, 0, 0)
                    ]
                ),
                ("zoom", [(c, 14.2, 0, 0), (c, 17.5, 0, 0)]),
                ("again", [(c, 14.2, 0, 0), (c, 17.5, 0, 0)]),
                ("tilt", [(c, 16.5, 60, 55), (LiveGeo.offset(c, east: 0, north: 400), 16.5, 120, 55)]),
            ]
            for (name, moves) in legs {
                _ = MapCost.take()
                (frames, last, busy) = ([], nil, 0)
                for (to, zoom, heading, pitch) in moves {
                    map.setCamera(center: to, zoom: zoom, heading: heading, pitch: pitch, duration: 2, curve: .linear)
                    try? await Task.sleep(for: .seconds(2))
                }
                lines.append(report(name))
            }
            link.invalidate()
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), watch, .commonModes)
            Self.show((lines + ["SHADERS on the main thread", ShaderTimes.report]).joined(separator: "\n"), on: map)
        }

        private func turned(_ what: CFRunLoopActivity) {
            let now = CACurrentMediaTime()
            if what == .afterWaiting { awake = now } else if let a = awake { busy += now - a; awake = nil }
        }

        /// A frame ends where the next begins: what the main thread did until now belongs to the one before.
        @objc private func tick(_ l: CADisplayLink) {
            let now = CACurrentMediaTime()
            if let a = awake { busy += now - a; awake = now }
            let work = Self.work()
            if let last { frames.append(Frame(
                time: l.timestamp - last,
                busy: busy,
                cpu: work - worked,
                parts: MapCost.take()
            )) } else { _ = MapCost.take() }
            (last, every, busy, worked) = (l.timestamp, l.duration, 0, work)
        }

        private func report(_ name: String) -> String {
            func ms(_ s: Double) -> String {
                String(format: "%.1f", s * 1000)
            }
            func text(_ list: [Double]) -> String {
                let s = list.sorted()
                guard !s.isEmpty else { return "–" }
                return "\(ms(s.reduce(0, +) / Double(s.count))) · p95 \(ms(s[Int(Double(s.count - 1) * 0.95)])) · worst \(ms(s.last ?? 0))"
            }
            let late = frames.filter { $0.time > every * 1.5 }, busy = frames.filter { $0.busy > every * 0.9 }
            let parts = Set(frames.flatMap(\.parts.keys)).sorted().compactMap { p in
                let list = frames.map { $0.parts[p] ?? 0 }
                return (list.max() ?? 0) > 0.001 ? "  \(p) \(text(list))" : nil
            }
            let worst = frames.sorted { $0.busy > $1.busy }.prefix(3).map { f in
                "\(ms(f.busy)) (" + f.parts.filter { $0.value > 0.001 }.sorted { $0.value > $1.value }
                    .map { "\($0.key) \(ms($0.value))" }.joined(separator: ", ") + ")"
            }
            return """
            \(name.uppercased()) \(frames.count) frames \(text(frames.map(\.time))) ms
              late \(late.count) (\(String(format: "%.1f", 100 * Double(late.count) / Double(max(frames.count, 1)))) %), main thread too long \(busy.count)
              cpu \(text(frames.map(\.cpu)))
              main thread \(text(frames.map(\.busy)))
            \(parts.joined(separator: "\n"))
              longest \(worst.joined(separator: ", "))
            """
        }

        private static let shown = 4711
        static func show(_ text: String, on map: MapModel) {
            for line in text
                .split(separator: "\n")
            {
                Logger(subsystem: "app.omniroute.santiago", category: "Meter").notice("\(line, privacy: .public)")
            }
            let view = map.hostView().view
            view.viewWithTag(shown)?.removeFromSuperview()
            let label = UILabel()
            label.numberOfLines = 0
            label.font = .monospacedDigitSystemFont(ofSize: 9, weight: .medium)
            label.backgroundColor = UIColor(white: 0, alpha: 0.8)
            label.textColor = .white
            label.text = text
            label.tag = shown
            // (between the buttons, on whichever side they are)
            label.frame = CGRect(
                origin: CGPoint(x: 64, y: 62),
                size: label.sizeThatFits(CGSize(width: view.bounds.width - 128, height: 700))
            )
            view.addSubview(label)
        }
    }

    /// Do the vehicles stay on the ground while the map moves? Discs that MapLibre draws, and in the middle of each a vehicle that
    /// stands there: one off its disc has slipped. Measures too how far they are from where the map has their places.
    final class MapDrift: NSObject, MapLayer, VehicleSource {
        let vehicles: [MapVehicle], layout = VehicleLayout()
        let isStale = false, focusedVehicle: String? = nil, openVehicle: String? = nil, showsAtAnyZoom = true
        private let map: MapModel, middle: CLLocationCoordinate2D
        private lazy var layer = VehicleLayer(source: self)
        private var offsets: [Double] = []

        init(_ map: MapModel, round c: CLLocationCoordinate2D) {
            self.map = map
            middle = c
            vehicles = [(-90.0, 150.0), (90, 150), (0, 0), (-90, -120), (90, -120), (-200, 0), (200, 0)].enumerated()
                .map { n, at in
                    let p = LiveGeo.offset(c, east: at.0, north: at.1)
                    return MapVehicle(
                        id: "\(n)",
                        hop: VehicleHop(from: p, to: p, dep: 0, arr: 0, nextSeq: 1, mode: .tram),
                        make: .of(mode: .tram, category: "T", operator: "", name: "4"),
                        line: ShownLine(category: "T", number: "4"),
                        headsign: ""
                    )
                }
        }

        func engineNow() -> Double {
            0
        }
        func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] {
            []
        }
        func vehicleTapped(_ id: String) {}

        func attach(to surface: MapSurface) {
            surface.setShapes(vehicles.map { MapShape(
                id: $0.id,
                geometry: .circle($0.hop.from, radius: 14),
                fill: .systemYellow
            ) })
        }

        @objc private func tick() {
            offsets += vehicles.compactMap { layer.debugOff($0.id, $0.hop.from) }
        }

        /// Back and forth for as long as the scene is open.
        func run() async {
            map.add(self)
            map.add(layer)
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            let to: [(Double, Double, Double, Double, Double)] = [
                (150, 0, 17, 0, 0),
                (-150, 100, 16.3, 0, 0),
                (0, -100, 17.2, 70, 0),
                (100, 50, 16.6, 30, 50),
                (0, 0, 17, 0, 0)
            ]
            while !Task.isCancelled {
                for (east, north, zoom, heading, pitch) in to {
                    offsets = []
                    map.setCamera(
                        center: LiveGeo.offset(middle, east: east, north: north),
                        zoom: zoom,
                        heading: heading,
                        pitch: pitch,
                        duration: 2,
                        curve: .linear
                    )
                    try? await Task.sleep(for: .seconds(2))
                    let s = offsets.sorted()
                    if let worst = s.last { MapMeter.show(
                        String(
                            format: "to zoom %.1f, pitch %.0f, heading %.0f: off the ground by median %.2f, worst %.2f pt",
                            zoom,
                            pitch,
                            heading,
                            s[s.count / 2],
                            worst
                        ),
                        on: map
                    ) }
                }
            }
            link.invalidate()
        }
    }
#endif
