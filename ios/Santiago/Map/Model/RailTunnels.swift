import CoreLocation
import Foundation

/// The rail tunnels of Switzerland (OpenStreetMap, `scripts/build-rail-tunnels.mjs`), to draw what runs in one as seen
/// through the ground. Trains and trams apart: a street's trams run
/// for hundreds of metres right above a railway tunnel (Bahnhofplatz in Zürich).
nonisolated struct RailTunnels: Sendable {
    private var trains: TunnelLines, trams: TunnelLines

    var count: Int { trains.count + trams.count }

    init(trains: [[CLLocationCoordinate2D]], trams: [[CLLocationCoordinate2D]] = []) {
        self.trains = TunnelLines(trains)
        self.trams = TunnelLines(trams)
    }

    /// One encoded polyline (precision 5) a line: those of trains, an empty line, those of trams and metros.
    init(text: String) {
        let l = Self.lines(text)
        self.init(trains: l.trains, trams: l.trams)
    }

    /// How high the rails lie in them. Only the world in 3D asks: it is made apart, and each who asks keeps a copy, as it remembers.
    static func heights(text: String) -> TunnelHeights {
        let l = lines(text)
        return TunnelHeights(trains: l.trains, trams: l.trams)
    }

    private static func lines(_ text: String) -> (trains: [[CLLocationCoordinate2D]], trams: [[CLLocationCoordinate2D]]) {
        let parts = text.split(separator: "\n", omittingEmptySubsequences: false).split(separator: "", maxSplits: 1).map { part in
            part.filter { !$0.isEmpty }.map { Polyline.decode(String($0), precision: 5) }
        }
        return (parts.first ?? [], parts.count > 1 ? parts[1] : [])
    }

    /// The parts of a ride in tunnels, in shares of its length on the map (as `MapShape.trim` counts).
    /// Shorter ones than a bridge over the tracks do not count, nor do gaps in one that are no longer.
    func stretches(of way: [CLLocationCoordinate2D], _ mode: LineMode) -> [ClosedRange<Double>] {
        guard way.count > 1, mode == .train || mode == .tram else { return [] }
        let p = way.map { (x: ($0.longitude + 180) / 360, y: MapFit.mercatorY($0.latitude)) }, lengths = zip(p, p.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }, all = lengths.reduce(0, +)
        guard all > 0 else { return [] }
        let metre = 1 / (MapZoom.equatorM * cos(way[0].latitude * .pi / 180)), shortest = 40 * metre
        var out: [(from: Double, to: Double)] = [], done = 0.0
        for (i, l) in lengths.enumerated() where l > 0 {
            defer { done += l }
            // (a long straight piece may go in and out of one)
            let n = max(1, Int((l / (30 * metre)).rounded(.up)))
            func at(_ k: Int) -> CLLocationCoordinate2D {
                let t = Double(k) / Double(n)
                return CLLocationCoordinate2D(latitude: way[i].latitude + (way[i + 1].latitude - way[i].latitude) * t, longitude: way[i].longitude + (way[i + 1].longitude - way[i].longitude) * t)
            }
            for k in 0..<n where (mode == .tram ? trams : trains).isUnder(at(k), at(k + 1)) {
                let from = done + l * Double(k) / Double(n), to = done + l * Double(k + 1) / Double(n)
                if let last = out.last, from - last.to < shortest { out[out.count - 1].to = to } else { out.append((from, to)) }
            }
        }
        return out.filter { $0.to - $0.from >= shortest }.map { min(1, $0.from / all)...min(1, $0.to / all) }
    }

    /// Whether what lies from `a` to `b` on the rails of such a vehicle is in a tunnel (its middle is).
    func isUnder(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, _ mode: Kante_V1_Mode) -> Bool {
        (mode == .tram || mode == .metro ? trams : trains).isUnder(a, b)
    }
}

/// Lines, to be asked whether something lies along one of them.
private nonisolated struct TunnelLines: Sendable {
    /// Ends of the pieces, as longitude and latitude.
    private var ax: [Double] = [], ay: [Double] = [], bx: [Double] = [], by: [Double] = []
    private var cells: [Int64: [Int32]] = [:]
    /// Degrees; about 40 by 55 m.
    private static let cell = 0.0005
    /// How far off its line a train is drawn at most (m, the web's RAIL_SNAP_M), and how much it may cross it.
    private static let snap = 4.0, along = cos(35 * Double.pi / 180)

    var count: Int { ax.count }

    init(_ lines: [[CLLocationCoordinate2D]]) {
        for line in lines { for (a, b) in zip(line, line.dropFirst()) { add(a, b) } }
    }

    private static func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }
    private static func cellOf(_ v: Double) -> Int { Int((v / cell).rounded(.down)) }

    private mutating func add(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) {
        let i = Int32(ax.count)
        ax.append(a.longitude); ay.append(a.latitude); bx.append(b.longitude); by.append(b.latitude)
        let steps = max(1, Int((max(abs(b.longitude - a.longitude), abs(b.latitude - a.latitude)) / Self.cell * 2).rounded(.up)))
        var last: Int64?
        for s in 0...steps {
            let t = Double(s) / Double(steps)
            let k = Self.key(Self.cellOf(a.longitude + (b.longitude - a.longitude) * t), Self.cellOf(a.latitude + (b.latitude - a.latitude) * t))
            if k != last { cells[k, default: []].append(i); last = k }
        }
    }

    func isUnder(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        let px = (a.longitude + b.longitude) / 2, py = (a.latitude + b.latitude) / 2, r = Self.cell * 0.4
        let kx = LiveGeo.kx(at: py), ky = LiveGeo.mPerDeg, dx = (b.longitude - a.longitude) * kx, dy = (b.latitude - a.latitude) * ky, dl = hypot(dx, dy)
        // (what is within `snap`, and as far again as a line may cut the corner of a cell without being in it: two or three cells of nine)
        for x in Self.cellOf(px - r)...Self.cellOf(px + r) { for y in Self.cellOf(py - r)...Self.cellOf(py + r) {
            for n in cells[Self.key(x, y)] ?? [] {
                let i = Int(n), sx = (bx[i] - ax[i]) * kx, sy = (by[i] - ay[i]) * ky, l2 = sx * sx + sy * sy
                guard l2 > 0, dl == 0 || abs(sx * dx + sy * dy) >= Self.along * l2.squareRoot() * dl else { continue }
                let u = min(1, max(0, ((px - ax[i]) * kx * sx + (py - ay[i]) * ky * sy) / l2))
                if hypot((ax[i] - px) * kx + u * sx, (ay[i] - py) * ky + u * sy) <= Self.snap { return true }
            }
        } }
        return false
    }
}

extension RailTunnels {
    /// The app's own, read once, off the main actor.
    nonisolated static func load() async -> RailTunnels? { await all.value }
    private static let all = Task { await read(RailTunnels.init(text:)) }
    nonisolated static func loadHeights() async -> TunnelHeights? { await read(heights(text:)) }

    private nonisolated static func read<T: Sendable>(_ make: @escaping @Sendable (String) -> T) async -> T? {
        await Task.detached(priority: .utility) {
            guard let url = Bundle.main.url(forResource: "rail-tunnels", withExtension: "txt")
                    ?? Bundle.main.url(forResource: "rail-tunnels", withExtension: "txt", subdirectory: "Data/Map"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return make(text)
        }.value
    }
}
