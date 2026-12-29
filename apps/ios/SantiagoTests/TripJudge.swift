// LOGIC_TEST
import CoreLocation
import Foundation
@testable import Santiago

/// What really happened on a trip: where they were, and in what.
struct TripTruth {
    enum What: Equatable {
        case walks
        /// On the platform or at the stop of this ride, wherever along it.
        case waits(Int)
        /// In its vehicle.
        case rides(Int)
        case elsewhere
    }
    struct Part { var from: Double, to: Double, what: What }
    struct Ride {
        /// Its vehicle, when it rolls off with them, and when it stands where they are to get off (nil: they are not in it then).
        var vehicle: String, rolls: Double, stands: Double?
        /// When they are off it and walk away.
        var leaves: Double
        /// When it left the stop before theirs.
        var lastStop: Double?
    }
    var parts: [Part] = [], rides: [Int: Ride] = [:]
    /// The vehicles that left without them, and when.
    var missed: [String: Double] = [:]
    /// How fast they go (m/s), where that is known.
    var speed: (Double) -> Double? = { _ in nil }

    func at(_ t: Double) -> What? {
        parts.last { $0.from <= t && t < $0.to }?.what
    }
    /// They got off where they were not to: that it says so is right.
    func strays(_ t: Double) -> Bool {
        rides.values.contains { $0.stands == nil && t >= $0.leaves }
    }
    /// They are in it, and it goes.
    func rolling(_ t: Double) -> Int? {
        guard case .rides(let n)? = at(t), let r = rides[n], t > r.rolls, t < r.stands ?? .infinity,
              speed(t).map({ $0 > 1.5 }) ?? true else { return nil }
        return n
    }
}

/// Finds the plain faults of a trip that was gone through: what somebody on it would have been annoyed by.
struct TripJudge {
    enum Kind: String, CaseIterable, Comparable {
        case dotBack = "dot thrown back"
        case dotAway = "dot away from a good fix"
        case cameraJump = "camera jumps"
        case hurryThere = "told to hurry though there already"
        case walkThere = "told to walk though there already"
        case walkAboard = "told to walk though in the vehicle"
        case waitAboard = "told to wait though the vehicle goes with them"
        case aboardNot = "told they are aboard though they are not"
        case offAboard = "trouble said though all is well"
        case otherVehicle = "shown in another vehicle"
        case notInVehicle = "not shown in the vehicle"
        case nextEarly = "first notice early", nextLate = "first notice late", nextTwice = "first notice twice",
             nextNever = "first notice never"
        case nowEarly = "second notice early", nowLate = "second notice late", nowTwice = "second notice twice",
             nowNever = "second notice never"
        case noticeWrong = "notice though not in the vehicle"
        case endedRolling = "trip ended while rolling"
        case stillAboard = "still aboard 20 s after walking off"
        case waitsForGone = "waits for a ride that is gone"
        case titleFlips = "title back and forth within 5 s"
        case metresPoor = "metres shown though the fix is worse than 40 m"
        static func < (a: Kind, b: Kind) -> Bool {
            allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
        }
    }
    struct Fault {
        var kind: Kind, t: Double, lasts = 0.0, says: String
    }

    /// Seconds before the vehicle stands at their stop in which each notice is right.
    static let next = 30.0 ... 150.0, now = -12.0 ... 30.0
    /// So long (s) something wrong has to be there before it is a fault: a second of it nobody reads.
    static let readS = 3.0

    let truth: TripTruth
    private(set) var faults: [Fault] = []

