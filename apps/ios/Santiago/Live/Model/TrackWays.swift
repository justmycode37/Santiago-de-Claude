import CoreLocation
import Foundation

/// It is there as long as a train has it.
nonisolated struct KnownSurvey { weak var survey: WaySurvey? }

nonisolated extension TrackNet {
    /// What the survey knows of ways: several at a time, as each looks along all of its metres, and the first trains wait for it.
    @concurrent func surveys(of paths: [EncodedPath]) async -> [EncodedPath: WaySurvey] {
        func look(_ some: [EncodedPath]) -> [EncodedPath: WaySurvey] {
            var known: [EncodedPath: WaySurvey] = [:]
            for i in stride(from: 0, to: some.count, by: 16) {
                if Task.isCancelled { break }
                let batch = some[i ..< min(i + 16, some.count)]
                let results = WaySurvey.read(batch.map(\.line), tracks, facts.speeds)
                for (path, survey) in zip(batch, results) { known[path] = survey }
            }
            return known
        }
        let n = min(4, paths.count / 8)
        guard n > 1 else { return look(paths) }
        return await withTaskGroup(of: [EncodedPath: WaySurvey].self) { g in
            for k in 0 ..< n { g.addTask { look(stride(from: k, to: paths.count, by: n).map { paths[$0] }) } }
            return await g.reduce(into: [:]) { $0.merge($1) { a, _ in a } }
        }
    }
    static func paths(of v: VehicleHop) -> [EncodedPath] {
        v.mode != .rail ? [] : [v.behind, v.way, v.onward?.way].flatMap { w in [
            w?.path,
            w?.beyond?.start,
            w?.beyond?.end
        ].compactMap(\.self) }
    }

    /// A train with what the survey knows of the tracks along its ways, as far as that is known.
    func survey(_ v: VehicleHop, _ known: [EncodedPath: WaySurvey]) -> VehicleHop {
        guard v.mode == .rail else { return v }
        func look(_ p: EncodedPath?) -> EncodedPath? {
            p.map { $0.surveyed(known[$0]) }
        }
        func look(_ w: HopWayData?) -> HopWayData? {
            guard var w else { return nil }
            w.path = look(w.path)
            w.beyond = w.beyond.map { b in HopWayData.Beyond(
                start: look(b.start) ?? b.start,
                end: look(b.end) ?? b.end,
                before: b.before,
                after: b.after
            ) }
            return w
        }
        var out = v
        out.behind = look(v.behind)
        out.way = look(v.way)
        if let w = look(v.onward?.way) { out.onward?.way = w }
        return out
    }

    /// The modes whose ways are laid on the survey's tracks (a funicular's where it has no loop; the others have theirs, `FunicularTracks`).
    static func lays(_ m: Kante_V1_Mode)
        -> Bool
    {
        switch m { case .rail, .tram, .metro, .rack, .funicular: true; default: false }
    }

    private struct Way: Encodable {
        var text: String, start: Double, end: Double, line: RailLine?, fixed: Bool
        init?(_ w: HopWayData?) {
            guard let w, let p = w.path else { return nil }
            (text, start, end) = (p.text, w.start, w.end)
            // Replays may carry a measured line already. A funicular loop has two distinct sides.
            let supplied = p.side?.passes == true ? p.line : p.laidLine
            line = supplied.map(RailLine.init)
            fixed = supplied?.loop != nil
        }
    }
    private struct Vehicle: Encodable {
        var mode: Int, from: RailPoint, to: RailPoint, standing: Bool, point: RailPoint?
        var behind: Way?, way: Way?, onward: Way?, sides: [Int]
        init(_ v: VehicleHop) {
            (mode, from, to) = (v.mode.rawValue, RailPoint(v.from), RailPoint(v.to))
            (standing, point, sides) = (v.standing, v.point.map(RailPoint.init), [v.sides.from, v.sides.to])
            (behind, way, onward) = (Way(v.behind), Way(v.way), Way(v.onward?.way))
        }
    }
    private struct LaidWay: Decodable {
        struct ExtensionLines: Decodable {
            var start: [RailPoint], end: [RailPoint], before: Double?, after: Double?, levels: [[Int]?]
        }
        var pts: [RailPoint], cum: [Double], tunnel: [Int]?, sideFrom: RailPoint?, sideTo: RailPoint?,
            beyond: ExtensionLines?
        func apply(_ source: HopWayData?) -> HopWayData? {
            guard var w = source, let p = w.path else { return source }
            let side = sideFrom == nil && sideTo == nil ? p.side : TrackSide(
                from: sideFrom.map { TrackSide.Spot($0.coordinate) },
                to: sideTo.map { TrackSide.Spot($0.coordinate) }
            )
            w.path = EncodedPath(p.text, side: side, laid: LiveLine(pts.map(\.coordinate), cum: cum, levels: tunnel))
            w.beyond = beyond.map { b in
                HopWayData.Beyond(
                    start: EncodedPath(
                        "<" + p.text,
                        side: side,
                        laid: LiveLine(b.start.map(\.coordinate), levels: b.levels[0])
                    ),
                    end: EncodedPath(
                        ">" + p.text,
                        side: side,
                        laid: LiveLine(b.end.map(\.coordinate), levels: b.levels[1])
                    ),
                    before: b.before, after: b.after
                )
            }
            return w
        }
    }
    private struct Result: Decodable {
        var behind: LaidWay?, way: LaidWay?, onward: LaidWay?, point: RailPoint?
        func apply(_ source: VehicleHop) -> VehicleHop {
            var v = source
            if let behind { v.behind = behind.apply(v.behind) }
            if let way { v.way = way.apply(v.way) }
            if let w = onward?.apply(v.onward?.way) { v.onward?.way = w }
            if let point { v.point = point.coordinate }
            return v
        }
    }

    func lay(_ v: VehicleHop, _ known: Matched = Matched()) -> VehicleHop {
        lay([v], known)[0]
    }
    func lay(_ hops: [VehicleHop], _ known: Matched) -> [VehicleHop] {
        struct Request: Encodable {
            var id: UInt32, session: UInt32, platforms: UInt32?, turn: Int, hops: [Vehicle]
        }
        let request = Request(id: tracks.handle.id, session: known.handle.id, platforms: facts.platforms?.handle.id,
                              turn: known.turn, hops: hops.map(Vehicle.init))
        guard let results = Rules.ask(.railway, ["vehicles": request], as: [Result].self) else { return hops }
        return zip(results, hops).map { $0.apply($1) }
    }

    private struct Stop: Encodable {
        var index: Int, place: RailPoint
        func encode(to encoder: Encoder) throws {
            var values = encoder.unkeyedContainer()
            try values.encode(index)
            try values.encode(place)
        }
    }
    private struct Ride: Encodable {
        var pts: [RailPoint], stops: [Stop], mode: Int, looped: RailLine?
        init(_ points: [CLLocationCoordinate2D], _ marks: [(Int, CLLocationCoordinate2D)], _ kind: Kante_V1_Mode) {
            pts = points.map(RailPoint.init)
            stops = marks.map { Stop(index: $0.0, place: RailPoint($0.1)) }
            mode = kind.rawValue
            if kind == .funicular {
                let line = FunicularTracks.app.line(points)
                if line.loop != nil { looped = RailLine(line) }
            }
        }
        init?(_ r: JourneyRide) {
            let way = JourneyGeometry.ridePath(r)
            if let stops = JourneyGeometry.rideStops(r) { self.init(way, stops, r.mode); return }
            guard way.count > 1, r.legs.allSatisfy({ !$0.path.isEmpty }), let a = r.stops.first?.quay,
                  let b = r.stops.last?.quay, a.hasPos, b.hasPos else { return nil }
            self.init(way, [(0, a.pos.coordinate), (way.count - 1, b.pos.coordinate)], r.mode)
        }
    }
    private func layRides(_ rides: [Ride]) -> [LiveLine?] {
        struct Request: Encodable { var id: UInt32, platforms: UInt32?, rides: [Ride] }
        let request = Request(id: tracks.handle.id, platforms: facts.platforms?.handle.id, rides: rides)
        return Rules.ask(.railway, ["rides": request], as: [RailLine?].self)?.map { $0?.line } ?? []
    }
    func lines(_ rides: [Int: JourneyRide]) -> [Int: LiveLine] {
        let input = rides.compactMapValues(Ride.init)
        return Dictionary(uniqueKeysWithValues: zip(input.keys, layRides(Array(input.values)))).compactMapValues { $0 }
    }
    func lay(_ r: JourneyRide) -> LiveLine? {
        guard let ride = Ride(r) else { return nil }
        return layRides([ride]).first ?? nil
    }
    func lay(
        _ line: [CLLocationCoordinate2D],
        stops: [(index: Int, place: CLLocationCoordinate2D)],
        _ mode: Kante_V1_Mode = .rail
    ) -> LiveLine? {
        layRides([Ride(line, stops, mode)]).first ?? nil
    }
}

