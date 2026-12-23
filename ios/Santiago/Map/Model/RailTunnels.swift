import CoreLocation
import Foundation

/// The rail tunnels of Switzerland (OpenStreetMap, `scripts/build-rail-tunnels.mjs`), to draw what runs in one as seen
/// through the ground: MapKit does not say which of its lines are below it.
nonisolated struct RailTunnels: Sendable {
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

    /// One encoded polyline (precision 5) a line.
    init(text: String) { self.init(text.split(separator: "\n").map { Polyline.decode(String($0), precision: 5) }) }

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

    /// Whether what lies from `a` to `b` on a railway is in a tunnel (its middle is).
    func isUnder(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        let px = (a.longitude + b.longitude) / 2, py = (a.latitude + b.latitude) / 2, cx = Self.cellOf(px), cy = Self.cellOf(py)
        let kx = LiveGeo.kx(at: py), ky = LiveGeo.mPerDeg, dx = (b.longitude - a.longitude) * kx, dy = (b.latitude - a.latitude) * ky, dl = hypot(dx, dy)
        for x in cx - 1...cx + 1 { for y in cy - 1...cy + 1 {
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
    /// The app's own, read off the main actor.
    nonisolated static func load() async -> RailTunnels? {
        await Task.detached(priority: .utility) {
            guard let url = Bundle.main.url(forResource: "rail-tunnels", withExtension: "txt")
                    ?? Bundle.main.url(forResource: "rail-tunnels", withExtension: "txt", subdirectory: "Data/Map"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return RailTunnels(text: text)
        }.value
    }
}
