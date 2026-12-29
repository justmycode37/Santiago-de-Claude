import CoreLocation
import Foundation

/// The tour's pages in their order: one trip from Bern to Zürich, then what makes the app one's own.
nonisolated enum TourPage: String, CaseIterable, Identifiable, Sendable {
    case hello, search, leave, walk, ride, arrived
    case places, pace, ticket, look, location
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
    static func comesByItself(isUsed: Bool, asksLocation: Bool,
                              isOpenedFor something: Bool) -> Bool
    {
        !isUsed && asksLocation && !something
    }
}

/// The trip of the tour: from somewhere in Bern to Zürich HB, with the direct trains of the timetable, two each hour, always the next ones. They are made here: the pages
/// show them at once, without a network too, and ask nobody.
nonisolated enum TourTrips {
    static let from = (name: "Bern", latitude: 46.9488, longitude: 7.4391)
    static let there = (name: "Zürich HB", latitude: 47.3779, longitude: 8.5402)
    /// One of the two trains of an hour.
    struct Train: Equatable, Sendable {
        var leaves: Date
        var line: String, toward: String, platform: String
        /// The platform in Zürich, and how many minutes it is until there.
        var platformThere: String, minutes: Int
    }

    /// The timetable of a day, Swiss time: from seven to eight in the evening it is the same each hour, but for the platform the IC 1 leaves from and whether it is the IC 81 or
    /// the IC 8 that goes at two past; early and late each train is its own.
    static let timetable: [(
        hour: Int,
        minute: Int,
        line: String,
        toward: String,
        platform: String,
        platformThere: String,
        minutes: Int
    )] = {
        let platforms = ["6", "7", "8", "8", "8", "8", "7", "8", "8", "8", "8", "8", "8"], is81 = [
            false,
            true,
            true,
            false,
            true,
            false,
            true,
            false,
            true,
            false,
            true,
            false,
            true
        ]
        let early = [
            (5, 29, "IC1", "St. Gallen", "6", "33", 59),
            (6, 2, "IC8", "Romanshorn", "7", "34", 59),
            (6, 31, "IC1", "St. Gallen", "8", "33", 57)
        ]
        let day = (7 ... 19).flatMap { h in [
            (h, 2, is81[h - 7] ? "IC81" : "IC8", "Romanshorn", "4", "34", 56),
            (h, 31, "IC1", "St. Gallen", platforms[h - 7], "33", 57)
        ] }
        let late = [
            (20, 2, "IC8", there.name, "4", "9", 56),
            (20, 31, "IC1", "St. Gallen", "8", "33", 57),
            (21, 2, "IC81", "Romanshorn", "4", "33", 56),
            (21, 31, "IC1", "St. Gallen", "8", "34", 60),
            (22, 2, "IC8", "Romanshorn", "4", "34", 59),
            (22, 31, "IC1", there.name, "10", "12", 60),
            (23, 2, "IC8", there.name, "6", "11", 59),
            (23, 31, "IC1", there.name, "10", "7", 69)
        ]
        return early + day + late
    }()

    /// The next ones there is time for: to walk to them, however slowly (3 km/h, the slowest of `Settings.speedPresets`), and to look up from the page.
    static func next(after now: Date, count: Int = 3) -> [Train] {
        trains(
            from: now.addingTimeInterval(Double(walk(kmh: 3) + 3) * 60),
            count: count
        )
    }

    private static func trains(from first: Date, count: Int) -> [Train] {
        let calendar = SwissDate.calendar
        var out: [Train] = [], day = calendar.startOfDay(for: first)
        while out.count < count {
            for t in timetable {
                guard let leaves = calendar.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: day),
                      leaves >= first else { continue }
                out.append(Train(
                    leaves: leaves,
                    line: t.line,
                    toward: t.toward,
                    platform: t.platform,
                    platformThere: t.platformThere,
                    minutes: t.minutes
                ))
            }
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        }
        return Array(out.prefix(count))
    }

    /// The one the trip is made with, on every page: the next IC 1 from the platform the film walks to.
    static func trip(after now: Date) -> Train {
        let day = next(after: now, count: timetable.count)
        return day.first { $0.line == "IC1" && $0.platform == platform } ?? day[0]
    }
    static let platform = "8"
    static func arrives(_ t: Train) -> Date {
        t.leaves.addingTimeInterval(Double(t.minutes) * 60)
    }

    // MARK: The way to the station

    static let metres = 560.0
    /// Whole minutes on foot to the platform.
    static func walk(kmh: Double) -> Int {
        Int((metres / (kmh / 3.6) / 60).rounded(.up))
    }
    /// When to leave for a train: the walk, and a minute on the platform.
    static func leave(for t: Train,
                      kmh: Double) -> Date
    {
        t.leaves.addingTimeInterval(-Double(walk(kmh: kmh) + 1) * 60)
    }

    /// The train of the trip, and the two after it.
    static func journeys(with trip: Train,
                         kmh: Double) -> [Journey]
    {
        trains(from: trip.leaves, count: 3).map { Journey(journey(
            $0,
            kmh: kmh
        )) }
    }

    /// What it costs, as the app asks for it (`FareQuote.ask`; the fare from 13 December 2026 on).
    static let fare = FareQuote(full: 56, halfFare: 28)

    private static func journey(_ t: Train, kmh: Double) -> Kante_V1_Journey {
        let start = leave(for: t, kmh: kmh).kanteSeconds, leaves = t.leaves.kanteSeconds, end = arrives(t).kanteSeconds,
            onFoot = UInt32(walk(kmh: kmh) * 60)
        typealias Place = (name: String, latitude: Double, longitude: Double)
        func call(_ seq: UInt32, _ p: Place, _ platform: String) -> Kante_V1_StopCall {
            .with {
                $0.seq = seq
                ($0.quay.id, $0.quay.stationID, $0.quay.stationName) = (
                    "tour:\(p.name):\(platform)",
                    "tour:\(p.name)",
                    p.name
                )
                ($0.quay.label, $0.quay.precision) = (platform, .edge)
                $0.quay.pos = .init(CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude))
            }
        }
        var a = call(1, from, t.platform), b = call(2, there, t.platformThere)
        (a.dep, a.aimedDep, b.arr, b.aimedArr) = (leaves, leaves, end, end)
        return .with {
            ($0.id, $0.dep, $0.arr, $0.durationS) = ("tour-\(leaves)", start, end, Int32(end - start))
            $0.legs = [
                .with {
                    $0.walk = .with {
                        ($0.kind, $0.dep, $0.arr, $0.durationS, $0.distanceM) = (
                            .access,
                            start,
                            start + onFoot,
                            Int32(onFoot),
                            UInt32(metres)
                        )
                        $0.from.pos = .init(CLLocationCoordinate2D(
                            latitude: from.latitude - 0.0013,
                            longitude: from.longitude + 0.0041
                        ))
                        $0.to.pos = a.quay.pos
                    }
                },
                .with {
                    $0.ride = .with {
                        ($0.line.name, $0.line.category, $0.line.mode, $0.line.operator) = (t.line, "IC", .rail, "SBB")
                        ($0.headsign, $0.tripID, $0.serviceDate, $0.from, $0.to) = (
                            t.toward,
                            "tour-\(t.line)-\(leaves)",
                            SwissTime.date(t.leaves),
                            a,
                            b
                        )
                    }
                },
            ]
        }
    }
}

/// What the search answers while "Zürich HB" is typed, letter by letter: the app's own answers, kept here so that the page shows them at once.
nonisolated enum TourFinds {
    struct Find: Hashable, Identifiable, Sendable {
        var name: String, modes: String
        var id: String { name }
    }
    static func finds(for typed: String) -> [Find] {
        let main = Find(name: TourTrips.there.name, modes: "Train")
        if typed.isEmpty { return [] }
        return typed.count <= "Zürich".count
            ? [main, .init(name: "Zürich Oerlikon", modes: "Train"), .init(name: "Zürich Stadelhofen", modes: "Train")]
            : [
                main,
                .init(name: "Zürich, Bahnhofquai/HB", modes: "Tram, Bus"),
                .init(name: "Zürich, Bahnhofstrasse/HB", modes: "Tram, Bus")
            ]
    }
}
