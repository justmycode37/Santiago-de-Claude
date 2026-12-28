import CoreLocation
import Foundation

/// It is there as long as a train has it.
nonisolated struct KnownSurvey { weak var survey: WaySurvey? }

nonisolated extension TrackNet {
    /// What the survey knows of ways: several at a time, as each looks along all of its metres, and the first trains wait for it.
    @concurrent func surveys(of paths: [EncodedPath]) async -> [EncodedPath: WaySurvey] {
        func look(_ some: [EncodedPath]) -> [EncodedPath: WaySurvey] {
            some.reduce(into: [:]) { out, p in
                if !Task.isCancelled { out[p] = WaySurvey(
                    p.line,
                    tracks,
                    facts.speeds
                ) }
            }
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

    /// What runs on rails with its ways on the tracks the map draws (`match`), and a train's also led to those of its platforms: the one it came on, the one it is on and the next, which all go through
    /// the same place of a stop.
    func lay(_ v: VehicleHop, _ known: Matched = Matched()) -> VehicleHop {
        guard Self.lays(v.mode) else { return v }
        var v = v
        func on(_ w: HopWayData?, after: HopWayData?) -> HopWayData? {
            guard var w, let path = w.path else { return w }
            // (at points each may have chosen another track where they meet: the later one goes on from the earlier one, and still does when that is no longer known)
            w.path = w.start > 0 ? known.path(path, v.mode, self) : after == nil ? known
                .again(path, v.mode, self) : known.path(
                    path,
                    v.mode,
                    self,
                    from: after!.end >= 1 ? after!.path?.line.points.last : nil
                )
            return w
        }
        v.behind = on(v.behind, after: nil)
        if !v.standing { v.way = on(v.way, after: v.behind) }
        if let o = v.onward, let w = on(o.way, after: v.standing ? v.behind : v.way) { v.onward!.way = w }
        // (what stands at an end lies with half its length beyond it: on the tracks there)
        func reaching(_ w: HopWayData?) -> HopWayData? {
            guard var w, let own = w.path, case let line = own.line.points, line.count > 1 else { return w }
            // (a way's name and which of its ends say which track it is)
            func path(_ end: String, _ line: [CLLocationCoordinate2D]) -> EncodedPath {
                EncodedPath(
                    end + own.text,
                    side: own.side,
                    laid: LiveLine(line)
                )
            }
            let start = beyond(line.reversed()), end = beyond(line)
            w.beyond = HopWayData.Beyond(
                start: path("<", start.line.reversed()),
                end: path(">", end.line),
                before: start.ends,
                after: end.ends
            )
            return w
        }
        if v.mode != .rail {
            if v.standing, v.point != nil,
               let p = v.behind.flatMap({ $0.end >= 1 ? $0.path?.line.points.last : nil }) ?? v.onward
                   .flatMap({ $0.way.start <= 0 ? $0.way.path?.line.points.first : nil }), LiveGeo.distM(
                       p,
                       v.from
                   ) < 60 { v.point = p }
            if v.mode != .funicular {
                v.behind = reaching(v.behind)
                v.way = reaching(v.way)
                if let w = reaching(v.onward?.way) { v.onward?.way = w }
            }
            return v
        }
        struct Read { var way: HopWayData, text: String, line: LiveLine, before: Double, after: Double }
        func read(_ w: HopWayData?) -> Read? {
            guard let w, let path = w.path, w.end > w.start else { return nil }
            let line = path.line, whole = line.lengthKm * 1000 / (w.end - w.start)
            return Read(way: w, text: path.text, line: line, before: w.start * whole, after: (1 - w.end) * whole)
        }
        let behind = read(v.behind), now = v.standing ? nil : read(v.way), next = read(v.onward?.way)
        func track(_ stop: CLLocationCoordinate2D, _ a: Read?, _ b: Read?, _ side: Int) -> Track? {
            self.track(
                at: stop,
                [a.map { Part(to: $0.line, after: $0.after, beyond: $0.before) }, b.map { Part(
                    from: $0.line,
                    before: $0.before,
                    beyond: $0.after
                ) }].compactMap { $0 },
                side: side
            )
        }
        // (the stop after the next one is looked at when the train is on its way there: what comes after it is not known before)
        let from = track(v.from, behind, v.standing ? next : now, v.sides.from), to = v.standing ? from : track(
            v.to,
            now,
            next,
            v.sides.to
        )
        func laid(_ r: Read?, _ a: Track?, _ b: Track?) -> HopWayData? {
            guard let r, let line = lay(r.line, from: a, to: b) else { return nil }
            var w = r.way
            w.path = EncodedPath(
                r.text,
                side: TrackSide(from: a.map { TrackSide.Spot(place($0.place)) },
                                to: b.map { TrackSide.Spot(place($0.place)) }),
                laid: line
            )
            return w
        }
        var out = v
        if let w = laid(behind, nil, from) { out.behind = w }
        if let w = laid(now, from, to) { out.way = w }
        if let w = laid(next, to, nil) { out.onward?.way = w }
        if v.standing, let from { out.point = place(from.place) }
        out.behind = reaching(out.behind)
        out.way = reaching(out.way)
        if let w = reaching(out.onward?.way) { out.onward?.way = w }
        return out
    }

    /// The line of a journey's ride. Where nobody says which points of its way its stops are, it is laid between its two ends: the line of its train all the same.
    func lay(_ r: JourneyRide) -> LiveLine? {
        let way = JourneyGeometry.ridePath(r)
        if let stops = JourneyGeometry.rideStops(r) { return lay(way, stops: stops, r.mode) }
        guard way.count > 1, r.legs.allSatisfy({ !$0.path.isEmpty }), let a = r.stops.first?.quay,
              let b = r.stops.last?.quay, a.hasPos, b.hasPos else { return nil }
        return lay(way, stops: [(0, a.pos.coordinate), (way.count - 1, b.pos.coordinate)], r.mode)
    }

    /// The way of a ride through several stops, which are points of it: the same tracks as its train takes, and measured as the way that was given. nil: it stays as it is.
    func lay(
        _ line: [CLLocationCoordinate2D],
        stops: [(index: Int, place: CLLocationCoordinate2D)],
        _ mode: Kante_V1_Mode = .rail
    ) -> LiveLine? {
        guard stops.count > 1, zip(stops, stops.dropFirst()).allSatisfy({ $0.index < $1.index }), stops[0].index >= 0,
              stops[stops.count - 1].index < line.count else { return nil }
        let own = LiveLine(line)
        if mode == .funicular, case let l = FunicularTracks.app.line(line), l.loop != nil,
           l.lengthKm > 0
        { return LiveLine(
            l.points,
            cum: l.cum.map { $0 / l.lengthKm * own.lengthKm }
        ) }
        let on = match(own, mode), way = on ?? own
        guard mode == .rail else { return on }
        // (between two stops, from one place on it to the other)
        let at = stops.map { own.cum[$0.index] }, hops = zip(at, at.dropFirst()).map { way.part($0, $1) }
        let tracks = stops.indices.map { k in track(
            at: stops[k].place,
            (k > 0 ? [Part(to: hops[k - 1])] : []) + (k < hops.count ? [Part(from: hops[k])] : [])
        ) }
        guard tracks.contains(where: { $0 != nil }) else { return on }
        var out = LiveLine([], cum: [])
        func add(_ l: LiveLine, _ from: Double) {
            for (p, km) in zip(l.points, l.cum)
                where from + km > (out.cum.last ?? -1) { out.points.append(p); out.cum.append(from + km) }
        }
        // (the first stop's own place is the led one's: with the way's there it would begin with a step from track to track)
        for (p, km) in zip(way.points, way.cum) where km < at[0] { out.points.append(p); out.cum.append(km) }
        for k in hops.indices { add(lay(hops[k], from: tracks[k], to: tracks[k + 1]) ?? hops[k], at[k]) }
        add(way.part(at[at.count - 1], way.lengthKm), at[at.count - 1])
        return out
    }

    /// The ways that were laid on the tracks, each once: the same one is a vehicle's next, then the one it is on, then the one it came, and that of the others of its line. For one caller at a time.
    final class Matched {
        private struct Key: Hashable { var path: EncodedPath, mode: Kante_V1_Mode, from: TrackSide.Spot? = nil }
        private var paths: [Key: (path: EncodedPath, used: Int)] = [:]
        /// Where those begin that go on from the way before them, on another track than they would by themselves. It is kept with the way: when it is the one behind, nobody knows any more what came before it.
        private var starts: [Key: (at: CLLocationCoordinate2D, used: Int)] = [:]
        var turn = 0
        var count: Int { paths.count }
        /// Going on from where the way before it ended.
        fileprivate func path(
            _ p: EncodedPath,
            _ mode: Kante_V1_Mode,
            _ net: TrackNet,
            from end: CLLocationCoordinate2D?
        ) -> EncodedPath {
            let own = path(p, mode, net), name = Key(path: p, mode: mode)
            guard let end, own.line.loop == nil, let first = own.line.points.first, case let d = LiveGeo.distM(
                end,
                first
            ), d > 0.5, d < 30 else { starts[name] = nil; return own }
            let key = Key(path: p, mode: mode, from: TrackSide.Spot(end)), led: EncodedPath
            if let hit = paths[key] { led = hit.path } else {
                let line = net.match(p.line, mode, from: end)
                led = line?.points.first.map { LiveGeo.distM($0, end) < 0.5 } == true ? EncodedPath(
                    p.text,
                    side: TrackSide(from: TrackSide.Spot(end)),
                    laid: line
                ) : own
            }
            paths[key] = (led, turn)
            starts[name] = led == own ? nil : (end, turn)
            return led
        }
        /// As it was laid last.
        fileprivate func again(_ p: EncodedPath, _ mode: Kante_V1_Mode, _ net: TrackNet) -> EncodedPath {
            path(
                p,
                mode,
                net,
                from: start(of: p, mode)
            )
        }
        fileprivate func start(of p: EncodedPath, _ mode: Kante_V1_Mode) -> CLLocationCoordinate2D? {
            guard !starts.isEmpty, case let key = Key(path: p, mode: mode), let hit = starts[key] else { return nil }
            starts[key]!.used = turn
            return hit.at
        }

        /// By itself. As it was where none of it is on a track.
        fileprivate func path(_ p: EncodedPath, _ mode: Kante_V1_Mode, _ net: TrackNet) -> EncodedPath {
            let key = Key(path: p, mode: mode)
            if let hit = paths[key] { paths[key]!.used = turn; return hit.path }
            // (a funicular with a loop has its own side of it)
            let line = p.line, path = line.loop != nil ? p : net.match(line, mode).map { EncodedPath(
                p.text,
                side: p.side,
                laid: $0
            ) } ?? p
            paths[key] = (path, turn)
            return path
        }
        func keep(since: Int) {
            (paths, starts) = (
                paths.filter { $0.value.used >= since },
                starts.filter { $0.value.used >= since }
            )
        }
    }
}

/// Lays the ways of what runs on rails on the map (`TrackNet`), away from the main thread and before they are shown, so that none changes its track in the picture: each once, however many answers tell of it.
actor TrackWays {
    static let app = TrackWays()
    /// What a train's ways follow from.
    private struct Name: Hashable {
        var texts: [String], spans: [Double], stops: [TrackSide.Spot], isStanding: Bool, sides: [Int],
            start: TrackSide.Spot?
        init?(_ v: VehicleHop, _ matched: TrackNet.Matched) {
            guard TrackNet.lays(v.mode) else { return nil }
            let ways = [v.behind, v.way, v.onward?.way]
            (texts, spans, stops) = (
                ways.map { $0?.path?.text ?? "" },
                ways.flatMap { [$0?.start ?? 0, $0?.end ?? 0] },
                [v.from, v.to].map(TrackSide.Spot.init)
            )
            (isStanding, sides) = (v.standing, [v.sides.from, v.sides.to])
            // (all are asked: what a vehicle still goes on is not forgotten)
            let starts = ways.map { $0?.path.flatMap { matched.start(of: $0, v.mode) } }
            start = (v.behind != nil ? starts[0] : starts[1]).map(TrackSide.Spot.init)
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
    private var runs = TrainRuns(), surveys: [EncodedPath: KnownSurvey] = [:]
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

    /// Of two trains at a boarding point between two tracks at one time ("41/42") each has a track of its own, and keeps it. Which one it really is nobody says.
    private struct Berth { var side: Int, from: Double, to: Double }
    private var berths: [TrackSide.Spot: [String: Berth]] = [:]
    private func berth(_ hops: [VehicleHop], _ platforms: PlatformTracks) -> [VehicleHop] {
        var out = hops
        func side(_ v: VehicleHop, _ stop: CLLocationCoordinate2D, _ from: Double, _ to: Double) -> Int {
            guard v.mode == .rail, !v.trip.isEmpty, platforms[stop].count > 1 else { return 0 }
            let key = TrackSide.Spot(stop),
                others = berths[key]?.filter { $0.key != v.trip && $0.value.from < to && $0.value.to > from }
                .map(\.value.side) ?? []
            let side = berths[key]?[v.trip]?.side ?? (others.count { $0 == 0 } > others.count { $0 == 1 } ? 1 : 0)
            berths[key, default: [:]][v.trip] = Berth(side: side, from: from, to: to)
            return side
        }
        // (first those that are there first; it takes a train a minute to come in and half of one to be gone)
        for i in hops.indices.sorted(by: { (hops[$0].standing ? 0 : hops[$0].arr, hops[$0].trip) < (
            hops[$1].standing ? 0 : hops[$1].arr,
            hops[$1].trip
        ) }) {
            let v = hops[i], now = v.t ?? v.dep
            if v.standing { let s = side(v, v.from, min(now, v.dep) - 60, v.dep + 30); out[i].sides = (s, s) } else {
                out[i].sides = (
                    side(v, v.from, v.dep - 60, v.dep + 30),
                    side(v, v.to, v.arr - 60, (v.onward?.dep ?? v.arr + 60) + 30)
                )
            }
        }
        if let now = hops.compactMap(\.t).max() { berths = berths.mapValues { $0.filter { $0.value.to > now - 300 } } }
        return out
    }

    func lay(_ given: [VehicleHop]) async -> [VehicleHop] {
        turn += 1
        matched.turn = turn
        if platforms == nil, given.contains(where: { $0.mode == .rail }) {
            platforms = .some(await open()?.facts.platforms)
            letGo()
        }
        let hops = (platforms ?? nil).map { berth(given, $0) } ?? given
        let turn = turn, names = hops.map { Name($0, matched) }
        if names.contains(where: { $0.map { laid[$0] == nil } ?? false }) {
            defer { letGo() }
            guard !Task.isCancelled, let net = await open() else { return hops }
            var new: [Name: VehicleHop] = [:]
            for (v, name) in zip(hops, names) {
                guard let name, laid[name] == nil else { continue }
                if Task.isCancelled { return hops }
                if new[name] == nil { new[name] = net.lay(v, matched) }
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
            return runs.run(v)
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
        return trains.compactMapValues { r in Task.isCancelled ? nil : net.lay(r) }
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
