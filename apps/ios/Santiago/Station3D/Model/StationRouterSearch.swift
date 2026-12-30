import Foundation

nonisolated extension StationRouter {
    /// Only station data goes in the cache. Positions and preferences go with a single query.
    private struct FloorInfo: Encodable {
        var id: Double, z: Double, number: Double, name: String
    }
    private struct Span: Encodable {
        var ref: String, name: String, a: XY, b: XY
    }
    private struct Model: Encodable {
        var name: String
        var graph: Station3D.Graph
        var levels: [FloorInfo]
        var areas: [Station3D.Area]
        var connectors: [Station3D.Connector]
        var stops: [Station3D.Stop]
        var sectors: [Station3D.Sector]
        var sectorSpans: [Span]
        var entrances: [Station3D.Entrance]
        var solid: Station3D.Floor?
    }

    struct Loaded: Decodable { var id: UInt64, stopNodes: [[Int]] }
    final class Handle: @unchecked Sendable {
        // Rust keeps four models. A batch of other station loads can evict a
        // new handle between loading it and retrying the question. Hold off
        // other loads for that pair of calls. Warm queries remain independent.
        private static let loads = NSLock()
        private let lock = NSLock()
        private var loaded: Loaded?
        func load(_ m: Station3D.Model) -> Loaded? {
            lock.withLock {
                if let loaded { return loaded }
                return Self.loads.withLock { reload(m) }
            }
        }

        func retry(_ m: Station3D.Model, expired: UInt64, run: (UInt64) -> Reply?) -> Reply? {
            lock.withLock {
                if let loaded, loaded.id != expired {
                    let newer = run(loaded.id)
                    guard newer?.expired == true else { return newer }
                }
                return Self.loads.withLock { reload(m).flatMap { run($0.id) } }
            }
        }

        private func reload(_ m: Station3D.Model) -> Loaded? {
            let model = Model(
                name: m.name,
                graph: m.graph,
                levels: m.levels.map { FloorInfo(id: $0.id, z: $0.z, number: $0.number, name: $0.name) },
                areas: m.areas.filter { $0.kind != .room || $0.closed != nil },
                connectors: m.connectors.filter { $0.closed != nil || m.floor != nil },
                stops: m.stops,
                sectors: m.sectors,
                sectorSpans: m.sectorSpans.map { Span(ref: $0.ref, name: $0.name, a: $0.a, b: $0.b) },
                entrances: m.entrances,
                solid: m.floor
            )
            loaded = Rules.ask(.ways, ["load": model])
            return loaded
        }
    }

    private struct PlaceRequest: Encodable {
        var stop: StopRef?
        var node: Int?
        var entrance: String?
        var edge: Int?
        var s: Double?
        var xy: XY?
        var level: Double?
        init(_ endpoint: Endpoint) {
            switch endpoint {
            case .node(let n): node = n
            case .entrance(let name): entrance = name
            case .stop(let ref, let fallback, let floor): stop = ref; xy = fallback; level = floor
            case .position(let p, let floor): xy = p; level = floor
            case .matched(let e, let share): edge = e; s = share
            }
        }
    }
    private struct Request: Encodable {
        var id: UInt64, what: String, from: PlaceRequest?, to: PlaceRequest?, prefs: Prefs
        var localize: Bool?
    }
    struct Reply: Decodable {
        var expired: Bool?, fail: String?, route: Walked?, times: SectorTimes?, mask: [Bool]?
        var directions: Directions?
    }
    static func ask(_ p: Prepared, _ what: String, _ from: Endpoint? = nil, _ to: Endpoint? = nil,
                    prefs: Prefs, directions: Bool = false) -> Reply?
    {
        guard let id = p.handle.load(p.model)?.id else { return nil }
        var options = prefs
        options.day = Station3D.Closure.validDay(prefs.day) ?? today()
        func run(_ id: UInt64) -> Reply? {
            let request = Request(
                id: id,
                what: what,
                from: from.map(PlaceRequest.init),
                to: to.map(PlaceRequest.init),
                prefs: options,
                localize: directions ? true : nil
            )
            return Rules.ask(directions ? .stationSteps : .ways, ["ask": request])
        }
        let first = run(id)
        guard first?.expired == true else { return first }
        return p.handle.retry(p.model, expired: id, run: run)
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
