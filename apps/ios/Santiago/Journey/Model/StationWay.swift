import CoreLocation
import Foundation

// Walks and changes inside the stations that have a 3D model go the model's own way (`stationWalk` of apps/web/src/app/routing.ts): floors, stairs,
// escalators and lifts, from the coach to the platform, at the traveller's pace. The street up to the station stays the engine's.

/// What is asked for one walk of a journey: the same question has the same answer.
nonisolated struct StationAsk: Hashable, Sendable {
    /// The model's key, and the walk's ends in it.
    var station: String
    var from: Station3DPoint
    var to: Station3DPoint
    var prefs: StationRouter.Prefs
    /// The whole walk as the engine would be asked for it: its ends, their platforms, the options.
    var whole: Kante_V1_WalkRequest
    /// It ends at a place, not at a ride: the last metres to it are asked for however short (its door).
    var toPlace: Bool
    /// It begins at a place, not at a ride.
    var fromPlace = false
    /// Where the words of its directions come from: another language, another answer.
    var words = AppText.bundle.bundlePath

    private struct Street: Encodable {
        var platform: Bool, gapM: Double, toPlace: Bool
        var offsetM: Double?, rideGapM: Double?
    }
    private struct Link: Decodable { var exact: Bool, join: Bool }

    /// Align each street link with the ride the traveller will actually use.
    func link(before: Bool, at edge: CLLocationCoordinate2D,
              platform: Bool) -> (place: Kante_V1_PlaceRef, join: Bool)?
    {
        let engine = before ? whole.from : whole.to
        let ride = (before ? fromPlace : toPlace) ? nil : (before ? from : to).coordinate
        let q = Street(platform: platform, gapM: GuidanceMath.distance(engine.pos.coordinate, edge),
                       toPlace: !before && toPlace,
                       offsetM: ride.map { GuidanceMath.distance($0, engine.pos.coordinate) },
                       rideGapM: ride.map { GuidanceMath.distance($0, edge) })
        guard let result = Rules.ask(.ways, ["street": q], as: Link.self) else { return nil }
        guard result.exact, let ride else { return (engine, result.join) }
        return (.with { $0.pos = Kante_V1_Coord(ride); $0.exact = true }, result.join)
    }
    var start: Kante_V1_PlaceRef {
        link(before: true, at: whole.from.pos.coordinate, platform: false)?.place ?? whole.from
    }
    var goal: Kante_V1_PlaceRef { link(before: false, at: whole.to.pos.coordinate, platform: false)?.place ?? whole.to }
}

nonisolated extension JourneyStations {
    /// Nil: no model of the station, or the walk is not one to route (nothing to walk; on another way already).
    /// From the journey's own start, not from where the traveller is by now.
    func ask(forStep i: Int, options: Kante_V1_PlanOptions,
             prefs: (_ day: String?) -> StationRouter.Prefs) -> StationAsk?
    {
        guard let t = timeline, t.steps.indices.contains(i), t.steps[i].isFoot, !t.steps[i].lines.isEmpty,
              t.steps[i].reroute == nil,
              let ends = ends(ofWalk: i), var whole = t.walkRequest(i, options: options) else { return nil }
        // (the time for a change moves with every delay, and the way through the station does not depend on it)
        whole.clearLimitS()
        let st = t.steps[i]
        return StationAsk(
            station: ends.key,
            from: ends.from,
            to: ends.to,
            prefs: prefs(st.t0.map { SwissTime.date(Date(timeIntervalSince1970: $0)) }),
            whole: whole,
            toPlace: st.kind == .walk && (st.isFinal || st.via == .to),
            fromPlace: st.prevRide == nil || st.via == .from
        )
    }
}

