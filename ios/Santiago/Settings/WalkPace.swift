import CoreLocation
import Foundation
import Observation

// "Adjust to how I walk" (src/walk-pace.ts): with it on, the app measures how fast you walk from the location fixes it gets
// anyway while it is open. At the next start it moves the walking speed to the stop of the slider (Slow … Fast) that fits
// your usual pace and says so in a notice. Privacy: all that is kept is each stretch's day, length and duration, on this
// device. No positions are kept and nothing is sent anywhere. Turning the setting off deletes it.

/// A location fix as the tracker reads it.
nonisolated struct PaceFix: Sendable {
    var coordinate: CLLocationCoordinate2D
    /// Horizontal accuracy, metres.
    var accuracy: Double
    /// Speed over ground, m/s; nil when the phone gives none.
    var speed: Double?
    /// Seconds.
    var time: Double
}

/// A walked stretch: how long (seconds) and how far (metres).
nonisolated struct PaceStretch: Codable, Equatable, Sendable {
    var s: Double
    var m: Double
}

/// Turns location fixes into walked stretches, each handed to `commit`.
nonisolated struct PaceTracker {
    static let readSeconds = 12.0   // one pace reading spans at least this long, so the scatter of single fixes evens out
    static let gapSeconds = 45.0    // fixes further apart than this don't belong to one stretch
    static let maxAccuracy = 25.0   // m: a less accurate fix can't measure a pace
    static let walkMin = 0.5        // m/s: slower than this is standing
    static let walkMax = 2.3        // m/s: faster than this is running or riding
    static let minSeconds = 45.0    // a stretch counts from this long…
    static let minMetres = 50.0     // …and this far,
    static let straight = 0.5       // …and when it led somewhere: start to end at least half its length
    static let maxSeconds = 180.0   // a longer walk is kept as several stretches

    private struct Reading { var t: Double; var at: CLLocationCoordinate2D; var speeds: [Double] }
    private struct Bout { var s = 0.0; var m = 0.0; var a: CLLocationCoordinate2D; var b: CLLocationCoordinate2D }
    private var from: Reading?
    private var bout: Bout?
    private var riding = false

    /// Feeds a fix; returns the stretches that ended with it.
    mutating func fix(_ f: PaceFix) -> [PaceStretch] {
        var done: [PaceStretch] = []
        func end(_ tracker: inout PaceTracker) {
            guard let w = tracker.bout else { return }
            tracker.bout = nil
            if w.s >= PaceTracker.minSeconds, w.m >= PaceTracker.minMetres, PaceTracker.distance(w.a, w.b) >= PaceTracker.straight * w.m { done.append(PaceStretch(s: w.s, m: w.m)) }
        }
        guard f.accuracy <= Self.maxAccuracy else { end(&self); from = nil; return done }
        guard var reading = from, f.time >= reading.t, f.time - reading.t <= Self.gapSeconds else {
            end(&self)
            riding = false
            from = Reading(t: f.time, at: f.coordinate, speeds: [])
            return done
        }
        if let v = f.speed, v >= 0 { reading.speeds.append(v); from = reading }
        let dt = f.time - reading.t
        guard dt >= Self.readSeconds else { return done }
        // The phone's own speed (from the satellite signal) when it gives one, else distance over time
        let v = reading.speeds.count >= 3 ? reading.speeds.reduce(0, +) / Double(reading.speeds.count) : Self.distance(reading.at, f.coordinate) / dt
        from = Reading(t: f.time, at: f.coordinate, speeds: [])
        if v > Self.walkMax { bout = nil; riding = true; return done } // drops the stretch so far: a tram that crawled, then sped up
        if v < Self.walkMin { end(&self); riding = false; return done }
        if riding { return done } // a vehicle slowing down or crawling
        if bout == nil { bout = Bout(a: reading.at, b: f.coordinate) }
        bout!.s += dt
        bout!.m += v * dt
        bout!.b = f.coordinate
        if bout!.s >= Self.maxSeconds { end(&self) }
        return done
    }

    /// The fixes end here (the app goes to the background).
    mutating func stop() -> [PaceStretch] {
        var done: [PaceStretch] = []
        if let w = bout, w.s >= Self.minSeconds, w.m >= Self.minMetres, Self.distance(w.a, w.b) >= Self.straight * w.m {
            done.append(PaceStretch(s: w.s, m: w.m))
        }
        from = nil; bout = nil; riding = false
        return done
    }

    mutating func drop() { from = nil; bout = nil; riding = false }

    /// Metres between two positions (haversine).
    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let r = 6_371_000.0, p = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * p, dLon = (b.longitude - a.longitude) * p
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.latitude * p) * cos(b.latitude * p) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}

/// What is kept: the stretches walked (newest last), and the notice that the speed was changed.
nonisolated struct PaceData: Codable, Equatable, Sendable {
    struct Walk: Codable, Equatable, Sendable { var d: Int; var s: Double; var m: Double }
    struct Notice: Codable, Equatable, Sendable { var from: Double; var to: Double }
    var walks: [Walk] = []
    var notice: Notice?
    /// The walks were logged in the developer options, so they count however few or short they are.
    var dev = false
}

/// Deciding which stop of the slider fits the pace.
enum PaceDecision {
    static let keep = 40          // stretches kept, newest
    static let keepDays = 60
    static let needWalks = 3      // nothing changes before this many stretches…
    static let needSeconds = 480.0 // …and this much walking
    static let margin = 0.15      // km/h past the halfway point between two stops before the speed moves on

