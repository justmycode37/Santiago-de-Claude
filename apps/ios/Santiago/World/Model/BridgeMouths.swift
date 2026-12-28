import CoreLocation
import Foundation
import simd

/// Where a way goes into a covered bridge and out of it (`bridge-mouths.txt`, made by `make-bridge-mouths.py`).
///
/// swisstopo has a covered bridge as a closed box among its houses: a road or a path would run against a wall. An opening is one face just before that wall (`BridgeMesh.mouths`), in which `BridgeShader` draws what
/// one would see behind it. The houses themselves stay as they are.
nonisolated struct BridgeMouths: Sendable {
    struct Mouth: Sendable, Equatable {
        /// The middle of its floor, on the wall, and metres above the sea there.
        var place: CLLocationCoordinate2D, floor: Double
        /// Where the wall looks: out of the bridge, east and north, of one metre.
        var out: SIMD2<Double>
        var wide: Double
        /// Metres above the floor, for whoever stands before it: at its left edge, where it is highest, and at its right edge; and how far to the right of its middle it is highest.
        var left: Double, peak: Double, right: Double, apex: Double
        /// Metres straight in to where one sees out again; 0: one does not.
        var through: Double
        /// The house, by the first eight digits of its number.
        var house: UInt32

        static func == (a: Mouth,
                        b: Mouth) -> Bool
        {
            a.house == b.house && a.place.latitude == b.place.latitude && a.place.longitude == b
                .place.longitude && a.out == b.out
        }
    }
    let all: [Mouth]
    private let squares: [TileKey: [Int]], houses: [UInt32: [Int]]

    /// One to a line: longitude, latitude, metres above the sea of its floor, the degrees its wall looks to, how wide it is, how high (or left, peak, right and where that is), how far it is to the other end, the house.
    /// A line that says something else is left out.
    init(_ text: String) {
        let some = text.split(separator: "\n").compactMap { line -> Mouth? in
            let w = line.split(separator: " "),
                h = w.count == 8 ? w[5].split(separator: ",").compactMap { Double($0) } : [], n = w.count == 8 ? [
                    0,
                    1,
                    2,
                    3,
                    4,
                    6
                ].compactMap { Double(w[$0]) } : []
            guard n.count == 6, h.count == 1 || h.count == 4, let house = UInt32(w[7], radix: 16) else { return nil }
            guard abs(n[0]) < 180, abs(n[1]) < 85, (-500 ..< 5000).contains(n[2]), abs(n[3]) <= 360,
                  (0.5 ..< 40).contains(n[4]), (0 ..< 1000).contains(n[5]),
                  h.prefix(3).allSatisfy({ (0.5 ..< 12).contains($0) }) else { return nil }
            let apex = h.count == 4 ? h[3] : 0, turn = n[3] * .pi / 180
            guard abs(apex) <= n[4] / 2 else { return nil }
            return Mouth(
                place: CLLocationCoordinate2D(latitude: n[1], longitude: n[0]),
                floor: n[2],
                out: SIMD2(sin(turn), cos(turn)),
                wide: n[4],
                left: h[0],
                peak: h.count == 4 ? h[1] : h[0],
                right: h.count == 4 ? h[2] : h[0],
                apex: apex,
                through: n[5],
                house: house
            )
        }
        all = some
        squares = Dictionary(grouping: some.indices) { Self.square(some[$0].place) }
        houses = Dictionary(grouping: some.indices) { some[$0].house }
    }

    static func square(_ p: CLLocationCoordinate2D) -> TileKey {
        let n = Double(1 << BridgeIndex.level)
        return TileKey(BridgeIndex.level, Int(LocalFrame.x(p.longitude) * n), Int(LocalFrame.y(p.latitude) * n))
    }
    /// Those in a square of the bridges'.
    subscript(key: TileKey) -> [Mouth] {
        squares[key]?.map { all[$0] } ?? []
    }
    /// The squares in which one of these houses (`BuildingMesh.key`) has an opening, and which houses that are.
    func squares(of keys: Set<UInt64>) -> [TileKey: Set<UInt32>] {
        var out: [TileKey: Set<UInt32>] = [:]
        for k in keys {
            let house = UInt32(truncatingIfNeeded: k >> 16)
            for i in houses[house] ?? [] { out[Self.square(all[i].place), default: []].insert(house) }
        }
        return out
    }

    /// The app's, read once, by whoever is first; none without an app round this.
    static let app = BridgeMouths((Bundle.main.url(
        forResource: "bridge-mouths",
        withExtension: "txt",
        subdirectory: "Data/Map"
    ) ?? Bundle.main.url(forResource: "bridge-mouths", withExtension: "txt")
        ?? ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
        .map { URL(filePath: $0 + "/Map/bridge-mouths.txt") }).flatMap { try? String(
        contentsOf: $0,
        encoding: .utf8
    ) } ?? "")
}

nonisolated extension BridgeMesh {
    /// Metres an opening's face stands before its wall. (The houses' corners are rounded to a tenth of a metre, so it may still lie in one by 2 cm: that it hides the wall, and does not flicker with it from afar, is the depth's doing, `BridgeShader`.) And how far it goes
    /// down below its floor: the road there is as high as the survey has it, give or take some decimetres, and hides what is too much.
    static let before = 0.05, below = 0.35
    /// Metres that a unit of `nz` is of the way through (`mouth`). And what `edge` holds of one: half its width in the lower ten bits, 2 cm each, and in the others how high it is, 20 cm each (rather too high: its own upper edge is never over the roof).
    static let deep = 254.0, fine = 0.02, coarse = 0.2
    static func size(half: Double, high: Double) -> Int {
        min(1023, Int((half / fine).rounded())) + 1024 * min(
            63,
            Int((high / coarse - 1e-6).rounded(.up))
        )
    }
    /// Metres an opening may lie over or under all decks of its square: one that is further off is a mistake, and would make the corners of the whole square coarser (`step`).
    static let off = 50.0

    /// The openings of covered bridges: two triangles each, one more up to a gable.
    mutating func mouths(_ some: [BridgeMouths.Mouth]) {
        let was = layer
        layer = .near
        defer { layer = was }
        for m in some {
            let at = frame.metres(m.place) + m.out * Self.before, right = SIMD2(-m.out.y, m.out.x), half = m.wide / 2,
                size = Double(Self.size(
                    half: half,
                    high: m.peak
                )) / 100, n = SIMD3(m.out.x, m.out.y, min(1, m.through / Self.deep))
            func corner(_ x: Double, _ up: Double) -> Int {
                let p = at + right * x
                corners.append(Corner(
                    p: SIMD3(p.x, p.y, m.floor + up),
                    n: n,
                    tone: Self.mouth,
                    beside: x,
                    edge: size,
                    high: up
                ))
                return corners.count - 1
            }
            let a = corner(-half, -Self.below), b = corner(half, -Self.below), c = corner(-half, m.left), d = corner(
                half,
                m.right
            )
            quad(a, b, c, d)
            if m.peak > max(m.left, m.right) + 0.01 || m.left != m.right { quad(c, d, corner(m.apex, m.peak), d) }
        }
    }
}
