import CoreLocation
import Foundation

/// The last sensible connection from one place to another on the evening of a day (apps/web/src/last-connection.ts, docs/journeys.md).
nonisolated struct LastConnection: Sendable {
    /// nil where none leaves that day.
    var last: Journey?
    /// Walking all the way, where the engine offers it (short ways only).
    var walk: Journey?

    /// An evening begins at 17:00 and goes on to 04:00; one is there by 05:00 the next morning.
    private static let eveningH = 17, nightH = 4, dayEnds = "04:00", thereBy = "05:00"
    /// So much longer than the quickest (s) is still sensible: more is a night at a station.
    private static let longerS = 3600
    /// Pages of earlier journeys looked at, at most.
    static let pages = 3

    /// The day whose evening it is ("2027-01-15"): from 17:00 on to 04:00 the next morning; else nil.
    static func evening(of t: Date) -> String? {
        let hour = SwissTime.calendar.component(.hour, from: t)
        return hour >= eveningH ? SwissTime.date(t) : hour < nightH ? day(SwissTime.date(t), -1) : nil
    }

    /// From when until when a connection counts to the evening of `date`; nil for a date that is none.
    static func span(_ date: String) -> Range<Date>? {
        guard let next = day(date, 1), let a = SwissTime.moment(date: date, time: dayEnds), let b = SwissTime.moment(
            date: next,
            time: dayEnds
        ), a < b else { return nil }
        return a ..< b
    }

    /// By when one is there: 05:00 on the morning `span` ends.
    static func thereBy(_ span: Range<Date>) -> Date? {
        SwissTime.moment(
            date: SwissTime.date(span.upperBound),
            time: thereBy
        )
    }

    /// The last of `list` whose first ride leaves within `span`, goes, and takes at most an hour longer than the quickest.
    static func sensible(_ list: [Journey], in span: Range<Date>) -> Journey? {
        let going = list.filter { !$0.cancelled && !$0.missedConnection }
        guard let quickest = going.map(takes).min() else { return nil }
        return going.filter { span.contains(rides($0)) && takes($0) <= quickest + longerS }
            .max { $0.dep != $1.dep ? $0.dep < $1.dep : $0.transfers > $1.transfers }
    }

    /// When its first ride leaves: a walk begun before 04:00 to the first train of the morning is no way of that evening.
    static func rides(_ j: Journey) -> Date {
        j.rides.first?.from.expectedDep.map { Date(kante: $0) } ?? j.departure
    }
    private static func takes(_ j: Journey) -> Int {
        Int(j.arr) - Int(j.dep)
    }

    private static func day(_ date: String, _ n: Int) -> String? {
        SwissTime.moment(date: date, time: "12:00")
            .flatMap { SwissTime.calendar.date(byAdding: .day, value: n, to: $0) }.map(SwissTime.date)
    }
}

nonisolated extension JourneyPlanner {
    /// The last connection on the evening of the Swiss day `date`, which goes on to 04:00. One request, seldom more. Throws as `journeys` does.
    @concurrent func lastConnection(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, toKanteID: String? = nil,
                                    date: String,
                                    options: Kante_V1_PlanOptions,
                                    lessOutside: Bool = false) async throws -> LastConnection
    {
        guard let span = LastConnection.span(date) else { return LastConnection() }
        let request = JourneyPlanning.request(
            from: from,
            to: to,
            toKanteID: toKanteID,
            at: LastConnection.thereBy(span),
            arriveBy: true,
            options: options
        )
        guard var found = try await journeys(request, lessOutside: lessOutside) else { return LastConnection() }
        let walk = found.walk
        var last = LastConnection.sensible(found.list, in: span)
        // (only cancelled ones or the first ones of the next morning: the pages before them)
        for _ in 0 ..< LastConnection.pages where last == nil {
            guard let first = found.list.first, LastConnection.rides(first) >= span.lowerBound,
                  let page = try await more(
                      found,
                      earlier: true,
                      lessOutside: lessOutside
                  ) else { break }
            found = page.result
            last = LastConnection.sensible(found.list, in: span)
        }
        return LastConnection(last: last, walk: walk)
    }
}
