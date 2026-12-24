import Foundation

/// The last sensible connection from one place to another on the evening of a day (src/last-connection.ts, docs/journeys.md "The last way home").
nonisolated struct LastConnection: Sendable {
    /// nil when none leaves that evening.
    var last: Journey?
    /// Walking all the way, where the engine offers it (short ways only).
    var walk: Journey?

    static let eveningH = 17, nightH = 4, dayEnds = "04:00", homeBy = "05:00", longerS = 3600, pages = 3

    /// When its first ride leaves (s): a walk begun before 04:00 to the first train of the morning is no way home.
    static func rides(_ j: Journey) -> UInt32 { j.rides.first?.from.expectedDep ?? j.dep }

    /// The last of `list` whose first ride leaves from `from` until before `until` (s), goes, and takes at most an hour longer than the quickest.
    static func lastSensible(_ list: [Journey], from: UInt32, until: UInt32) -> Journey? {
        func takes(_ j: Journey) -> Int { Int(j.arr) - Int(j.dep) }
        let going = list.filter { !$0.cancelled && !$0.missedConnection }
        guard let quickest = going.map(takes).min() else { return nil }
        return going.filter { (from..<until).contains(rides($0)) && takes($0) <= quickest + longerS }
            .reduce(nil) { a, b in a.map { b.dep > $0.dep || (b.dep == $0.dep && b.transfers < $0.transfers) ? b : $0 } ?? b }
    }

    /// On the evening of the Swiss day `date` ("2027-01-15"), which goes on to 04:00. One request, seldom more. Throws as `JourneyPlanner.journeys`.
    /// - Parameter request: the way asked for, with its options; its time is set here
    static func find(_ request: Kante_V1_PlanRequest, on date: String, lessOutside: Bool, planner: JourneyPlanner) async throws -> LastConnection {
        let next = SwissTime.day(date, plus: 1)
        guard let start = SwissTime.moment(date: date, time: dayEnds)?.kanteSeconds, let end = SwissTime.moment(date: next, time: dayEnds)?.kanteSeconds,
              let by = SwissTime.moment(date: next, time: homeBy)?.kanteSeconds else { return LastConnection() }
        var request = request
        (request.time, request.arriveBy) = (by, true)
        guard var o = try await planner.journeys(request, lessOutside: lessOutside) else { return LastConnection() }
        var last = lastSensible(o.list, from: start, until: end)
        // (only cancelled ones or the first ones of the next morning: the pages before them, no further back than the day before)
        for _ in 0..<pages {
            guard last == nil, let first = o.list.first, rides(first) >= start, let more = try await planner.more(o, earlier: true, lessOutside: lessOutside) else { break }
            o = more.result
            last = lastSensible(o.list, from: start, until: end)
        }
        return LastConnection(last: last, walk: o.walk)
    }

    /// The day whose evening it is: from 17:00 on to 04:00 the next morning; else nil.
    static func evening(of moment: Date) -> String? {
        let date = SwissTime.date(moment), hour = SwissTime.calendar.component(.hour, from: moment)
        return hour >= eveningH ? date : hour < nightH ? SwissTime.day(date, plus: -1) : nil
    }
}
