import Foundation

/// A planned ride as a link with the timetable says it, for whoever has no way to look it up (docs/shared-trips.md).
nonisolated struct SentRide: Codable, Hashable, Sendable {
    struct Stop: Codable, Hashable, Sendable {
        var name: String, platform: String
        /// Latitude and longitude, in 1e-5 degrees.
        var pos: [Int]?

        init(_ c: Kante_V1_StopCall) {
            (name, platform) = (c.stopName, c.hasPlannedLabel ? c.plannedLabel : c.quay.label)
            pos = c.quay.hasPos ? [c.quay.pos.latE7, c.quay.pos.lonE7].map { Int((Double($0) / 100).rounded()) } : nil
        }
        /// "Platform 7", "Bay B"; "" where it has none.
        var at: String {
            guard let first = platform.first else { return "" }
            return "\((first.isNumber ? QuayText.Kind.platform : .bay).word) \(platform)"
        }
    }
    var from: Stop, to: Stop
    var dep: UInt32, arr: UInt32
    var line: String, towards: String, stay: Bool

    init(_ r: Kante_V1_RideLeg) {
        (from, to, dep, arr) = (Stop(r.from), Stop(r.to), r.from.aimedDep, r.to.aimedArr)
        (line, towards, stay) = (r.line.name.isEmpty ? r.line.category : r.line.name, r.headsign, r.stayOnBoard)
    }

    /// Those in a link; none in a short one.
    static func all(in link: URL) -> [SentRide] {
        struct Opened: Decodable {
            struct Schedule: Decodable { var rides: [SentRide] }
            var schedule: Schedule
        }
        guard let link = link.fragment(percentEncoded: true), link.hasPrefix("j1.") else { return [] }
        return Rules.ask("share", ["open": ["link": link]], as: Opened.self)?.schedule.rides ?? []
    }

    static func title(_ rides: [SentRide], now: Date = AppClock.now) -> String {
        let day = SwissTime.dayLabel(Date(timeIntervalSince1970: Double(rides.first?.dep ?? 0)), now: now)
        return String(localized: "The timetable as it was shared · \(day)")
    }
    var shown: JourneyCopy.Ride {
        JourneyCopy.Ride(
            dep: SwissTime.clock(dep),
            line: line,
            from: from.name,
            fromAt: from.at,
            arr: SwissTime.clock(arr),
            to: to.name,
            toAt: to.at
        )
    }
}
