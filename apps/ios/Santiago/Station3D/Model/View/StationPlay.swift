import Foundation

/// The way as one walks it: how long each step takes, where one is at any moment and where one looks. The shared viewer
/// makes a few frames a second; between two of them it goes straight.
nonisolated struct StationPlay: Sendable {
    typealias XY = Station3D.XY

    struct Pose: Sendable {
        var xy: XY
        var level: Double
        /// Metres above level 0.
        var height: Double
        var step: Int
        /// Metres along the way.
        var along: Double
        /// The way one goes; nil in a lift.
        var direction: XY?
        /// From the eye to what one looks at, in the scene.
        var look: SIMD3<Float>
    }
    struct Piece: Decodable, Sendable {
        let step: Int, start: Double, end: Double
        /// In a lift.
        let ride: Bool
        /// When one stands where a jump to the step leads.
        let jump: Double
        let first: Int, count: Int
    }
    private struct Request: Encodable, Sendable {
        let route: StationViewer.Route, way: StationWorld.Way?, pov: Bool
        var seek: Double?
    }
    private static let frame = 10

    private let request: Request
    private let frames: [Float]
    let pieces: [Piece]
    var duration: Double { pieces.last?.end ?? 0 }

    init(_ plan: StationPlan) {
        self.init(plan.way, along: plan.world.way, firstPerson: plan.firstPerson)
    }
    init(_ route: StationViewer.Route, along way: StationWorld.Way? = nil, firstPerson: Bool) {
        request = Request(route: route, way: way, pov: firstPerson)
        guard let (pieces, bytes) = StationViewer.answer("timeline", request, as: [Piece].self) else {
            (self.pieces, frames) = ([], [])
            return
        }
        var data = bytes
        self.pieces = pieces
        frames = data.array((pieces.last.map { $0.first + $0.count } ?? 0) * Self.frame)
    }

    func piece(ofStep i: Int) -> Piece? {
        pieces.first { $0.step == i }
    }
    /// When one has come so many metres along the way.
    func seek(_ along: Double) -> Double {
        var question = request
        question.seek = along
        return StationViewer.ask("timeline", question) ?? 0
    }

    func pose(at t: Double) -> Pose? {
        guard let piece = pieces.first(where: { t < $0.end }) ?? pieces.last, piece.count > 1 else { return nil }
        let at = min(1, max(0, (t - piece.start) / (piece.end - piece.start))) * Double(piece.count - 1),
            j = min(piece.count - 2, Int(at)), k = at - Double(j), from = (piece.first + j) * Self.frame
        let v = (0 ..< Self.frame).map { i in
            let a = Double(frames[from + i]), b = Double(frames[from + Self.frame + i])
            return a + (b - a) * k
        }
        return Pose(
            xy: XY(v[0], v[1]), level: v[2], height: v[3], step: piece.step, along: v[4],
            direction: piece.ride || hypot(v[5], v[6]) < 0.01 ? nil : XY(v[5], v[6]),
            look: SIMD3(Float(v[7]), Float(v[8]), Float(v[9]))
        )
    }
}