    init(_ r: TripReplay, _ truth: TripTruth) {
        self.truth = truth
        let all = r.moments
        lasting(all, .hurryThere) { x in
            if case .waits = truth.at(x.t), let h = x.hurry { "\(x.title) · \(h)" } else { nil }
        }
        lasting(all, .walkThere, for: 15) { x in
            if case .waits = truth.at(x.t), x.action == .walk,
               !x.isEstimated { "\(x.title) · \(Int(x.metres ?? -1)) m" } else { nil }
        }
        lasting(all, .walkAboard) { x in truth.rolling(x.t) != nil && x.action == .walk ? x.title : nil }
        lasting(all, .waitAboard, for: 20) { x in truth.rolling(x.t) != nil && x.action == .wait ? x.title : nil }
        lasting(all, .aboardNot, for: 5) { x in
            guard let what = truth.at(x.t), x.action == .ride || x.action == .alight,
                  !truth.rides.values.contains(where: { x.ride == $0.vehicle && x.t >= $0.rolls - 5 })
            else { return nil }
            if case .rides = what { return nil }
            return x.title
        }
        lasting(all, .offAboard) { x in
            guard let what = truth.at(x.t), what != .elsewhere, !truth.strays(x.t),
                  x.ride.flatMap({ truth.missed[$0] }) == nil,
                  let a = x.action, [.offRoute, .missed, .noTime].contains(a) else { return nil }
            return x.title
        }
        lasting(all, .otherVehicle, for: 5) { x in
            guard let v = x.vehicle, let what = truth.at(x.t) else { return nil }
            if case .rides(let n) = what { return truth.rides[n]?.vehicle == v ? nil : v }
            return truth.rides.values.contains { $0.vehicle == v && x.t >= $0.leaves } ? nil : v
        }
        lasting(all, .notInVehicle, for: 30) { x in
            truth.rolling(x.t) != nil && x.vehicle == nil && x.accuracy <= 30 && x.fixAge < 5 ? "in none" : nil
        }
        lasting(all, .metresPoor) { x in
            guard x.action == .walk, !x.isEstimated, !x.isInStation, let m = x.metres,
                  x.accuracy > 40 || x.fixAge > 20 else { return nil }
            return "\(x.title) · \(Int(m)) m, by a fix of \(Int(x.accuracy)) m, \(Int(x.fixAge)) s old"
        }
        lasting(all, .dotAway, for: 5) { x in
            guard let off = x.off, x.fixAge < 3, x.accuracy <= 20, off > max(40, 2.5 * x.accuracy),
                  !x.isInStation else { return nil }
            return "\(Int(off)) m from a fix of \(Int(x.accuracy)) m"
        }
        for (v, gone) in truth.missed.sorted(by: { $0.value < $1.value }) {
            lasting(all, .waitsForGone, for: 5) { x in
                guard x.t > gone + 120, x.ride == v, x.action == .wait || x.action == .walk else { return nil }
                return "\(x.title) · \(x.detail)"
            }
        }
        for r in truth.rides.values.sorted(by: { $0.rolls < $1.rolls }) {
            // (who only stands there has not gone away from it)
            guard let walks = truth.parts.first(where: { $0.what == .walks && $0.from >= r.leaves - 1 })?.from
            else { continue }
            lasting(all, .stillAboard, for: 1) { x in
                guard x.t > walks + 20, x.t < r.leaves + 600 else { return nil }
                let says = x.ride == r.vehicle && (x.action == .ride || x.action == .alight),
                    isIn = x.vehicle == r.vehicle
                return says || isIn ? "\(says ? x.title : "")\(isIn ? " (dot in the vehicle)" : "")" : nil
            }
        }
        for (a, b) in zip(all, all.dropFirst())
            where b.action == .arrived && a.action != .arrived || b.isOver && !a.isOver
        {
            if truth.rolling(b.t) != nil { add(.endedRolling, b.t, b.isOver ? "(over)" : b.title) }
        }
        moves(all)
        flips(all)
        rung(r)
        faults.sort { $0.t < $1.t }
    }

    private mutating func add(_ k: Kind, _ t: Double, lasts: Double = 0, _ says: String) {
        faults.append(.init(kind: k, t: t, lasts: lasts, says: says))
    }
    /// One fault for each stretch in which `what` says something for at least `s` seconds. (A break of two seconds is none.)
    private mutating func lasting(
        _ all: [TripReplay.Moment],
        _ k: Kind,
        for s: Double = readS,
        _ what: (TripReplay.Moment) -> String?
    ) {
        var from: Double?, last = 0.0, says = ""
        for x in all {
            if let w = what(x) {
                if from == nil { (from, says) = (x.t, w) }
                last = x.t
            } else if let f = from, x.t - last > 2 {
                if last - f + 1 >= s { add(k, f, lasts: last - f + 1, says) }
                from = nil
            }
        }
        if let f = from, last - f + 1 >= s { add(k, f, lasts: last - f + 1, says) }
    }

