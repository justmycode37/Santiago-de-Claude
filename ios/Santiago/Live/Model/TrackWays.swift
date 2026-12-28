import CoreLocation
import Foundation

/// It is there as long as a train has it.
nonisolated struct KnownSurvey { weak var survey: WaySurvey? }

nonisolated extension TrackNet {
    /// A train with what the survey knows of the tracks along its ways.
    /// - Parameter known: what has been looked up: the way a train came is the one it was on, and that of those of its line
    func survey(_ v: VehicleHop, _ known: inout [EncodedPath: KnownSurvey]) -> VehicleHop {
        guard v.mode == .rail else { return v }
        func look(_ p: EncodedPath?) -> EncodedPath? {
            guard let p else { return nil }
            let s = known[p]?.survey ?? WaySurvey(p.line, tracks, facts.speeds)
            known[p] = KnownSurvey(survey: s)
            return p.surveyed(s)
        }
        func look(_ w: HopWayData?) -> HopWayData? {
            guard var w else { return nil }
            w.path = look(w.path)
            w.beyond = w.beyond.map { b in HopWayData.Beyond(start: look(b.start) ?? b.start, end: look(b.end) ?? b.end, before: b.before, after: b.after) }
            return w
        }
        var out = v
        out.behind = look(v.behind)
        out.way = look(v.way)
        if let w = look(v.onward?.way) { out.onward?.way = w }
        return out
    }

    /// A train with its ways led to the tracks of its platforms: the one it came on, the one it is on and the next, which all go through the same place of a stop.
    func lay(_ v: VehicleHop) -> VehicleHop {
        guard v.mode == .rail else { return v }
        struct Read { var way: HopWayData, text: String, line: [CLLocationCoordinate2D], before: Double, after: Double }
        func read(_ w: HopWayData?) -> Read? {
            guard let w, let path = w.path, path.side == nil, w.end > w.start else { return nil }
            let line = path.line, whole = line.lengthKm * 1000 / (w.end - w.start)
            return Read(way: w, text: path.text, line: line.points, before: w.start * whole, after: (1 - w.end) * whole)
        }
        let behind = read(v.behind), now = v.standing ? nil : read(v.way), next = read(v.onward?.way)
        func track(_ stop: CLLocationCoordinate2D, _ a: Read?, _ b: Read?, _ side: Int) -> Track? {
            self.track(at: stop, [a.map { Part(to: $0.line, after: $0.after, beyond: $0.before) }, b.map { Part(from: $0.line, before: $0.before, beyond: $0.after) }].compactMap { $0 }, side: side)
        }
        // (the stop after the next one is looked at when the train is on its way there: what comes after it is not known before)
        let from = track(v.from, behind, v.standing ? next : now, v.sides.from), to = v.standing ? from : track(v.to, now, next, v.sides.to)
        func laid(_ r: Read?, _ a: Track?, _ b: Track?) -> HopWayData? {
            guard let r, let line = lay(r.line, from: a, to: b) else { return nil }
            var w = r.way
            w.path = EncodedPath(r.text, side: TrackSide(from: a.map { TrackSide.Spot(place($0.place)) }, to: b.map { TrackSide.Spot(place($0.place)) }), laid: line)
            return w
        }
        var out = v
        if let w = laid(behind, nil, from) { out.behind = w }
        if let w = laid(now, from, to) { out.way = w }
        if let w = laid(next, to, nil) { out.onward?.way = w }
        if v.standing, let from { out.point = place(from.place) }
        func reaching(_ w: HopWayData?) -> HopWayData? {
            guard var w, let own = w.path, case let line = own.line.points, line.count > 1 else { return w }
            // (a way's name and which of its ends say which track it is)
            func path(_ end: String, _ line: [CLLocationCoordinate2D]) -> EncodedPath { EncodedPath(end + own.text, side: own.side, laid: LiveLine(line)) }
            let start = beyond(line.reversed()), end = beyond(line)
            w.beyond = HopWayData.Beyond(start: path("<", start.line.reversed()), end: path(">", end.line), before: start.ends, after: end.ends)
            return w
        }
        out.behind = reaching(out.behind)
        out.way = reaching(out.way)
        if let w = reaching(out.onward?.way) { out.onward?.way = w }
        return out
    }

    /// The way of a ride through several stops, which are points of it: the same tracks as its train takes, and measured as the way that was given. nil: it stays as it is.
    func lay(_ line: [CLLocationCoordinate2D], stops: [(index: Int, place: CLLocationCoordinate2D)]) -> LiveLine? {
        guard stops.count > 1, zip(stops, stops.dropFirst()).allSatisfy({ $0.index < $1.index }), stops[0].index >= 0, stops[stops.count - 1].index < line.count else { return nil }
        let hops = zip(stops, stops.dropFirst()).map { Array(line[$0.index...$1.index]) }
        let tracks = stops.indices.map { k in track(at: stops[k].place, (k > 0 ? [Part(to: hops[k - 1])] : []) + (k < hops.count ? [Part(from: hops[k])] : [])) }
        guard tracks.contains(where: { $0 != nil }) else { return nil }
        let cum = LiveGeo.cumKm(line)
        var out = LiveLine(Array(line[..<stops[0].index]), cum: Array(cum[..<stops[0].index]))
        func add(_ points: ArraySlice<CLLocationCoordinate2D>, _ at: ArraySlice<Double>) { for (p, km) in zip(points, at) where km > (out.cum.last ?? -1) { out.points.append(p); out.cum.append(km) } }
        for k in hops.indices {
            let a = stops[k].index, b = stops[k + 1].index
            if let l = lay(hops[k], from: tracks[k], to: tracks[k + 1]) {
                let scale = l.lengthKm > 0 ? (cum[b] - cum[a]) / l.lengthKm : 1
                add(l.points[...], l.cum.map { cum[a] + $0 * scale }[...])
            } else { add(line[a...b], cum[a...b]) }
        }
        add(line[(stops[stops.count - 1].index)...], cum[(stops[stops.count - 1].index)...])
        return out
    }
}

