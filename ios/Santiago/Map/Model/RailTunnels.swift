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
        let parts = text.split(separator: "\n", omittingEmptySubsequences: false).split(separator: "", maxSplits: 1).map { part in
            part.filter { !$0.isEmpty }.map { Polyline.decode(String($0), precision: 5) }
        }
        self.init(trains: parts.first ?? [], trams: parts.count > 1 ? parts[1] : [])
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
        let px = (a.longitude + b.longitude) * 0.5, py = (a.latitude + b.latitude) * 0.5, cx = Self.cellOf(px), cy = Self.cellOf(py)
        let kx = LiveGeo.kx(at: py), ky = LiveGeo.mPerDeg, dx = (b.longitude - a.longitude) * kx, dy = (b.latitude - a.latitude) * ky
        let dl2 = dx * dx + dy * dy
        let along2 = Self.along * Self.along, snap2 = Self.snap * Self.snap
        for x in cx - 1...cx + 1 { for y in cy - 1...cy + 1 {
            guard let list = cells[Self.key(x, y)] else { continue }
            for n in list {
                let i = Int(n), sx = (bx[i] - ax[i]) * kx, sy = (by[i] - ay[i]) * ky, l2 = sx * sx + sy * sy
                guard l2 > 0 else { continue }
                if dl2 > 0 {
                    let dot = sx * dx + sy * dy
                    guard dot * dot >= along2 * l2 * dl2 else { continue }
                }
                let u = min(1, max(0, ((px - ax[i]) * kx * sx + (py - ay[i]) * ky * sy) / l2))
                let rx = (ax[i] - px) * kx + u * sx, ry = (ay[i] - py) * ky + u * sy
                if rx * rx + ry * ry <= snap2 { return true }
            }
        } }
        return false
    }
}

extension RailTunnels {
    /// The app's own, read off the main actor.
    nonisolated static func load() async -> RailTunnels? {
        await Task.detached(priority: .utility) {
            if let url = Bundle.main.url(forResource: "rail-tunnels", withExtension: "bin")
                    ?? Bundle.main.url(forResource: "rail-tunnels", withExtension: "bin", subdirectory: "Data/Map"),
               let data = try? Data(contentsOf: url, options: .mappedIfSafe),
               data.count > 8, data[data.startIndex] == 0x52, data[data.startIndex + 1] == 0x54,
               data[data.startIndex + 2] == 0x4E, data[data.startIndex + 3] == 0x31,
               let raw = try? (data.dropFirst(8) as NSData).decompressed(using: .zlib) as Data {
                return RailTunnels(text: String(decoding: raw, as: UTF8.self))
            }
            guard let url = Bundle.main.url(forResource: "rail-tunnels", withExtension: "txt")
                    ?? Bundle.main.url(forResource: "rail-tunnels", withExtension: "txt", subdirectory: "Data/Map"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return RailTunnels(text: text)
        }.value
    }
}
