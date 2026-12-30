import Foundation

/// Where the filter takes you to be in the station.
nonisolated struct IndoorEstimate: Sendable {
    var x: Double
    var y: Double
    /// The floor: its index in the model and its number.
    var li: Int
    var level: Double
    /// How likely that floor is, and each of them.
    var levelProb: Double
    var levelProbs: [Double: Double]
    /// Metres.
    var sigma: Double
    var confident: Bool
}

/// The sensor queue owns one Rust filter. Only the initial open sends the graph.
/// All subsequent measurements and positions are in station-local metres and seconds.
nonisolated final class IndoorFilter {
    struct Options: Encodable {
        var particles: Int?
        var stepLength: Double?, stepSigma: Double?, headingSigma: Double?, escalatorSpeed: Double?
        var liftSpeed: Double?, liftRate: Double?
        var baroSigma: Double?
        var baroOutlier: Double?, baroJump: Double?, gpsMinSigma: Double?, gpsOutlier: Double?, resampleEss: Double?
        var stairsStep: Double?
        var seed: UInt32?
    }
    struct Candidate: Codable, Sendable {
        var x: Double; var y: Double; var li: Int?; var sigma = 10.0; var w = 1.0; var label = ""
    }

    static func angle(_ a: Double, _ b: Double) -> Double {
        (a - b + 540).truncatingRemainder(dividingBy: 360) - 180
    }

    private struct Graph: Encodable {
        let graph: IndoorModel
        private enum Keys: CodingKey { case levels, nodes, edges }

        func encode(to encoder: Encoder) throws {
            var out = encoder.container(keyedBy: Keys.self)
            try out.encode(graph.levels.map { [$0.id, $0.h, $0.sh] }, forKey: .levels)
            var nodes = out.nestedUnkeyedContainer(forKey: .nodes)
            for i in graph.x.indices {
                var row = nodes.nestedUnkeyedContainer()
                try row.encode(graph.x[i])
                try row.encode(graph.y[i])
                try row.encode(graph.z[i])
                try row.encode(graph.li[i])
            }
            var edges = out.nestedUnkeyedContainer(forKey: .edges)
            for i in graph.ea.indices {
                var row = edges.nestedUnkeyedContainer()
                try row.encode(graph.ea[i])
                try row.encode(graph.eb[i])
                try row.encode(graph.ek[i].rawValue)
                try row.encode(graph.oneway[i])
                try row.encode(graph.indoor[i])
                try row.encode(graph.elen[i])
                try row.encode(graph.ebear[i])
            }
        }
    }
    private struct Open: Encodable { let model: Graph, options: Options }
    private struct Place: Encodable {
        let place: IndoorModel.Place
        func encode(to encoder: Encoder) throws {
            var row = encoder.unkeyedContainer()
            try row.encode(place.e)
            try row.encode(place.s)
        }
    }
    private struct Event: Encodable {
        var id: UInt32 = 0
        var kind: String
        var t: Double?, x: Double?, y: Double?, li: Int?, levels: [Int]?, r: Double?, places: [Place]?
        var length: Double?, heading: Double?, headingSigma: Double?, hPa: Double?, acc: Double?
        var candidates: [Candidate]?, strength: Double?, dt: Double?
    }
    private struct Report: Decodable {
        private enum Keys: CodingKey { case state, knowsHeight }
        private struct Position: Decodable {
            let x, y: Double, li: Int, level, levelProb: Double
            let levelProbs: [String: Double], sigma: Double, confident: Bool
        }
        let knowsHeight: Bool
        let estimate: IndoorEstimate?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            knowsHeight = try c.decode(Bool.self, forKey: .knowsHeight)
            if try c.decode(String.self, forKey: .state) == "tracking" {
                let p = try Position(from: decoder)
                var byLevel = [Double: Double]()
                for (level, probability) in p.levelProbs { byLevel[Double(level)!] = probability }
                estimate = IndoorEstimate(x: p.x, y: p.y, li: p.li, level: p.level, levelProb: p.levelProb,
                                          levelProbs: byLevel, sigma: p.sigma, confident: p.confident)
            } else {
                estimate = nil
            }
        }
    }

    let model: IndoorModel
    private let options: Options
    private var session: UInt32?
    private var pendingClose: UInt32?
    private var closed = false
    private(set) var available = false
    private(set) var knowsHeight = false
    private(set) var last: IndoorEstimate?
    var initialised: Bool { last != nil }

    init(_ model: IndoorModel, _ options: Options = Options()) {
        self.model = model
        var config = options
        config.seed = options.seed ?? UInt32.random(in: 1 ... UInt32.max)
        self.options = config
        open()
    }

    private func open() {
        guard !closed, session == nil, !model.levels.isEmpty, !model.ea.isEmpty else { return }
        // A failed event may have left a live native handle. Release it before opening a new one.
        if let pendingClose {
            guard Rules.ask(.indoor, ["close": pendingClose], as: Bool.self) != nil else { return }
            self.pendingClose = nil
        }
        let request = Open(model: Graph(graph: model), options: options)
        session = Rules.ask(.indoor, ["open": request])
        available = session != nil
    }

    func close() {
        closed = true
        available = false
        last = nil
        knowsHeight = false
        guard let id = session ?? pendingClose else { return }
        session = nil
        pendingClose = Rules.ask(.indoor, ["close": id], as: Bool.self) == nil ? id : nil
    }

    deinit { close() }

    private func send(_ event: Event) -> IndoorEstimate? {
        guard !closed else { return nil }
        // A missing bridge must not keep an old position on screen. A fresh fix or explicit
        // starting point can reopen the session without re-encoding the graph on every tick.
        if session == nil, ["gps", "start", "prior", "landmark"].contains(event.kind) { open() }
        guard let session else { return nil }
        var input = event
        input.id = session
        let report: Report? = Rules.ask(.indoor, ["event": input])
        if report == nil {
            pendingClose = session
            self.session = nil
        }
        available = report != nil
        last = report?.estimate
        knowsHeight = report?.knowsHeight == true
        return last
    }

    @discardableResult
    func start(x: Double? = nil, y: Double? = nil, r: Double = 20, floors: [Int]? = nil,
               on places: [IndoorModel.Place] = []) -> IndoorEstimate?
    {
        send(.init(kind: "start", x: x, y: y, levels: floors, r: r, places: places.map { Place(place: $0) }))
    }

    @discardableResult
    func step(t: Double, length: Double? = nil, heading: Double? = nil,
              headingSigma: Double? = nil) -> IndoorEstimate?
    {
        send(.init(kind: "step", t: t, length: length, heading: heading, headingSigma: headingSigma))
    }

    @discardableResult
    func tick(_ t: Double) -> IndoorEstimate? {
        send(.init(kind: "tick", t: t))
    }

    @discardableResult
    func pressure(t: Double, hPa: Double) -> IndoorEstimate? {
        send(.init(kind: "pressure", t: t, hPa: hPa))
    }

    @discardableResult
    func gps(t: Double, x: Double, y: Double, accuracy: Double?) -> IndoorEstimate? {
        send(.init(kind: "gps", t: t, x: x, y: y, acc: accuracy))
    }

    @discardableResult
    func landmark(t: Double, _ cands: [Candidate], strength k: Double = 0.8) -> IndoorEstimate? {
        send(.init(kind: "landmark", t: t, candidates: cands, strength: k))
    }

    @discardableResult
    func prior(li: Int?, x: Double? = nil, y: Double? = nil, r: Double = 40) -> IndoorEstimate? {
        send(.init(kind: "prior", x: x, y: y, li: li, r: r))
    }

    @discardableResult
    func prior(on places: [IndoorModel.Place], li: Int, x: Double, y: Double, r: Double) -> IndoorEstimate? {
        send(.init(kind: "prior", x: x, y: y, li: li, r: r, places: places.map { Place(place: $0) }))
    }

    @discardableResult
    func gap(t: Double, _ dt: Double) -> IndoorEstimate? {
        send(.init(kind: "gap", t: t, dt: dt))
    }

    var guesses: [SIMD4<Double>] {
        guard initialised, let session,
              let rows: [[Double]] = Rules.ask(.indoor, ["guesses": session]) else { return [] }
        return rows.map { SIMD4($0[0], $0[1], $0[2], $0[3]) }
    }

    @discardableResult
    func estimate() -> IndoorEstimate? {
        last
    }
}