/// Lays the ways of the trains on the map (`TrackNet`), away from the main thread and before they are shown, so that none changes its track in the picture: each once, however many answers tell of it.
actor TrackWays {
    static let app = TrackWays()
    /// What a train's ways follow from.
    private struct Name: Hashable {
        var texts: [String], spans: [Double], stops: [TrackSide.Spot], isStanding: Bool, sides: [Int]
        init?(_ v: VehicleHop) {
            guard v.mode == .rail else { return nil }
            let ways = [v.behind, v.way, v.onward?.way]
            (texts, spans, stops) = (ways.map { $0?.path?.text ?? "" }, ways.flatMap { [$0?.start ?? 0, $0?.end ?? 0] }, [v.from, v.to].map(TrackSide.Spot.init))
            (isStanding, sides) = (v.standing, [v.sides.from, v.sides.to])
            guard texts.contains(where: { !$0.isEmpty }) else { return nil }
        }
    }
    private struct Laid { var behind: EncodedPath?, now: EncodedPath?, next: EncodedPath?, point: CLLocationCoordinate2D?, beyond: [HopWayData.Beyond?], used: Int }
    private var laid: [Name: Laid] = [:], turn = 0
    private var net: Task<TrackNet?, Never>?, idle: Task<Void, Never>?
    private let read: @Sendable () async -> RailTracks?, facts: @Sendable (RailTracks) -> RailFacts
    private var runs = TrainRuns(), surveys: [EncodedPath: KnownSurvey] = [:]
    /// nil: not asked for yet.
    private var platforms: PlatformTracks??
    /// Seconds without a new way until the survey, some 12 MB, and its net are let go; and how many trains are kept.
    private let rest: Double
    private static let most = 1000

    init(rest: Double = 90, facts: @escaping @Sendable (RailTracks) -> RailFacts = { RailFacts.app($0) }, _ read: @escaping @Sendable () async -> RailTracks? = { await RailTracks.load() }) { (self.rest, self.facts, self.read) = (rest, facts, read) }

    var count: Int { laid.count }
    var hasNet: Bool { net != nil }

    /// Of two trains at a boarding point between two tracks at one time ("41/42") each has a track of its own, and keeps it. Which one it really is nobody says.
    private struct Berth { var side: Int, from: Double, to: Double }
    private var berths: [TrackSide.Spot: [String: Berth]] = [:]
    private func berth(_ hops: [VehicleHop], _ platforms: PlatformTracks) -> [VehicleHop] {
        var out = hops
        func side(_ v: VehicleHop, _ stop: CLLocationCoordinate2D, _ from: Double, _ to: Double) -> Int {
            guard v.mode == .rail, !v.trip.isEmpty, platforms[stop].count > 1 else { return 0 }
            let key = TrackSide.Spot(stop), others = berths[key]?.filter { $0.key != v.trip && $0.value.from < to && $0.value.to > from }.map(\.value.side) ?? []
            let side = berths[key]?[v.trip]?.side ?? (others.count { $0 == 0 } > others.count { $0 == 1 } ? 1 : 0)
            berths[key, default: [:]][v.trip] = Berth(side: side, from: from, to: to)
            return side
        }
        // (first those that are there first; it takes a train a minute to come in and half of one to be gone)
        for i in hops.indices.sorted(by: { (hops[$0].standing ? 0 : hops[$0].arr, hops[$0].trip) < (hops[$1].standing ? 0 : hops[$1].arr, hops[$1].trip) }) {
            let v = hops[i], now = v.t ?? v.dep
            if v.standing { let s = side(v, v.from, min(now, v.dep) - 60, v.dep + 30); out[i].sides = (s, s) } else {
                out[i].sides = (side(v, v.from, v.dep - 60, v.dep + 30), side(v, v.to, v.arr - 60, (v.onward?.dep ?? v.arr + 60) + 30))
            }
        }
        if let now = hops.compactMap(\.t).max() { berths = berths.mapValues { $0.filter { $0.value.to > now - 300 } } }
        return out
    }

    func lay(_ given: [VehicleHop]) async -> [VehicleHop] {
        turn += 1
        if platforms == nil, given.contains(where: { $0.mode == .rail }) {
            platforms = .some(await open()?.facts.platforms)
            letGo()
        }
        let hops = (platforms ?? nil).map { berth(given, $0) } ?? given
        let turn = turn, names = hops.map(Name.init)
        if names.contains(where: { $0.map { laid[$0] == nil } ?? false }) {
            defer { letGo() }
            guard !Task.isCancelled, let net = await open() else { return hops }
            for (v, name) in zip(hops, names) {
                guard let name, laid[name] == nil else { continue }
                if Task.isCancelled { return hops }
                let l = net.survey(net.lay(v), &surveys)
                laid[name] = Laid(behind: l.behind?.path, now: l.way?.path, next: l.onward?.way.path, point: l.point.flatMap { p in v.point.map { $0.latitude == p.latitude && $0.longitude == p.longitude } ?? false ? nil : p },
                                    beyond: [l.behind?.beyond, l.way?.beyond, l.onward?.way.beyond], used: turn)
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
            return runs.run(v)
        }
        if laid.count > Self.most { laid = laid.filter { $0.value.used >= turn - 2 } }
        if surveys.count > Self.most * 4 { surveys = surveys.filter { $0.value.survey != nil } }
        return out
    }

    /// The way of each train ride of a journey, by its step, as its train takes it: those that are not the engine's.
    func lines(_ rides: [Int: JourneyRide]) async -> [Int: LiveLine] {
        let trains = rides.filter { $0.value.mode == .rail }
        guard !trains.isEmpty else { return [:] }
        defer { letGo() }
        guard !Task.isCancelled, let net = await open() else { return [:] }
        return trains.compactMapValues { r in Task.isCancelled ? nil : JourneyGeometry.rideStops(r).flatMap { net.lay(JourneyGeometry.ridePath(r), stops: $0) } }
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
            if !Task.isCancelled { net = nil; laid = laid.filter { $0.value.used >= turn } }
        }
    }
}
