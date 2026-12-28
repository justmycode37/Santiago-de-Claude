import CoreLocation
import Foundation

// Your position from the GPS fixes, steadier where they are coarse (apps/web/src/gps-filter.ts, docs/journeys.md "Your position on
// coarse GPS"). A fix as precise as `goodM` or better is taken as it is. A coarser one (a street canyon, inside a train, a
// fix from the mobile network) is blended with where you were: the coarser it is next to how sure that still is, the less
// it moves you. A coarse fix far further off than both accuracies allow is left out unless more fixes agree with it. After
// a gap without fixes you are where the next one says.

/// One GPS fix as the tracking reads it.
nonisolated struct LiveFix: Sendable, Equatable {
    var coordinate: CLLocationCoordinate2D
    /// How accurate it is (m).
    var accuracy: Double
    /// When it was taken (ms).
    var time: Double
    /// The speed the phone gives with it (m/s), if any.
    var speed: Double?
    /// The course the phone gives with it (degrees clockwise from true north), if any.
    var course: Double?
    /// How accurate that speed is (m/s), if known.
    var speedAccuracy: Double?

    init(
        coordinate: CLLocationCoordinate2D,
        accuracy: Double,
        time: Double,
        speed: Double? = nil,
        course: Double? = nil,
        speedAccuracy: Double? = nil
    ) {
        self.speedAccuracy = speedAccuracy
        self.coordinate = coordinate
        self.accuracy = accuracy
        self.time = time
        self.speed = speed
        self.course = course
    }

    init?(_ l: CLLocation) {
        guard l.horizontalAccuracy >= 0 else { return nil }
        let time = l.timestamp.timeIntervalSince1970 + AppClock.shared.offset // (in the app's time)
        self.init(coordinate: l.coordinate, accuracy: l.horizontalAccuracy, time: time * 1000,
                  speed: l.speed >= 0 ? l.speed : nil, course: l.course >= 0 && l.courseAccuracy >= 0 ? l.course : nil,
                  speedAccuracy: l.speed >= 0 && l.speedAccuracy > 0 ? l.speedAccuracy : nil)
    }

    static func == (a: LiveFix, b: LiveFix) -> Bool {
        a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
            && a.accuracy == b.accuracy && a.time == b.time
    }
}

/// What the filter makes of a fix: where you are, how sure (m), as of when; `taken`: the fix counted (false: left out);
/// `raw`: it is the fix as it came.
nonisolated struct GpsEstimate: Sendable {
    var coordinate: CLLocationCoordinate2D
    var accuracy: Double
    var time: Double
    var taken: Bool
    var raw: Bool
}

nonisolated enum GpsFilterTuning {
    /// As precise as this (m), a fix is taken as it is.
    static let goodM = 20.0
    /// How sure a blended position is: at least this share of the fix's accuracy (where it decides), and this many m.
    static let floor = 0.6
    static let minM = 8.0
    /// How far you can have gone each second without it showing in your speed (m/s): walking off, turning a corner.
    static let wander = 3.0
    /// …and how much of your speed counts towards that.
    static let speedK = 2.0
    /// A coarse fix further off than this many times the two accuracies together, plus `outM`, is left out…
    static let gate = 3.0
    static let outM = 30.0
    /// …unless others agree with it: one taken `agreeMs` later, both as precise as `agreeAcc` (m), or two more of any.
    static let agreeMs = 2000.0
    static let agreeAcc = 150.0
    /// After this long without a fix (ms), the next one is where you are.
    static let gapMs = 30000.0
    /// How long back (ms) the fixes are looked at for how fast you go.
    static let speedMs = 12000.0
}

