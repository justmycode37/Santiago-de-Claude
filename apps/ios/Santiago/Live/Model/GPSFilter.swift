import CoreLocation
import Foundation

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

/// The shared engine takes latitude first, time in milliseconds and speed in metres per second.
nonisolated struct SensorFix: Encodable {
    var ll: [Double]
    var t: Double
    var acc: Double
    var speed: Double?
    var course: Double?

    init(_ coordinate: CLLocationCoordinate2D, time: Double, accuracy: Double, speed: Double?, course: Double? = nil) {
        ll = [coordinate.latitude, coordinate.longitude]
        t = time
        acc = accuracy
        self.speed = speed?.isFinite == true ? speed : nil
        self.course = course?.isFinite == true ? course : nil
    }

    init(_ fix: LiveFix) {
        self.init(fix.coordinate, time: fix.time, accuracy: fix.accuracy, speed: fix.speed, course: fix.course)
    }
}

nonisolated struct GpsFilter: Sendable {
    private struct Request: Encodable { var state: String?, fix: SensorFix }
    private struct Estimate: Decodable { var ll: [Double], acc: Double, t: Double, taken: Bool, raw: Bool }
    private struct Reply: Decodable { var state: String, estimate: Estimate }
    private var state: String?

    init() {}

    mutating func reset() {
        state = nil
    }

    mutating func update(_ f: LiveFix) -> GpsEstimate {
        let request = Request(state: state, fix: SensorFix(f))
        let reply: Reply? = Rules.ask(.motion, ["filter": request])
        state = reply?.state
        guard let e = reply?.estimate else {
            return GpsEstimate(coordinate: f.coordinate, accuracy: f.accuracy, time: f.time, taken: false, raw: false)
        }
        let coordinate = e.raw ? f.coordinate : CLLocationCoordinate2D(latitude: e.ll[0], longitude: e.ll[1])
        return GpsEstimate(coordinate: coordinate, accuracy: e.acc, time: e.t, taken: e.taken, raw: e.raw)
    }

    static func speedOf(_ fixes: [LiveFix]) -> Double? {
        Rules.ask(.motion, ["speed": fixes.map(SensorFix.init)])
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
nonisolated struct CourseNeed: Sendable, Encodable {
    var withinMs: Double
    var maxAcc: Double
    var minM: Double
    var courseMinV: Double
}

nonisolated enum Course {
    private struct Request: Encodable { var fixes: [SensorFix], need: CourseNeed }
    private struct Reply: Decodable { var deg: Double, spread: Double, at: Double }

    static func of(_ fixes: [LiveFix], need: CourseNeed) -> LiveCourse? {
        let request = Request(fixes: fixes.map(SensorFix.init), need: need)
        let reply: Reply? = Rules.ask(.motion, ["course": request])
        return reply.map { LiveCourse(degrees: $0.deg, spread: $0.spread, at: $0.at) }
    }
}
