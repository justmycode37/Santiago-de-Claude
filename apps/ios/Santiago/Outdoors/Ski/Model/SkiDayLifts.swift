import Foundation

/// What Ski day says of an area's lifts: only what is known, and of the day it is known for (apps/web/src/extensions/ski/day-sheet.ts `liftRow`).
nonisolated enum SkiDayLifts: Hashable, Sendable {
    /// Nobody was asked: LiftRadar is another company's service, so that is the traveller's choice.
    case mayAsk
    case asking
    /// LiftRadar does not know the area, or gave no answer.
    case unknown
    /// Its reports are of yesterday, or of before the lifts run in the morning, when all are closed.
    case notYet(LiftRadar.Time)
    /// The names of those that are open and closed right now. `isToday`: the day that is planned is today.
    case known(open: [String], closed: [String], isToday: Bool, asOf: LiftRadar.Time)

    /// - Parameters:
    ///   - isAnswered: LiftRadar was asked and has answered; `status` nil then: it knows nothing
    ///   - day: the one that is planned ("2027-01-15")
    static func of(_ area: SportArea, status: LiftRadar.Status?, mayAsk: Bool, isAnswered: Bool, day: String,
                   now: Date) -> SkiDayLifts
    {
        guard mayAsk else { return .mayAsk }
        guard isAnswered else { return .asking }
        guard let s = status, s.open.contains(where: { $0 != nil }) else { return .unknown }
        let open = SkiDay.openToday(s, now: now), used = zip(open, s.at).compactMap { $0.0 == nil ? nil : $0.1 }
        guard let oldest = used.min() else { return .notYet(s.time(s.updated)) }
        func names(_ isOpen: Bool) -> [String] {
            zip(area.lifts, open).compactMap { l, state in
                state == isOpen && !l.goesOn ? l.name : nil
            }
        }
        return .known(
            open: names(true),
            closed: names(false),
            isToday: day == SwissTime.date(now),
            asOf: s.time(oldest)
        )
    }
}