/// The filter, one per position source.
nonisolated struct GpsFilter: Sendable {
    private var p: CLLocationCoordinate2D?
    private var s = 0.0 // how sure the position is (m)
    private var t = 0.0
    private var speed = 0.0 // m/s, as last known
    private var out: [LiveFix] = [] // coarse fixes left out, oldest first, that agree with each other
    private var recent: [LiveFix] = [] // the fixes of the last speedMs taken
    private var anchor: (acc: Double, t: Double)? // the last precise fix taken

    init() {}

    /// Forget everything.
    mutating func reset() {
        p = nil; out = []; speed = 0; recent = []; anchor = nil
    }

    mutating func update(_ f: LiveFix) -> GpsEstimate {
        typealias F = GpsFilterTuning
        let acc = max(1, f.accuracy)
        let dt = (f.time - t) / 1000
        // (afresh: nothing of before holds, how fast you went neither)
        guard let here = p, dt <= F.gapMs / 1000, dt >= 0 else {
            speed = 0
            recent = []
            return take(f, acc)
        }
        if acc <= F.goodM { return take(f, acc) }
        // how sure where you were still is: less with the time since, more so at speed
        let sp = hypot(s, (F.wander + F.speedK * speed) * dt)
        let off = LiveGeo.distM(here, f.coordinate)
        if off > F.gate * hypot(sp, acc) + F.outM {
            let near = { (a: LiveFix) in LiveGeo.distM(a.coordinate, f.coordinate) <= a.accuracy + acc + F.outM }
            out = out.filter { $0.time < f.time && near($0) } + [f]
            let first = out[0]
            let agreed = out
                .count >= 3 ||
                (out.count >= 2 && f.time - first.time >= F.agreeMs && first.accuracy <= F.agreeAcc && acc <= F
                    .agreeAcc)
            if agreed { return take(f, acc) }
            return GpsEstimate(coordinate: here, accuracy: s, time: t, taken: false, raw: false)
        }
        out = []
        // blended: as far towards the fix as how sure each is. Never surer than `floor` of its accuracy, unless a precise
        // fix not long ago made it so (as sure as that one, less what you can have gone since)
        let w = (sp * sp) / (sp * sp + acc * acc)
        let (de, dn) = LiveGeo.xy(f.coordinate, from: here)
        let ll = LiveGeo.offset(here, east: w * de, north: w * dn)
        let anchored = anchor.map { $0.acc + (F.wander + F.speedK * speed) * (f.time - $0.t) / 1000 } ?? .infinity
        let sure = max(w.squareRoot() * acc, min(F.floor * acc, anchored), F.minM)
        p = ll
        s = sure
        t = f.time
        noteSpeed(f)
        return GpsEstimate(coordinate: ll, accuracy: sure, time: f.time, taken: true, raw: false)
    }

    // Where you are is where the fix says
    private mutating func take(_ f: LiveFix, _ acc: Double) -> GpsEstimate {
        p = f.coordinate
        s = acc
        t = f.time
        out = []
        anchor = acc <= GpsFilterTuning.goodM ? (acc, f.time) : nil
        noteSpeed(f)
        return GpsEstimate(coordinate: f.coordinate, accuracy: acc, time: f.time, taken: true, raw: true)
    }

    // How fast you go over the fixes taken in the last speedMs, eased so that one fix does not swing it
    private mutating func noteSpeed(_ f: LiveFix) {
        recent = recent.filter { $0.time > f.time - GpsFilterTuning.speedMs && $0.time < f.time } + [f]
        guard let v = Self.speedOf(recent) else { return }
        speed += (min(v, 70) - speed) * 0.5
    }

    /// How fast you go (m/s), from fixes (oldest first, the newest last): the phone's own speed with the newest where it
    /// gives one, else the straight line that fits the fixes best (its slope, less what their scatter alone could make of
    /// it: standing is no speed), with fewer than 4 fixes over 3 s the way from the one before the newest (less both
    /// accuracies); nil: too few fixes to tell.
    static func speedOf(_ r: [LiveFix]) -> Double? {
        guard let f = r.last else { return nil }
        let n = r.count
        if let v = f.speed, v.isFinite, v >= 0 { return v }
        let tSpan = (f.time - r[0].time) / 1000
        if n >= 4, tSpan >= 3 {
            let t0 = r[0].time, origin = r[0].coordinate
            let ts = r.map { ($0.time - t0) / 1000 }, xy = r.map { LiveGeo.xy($0.coordinate, from: origin) }
            let mt = ts.reduce(0, +) / Double(n), stt = ts.reduce(0) { $0 + pow($1 - mt, 2) }
            func slope(_ pick: ((x: Double, y: Double)) -> Double) -> Double {
                let m = xy.reduce(0) { $0 + pick($1) } / Double(n)
                return ts.indices.reduce(0) { $0 + (ts[$1] - mt) * (pick(xy[$1]) - m) } / stt
            }
            let acc = r.reduce(0) { $0 + $1.accuracy } / Double(n)
            return max(0, hypot(slope { $0.x }, slope { $0.y }) - 0.8 * acc / stt.squareRoot())
        }
        if n >= 2, tSpan >= 1 {
            let a = r[n - 2]
            return max(0, LiveGeo.distM(a.coordinate, f.coordinate) - a.accuracy - f.accuracy) /
                ((f.time - a.time) / 1000)
        }
        return nil
    }
}

// MARK: Which way you go (apps/web/src/compass.ts courseOf)

/// The direction you go, as the GPS fixes say it: degrees, half the angle it may be off, when (ms: the fix it is of).
nonisolated struct LiveCourse: Sendable, Equatable {
    var degrees: Double
    var spread: Double
    var at: Double
}

/// What a caller asks of a direction from the fixes: measured between fixes at most `withinMs` apart, both as accurate as
/// `maxAcc` (m), and at least `minM` apart (and further than both may be off); the phone's own course counts from
/// `courseMinV` (m/s).
nonisolated struct CourseNeed: Sendable {
    var withinMs: Double
    var maxAcc: Double
    var minM: Double
    var courseMinV: Double
}

nonisolated enum Course {
    /// The direction you go at the newest of `fixes` (oldest first), as the fixes say it: the course the phone reports with
    /// it at `courseMinV` or faster, else the line to it from the newest fix before it that is clearly further away than
    /// both may be off. nil: not moved far enough within `withinMs`, or the fixes too rough.
    static func of(_ fixes: [LiveFix], need: CourseNeed) -> LiveCourse? {
        guard let z = fixes.last else { return nil }
        if let c = z.course, c.isFinite, c >= 0, let v = z.speed, v.isFinite, v >= need.courseMinV {
            return LiveCourse(degrees: LiveGeo.norm(c), spread: 25, at: z.time)
        }
        guard z.accuracy <= need.maxAcc else { return nil }
        for k in stride(from: fixes.count - 2, through: 0, by: -1) {
            let a = fixes[k]
            if z.time - a.time > need.withinMs { break }
            if !(a.accuracy <= need.maxAcc) || a.time >= z
                .time { continue } // (a rough fix is no place to measure from)
            let d = LiveGeo.distM(a.coordinate, z.coordinate), noise = a.accuracy + z.accuracy
            if d < max(need.minM, noise) { continue } // not yet clearly further than the fixes may be off
            return LiveCourse(degrees: LiveGeo.bearing(a.coordinate, z.coordinate),
                              spread: min(45, max(12, atan2(noise, d) / LiveGeo.rad)), at: z.time)
        }
        return nil
    }
}
