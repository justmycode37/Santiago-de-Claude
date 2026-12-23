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
    private let began = Date()

    init(round middle: CLLocationCoordinate2D, count: Int) {
        var seed: UInt64 = 7
        func random(_ from: Double, _ to: Double) -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return from + (to - from) * Double(seed >> 11) / Double(1 << 53)
        }
        let lines: [(Kante_V1_Mode, String, String, String)] = [
            (.tram, "T", "11", "Verkehrsbetriebe Zürich"), (.bus, "B", "31", "Verkehrsbetriebe Zürich"), (.tram, "T", "4", "Verkehrsbetriebe Zürich"),
            (.rail, "S", "S 12", "SBB"), (.bus, "B", "46", "Verkehrsbetriebe Zürich"), (.rail, "IC", "IC 8", "SBB"),
        ]
        vehicles = (0..<count).map { n in
            let (mode, category, name, owner) = lines[n % lines.count], speed = mode == .rail ? 22.0 : 11.0, stops = mode == .rail ? 1500.0 : 380.0
            var line = Kante_V1_Line()
            (line.mode, line.category, line.name, line.operator) = (mode, category, name, owner)
            // three hops through the middle part, turning a little now and then
            var heading = random(0, 2 * .pi), p = LiveGeo.offset(middle, east: random(-700, 700), north: random(-900, 900))
            p = LiveGeo.offset(p, east: -sin(heading) * stops * 1.5, north: -cos(heading) * stops * 1.5)
            let hops = (0..<3).map { _ in
                var way = [p], metres = 0.0
                while metres < stops {
                    let step = random(8, 40)
                    p = LiveGeo.offset(p, east: sin(heading) * step, north: cos(heading) * step)
                    way.append(p)
                    metres += step
                    heading += random(-0.09, 0.09)
                }
                let motion = HopMotion(accel: 1, brake: 1, cruise: speed, lenM: metres)
                return (from: way[0], to: p, seconds: metres / speed + speed, way: HopWayData(path: Polyline.encode(way, precision: 5), motion: motion))
            }
            let now = hops[1], next = hops[2], stands = n % 5 == 4, share = random(0, 1)
            let dep = stands ? Self.start + random(4, 25) : Self.start - share * now.seconds, leaves = stands ? dep : dep + now.seconds + 20
            let onward = OnwardHop(nextSeq: 3, to: next.to, dep: leaves, arr: leaves + next.seconds, way: next.way)
            var hop = VehicleHop(from: now.from, to: stands ? now.from : now.to, dep: dep, arr: stands ? Self.start : dep + now.seconds, nextSeq: 2,
                                 frac: stands ? 0 : share, t: Self.start, way: stands ? nil : now.way, point: stands ? now.from : nil, onward: onward, mode: mode)
            if stands { hop.onward = OnwardHop(nextSeq: 3, to: now.to, dep: dep, arr: dep + now.seconds, way: now.way) }
            hop.behind = hops[0].way
            hop.lineName = name
            return MapVehicle(id: "fleet\(n)", hop: hop, make: .of(mode: mode, category: category, operator: owner, name: name),
                              line: ShownLine(line, to: "Zürich"), headsign: "Zürich, Bahnhof", live: n % 9 != 0, extra: n % 23 == 0)
        }
        layout.bodies.stopMark = { quay, _ in LiveGeo.offset(quay, east: 2, north: 2) }
        Task { [layout] in layout.tunnels = await RailTunnels.load() }
    }

    private static let start = 120.0
    func engineNow() -> Double { Self.start + Date().timeIntervalSince(began) }
    func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] { [] }
    func vehicleTapped(_ id: String) { openVehicle = id }
}

/// How long the frames take while the map is moved with everything on it: drives the camera, counts the display's frames
/// and writes the result on the map (and to the log, category "Meter").
final class MapMeter: NSObject {
    private let map: MapModel, vehicles: VehicleLayer
    private var last: CFTimeInterval?, every = 1 / 60.0
    private var frames: [Double] = [], costs: [Double] = []

    init(_ map: MapModel, _ vehicles: VehicleLayer) {
        self.map = map
        self.vehicles = vehicles
    }

    struct Result: Equatable {
        var frames: Int, mean: Double, p95: Double, worst: Double
        /// Frames that took more than one and a half of the display's.
        var late: Double

        init(_ list: [Double], every: Double) {
            let s = list.sorted()
            frames = s.count
            mean = s.isEmpty ? 0 : s.reduce(0, +) / Double(s.count)
            p95 = s.isEmpty ? 0 : s[Int(Double(s.count - 1) * 0.95)]
            worst = s.last ?? 0
            late = s.isEmpty ? 0 : Double(s.count { $0 > every * 1.5 }) / Double(s.count)
        }

        var text: String { String(format: "%d frames · mean %.1f · p95 %.1f · worst %.1f ms · late %.1f %%", frames, mean * 1000, p95 * 1000, worst * 1000, late * 100) }
    }

