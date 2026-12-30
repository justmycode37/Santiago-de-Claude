import Foundation

/// Direct access to the same contact queries used by the full layout batch.
nonisolated struct VehicleTrack: Encodable {
    private var line: [[Double]], body: Double, width: Double, kind = 0

    init?(_ points: [SIMD2<Double>], body: Double, width: Double) {
        guard points.count > 1 else { return nil }
        self.line = points.map { [$0.x, $0.y] }
        self.body = body
        self.width = width
    }

    struct Contact: Decodable {
        var from: Double, to: Double, there: Double, deep: Bool, turn: Double, right: [Double]
    }
    struct Meeting: Decodable {
        let a: Contact?, b: Contact?, ahead: Bool
    }
    func meeting(_ other: VehicleTrack) -> Meeting? {
        Rules.ask(.vehicleMap, ["meeting": [self, other]])
    }
    static func close(_ tracks: [(kind: Int, track: VehicleTrack)]) -> [(Int, Int)] {
        let rows = tracks.map { var t = $0.track; t.kind = $0.kind; return t }
        let pairs: [[Int]] = Rules.ask(.vehicleMap, ["close": rows]) ?? []
        return pairs.map { ($0[0], $0[1]) }
    }
}
