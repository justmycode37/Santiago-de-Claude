import Foundation
import Observation

/// A formation lookup needs only the operator, train number and day. Both stops stay local.
nonisolated struct CoachQuery: Hashable, Sendable {
    var fromPublicPlan: Bool
    var operatorName: String, number: String, date: String
    var uic: String, toUic: String
    /// The part of a train that divides on the way.
    var section: String?
    /// The engine's own forecast, where it has one.
    var crowd: TrainCrowd?

    init?(_ timeline: JourneyTimeline, ride index: Int, allowsFormation: Bool = false) {
        guard timeline.rides.indices.contains(index) else { return nil }
        let ride = timeline.rides[index]
        fromPublicPlan = allowsFormation && timeline.journey.fromPublicPlan
        guard let leg = ride.legs.first, ride.mode == .rail else { return nil }
        (operatorName, number, date) = (
            leg.line.operator,
            leg.hasNumber ? leg.number : "",
            leg.serviceDate
        )
        (uic, toUic) = (ride.from.uic, ride.to.uic)
        section = TrainSplit(legs: ride.legs)?.destination
        crowd = TrainCrowd.forecast(ride.from)
    }
}

nonisolated struct CoachOrder: Sendable {
    /// The coaches as they stand; `placed`: the platform's sectors are known.
    var coaches: [TrainCoach]?
    var placed = false
    var missing: TrainShown.Missing?
    var crowd: TrainCrowd?
    /// "Section · Sectors A, B": where the part of the train to board stands.
    var section: (name: String, sectors: [String])?

    var retries: Bool { missing == .failed }

    var isNothing: Bool {
        coaches == nil && crowd == nil && !retries && missing != .nokey
    }

    func caption(retrying: Bool) -> String {
        if coaches != nil {
            return placed ? String(localized: "Platform sector · Coach class") :
                String(localized: "Coach order · Sectors unknown")
        }
        if missing == .nokey { return String(localized: "The order of its coaches isn’t available right now.") }
        if retries {
            return retrying ? String(localized: "Loading coach order…") :
                String(localized: "Coach order couldn’t be loaded")
        }
        return String(localized: "No coach order is published for this train")
    }
    static var nothing: String { String(localized: "No coach order or crowding forecast is published for this train") }

    init(_ found: TrainFormationStore.Got, for q: CoachQuery) {
        crowd = q.crowd
        guard let at = TrainFormation.atStop(found.formation, uic: q.uic, toUic: q.toUic,
                                             arriving: false, section: q.section)
        else {
            missing = found.missing ?? .noFormation
            return
        }
        let all = at.coaches
        coaches = all
        placed = !at.sectors.isEmpty
        if let section = q.section, placed {
            let sectors = TrainFormation.sectionSectors(all)
            if !sectors.isEmpty { self.section = (section, sectors) }
        }
    }
}

/// Only transient formation failures are retried while the strip is open.
@Observable
final class CoachOrderModel {
    private(set) var order: CoachOrder?
    private(set) var retrying = false
    static let retryS = [2.0, 6, 15, 40]

    func run(_ q: CoachQuery) async {
        order = nil
        retrying = false
        var tries = 0
        while !Task.isCancelled {
            let formation = await TrainFormationStore.shared.formation(
                operatorName: q.operatorName, number: q.number, day: q.date, fromPublicPlan: q.fromPublicPlan
            )
            guard !Task.isCancelled else { return }
            let got = CoachOrder(formation, for: q)
            retrying = got.retries && tries < Self.retryS.count
            order = got
            guard retrying else { return }
            try? await Task.sleep(for: .seconds(Self.retryS[tries]))
            tries += 1
        }
    }
}
