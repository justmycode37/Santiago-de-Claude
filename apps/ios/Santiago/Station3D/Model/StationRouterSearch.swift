import Foundation

nonisolated extension StationRouter {
    /// A question to a station the rules have open (`StationRules`).
    static func ask<Answer: Decodable>(_ question: some Encodable, directions: Bool) -> Answer? {
        Rules.ask(directions ? .stationSteps : .ways, ["ask": question])
    }
    /// Opens a station that is no published file, and gives its number.
    static func load(_ m: Station3D.Model) -> UInt64? {
        struct Records: Encodable { var model: Station3D.Model, solid: Station3D.Solid? }
        struct Opened: Decodable { var id: UInt64 }
        return Rules.ask(.ways, ["load": Records(model: m, solid: m.solid)], as: Opened.self)?.id
    }

    struct Reply: Decodable {
        var fail: String?, route: Walked?, times: SectorTimes?, directions: Directions?
    }
    static func ask(_ m: Station3D.Model, _ what: String, _ from: Endpoint, _ to: Endpoint,
                    prefs: Prefs, directions: Bool = false) -> Reply?
    {
        m.opened?.way(what, from, to, prefs, directions: directions)
    }

    struct Directions: Decodable {
        struct GraphPoint: Decodable { let point: XYL, index: Int }
        var points: [XYL], nodes: [Int], length: Int, seconds: Int
        var steps: [Instruction], dists: [Double], edges: [Int]
        var fromDist: Double, toDist: Double
        var laid: Bool, graph: [GraphPoint], same: Bool
        var relaxed: [Relaxed], closed: [ClosureInfo]
        var incomplete: Bool, throughClosed: Bool, blocked: Bool
        var fromAssumed: Assumed?, toAssumed: Assumed?
        var notice: String?, said: [Notice]
        var fromStop: Int?, toStop: Int?
        var fromSectors: [String]?, toSectors: [String]?
        var fromAt: Bool, toAt: Bool
    }

    struct Seg: Decodable {
        var edge: Int, len: Double
    }

    struct Shape: Decodable {
        let pts: [XYL], segs: [Int], starts: [Int], dists: [Double]
    }

    struct Walked: Decodable {
        var shape: Shape?
        var dists: [Double]
        var length: Int, seconds: Int
        var closures: [ClosureInfo], relaxed: [Relaxed]
        var incomplete: Bool, through: Bool, blocked: Bool
        var pts: [XYL]
        var segs: [Seg]
        var nodes: [Int]
        var used: UInt8
    }
}
