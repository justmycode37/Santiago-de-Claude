#if DEBUG
import CoreLocation
import OSLog
import UIKit

/// Vehicles that are always the same, for pictures and for the frame meter: each on a way of its own round a point, two
/// minutes into a drive of about ten.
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
            let (mode, category, name, owner) = lines[n % lines.count], speed = mode == .rail ? 14.0 : 8.0
            var line = Kante_V1_Line()
            (line.mode, line.category, line.name, line.operator) = (mode, category, name, owner)
            // it goes through the middle part, turning a little now and then
            var heading = random(0, 2 * .pi), p = LiveGeo.offset(middle, east: random(-700, 700), north: random(-900, 900)), metres = 0.0
            p = LiveGeo.offset(p, east: -sin(heading) * speed * 120, north: -cos(heading) * speed * 120)
            var way = [p]
            while metres < speed * 600 {
                let step = random(60, 220)
                p = LiveGeo.offset(p, east: sin(heading) * step, north: cos(heading) * step)
                way.append(p)
                metres += step
                heading += random(-0.4, 0.4)
            }
            let hop = VehicleHop(from: way[0], to: way[way.count - 1], dep: 0, arr: metres / speed, nextSeq: 2,
                                 way: HopWayData(path: Polyline.encode(way, precision: 5)), mode: mode)
            return MapVehicle(id: "fleet\(n)", hop: hop, make: .of(mode: mode, category: category, operator: owner, name: name),
                              line: ShownLine(line, to: "Zürich"), headsign: "Zürich, Bahnhof", live: n % 9 != 0, extra: n % 23 == 0)
        }
    }

    func engineNow() -> Double { 120 + Date().timeIntervalSince(began) }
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

    private func show(_ text: String) {
        Logger(subsystem: "app.omniroute.santiago", category: "Meter").notice("\(text, privacy: .public)")
        let label = UILabel(frame: CGRect(x: 10, y: 130, width: 380, height: 130)), view = map.hostView().view
        label.numberOfLines = 0
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.backgroundColor = UIColor(white: 0, alpha: 0.8)
        label.textColor = .white
        label.text = text
        view.addSubview(label)
    }
}
#endif