/// The answer: the way inside, and the engine's from the start to the station and from there on.
nonisolated struct StationWay: Sendable {
    var before: Kante_V1_Walk?
    var inside: StationWalk
    var after: Kante_V1_Walk?

    /// Nil where the model knows no way, or the street to it could not be had: the engine's walk stands.
    static func find(_ ask: StationAsk, stations: StationWalks = .shared,
                     street: @Sendable (Kante_V1_WalkRequest) async throws -> Kante_V1_Walk) async -> StationWay?
    {
        guard let inside = await stations.walk(at: ask.station, from: ask.from, to: ask.to, prefs: ask.prefs),
              let first = inside.coordinates.first, let last = inside.coordinates.last else { return nil }
        var way = StationWay(inside: inside)
        func edge(_ c: CLLocationCoordinate2D)
            -> Kante_V1_PlaceRef
        {
            .with { $0.pos = Kante_V1_Coord(c); $0.exact = true }
        }
        // (the engine's walk may lead to another place of the same stop than the one the way inside goes to: the street would go on from there, and back to it)
        guard let start = ask.link(before: true, at: first, platform: inside.startsAtPlatform),
              let goal = ask.link(before: false, at: last, platform: inside.endsAtPlatform) else { return nil }
        if start.join {
            var r = ask.whole
            r.from = start.place
            r.to = edge(first)
            guard let w = try? await street(r) else { return nil }
            way.before = w
        }
        if goal.join {
            var r = ask.whole
            r.to = goal.place
            r.from = edge(last)
            guard let w = try? await street(r) else { return nil }
            way.after = w
        }
        return way
    }

    /// The whole way as a walk of the engine, in the place of `old`: so the steps, the map and the trip that is followed all have it.
    func walk(for old: Kante_V1_Walk) -> Kante_V1_Walk {
        var out = Kante_V1_Walk(), line: [CLLocationCoordinate2D] = [], seconds = 0
        (out.kind, out.from, out.to) = (old.kind, old.from, old.to)
        var stepFree = inside.notice == nil && !inside.directions
            .contains { $0.connector == "stairs" || $0.connector == "escalator" }

        func add(_ w: Kante_V1_Walk, isBefore: Bool) {
            var path = Polyline.decode(w.geometry)
            if path.count < 2 { path = [w.from.pos.coordinate, w.to.pos.coordinate] }
            let at = UInt32(line.count), last = UInt32(line.count + path.count - 1)
            line += path
            out.levels += path.indices.map { $0 < w.levels.count ? w.levels[$0] : Kante_V1_Floor() }
            out.steps += w.steps.filter { $0.kind != .arrive }
                .map { s in var s = s; s.from += at; s.to += at; return s }
            out.covered += w.covered.map { c in var c = c; c.from += at; c.to += at; return c }
            // (a part no way is mapped for is a guess at the walk's end, not all of it)
            if isBefore {
                if w.approximate { out.approxStart = last }
                else if w.hasApproxStart { out.approxStart = w.approxStart }
            } else if w.approximate { out.approxEnd = at } else if w.hasApproxEnd { out.approxEnd = at + w.approxEnd }
            seconds += Int(w.durationS)
            out.distanceM += w.distanceM; out.climbM += w.climbM; out.descentM += w.descentM
            out.stairsUp += w.stairsUp; out.stairsDown += w.stairsDown; out.escalators += w.escalators; out.lifts += w
                .lifts
            stepFree = stepFree && w.stepFree
        }

        if let before { add(before, isBefore: true) }
        addInside(to: &out, &line)
        seconds += inside.seconds
        if let after { add(after, isBefore: false) }

        out.geometry = Polyline.encode(line)
        out.durationS = Int32(clamping: seconds)
        out.stepFree = stepFree
        // (what is at its ends is the engine's to say)
        if after?.hasDoor == true { out.door = after!.door } else if old.hasDoor { out.door = old.door }
        if old.hasStartDoor { out.startDoor = old.startDoor }
        out.noStepFreeDoor = old.noStepFreeDoor
        if old.hasOfficialMinS { out.officialMinS = old.officialMinS }
        out.takeTimes(of: old)
        return out
    }

    private func addInside(to out: inout Kante_V1_Walk, _ line: inout [CLLocationCoordinate2D]) {
        let at = line.count, points = inside.coordinates
        line += points
        out.levels += points.indices
            .map { i in .with { if inside.levels.indices.contains(i) { $0.level = Float(inside.levels[i]) } } }
        out.distanceM += UInt32(max(0, inside.length))
        var k = 0
        for d in inside.directions {
            // (one follows the other along the line, sharing the point between them)
            let end = min(points.count - 1, k + max(0, d.coordinates.count - 1))
            var s = Kante_V1_WalkStep()
            (s.text, s.from, s.to) = (d.text, UInt32(at + k), UInt32(at + end))
            s.kind = Self.kind(d)
            if d.connector != nil, let a = d.from, let b = d.to { (s.level, s.toLevel) = (Float(a), Float(b)) }
            if s.kind == .escalatorUp || s.kind == .escalatorDown { out.escalators += 1 }
            if s.kind == .lift { out.lifts += 1 }
            out.steps.append(s)
            k = end
        }
    }

    private static func kind(_ d: StationWalk.Direction) -> Kante_V1_WalkStepKind {
        let up = d.kind == .stairsUp
        switch d.connector {
        case "stairs": return up ? .stairsUp : .stairsDown
        case "escalator": return up ? .escalatorUp : .escalatorDown
        case "ramp": return up ? .rampUp : .rampDown
        case "lift": return .lift
        default: return d.kind == .depart ? .depart : .walk
        }
    }
}

