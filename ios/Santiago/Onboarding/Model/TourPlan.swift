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

/// The journeys the tour finds for "Zermatt": real ones of the timetable, which leave Bern each hour at seven past, always the next three. They are made
/// here: the page shows them at once, without a network too, and asks nobody.
nonisolated enum TourTrips {
    static let bern = (name: "Bern", latitude: 46.9488, longitude: 7.4391)
    static let visp = (name: "Visp", latitude: 46.2940, longitude: 7.8815)
    static let zermatt = (name: "Zermatt", latitude: 46.0240, longitude: 7.7485)
    /// Swiss time. (Before and after them there are others, at other minutes.)
    static let hours = 7...19, minute = 7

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

    /// To Château de Chillon it is each hour at four past from Bern, and one is there at two past two hours later.
    static func chillon(after now: Date) -> (leaves: String, arrives: String) {
        let at = departures(after: now, minute: 4, count: 1)[0]
        return (SwissTime.clock(at), SwissTime.clock(at.addingTimeInterval(118 * 60)))
    }

    static func line(hour: Int) -> (name: String, category: String) {
        hour % 6 == 0 ? ("ICE", "ICE") : hour % 2 == 0 ? ("IC6", "IC") : ("IC8", "IC")
    }

    static func journeys(now: Date) -> [Journey] { departures(after: now).map { Journey(journey(leaving: $0)) } }

    private static func journey(leaving at: Date) -> Kante_V1_Journey {
        let start = at.kanteSeconds, hour = SwissDate.calendar.component(.hour, from: at), train = line(hour: hour)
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
                    ($0.headsign, $0.tripID, $0.serviceDate, $0.from, $0.to) = (head, "tour-\(name)-\(hour)", SwissTime.date(at), a, b)
                }
            }
        }
        return .with {
            ($0.id, $0.dep, $0.arr, $0.durationS) = ("tour-\(start)", start, t(127), 127 * 60)
            $0.legs = [ride(train.name, train.category, "SBB", to: "Brig", (bern, "6", start), (visp, "7", t(57))),
                       ride("R41", "R", "MGB", to: zermatt.name, (visp, "3", t(62)), (zermatt, "5", t(127)))]
        }
    }
}
