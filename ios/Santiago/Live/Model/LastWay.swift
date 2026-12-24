import CoreLocation
import Foundation

// The last way home of the evening (src/app/last-way-home.ts, docs/journeys.md "The last way home"): what its line says, when it is asked for
// again, and the warning half an hour before. `LastWayStore` asks the engine and tells the traveller.
nonisolated enum LastWay {
    /// Seconds: the warning comes this long before it is time to leave; an answer holds this long, and this long from the warning on; a warning comes again
    /// where it is time this much sooner; the fixes speed is told by, and a position, are this old at most.
    static let warnS = 1800.0, againS = 600.0, soonS = 60.0, soonerS = 300.0, fixS = 90.0, hereS = 900.0
    /// Metres: this near is home, or the same place. Metres a second: faster than this they ride; a slow walk.
    static let nearM = 500.0, ridingMps = 5.0, slowMps = 1.0

    static var title: String { String(localized: "Last way home") }

    struct Way: Equatable, Sendable {
        /// When to leave, the walk to the stop included, and when its first ride leaves (s).
        var leave: Double, ride: Double
        /// "The 6 at 00:11 from Zytglogge".
        var words = ""

        init(leave: Double, ride: Double) { (self.leave, self.ride) = (leave, ride) }
        init(_ j: Journey) {
            self.init(leave: Double(j.dep), ride: Double(LastConnection.rides(j)))
            if let r = j.rides.first { words = String(localized: "The \(r.line.label) at \(Guidance.clock(ride)) from \(r.from.stopName)") }
        }
        /// nil: none leaves, or home is no longer a walk than their maximum.
        init?(_ c: LastConnection, maxWalkMin: Int) {
            if let walk = c.walk, walk.durationS <= maxWalkMin * 60 { return nil }
            guard let last = c.last else { return nil }
            self.init(last)
        }
    }

    /// Fast enough to be on a ride. By the positions: the phone's own speed is 0 at each stop of a tram.
    static func isRiding(_ fixes: [LiveFix], now: Double) -> Bool {
        let fresh = fixes.filter { now * 1000 - $0.time < fixS * 1000 }.map { f in var f = f; f.speed = nil; return f }
        return GpsFilter.speedOf(fresh) ?? 0 > ridingMps
    }

    /// When the way home is planned for: a few streets further on since it was asked for it is time that much earlier. nil: now.
    static func start(_ w: Way?, movedM: Double, now: Double) -> Double? { w.map { $0.leave - movedM / slowMps }.flatMap { $0 > now ? $0 : nil } }

    // MARK: Asking

    /// What an answer depends on besides the place.
    struct Key: Equatable, Sendable { var evening: String, home: String, options: Kante_V1_PlanOptions, lessOutside: Bool }

    /// What is known of the last way home from a place.
    struct Answer: Sendable {
        var from: CLLocationCoordinate2D
        var key: Key
        /// When it was asked for.
        var at: Double
        /// Until it has come the one before stands, of about the same place.
        var isIn = false
        var isDown = false
        var way: Way?

        func isFor(_ p: CLLocationCoordinate2D, _ k: Key) -> Bool { key == k && LiveGeo.distM(from, p) < nearM }
        /// It is asked for again: often from the warning until half an hour after the ride has left, for delays, and where the engine was not reached.
        func isDue(now: Double) -> Bool {
            let isSoon = isDown || way.map { $0.leave - now < warnS && now - $0.ride < warnS } == true
            return now - at >= (isSoon ? soonS : againS)
        }
    }

    // MARK: What it says

    /// The line: `title` and this.
    struct Line: Equatable, Sendable {
        var text: String
        /// Half an hour or less.
        var isNear = false

        init(_ w: Way, now: Double) {
            let left = w.leave - now
            if w.ride <= now { text = String(localized: "Left at \(Guidance.clock(w.ride))"); return }
            isNear = left <= warnS
            text = left <= 0 ? String(localized: "Time to leave")
                : isNear ? String(localized: "Leave in \(SwissTime.minutes(Int((left / 60).rounded(.up))))") : String(localized: "Leave by \(Guidance.clock(w.leave))")
        }
    }

    /// The last way home from where a journey ends.
    struct Back: Equatable, Sendable {
        var leave: Double
        /// It has left by the time they arrive: said at the top of the journey, by itself.
        var isLate: Bool

        init(_ w: Way, arrives: Double) { (leave, isLate) = (w.leave, w.leave < arrives) }
        var title: String {
            isLate ? String(localized: "You arrive after the last way home from there (\(Guidance.clock(leave))).") : String(localized: "Last way home from there")
        }
        var detail: String? { isLate ? nil : String(localized: "Leave by \(Guidance.clock(leave))") }
    }

    // MARK: The warning

    /// What is known of the way home from where they are.
    enum Look: Equatable, Sendable {
        /// There is nothing to say: no Home, not evening, at home, on the way.
        case none
        /// Not known yet.
        case unknown
        case way(Way)
    }

    /// The warning half an hour before: booked ahead, so that it comes with the app closed too, and moved while the app runs. Kept on the device.
    struct Warning: Codable, Equatable, Sendable {
        private struct Told: Codable, Equatable { var leave: Double, ride: Double }
        private struct Booked: Codable, Equatable { var told: Told, at: Double, title: String, body: String }
        private var told: Told?
        private var booked: Booked?
        static let id = "santiago.home"

        private static func notice(_ title: String, _ body: String, at: Double? = nil) -> TripNotice { .init(id: id, kind: .home, title: title, body: body, at: at) }

        /// What to book or take back, and what is said now (for a phone that lets no notification come).
        mutating func look(_ look: Look, now: Double) -> (orders: [NoticeOrder], said: String?) {
            var said: String?
            if let b = booked, b.at <= now {
                (told, booked) = (b.told, nil)
                if b.told.leave > now { said = b.title }
            }
            guard case .way(let w) = look else { return (look == .none ? takeBack() : [], said) }
            let isSooner = told.map { w.leave < $0.leave - soonerS } == true
            if w.ride <= now {
                // (the one told is cancelled, and the one before has left)
                guard isSooner, told!.ride > now else { return (takeBack(), said) }
                let title = String(localized: "The last way home has already left, at \(Guidance.clock(w.ride))")
                told = Told(leave: w.leave, ride: w.ride)
                return ([.book(Self.notice(title, ""))], title)
            }
            if told != nil { told!.ride = max(told!.ride, w.ride) } // (delayed: it can still be cancelled after its old time)
            // (told already, unless it is sooner now, cancelled or from another place, or another one)
            guard w.leave > now, isSooner || told.map({ w.leave > $0.leave + warnS }) ?? true else { return (takeBack(), said) }
            let title = String(localized: "Last way home: leave by \(Guidance.clock(w.leave))"), at = w.leave - warnS
            if at > now {
                if booked?.title == title, booked?.body == w.words { return ([], said) }
                booked = Booked(told: Told(leave: w.leave, ride: w.ride), at: at, title: title, body: w.words)
                return ([.book(Self.notice(title, w.words, at: at))], said)
            }
            (told, booked) = (Told(leave: w.leave, ride: w.ride), nil)
            return ([.book(Self.notice(title, w.words))], title)
        }
        private mutating func takeBack() -> [NoticeOrder] {
            guard booked != nil else { return [] }
            booked = nil
            return [.cancel(Self.id)]
        }
    }
}