nonisolated extension Kante_V1_Walk {
    /// In the place of `old`: a walk to a ride still ends when it did; any other starts when it did.
    mutating func takeTimes(of old: Kante_V1_Walk) {
        let all = UInt32(max(0, durationS))
        switch old.kind {
        case .access, .fromVia, .direct: (arr, dep) = (old.arr, old.arr >= all ? old.arr - all : 0)
        default: (dep, arr) = (old.dep, old.dep + all)
        }
    }
}

nonisolated extension JourneyTimeline {
    /// The engine's walk to another platform on the journey too, which the map draws. (One from where the traveller is has its own line there.)
    mutating func takeEngineWalk(_ walk: Kante_V1_Walk, for i: Int) {
        guard steps.indices.contains(i), steps[i].reroute == nil, steps[i].walks.count == 1, WalkParts(walk) != nil,
              let p = JourneyStations.part(
                  ofStep: i,
                  in: self
              ),
              let old = journey.parts[p].walk else { return }
        var walk = walk
        walk.kind = old.kind
        if !walk.hasFrom { walk.from = old.from }
        if !walk.hasTo { walk.to = old.to }
        walk.takeTimes(of: old)
        setWalk(walk, part: p)
    }

    /// Puts the station's way on walk `i`: its line, time and directions, on the journey the map draws and the followed trip is made of too.
    mutating func takeStationWay(_ way: StationWay, for i: Int, speed: Double) {
        guard steps.indices.contains(i), steps[i].isFoot, let old = steps[i].walks.last ?? bareWalk(i) else { return }
        let walk = way.walk(for: old)
        rewalked(i, walk, speed: speed)
        (steps[i].stationExit, steps[i].stationFromKm) = (
            way.after,
            way.before.map { LiveGeo.lengthKm(Polyline.decode($0.geometry)) } ?? 0
        )
        (steps[i].isStations, steps[i].notice) = (true, way.inside.notice)
        // (walks of several legs, and changes the engine has no walk for, are no single part of the journey)
        if steps[i].walks.count == 1, let p = JourneyStations.part(ofStep: i, in: self),
           journey.parts[p].walk != nil
        { setWalk(
            walk,
            part: p
        ) }
    }

    /// A change the engine has no walk for, as one.
    func bareWalk(_ i: Int) -> Kante_V1_Walk? {
        guard steps[i].kind == .change, let t0 = steps[i].t0 else { return nil }
        return .with { $0.kind = .transfer; $0.dep = UInt32(max(0, t0)) }
    }
}

nonisolated extension Journey {
    /// Another way for one of its walks. What it was planned with stays known: the time outside counts by that (`plannedParts`).
    mutating func setWalk(_ w: Kante_V1_Walk, part p: Int) {
        guard parts.indices.contains(p), let old = parts[p].walk else { return }
        if engineWalks[p] == nil { engineWalks[p] = old }
        parts[p] = .walk(w)
    }
    var plannedParts: [JourneyPart] {
        engineWalks.isEmpty ? parts : parts.enumerated().map { i, p in engineWalks[i].map(JourneyPart.walk) ?? p }
    }
}