    func run(round c: CLLocationCoordinate2D) async {
        map.setCamera(center: c, zoom: 16.5, heading: 0, pitch: 0, duration: 0)
        try? await Task.sleep(for: .seconds(4)) // (tiles, stops, places)
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        var lines: [String] = []
        let legs: [(String, [(CLLocationCoordinate2D, Double, Double, Double)])] = [
            ("pan", [(LiveGeo.offset(c, east: 500, north: 0), 16.5, 0, 0), (LiveGeo.offset(c, east: 0, north: -500), 16.5, 0, 0)]),
            ("zoom", [(c, 14.2, 0, 0), (c, 17.5, 0, 0)]),
            ("tilt and turn", [(c, 16.5, 60, 55), (LiveGeo.offset(c, east: 0, north: 400), 16.5, 120, 55)]),
        ]
        for (name, moves) in legs {
            (frames, costs, last) = ([], [], nil)
            for (to, zoom, heading, pitch) in moves {
                map.setCamera(center: to, zoom: zoom, heading: heading, pitch: pitch, duration: 2, curve: .linear)
                try? await Task.sleep(for: .seconds(2))
            }
            lines.append("\(name): \(Result(frames, every: every).text)\n   vehicles \(Result(costs, every: every).text)")
        }
        link.invalidate()
        show(lines.joined(separator: "\n"))
    }

    @objc private func tick(_ l: CADisplayLink) {
        if let last { frames.append(l.timestamp - last); costs.append(vehicles.lastCost) }
        (last, every) = (l.timestamp, l.duration)
    }

    private func show(_ text: String) { Self.show(text, on: map) }

    private static let shown = 4711
    static func show(_ text: String, on map: MapModel) {
        Logger(subsystem: "app.omniroute.santiago", category: "Meter").notice("\(text, privacy: .public)")
        map.hostView().view.viewWithTag(shown)?.removeFromSuperview()
        let label = UILabel(frame: CGRect(x: 10, y: 60, width: 380, height: 120)), view = map.hostView().view
        label.numberOfLines = 0
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.backgroundColor = UIColor(white: 0, alpha: 0.8)
        label.textColor = .white
        label.text = text
        label.tag = shown
        view.addSubview(label)
    }
}

/// Do the vehicles stay on the ground while the map moves? Discs that MapKit draws, and in the middle of each a vehicle that
/// stands there: one off its disc has slipped. Measures too how far they are from where MapKit has their places.
final class MapDrift: NSObject, MapLayer, VehicleSource {
    let vehicles: [MapVehicle], layout = VehicleLayout()
    let isStale = false, focusedVehicle: String? = nil, openVehicle: String? = nil, showsAtAnyZoom = true
    private let map: MapModel, middle: CLLocationCoordinate2D
    private lazy var layer = VehicleLayer(source: self)
    private var offsets: [Double] = []

    init(_ map: MapModel, round c: CLLocationCoordinate2D) {
        self.map = map
        middle = c
        vehicles = [(-90.0, 150.0), (90, 150), (0, 0), (-90, -120), (90, -120), (-200, 0), (200, 0)].enumerated().map { n, at in
            let p = LiveGeo.offset(c, east: at.0, north: at.1)
            return MapVehicle(id: "\(n)", hop: VehicleHop(from: p, to: p, dep: 0, arr: 0, nextSeq: 1, mode: .tram), make: .of(mode: .tram, category: "T", operator: "", name: "4"),
                              line: ShownLine(category: "T", number: "4"), headsign: "")
        }
    }

    func engineNow() -> Double { 0 }
    func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] { [] }
    func vehicleTapped(_ id: String) {}

    func attach(to surface: MapSurface) {
        surface.setShapes(vehicles.map { MapShape(id: $0.id, geometry: .circle($0.hop.from, radius: 14), fill: .systemYellow) })
    }

    @objc private func tick() { offsets += vehicles.compactMap { layer.debugOff($0.id, $0.hop.from) } }

    /// Back and forth for as long as the scene is open.
    func run() async {
        map.add(self)
        map.add(layer)
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        let to: [(Double, Double, Double, Double, Double)] = [(150, 0, 17, 0, 0), (-150, 100, 16.3, 0, 0), (0, -100, 17.2, 70, 0), (100, 50, 16.6, 30, 50), (0, 0, 17, 0, 0)]
        while !Task.isCancelled {
            for (east, north, zoom, heading, pitch) in to {
                offsets = []
                map.setCamera(center: LiveGeo.offset(middle, east: east, north: north), zoom: zoom, heading: heading, pitch: pitch, duration: 2, curve: .linear)
                try? await Task.sleep(for: .seconds(2))
                let s = offsets.sorted()
                if let worst = s.last { MapMeter.show(String(format: "to zoom %.1f, pitch %.0f, heading %.0f: off the ground by median %.2f, worst %.2f pt", zoom, pitch, heading, s[s.count / 2], worst), on: map) }
            }
        }
        link.invalidate()
    }
}
#endif