    /// Your usual pace in km/h: the middle one of the stretches, each counted by how long it was; nil = too little walking.
    static func usualKmh(_ walks: [PaceData.Walk], dev: Bool = false) -> Double? {
        let total = walks.reduce(0) { $0 + $1.s }
        guard total > 0, dev || (walks.count >= needWalks && total >= needSeconds) else { return nil }
        var seen = 0.0
        for w in walks.map({ (kmh: $0.m / $0.s * 3.6, s: $0.s) }).sorted(by: { $0.kmh < $1.kmh }) {
            seen += w.s
            if seen >= total / 2 { return w.kmh }
        }
        return nil
    }

    static func stopIndex(_ kmh: Double) -> Int {
        let stops = Settings.speedPresets
        return stops.indices.min { abs(stops[$0].kmh - kmh) < abs(stops[$1].kmh - kmh) } ?? 0
    }

    /// The stop a usual pace belongs to, seen from the stop in use. It only moves on when the pace is clearly past the halfway
    /// point to the next stop, so a pace near a boundary doesn't flip the setting back and forth.
    static func stop(for kmh: Double, current: Int) -> Int {
        let s = Settings.speedPresets.map(\.kmh)
        var i = current
        while i < s.count - 1, kmh > (s[i] + s[i + 1]) / 2 + margin { i += 1 }
        while i > 0, kmh < (s[i] + s[i - 1]) / 2 - margin { i -= 1 }
        return i
    }

    private static func span(_ s: Double) -> String {
        let s = Int(s.rounded())
        return s < 60 ? "\(s) s" : "\(s / 60) min" + (s % 60 > 0 ? " \(s % 60) s" : "")
    }

    /// What the developer section says about the measuring (the web's `stateText`).
    static func state(on: Bool, seconds: Double, stretches: Int, usual: Double?, current: Double) -> String {
        if !on { return "Off. Turn on “Adjust to how I walk”, or log a walk below (that turns it on)." }
        if stretches == 0 { return "Nothing recorded yet." }
        let head = "\(span(seconds)) of walking in \(stretches) stretch\(stretches == 1 ? "" : "es")"
        guard let usual else { return "\(head). A change needs at least \(span(PaceDecision.needSeconds)) of walking in \(PaceDecision.needWalks) stretches." }
        let cur = PaceDecision.stopIndex(current), to = PaceDecision.stop(for: usual, current: cur)
        let stops = Settings.speedPresets
        return "\(head), usual pace \(String(format: "%.1f", usual)) km/h. "
            + (to == cur ? "That fits \(stops[cur].label), the speed in use."
               : "At the next start the speed changes from \(stops[cur].label) to \(stops[to].label).")
    }
}

/// The measuring, kept on the device. The app feeds it location fixes (`feed`) and asks it once at the start whether the walking
/// speed should change (`check`).
@Observable
final class WalkPace {
    static let key = "santiago.walkpace.v1"
    private(set) var data: PaceData
    @ObservationIgnored private var tracker = PaceTracker()
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        data = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(PaceData.self, from: $0) } ?? PaceData()
    }

    private static func day(_ now: Date) -> Int { Int(now.timeIntervalSince1970 / 86_400) }

    /// A location fix, while "Adjust to how I walk" is on.
    func feed(_ location: CLLocation, now: Date = Date()) {
        guard location.horizontalAccuracy >= 0 else { return }
        let fix = PaceFix(coordinate: location.coordinate, accuracy: location.horizontalAccuracy,
                          speed: location.speed >= 0 ? location.speed : nil, time: location.timestamp.timeIntervalSince1970)
        keep(tracker.fix(fix), now: now)
    }

    /// The app goes to the background: the stretch under way ends here.
    func pause(now: Date = Date()) { keep(tracker.stop(), now: now) }

    private func keep(_ stretches: [PaceStretch], now: Date) {
        guard !stretches.isEmpty else { return }
        data.dev = false // a real stretch: the usual rules apply again
        for w in stretches { data.walks.append(.init(d: Self.day(now), s: w.s.rounded(), m: w.m.rounded())) }
        data.walks = Array(data.walks.filter { $0.d > Self.day(now) - PaceDecision.keepDays }.suffix(PaceDecision.keep))
        save()
    }

    /// The check made at every start: does the usual pace fit another stop than the one in use? Returns the new speed (km/h)
    /// when it does; the notice says so until it is closed.
    func check(current kmh: Double) -> Double? {
        guard let usual = PaceDecision.usualKmh(data.walks, dev: data.dev) else { return nil }
        let stops = Settings.speedPresets
        let cur = PaceDecision.stopIndex(kmh), to = PaceDecision.stop(for: usual, current: cur)
        guard to != cur else { return nil }
        data.notice = .init(from: stops[cur].kmh, to: stops[to].kmh)
        save()
        return stops[to].kmh
    }

    /// Switched off, or the speed was set by hand: delete what was measured.
    func forget() {
        data = PaceData()
        tracker.drop()
        defaults.removeObject(forKey: Self.key)
    }

    func closeNotice() {
        guard data.notice != nil else { return }
        data.notice = nil
        save()
    }

    /// What Settings says about the measuring.
    var summary: (seconds: Double, stretches: Int, usualKmh: Double?) {
        (data.walks.reduce(0) { $0 + $1.s }, data.walks.count, PaceDecision.usualKmh(data.walks, dev: data.dev))
    }

    /// Developer options: logs a walk of `minutes` at a speed straight away, replacing what was recorded.
    func logDevWalk(kmh: Double, minutes: Double = 10, now: Date = Date()) {
        let seconds = minutes * 60
        data = PaceData(walks: [.init(d: Self.day(now), s: seconds, m: (kmh / 3.6 * seconds).rounded())], notice: nil, dev: true)
        save()
    }

    private func save() {
        if let d = try? JSONEncoder().encode(data) { defaults.set(d, forKey: Self.key) }
    }
}
