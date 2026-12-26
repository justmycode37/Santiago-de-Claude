import CoreLocation
import Foundation

/// The tour's pages in their order.
nonisolated enum TourPage: String, CaseIterable, Identifiable, Sendable {
    case hello, search, guide, explore, places, travel, location
    var id: String { rawValue }
}

/// Which pages somebody sees, and when the tour comes without being asked for.
nonisolated enum TourPlan {
    /// What is answered already is not asked again.
    static func pages(asksLocation: Bool, hasHome: Bool, hasWork: Bool) -> [TourPage] {
        TourPage.allCases.filter { page in
            switch page {
            case .places: !(hasHome && hasWork)
            case .location: asksLocation
            default: true
            }
        }
    }

    /// Once, on the very first start after the installation, and only where the app was opened for itself.
    /// - Parameters:
    ///   - isUsed: the first question was answered before, or the tour has come once
    ///   - asksLocation: nobody has answered the system's question yet (it outlives the app's own settings, not the app)
    ///   - isOpenedFor: a link, a widget, a shortcut or a share opened it: they want something, and have it at once
    static func comesByItself(isUsed: Bool, asksLocation: Bool, isOpenedFor something: Bool) -> Bool { !isUsed && asksLocation && !something }
}

/// The journeys the tour finds for "St. Moritz", as its film tells of one: real ones of the timetable, which leave Zürich HB each hour at 38 past,
/// always the next three. They are made here: the page shows them at once, without a network too, and asks nobody.
nonisolated enum TourTrips {
    static let from = (name: "Zürich HB", latitude: 47.3779, longitude: 8.5402)
    static let change = (name: "Chur", latitude: 46.8533, longitude: 9.5289)
    static let there = (name: "St. Moritz", latitude: 46.4983, longitude: 9.8459)
    /// Swiss time. (Before and after them there are others, at other minutes.)
    static let hours = 7...17, minute = 38
    /// The platform in Zürich, hour by hour from the first.
    private static let platforms = [9, 12, 13, 14, 10, 13, 6, 11, 9, 6, 12]
    static func platform(leaving at: Date) -> String { "\(platforms[min(max(SwissDate.calendar.component(.hour, from: at) - hours.lowerBound, 0), platforms.count - 1)])" }
    /// Minutes from the start: there in Chur, on from there, there.
    static let rides = (change: 74, on: 80, there: 197)

    /// The next departures there is time for.
    static func departures(after now: Date, minute: Int = minute, count: Int = 3) -> [Date] {
        let calendar = SwissDate.calendar, first = now.addingTimeInterval(10 * 60)
        var out: [Date] = [], day = calendar.startOfDay(for: now)
        while out.count < count {
            for hour in hours where out.count < count {
                if let at = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), at >= first { out.append(at) }
            }
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        }
        return out
    }

    /// The one the film is about: 8:38, as the clocks in it say. Where it leaves, and when it is in Chur, and there.
    static func filmed(on day: Date) -> (platform: String, change: Double, arrives: Double) {
        let at = SwissDate.calendar.date(bySettingHour: 8, minute: minute, second: 0, of: day) ?? day, s = at.timeIntervalSince1970
        return (platform(leaving: at), s + Double(rides.change * 60), s + Double(rides.there * 60))
    }

    /// To Château de Chillon it is each hour at four past from Zürich HB (IC 5, on in Lausanne and in Vevey), and one is there at two past three hours later.
    static func chillon(after now: Date) -> (leaves: String, arrives: String) {
        let at = departures(after: now, minute: 4, count: 1)[0]
        return (SwissTime.clock(at), SwissTime.clock(at.addingTimeInterval(178 * 60)))
    }

    static func journeys(now: Date) -> [Journey] { departures(after: now).map { Journey(journey(leaving: $0)) } }

    private static func journey(leaving at: Date) -> Kante_V1_Journey {
        let start = at.kanteSeconds
        func t(_ m: Int) -> UInt32 { start + UInt32(m * 60) }
        typealias Place = (name: String, latitude: Double, longitude: Double)
        func call(_ seq: UInt32, _ p: Place, _ platform: String) -> Kante_V1_StopCall {
            .with {
                $0.seq = seq
                ($0.quay.id, $0.quay.stationID, $0.quay.stationName) = ("tour:\(p.name):\(platform)", "tour:\(p.name)", p.name)
                ($0.quay.label, $0.quay.precision) = (platform, .edge)
                $0.quay.pos = .init(CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude))
            }
        }
        func ride(_ name: String, _ category: String, _ company: String, to head: String, _ from: (Place, String, UInt32), _ to: (Place, String, UInt32)) -> Kante_V1_Leg {
            var a = call(1, from.0, from.1), b = call(2, to.0, to.1)
            (a.dep, a.aimedDep, b.arr, b.aimedArr) = (from.2, from.2, to.2, to.2)
            return .with {
                $0.ride = .with {
                    ($0.line.name, $0.line.category, $0.line.mode, $0.line.operator) = (name, category, .rail, company)
                    ($0.headsign, $0.tripID, $0.serviceDate, $0.from, $0.to) = (head, "tour-\(name)-\(start)", SwissTime.date(at), a, b)
                }
            }
        }
        return .with {
            ($0.id, $0.dep, $0.arr, $0.durationS) = ("tour-\(start)", start, t(rides.there), Int32(rides.there * 60))
            $0.legs = [ride("IC3", "IC", "SBB", to: change.name, (from, platform(leaving: at), start), (change, "9", t(rides.change))),
                       ride("IR38", "IR", "RhB", to: there.name, (change, "10", t(rides.on)), (there, "1", t(rides.there)))]
        }
    }
}
