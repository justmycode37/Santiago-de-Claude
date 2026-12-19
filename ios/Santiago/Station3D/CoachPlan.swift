import Foundation

/// Which coach to take on a train ride, chosen once for the whole ride (src/coach-plan.ts): among the coaches that suit
/// you (your class, open, a wheelchair space when you need one, in the part of a splitting train that goes where you
/// get off), the one with the shortest walk to its door where you get on plus from its door where you get off. Each
/// walk is the station router's, to the door itself. Crowding does not take part: the open forecast is one figure per
/// class for the whole train, which cannot tell two coaches apart.
nonisolated enum CoachPlan {
    typealias Door = TrainLayout.Door

    /// One end of a ride: the stop, its platform, the station model it is in and the other end of the walk there (at
    /// the boarding end where the walk starts, at the alighting end where it goes).
    struct RideEnd: Hashable, Sendable {
        var uic: String
        var ref: String
        /// The sectors the timetable gives the train there: "A-D".
        var sectors: String
        var name: String
        /// The station model's key, when it has one.
        var modelKey: String?
        var walk: StationRouter.Endpoint?
        init(uic: String, ref: String, sectors: String = "", name: String = "", modelKey: String? = nil, walk: StationRouter.Endpoint? = nil) {
            self.uic = uic; self.ref = ref; self.sectors = sectors; self.name = name; self.modelKey = modelKey; self.walk = walk
        }
    }

    struct Ride: Hashable, Sendable {
        var board: RideEnd
        var alight: RideEnd
        /// One trip from end to end: the coach is chosen over both ends.
        var through = true
        var operatorName = ""
        var number = ""
        /// The operating day, "2026-11-24".
        var date = ""
    }

    struct End: Hashable, Sendable { var idx: Int; var door: Door?; var seconds: Int? }

    enum Missing: String, Sendable { case portion, travelClass = "class", wheelchair, unreachable, unmatched }

    struct Result: Sendable {
        var coachID: String?
        var board: End?
        var alight: End?
        var missing: Missing?
        /// The walks the choice weighed: to the train ("in"), from it ("out").
        var weighed: [String] = []
        /// Not a coach of your class but the nearest door of the train: "formation", "sectors" or "arrival".
        var nearest: String?
    }

    /// The candidate with the shortest walk in plus out. A side weighed for some candidates rules out those it has no
    /// way for; a side weighed for none does not count. Ties: the shorter walk in, then the order given.
    struct Candidate: Hashable, Sendable { var id: String; var inS: Double?; var outS: Double? }
    static func pick(_ cands: [Candidate]) -> String? {
        let weighIn = cands.contains { $0.inS != nil }, weighOut = cands.contains { $0.outS != nil }
        let ok = cands.filter { c in
            (!weighIn || (c.inS.map(\.isFinite) ?? false)) && (!weighOut || (c.outS.map(\.isFinite) ?? false))
        }
        guard var best = ok.first else { return nil }
        func tot(_ c: Candidate) -> Double { (weighIn ? c.inS! : 0) + (weighOut ? c.outS! : 0) }
        for c in ok.dropFirst() where tot(c) < tot(best) - 0.5 || (abs(tot(c) - tot(best)) <= 0.5 && (c.inS ?? 0) < (best.inS ?? 0)) { best = c }
        return best.id
    }

    /// A walk that keeps your access settings ranks before any that had to break them, then the shortest.
    static let relaxedPenalty = 1e5
    static func rank(_ r: StationRouter.Route) -> Double { Double(r.seconds) + (r.relaxed.isEmpty ? 0 : relaxedPenalty) }

    /// One end of the ride in a station model: the best door of each coach for the walk to (in) or from (out) it.
    struct Side {
        var layout: TrainLayout
        var best: [Int: (door: Door, seconds: Int, rank: Double)]
    }

    static func side(model: Station3D.Model, end: RideEnd, coaches: [TrainCoach], indices: [Int], into: Bool,
                     anchor: StationRouter.Endpoint, prefs: StationRouter.Prefs) -> Side? {
        guard let layout = TrainLayout.layout(model, ref: end.ref, coaches: coaches), !layout.guessed else { return nil }
        var best: [Int: (door: Door, seconds: Int, rank: Double)] = [:]
        for idx in indices {
            for door in layout.doors(of: idx) {
                let at = StationRouter.Endpoint.stop(StationRouter.StopRef(uic: end.uic, ref: end.ref, sector: door.sector, at: door.xy))
                guard let r = into ? StationRouter.route(model, from: anchor, to: at, prefs: prefs)
                                   : StationRouter.route(model, from: at, to: anchor, prefs: prefs) else { continue }
                let reached = !r.incomplete && (into ? r.toAt || !(r.toSectors ?? []).isEmpty : r.fromAt || !(r.fromSectors ?? []).isEmpty)
                guard reached else { continue }
                let rk = rank(r)
                if best[idx] == nil || rk < best[idx]!.rank { best[idx] = (door, r.seconds, rk) }
            }
        }
        return Side(layout: layout, best: best)
    }

    /// The coach for a ride. `formation`: the engine's answer; `boardModel` / `alightModel`: the station models at the
    /// two ends (nil: not modelled, that end is not weighed). Nil when the formation has no coaches at the boarding stop.
    static func plan(_ ride: Ride, formation: Kante_V1_Formation?, boardModel: Station3D.Model?, alightModel: Station3D.Model?,
                     travelClass: Int, prefs: StationRouter.Prefs) -> Result? {
        guard let atB = TrainFormation.coaches(formation, at: ride.board.uic, toUic: ride.alight.uic), atB.contains(where: { !$0.sectors.isEmpty }) else { return nil }
        let atA = ride.through ? TrainFormation.coaches(formation, at: ride.alight.uic, arriving: true) : nil
        let fit = TrainFormation.coachesFor(atB, travelClass: travelClass, wheelchair: prefs.wheelchair)
        if let m = fit.missing {
            return Result(missing: m == .portion ? .portion : m == .travelClass ? .travelClass : .wheelchair)
        }
        func idxA(_ c: TrainCoach) -> Int { atA?.firstIndex { $0.id == c.id } ?? -1 }
        let picks = atA != nil ? fit.picks.filter { idxA(atB[$0]) >= 0 } : fit.picks
        if picks.isEmpty { return Result(missing: .unmatched) }

        var sideB: Side?, sideA: Side?
        if let model = boardModel, let anchor = ride.board.walk {
            sideB = side(model: model, end: ride.board, coaches: atB, indices: picks, into: true, anchor: anchor, prefs: prefs)
        }
        if let atA, let model = alightModel, let anchor = ride.alight.walk {
            sideA = side(model: model, end: ride.alight, coaches: atA, indices: picks.map { idxA(atB[$0]) }, into: false, anchor: anchor, prefs: prefs)
        }
        let cands = picks.map { i -> Candidate in
            let ia = idxA(atB[i])
            let b = sideB?.best[i], a = ia >= 0 ? sideA?.best[ia] : nil
            return Candidate(id: atB[i].id, inS: sideB == nil ? nil : (b?.rank ?? .infinity), outS: sideA == nil ? nil : (a?.rank ?? .infinity))
        }
        var weighed: [String] = []
        if sideB != nil { weighed.append("in") }
        if sideA != nil { weighed.append("out") }
        guard let chosen = pick(cands), let i = picks.first(where: { atB[$0].id == chosen }) else {
            return Result(missing: .unreachable, weighed: weighed)
        }
        let ia = idxA(atB[i])
        func doorOr(_ layout: TrainLayout?, _ idx: Int, _ got: (door: Door, seconds: Int, rank: Double)?) -> Door? {
            got?.door ?? layout?.doors(of: idx).first
        }
        let boardLayout = sideB?.layout ?? boardModel.flatMap { m in TrainLayout.layout(m, ref: ride.board.ref, coaches: atB).flatMap { $0.guessed ? nil : $0 } }
        let b = sideB?.best[i]
        var result = Result(coachID: chosen, board: End(idx: i, door: doorOr(boardLayout, i, b), seconds: b?.seconds), weighed: weighed)
        if let atA, ia >= 0 {
            let alightLayout = sideA?.layout ?? alightModel.flatMap { m in TrainLayout.layout(m, ref: ride.alight.ref, coaches: atA).flatMap { $0.guessed ? nil : $0 } }
            let a = sideA?.best[ia]
            result.alight = End(idx: ia, door: doorOr(alightLayout, ia, a), seconds: a?.seconds)
        }
        return result
    }

    /// No coach of your class can be chosen: the door of the train nearest the way. With the formation, the nearest
    /// open coach with seats; without it, the train laid over the timetable's sectors (or four coaches round where the
    /// way reaches the platform). Nil where the model has no sectors at that platform or no door can be walked to.
    static func nearestDoor(_ ride: Ride, model: Station3D.Model, coaches: [TrainCoach]?, missing: Missing?, around: Station3D.XY?,
                            prefs: StationRouter.Prefs) -> Result? {
        guard let anchor = ride.board.walk else { return nil }
        if coaches != nil && (missing == .portion || missing == .unmatched) { return nil }
        let sectors = TrainFormation.sectorList(ride.board.sectors)
        let pk = StationRouter.platformKey(ride.board.ref)
        var all: [String] = []
        for s in model.sectors where StationRouter.platformKey(s.ref) == pk && !all.contains(s.name) { all.append(s.name) }
        let layout: TrainLayout?
        if let coaches { layout = TrainLayout.layout(model, ref: ride.board.ref, coaches: coaches) }
        else if !sectors.isEmpty { layout = TrainLayout.layout(model, ref: ride.board.ref, coaches: nil, sectors: sectors) }
        else { layout = TrainLayout.layout(model, ref: ride.board.ref, coaches: nil, sectors: all, around: around, maxLen: 4 * TrainLayout.coachM) }
        guard let layout, !layout.guessed, !layout.cars.isEmpty else { return nil }
        let reach = coaches?.contains { $0.reaches == true } ?? false
        func boardable(_ car: TrainLayout.Car) -> Bool {
            guard coaches != nil else { return true }
            guard let c = car.coach else { return false }
            return !c.closed && c.hasSeats && c.reaches != false && (!reach || c.reaches == true)
        }
        var best: (idx: Int, door: Door, seconds: Int, rank: Double)?
        for car in layout.cars where boardable(car) {
            for door in layout.doors(of: car.idx) {
                let to = StationRouter.Endpoint.stop(StationRouter.StopRef(uic: ride.board.uic, ref: ride.board.ref, sector: door.sector, at: door.xy))
                guard let r = StationRouter.route(model, from: anchor, to: to, prefs: prefs), !r.incomplete, r.toAt,
                      let e = r.points.last, hypot(e.x - door.xy.x, e.y - door.xy.y) < 9 else { continue }
                if best == nil || rank(r) < best!.rank { best = (car.idx, door, r.seconds, rank(r)) }
            }
        }
        guard let best else { return nil }
        return Result(coachID: coaches.map { $0[best.idx].id }, board: End(idx: best.idx, door: best.door, seconds: best.seconds),
                      weighed: ["in"], nearest: coaches != nil ? "formation" : !sectors.isEmpty ? "sectors" : "arrival")
    }
}
