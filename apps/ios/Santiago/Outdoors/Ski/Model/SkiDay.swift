import CoreLocation
import Foundation

/// A day on skis: which valley station to go to, and which journey there (apps/web/src/extensions/ski/day.ts).
nonisolated enum SkiDay {
    /// A lift's valley station worth going to.
    struct Valley: Hashable, Sendable, Identifiable {
        /// Its index in the area.
        var lift: Int
        var name: String?
        var kind: String
        var at: SportPoint
        /// The runs you get to from there on skis and lifts.
        var km: Double
        var id: Int { lift }
    }

    /// The nearest stop of a bus, train, tram or boat.
    struct Stop: Hashable, Sendable { var metres: Double, hasTrain: Bool }

    /// When you leave and are there (seconds since 1970).
    struct Trip: Hashable, Sendable, Encodable { var dep: Double, arr: Double, changes: Int }

    /// Search radius of the platform index. No result inside it is reported as a known distant stop.
    static let stopM = 800.0

    /// Where a day may start: a position of the last quarter of an hour, as on the web. Without "Precise Location" iOS tells one only about
    /// every 20 minutes, a few kilometres wide: there one of the last hour does.
    static func start(at fix: CLLocation?, isPrecise: Bool, now: Date = Date()) -> CLLocation? {
        fix.flatMap { now.timeIntervalSince($0.timestamp) <= (isPrecise ? 900 : 3600) ? $0 : nil }
    }

    /// Whether what was planned no longer says how you get there. Before it leaves: it goes from where you are (`isFromHere`), and you are
    /// somewhere else now. Later, on the same day: you are still where it starts, so it left without you. (Elsewhere you are on your way, or
    /// there: it stays, and with it the last way home to where you came from.)
    static func isOutdated(leaves: Date, isFromHere: Bool, isAtStart: Bool, now: Date) -> Bool {
        now < leaves ? isFromHere && !isAtStart : isAtStart && SwissTime.date(leaves) == SwissTime.date(now)
    }

    struct Lift: Encodable {
        let name, kind: String
        let joined: Bool
        let at: [Double]
        let length: Double
        let stop: Double?
        let train: Bool

        init(_ l: SportLift, near: Stop? = nil) {
            name = l.name ?? ""
            kind = l.kind
            joined = l.goesOn
            at = [l.bottom.lon, l.bottom.lat]
            length = SportGeo.lengthM(l.path)
            // The platform index uses infinity for no stop in range. Nil means no index.
            stop = near.map { $0.metres.isFinite ? $0.metres : Double(Int32.max) }
            train = near?.hasTrain ?? false
        }
    }

    /// Measure the chosen feet on the local graph. The rules choose which stations to plan to.
    static func valleys(
        _ area: SportArea,
        max count: Int? = nil,
        start: SportPoint? = nil,
        stop: (SportPoint) -> Stop?
    ) -> [Valley] {
        struct Feet: Decodable { let feet: [Int] }
        struct Reach: Codable { let lift: Int, km, down: Double }
        struct Valleys: Encodable {
            let lifts: [Lift], reach: [Reach], start: [Double]?, max: Int?
        }
        let lifts = area.lifts.map { Lift($0, near: stop($0.bottom)) }
        guard let answer: Feet = Rules.ask("ski-day", ["feet": ["lifts": lifts]]) else { return [] }
        let feet = answer.feet
        let measured = SkiRouter.reach(area, from: feet.map { area.lifts[$0].bottom })
        let q = Valleys(
            lifts: lifts,
            reach: zip(feet, measured).map { Reach(lift: $0, km: $1.km, down: $1.downKm) },
            start: start.map { [$0.lon, $0.lat] },
            max: count
        )
        let chosen: [Reach] = Rules.ask("ski-day", ["valleys": q]) ?? []
        return chosen.map { r in
            let l = area.lifts[r.lift]
            return Valley(lift: r.lift, name: l.name, kind: l.kind, at: l.bottom, km: r.km)
        }
    }

    /// Only times and counts, never a traveller's journey or the name of their start.
    struct Offer: Encodable {
        let lift: Int, km: Double, trips: [Trip], walk: Int?
    }

    struct Pick: Decodable {
        let lift: Int, index: Int?, dep, arr: Double, changes: Int, shut: Bool
        var trip: Trip { Trip(dep: dep, arr: arr, changes: changes) }
    }

    struct Comparison: Encodable {
        let lifts: [Lift], offers: [Offer]
        let from, by, longest: Int
        let soonest: Bool
        var open: [Bool?] = []

        func ranked(open: [Bool?] = []) -> [Pick] {
            var q = self
            q.open = open
            return Rules.ask("ski-day", ["compare": q]) ?? []
        }
    }

    static func usual(now: Date) -> (day: String, by: String) {
        struct Usual: Decodable { let days, hour: Int }
        let c = SwissTime.calendar
        let question = ["usual": ["hour": c.component(.hour, from: now)]]
        guard let u: Usual = Rules.ask("ski-day", question) else { return (SwissTime.date(now), SwissTime.clock(now)) }
        return (SwissTime.date(c.date(byAdding: .day, value: u.days, to: now) ?? now),
                String(format: "%02d:00", u.hour))
    }

    static func openToday(_ s: LiftRadar.Status, now: Date) -> [Bool?] {
        struct Reports: Encodable { let open: [Bool?], minutes: [Int?] }
        let c = SwissTime.calendar
        let minutes = s.at.map { at -> Int? in
            guard let at, at <= now, c.isDate(at, inSameDayAs: now) else { return nil }
            return c.component(.hour, from: at) * 60 + c.component(.minute, from: at)
        }
        return Rules.ask("ski-day", ["reports": Reports(open: s.open, minutes: minutes)]) ?? []
    }
}