    /// The dot goes back against the way they go, and not because the fix did; the camera leaps.
    private mutating func moves(_ all: [TripReplay.Moment]) {
        var free = -Double.infinity, freeCamera = -Double.infinity
        for k in all.indices.dropFirst() {
            let a = all[k - 1], b = all[k]
            if b.camera > 40, b.t > freeCamera { add(
                .cameraJump,
                b.t,
                "\(Int(b.camera)) m in a quarter of a second"
            ); freeCamera = b.t + 5 }
            guard let p = a.dot, let q = b.dot, let f = a.fix, let g = b.fix, b.t > free else { continue }
            // (which way they go: from ten seconds before to ten after)
            let some = all[max(0, k - 10) ... min(all.count - 1, k + 10)].compactMap(\.fix)
            guard let from = some.first, let to = some.last, case let way = LiveGeo.xy(to, from: from),
                  case let l = hypot(
                      way.x,
                      way.y
                  ),
                  l > 30 else { continue }
            func along(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
                let d = LiveGeo.xy(b, from: a)
                return (d.x * way.x + d.y * way.y) / l
            }
            let back = -along(p, q)
            if back > 12, along(f, g) > -5 { add(.dotBack, b.t, "\(Int(back)) m back within a second"); free = b.t + 5 }
        }
    }

    private mutating func flips(_ all: [TripReplay.Moment]) {
        var titles: [(t: Double, title: String)] = [], free = -Double.infinity
        for x in all where !x.isOver && titles.last?.title != x.title {
            titles.append((x.t, x.title))
            guard titles.count > 2, case let a = titles[titles.count - 3], a.title == x.title,
                  case let b = titles[titles.count - 2],
                  x.t - b.t <= 5, x.t > free else { continue }
            add(.titleFlips, b.t, lasts: x.t - b.t, "\(a.title) → \(b.title) → \(x.title)")
            free = x.t + 5
        }
    }

    private mutating func rung(_ r: TripReplay) {
        var left = r.notices.filter(\.isSeen)
        // (a notice says itself which vehicle it is for, `TripReminders.stopKey`; one that names none of theirs goes by its time)
        func isOf(_ x: TripReplay.Notice, _ r: TripTruth.Ride) -> Bool {
            x.id.contains(r.vehicle.replacing("|", with: "@") + ">")
        }
        for (n, ride) in truth.rides.sorted(by: { $0.key < $1.key }) {
            guard let stands = ride.stands else { continue }
            let mine = left.filter { x in
                isOf(x, ride) || !truth.rides.values.contains { isOf(x, $0) } && x.t > ride.rolls - 60 &&
                    x.t < max(ride.leaves, stands) + 120
            }
            left.removeAll { x in mine.contains { $0.t == x.t && $0.id == x.id } }
            func look(_ some: [TripReplay.Notice], _ right: ClosedRange<Double>, _ k: (Kind, Kind, Kind, Kind)) {
                guard let first = some.first else { add(k.3, stands, "ride \(n + 1)"); return }
                let before = stands - first.t, isShort = ride.lastStop.map { first.t >= $0 - 1 } == true
                if before > right.upperBound { add(k.0, first.t, "\(Int(before)) s before") }
                // (with a short way from the stop before, it cannot come sooner than that is left)
                else if before < right.lowerBound, !(isShort && first.t - ride.lastStop! < 15) { add(
                    k.1,
                    first.t,
                    "\(Int(before)) s before"
                ) }
                if some.count > 1 { add(
                    k.2,
                    some[1].t,
                    "\(some.count) times, \(some.map { "\(Int(stands - $0.t))" }.joined(separator: ", ")) s before"
                ) }
            }
            look(mine.filter { !$0.isNow }, Self.next, (.nextEarly, .nextLate, .nextTwice, .nextNever))
            look(mine.filter(\.isNow), Self.now, (.nowEarly, .nowLate, .nowTwice, .nowNever))
        }
        for x in r.notices.filter(\.isSeen) {
            if case .rides = truth.at(x.t) { continue }
            guard truth.at(x.t) != nil,
                  !truth.rides.values.contains(where: { abs(x.t - $0.leaves) < 15 }) else { continue }
            add(.noticeWrong, x.t, x.title)
        }
    }

    var kinds: Set<Kind> { Set(faults.map(\.kind)) }
    func told(from: Double) -> [String] {
        faults
            .map {
                "\(Int($0.t - from)) s: \($0.kind.rawValue)\($0.lasts > 0 ? ", \(Int($0.lasts)) s" : "") | \($0.says)"
            }
    }
}