/// Lays the ways of what runs on rails on the map (`TrackNet`), away from the main thread and before they are shown, so that none changes its track in the picture: each once, however many answers tell of it.
actor TrackWays {
    static let app = TrackWays()
    /// What a train's ways follow from.
    private struct Name: Hashable {
        var texts: [String], spans: [Double], stops: [TrackSide.Spot], isStanding: Bool, sides: [Int],
            start: TrackSide.Spot?
        init?(_ v: VehicleHop, _ starts: [RailPoint?]) {
            guard TrackNet.lays(v.mode) else { return nil }
            let ways = [v.behind, v.way, v.onward?.way]
            (texts, spans, stops) = (
                ways.map { $0?.path?.text ?? "" },
                ways.flatMap { [$0?.start ?? 0, $0?.end ?? 0] },
                [v.from, v.to].map(TrackSide.Spot.init)
            )
            (isStanding, sides) = (v.standing, [v.sides.from, v.sides.to])
            start = (v.behind != nil ? starts[0] : starts[1]).map { TrackSide.Spot($0.coordinate) }
            guard texts.contains(where: { !$0.isEmpty }) else { return nil }
        }
    }
    private struct Laid { var behind: EncodedPath?, now: EncodedPath?, next: EncodedPath?,
                              point: CLLocationCoordinate2D?, beyond: [HopWayData.Beyond?], used: Int
    }
    private var laid: [Name: Laid] = [:], turn = 0
    private let matched = TrackNet.Matched()
    private var net: Task<TrackNet?, Never>?, idle: Task<Void, Never>?
    private let read: @Sendable () async -> RailTracks?, facts: @Sendable (RailTracks) -> RailFacts
    private var surveys: [EncodedPath: KnownSurvey] = [:]
    /// nil: not asked for yet.
    private var platforms: PlatformTracks??
    /// Seconds without a new way until the survey, some 12 MB, and its net are let go; and how many trains are kept.
    private let rest: Double
    private static let most = 1000

    init(
        rest: Double = 90,
        facts: @escaping @Sendable (RailTracks) -> RailFacts = { RailFacts.app($0) },
        _ read: @escaping @Sendable () async -> RailTracks? = { await RailTracks.load() }
    ) {
        (self.rest, self.facts, self.read) = (rest, facts, read)
    }

    var count: Int { laid.count }
    var hasNet: Bool { net != nil }

    private struct Assignment: Decodable {
        var sides: [Int], starts: [RailPoint?]
    }
    private func assign(_ hops: [VehicleHop]) -> [Assignment]? {
        struct Times: Encodable {
            var trip: String, mode: Int, from: RailPoint, to: RailPoint, standing: Bool
            var dep: Double, arr: Double, t: Double?, next: Double?, paths: [String?], sides: [Int]
            init(_ v: VehicleHop) {
                (trip, mode, standing) = (v.trip, v.mode.rawValue, v.standing)
                (from, to) = (RailPoint(v.from), RailPoint(v.to))
                (dep, arr, t, next) = (v.dep, v.arr, v.t, v.onward?.dep)
                paths = [v.behind, v.way, v.onward?.way].map { $0?.path?.text }
                sides = [v.sides.from, v.sides.to]
            }
        }
        struct Request: Encodable { var session: UInt32, platforms: UInt32?, turn: Int, hops: [Times] }
        let request = Request(session: matched.handle.id, platforms: (platforms ?? nil)?.handle.id,
                              turn: turn, hops: hops.map(Times.init))
        return Rules.ask(.railway, ["assign": request])
    }

    func lay(_ given: [VehicleHop]) async -> [VehicleHop] {
        turn += 1
        matched.turn = turn
        if platforms == nil, given.contains(where: { $0.mode == .rail }) {
            platforms = .some(await open()?.facts.platforms)
            letGo()
        }
        guard let choices = assign(given) else { return given }
        var hops = given
        for i in hops.indices {
            hops[i].sides = (choices[i].sides[0], choices[i].sides[1])
        }
        let turn = turn, names = zip(hops, choices).map { Name($0, $1.starts) }
        if names.contains(where: { $0.map { laid[$0] == nil } ?? false }) {
            defer { letGo() }
            guard !Task.isCancelled, let net = await open() else { return hops }
            var new: [Name: VehicleHop] = [:]
            var seen = Set<Name>()
            let pending = zip(hops, names).compactMap { v, name -> (Name, VehicleHop)? in
                guard let name, laid[name] == nil, seen.insert(name).inserted else { return nil }
                return (name, v)
            }
            for i in stride(from: 0, to: pending.count, by: 16) {
                if Task.isCancelled { return hops }
                let batch = pending[i ..< min(i + 16, pending.count)]
                let results = net.lay(batch.map { $0.1 }, matched)
                for (input, result) in zip(batch, results) { new[input.0] = result }
            }
            // (the way a train came is the one it was on, and that of those of its line)
            var known: [EncodedPath: WaySurvey] = [:], open: Set<EncodedPath> = []
            for p in new.values
                .flatMap(TrackNet.paths) { if let s = surveys[p]?.survey { known[p] = s } else { open.insert(p) } }
            if !open.isEmpty { known.merge(await net.surveys(of: Array(open))) { a, _ in a } }
            if Task.isCancelled { return hops }
            for (p, s) in known { surveys[p] = KnownSurvey(survey: s) }
            for (v, name) in zip(hops, names) {
                guard let name, laid[name] == nil, let l = new[name].map({ net.survey($0, known) }) else { continue }
                laid[name] = Laid(
                    behind: l.behind?.path,
                    now: l.way?.path,
                    next: l.onward?.way.path,
                    point: l.point
                        .flatMap { p in
                            v.point.map { $0.latitude == p.latitude && $0.longitude == p.longitude } ?? false ? nil : p
                        },
                    beyond: [l.behind?.beyond, l.way?.beyond, l.onward?.way.beyond],
                    used: turn
                )
            }
        }
        let out = zip(hops, names).map { v, name in
            guard let name, let l = laid[name] else { return v }
            laid[name]?.used = turn
            var v = v
            v.behind?.path = l.behind
            v.way?.path = l.now
            v.onward?.way.path = l.next
            v.behind?.beyond = l.beyond[0]
            v.way?.beyond = l.beyond[1]
            v.onward?.way.beyond = l.beyond[2]
            if let p = l.point { v.point = p }
            return v
        }
        if laid.count > Self.most { laid = laid.filter { $0.value.used >= turn - 2 } }
        if surveys.count > Self.most * 4 { surveys = surveys.filter { $0.value.survey != nil } }
        if matched.count > Self.most * 2 { matched.keep(since: turn - 2) }
        return out
    }

    /// The way of each train ride of a journey, by its step, as its train takes it: those that are not the engine's.
    func lines(_ rides: [Int: JourneyRide]) async -> [Int: LiveLine] {
        let trains = rides.filter { TrackNet.lays($0.value.mode) }
        guard !trains.isEmpty else { return [:] }
        defer { letGo() }
        guard !Task.isCancelled, let net = await open() else { return [:] }
        return Task.isCancelled ? [:] : net.lines(trains)
    }

    /// Reads the survey for trains that are expected, so that the first ones do not wait for it. In the caller's own time: a train that comes meanwhile hurries it. Where none comes it is let go
    /// as after the last one.
    func getReady() async {
        defer { letGo() }
        _ = await open()
    }
    /// The app goes to the background, where no time passes for `letGo`: the survey would stay for as long as it is there.
    func leave() {
        idle?.cancel()
        net = nil
    }

    private func open() async -> TrackNet? {
        idle?.cancel()
        let task = net ?? Task { [read, facts] in await read().map { TrackNet($0, facts($0)) } }
        net = task
        return await task.value
    }

    private func letGo() {
        idle?.cancel()
        idle = Task { [rest] in
            try? await Task.sleep(for: .seconds(rest))
            // (and the ways of the trains that have gone since)
            if !Task.isCancelled { net = nil; laid = laid.filter { $0.value.used >= turn }; matched.keep(since: turn) }
        }
    }
}
