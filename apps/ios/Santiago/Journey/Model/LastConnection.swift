import CoreLocation
import Foundation

/// The shared Now rules choose a ride. The app supplies Swiss calendar dates and pages of running journeys.
nonisolated struct LastConnection: Sendable {
    var last: Journey?
    var walk: Journey?

    private struct Hours: Decodable {
        let evening: Int?
        let end, arriveBy: String
    }

    static func evening(of t: Date) -> String? {
        let hour = SwissTime.calendar.component(.hour, from: t)
        let hours: Hours? = Rules.ask("now", ["hours": ["hour": hour]])
        return hours?.evening.flatMap { day(SwissTime.date(t), $0) }
    }

    struct Night {
        let span: Range<Date>
        let arriveBy: Date
    }

    static func night(_ date: String) -> Night? {
        guard let hours: Hours = Rules.ask("now", ["hours": [String: Int]()]),
              let next = day(date, 1),
              let start = SwissTime.moment(date: date, time: hours.end),
              let end = SwissTime.moment(date: next, time: hours.end), start < end,
              let arriveBy = SwissTime.moment(date: next, time: hours.arriveBy)
        else { return nil }
        return Night(span: start ..< end, arriveBy: arriveBy)
    }

    static func rides(_ j: Journey) -> Date {
        j.rides.first?.from.expectedDep.map { Date(kante: $0) } ?? j.departure
    }

    private static func day(_ date: String, _ n: Int) -> String? {
        SwissTime.moment(date: date, time: "12:00")
            .flatMap { SwissTime.calendar.date(byAdding: .day, value: n, to: $0) }.map(SwissTime.date)
    }

    private struct Way: Encodable {
        let leave, arrive: UInt32
        let changes: Int
        let ride: UInt32?
    }

    private struct Pick: Encodable {
        let now: UInt32
        let ways: [Way]
        let night: [String: Int]
    }

    private struct Choice: Decodable {
        let index: Int?
        let earlier: Bool?
    }

    static func pick(_ list: [Journey], in span: Range<Date>, page: Int) -> (last: Journey?, earlier: Bool) {
        let going = list.filter(\.canBeMade)
        let pick = Pick(
            now: Date().kanteSeconds,
            ways: going.map {
                Way(
                    leave: $0.dep,
                    arrive: $0.arr,
                    changes: $0.transfers,
                    ride: $0.rides.isEmpty ? nil : rides($0).kanteSeconds
                )
            },
            night: ["start": Int(span.lowerBound.kanteSeconds), "end": Int(span.upperBound.kanteSeconds), "page": page]
        )
        let choice: Choice? = Rules.ask("now", ["pick": pick])
        return (choice?.index.map { going[$0] }, choice?.earlier == true)
    }
}

nonisolated extension JourneyPlanner {
    @concurrent func lastConnection(from: CLLocationCoordinate2D, fromStation: String? = nil,
                                    to: CLLocationCoordinate2D, toKanteID: String? = nil,
                                    date: String,
                                    options: Kante_V1_PlanOptions,
                                    preferences: Kante_V1_Choose = .init()) async throws -> LastConnection
    {
        guard let night = LastConnection.night(date) else { return LastConnection() }
        var request = JourneyPlanning.request(
            from: from,
            fromStation: fromStation,
            to: to,
            toKanteID: toKanteID,
            at: night.arriveBy,
            arriveBy: true,
            options: options
        )
        // (the longest walk stays a wish here: a last way with a longer one is better than none)
        request.choose = preferences
        let lessOutside = preferences.lessOutside
        guard var found = try await journeys(request, lessOutside: lessOutside) else { return LastConnection() }
        let walk = found.walk
        var page = 0
        while true {
            let choice = LastConnection.pick(found.list, in: night.span, page: page)
            guard choice.earlier, !found.list.isEmpty,
                  let earlier = try await more(found, earlier: true, lessOutside: lessOutside)
            else { return LastConnection(last: choice.last, walk: walk) }
            found = earlier.result
            page += 1
        }
    }
}
