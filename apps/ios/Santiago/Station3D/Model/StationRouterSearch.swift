import Foundation

nonisolated extension StationRouter {
    /// Only station data goes in the cache. Positions and preferences go with a single query.
    private struct Model: Encodable {
        var graph: Station3D.Graph
        var levels: [Station3D.Level]
        var areas: [Station3D.Area]
        var connectors: [Station3D.Connector]
        var stops: [Station3D.Stop]
        var sectors: [Station3D.Sector]
        var entrances: [Station3D.Entrance]
        var floor: Station3D.Floor?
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
            let model = Model(graph: m.graph, levels: m.levels,
                              areas: m.areas.filter { $0.kind == .platform || $0.closed != nil },
                              connectors: m.connectors.filter { $0.closed != nil || m.floor != nil },
                              stops: m.stops, sectors: m.sectors, entrances: m.entrances, floor: m.floor)
            loaded = Rules.ask("ways", ["load": model])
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
    }
    struct Reply: Decodable {
        var expired: Bool?, fail: String?, route: Walked?, times: SectorTimes?, mask: [Bool]?
    }
    static func ask(_ p: Prepared, _ what: String, _ from: Endpoint? = nil, _ to: Endpoint? = nil,
                    prefs: Prefs) -> Reply?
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
                prefs: options
            )
            return Rules.ask("ways", ["ask": request])
        }
        let first = run(id)
        guard first?.expired == true else { return first }
        return p.handle.retry(p.model, expired: id, run: run)
    }

    struct End: Decodable {
        let node: Int?
        let point: XYL
        let dist: Double
        let stop: Int?
        let onPlatform: Bool
        let entrance: Int?
        let sectors: [String]?
        let at: Bool
    }
    struct Seg: Decodable {
        var kind: String
        var edge: Int
        /// Along the slope / in plan, metres.
        var len: Double
        var hlen: Double
        var time: Double
        var dz: Double
        var l0: Double
        var l1: Double
        var outdoor: Bool
        var warn: Bool
    }

    /// The line somebody walks, and which of the segments each piece of it is of.
    struct Shape: Decodable { var pts: [XYL], segs: [Int] }

    struct Walked: Decodable {
        var shape: Shape?
        var length: Int, seconds: Int
        var closures: [ClosureInfo], relaxed: [Relaxed]
        var incomplete: Bool, through: Bool, blocked: Bool
        var pts: [XYL]
        var segs: [Seg]
        var nodes: [Int]
        var used: UInt8
        var srcCand: End?
        var dstCand: End?
    }

}
