import CoreLocation
import Foundation

// Finding a shared or saved journey again (`startJourney` and `paceOf` of src/app/pill.ts): with the reader's own
// settings, a little earlier or later, then timed as the sender walks.

nonisolated struct FoundShared: Sendable {
    /// The journeys to show; its `shared` is the one asked for, nil where it is no longer offered.
    var result: PlanResult?
    /// The time it was found for, where that is not the one asked for.
    var query: JourneyTimeQuery?
    /// Only the sender's settings find it: their walks may be shorter than the reader's.
    var bySender = false
}

nonisolated extension JourneyPlanner {
    /// The sender's walking and changing, in reasonable bounds, over the reader's options; nil when they sent none.
    static func pace(of sent: Kante_V1_PlanOptions?, over own: Kante_V1_PlanOptions) -> Kante_V1_PlanOptions? {
        guard let s = sent else { return nil }
        var pace = own, any = false
        if s.hasWalkSpeed, s.walkSpeed.isFinite, (0.3...3).contains(s.walkSpeed) { pace.walkSpeed = s.walkSpeed; any = true }
        if s.hasMaxWalkMin, (1...180).contains(s.maxWalkMin) { pace.maxWalkMin = s.maxWalkMin; any = true }
        if s.hasTransferMarginS, (0...1800).contains(s.transferMarginS) { pace.transferMarginS = s.transferMarginS; any = true }
        if s.modes.isEmpty { pace.modes = [] } else if s.modes.allSatisfy({ $0.rawValue > 0 }) { pace.modes = s.modes; any = true }
        return any ? pace : nil
    }

    /// Looks for the journey of a link between its ends (or from `from`): as asked, 20 and 60 minutes wider, then as the
    /// sender walks.
    func find(_ shared: SharedJourney, from: CLLocationCoordinate2D? = nil, options: Kante_V1_PlanOptions, viaByPlace: Bool = true, lessOutside: Bool) async throws -> FoundShared {
        let want = PlanResult.Wanted(rides: shared.rides, core: shared.core)
        func plan(_ shift: Int, _ o: Kante_V1_PlanOptions, asSent: Bool) async throws -> PlanResult? {
            let q = shared.query(shiftMin: shift)
            let r = JourneyPlanning.request(from: from ?? shared.from.coordinate, to: shared.to.coordinate, toKanteID: shared.to.kanteID, at: q.date,
                                            arriveBy: q.arriveBy, options: o, vias: shared.vias, viaByPlace: viaByPlace)
            return try await journeys(r, lessOutside: lessOutside, wanted: want, asSent: asSent)
        }
        let own = try await plan(0, options, asSent: false)
        if own?.shared != nil { return FoundShared(result: own) }
        var tries: [(shift: Int, pace: Kante_V1_PlanOptions?)] = shared.rides.isEmpty ? [] : [(0, nil), (20, nil), (60, nil)]
        if let pace = Self.pace(of: shared.options, over: options) { tries += [(0, pace), (30, pace)] }
        for t in tries {
            var again: PlanResult?
            if t.shift == 0, t.pace == nil { again = own } else {
                do { again = try await plan(t.shift, t.pace ?? options, asSent: t.pace != nil) } catch let e as KanteError where e.isOutsideTimetable { continue }
            }
            if let r = again, r.shared == nil { again = try await more(r, earlier: shared.arriveBy, lessOutside: lessOutside)?.result ?? r }
            guard var r = again, let found = r.shared else { continue }
            if t.pace == nil { return FoundShared(result: r, query: shared.query(shiftMin: t.shift)) }
            // timed as the sender: the reader's own journeys stay as they are, with this one among them
            let onFoot = found.id == r.walk?.id
            if var mine = own {
                (mine.best, mine.shared) = (found, found)
                if onFoot { mine.walk = found } else { mine.list = (mine.list + [found]).sorted(by: JourneyPlanning.byDeparture) }
                r = mine
            } else {
                (r.list, r.walk, r.earlier, r.later) = (onFoot ? [] : [found], onFoot ? found : nil, nil, nil)
            }
            return FoundShared(result: r, bySender: true)
        }
        return FoundShared(result: own)
    }
}
