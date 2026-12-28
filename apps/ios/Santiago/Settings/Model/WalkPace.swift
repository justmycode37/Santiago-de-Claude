import CoreLocation
import Foundation
import Observation

// "Adjust to how I walk" (apps/web/src/walk-pace.ts): with it on, the app measures how fast you walk from the location fixes it gets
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
    static let readSeconds = 12.0 // one pace reading spans at least this long, so the scatter of single fixes evens out
    static let gapSeconds = 45.0 // fixes further apart than this don't belong to one stretch
    static let maxAccuracy = 25.0 // m: a less accurate fix can't measure a pace
    static let walkMin = 0.5 // m/s: slower than this is standing
    static let walkMax = 2.3 // m/s: faster than this is running or riding
    static let minSeconds = 45.0 // a stretch counts from this long…
    static let minMetres = 50.0 // …and this far,
    static let straight = 0.5 // …and when it led somewhere: start to end at least half its length
    static let maxSeconds = 180.0 // a longer walk is kept as several stretches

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
            if w.s >= PaceTracker.minSeconds, w.m >= PaceTracker.minMetres,
               PaceTracker.distance(w.a, w.b) >= PaceTracker.straight * w.m
            { done.append(PaceStretch(
                s: w.s,
                m: w.m
            )) }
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
        let v = reading.speeds.count >= 3 ? reading.speeds.reduce(0, +) / Double(reading.speeds.count) : Self.distance(
            reading.at,
            f.coordinate
        ) / dt
        from = Reading(t: f.time, at: f.coordinate, speeds: [])
        if v > Self
            .walkMax
        {
            bout = nil; riding = true; return done
        } // drops the stretch so far: a tram that crawled, then sped up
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

    mutating func drop() {
        from = nil; bout = nil; riding = false
    }

    /// Metres between two positions (haversine).
    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let r = 6_371_000.0, p = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * p, dLon = (b.longitude - a.longitude) * p
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.latitude * p) * cos(b.latitude * p) * sin(dLon / 2) *
            sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}

/// What is kept: the stretches walked (newest last), and the notice that the speed was changed.
nonisolated struct PaceData: Codable, Equatable, Sendable {
    struct Walk: Codable, Equatable, Sendable { var d: Int; var s: Double; var m: Double }
    /// `sample`: shown from the developer options, with nothing changed.
    struct Notice: Codable, Equatable, Sendable { var from: Double; var to: Double; var sample: Bool? }
    var walks: [Walk] = []
    var notice: Notice?
    /// The walks were logged in the developer options, so they count however few or short they are.
    var dev = false

    /// Without what the developer options made. (Logged walks took the place of the measured ones: with `dev` they are all of them,
    /// and enough of them would change the speed by the usual rules too.)
    var measured: PaceData { PaceData(walks: dev ? [] : walks, notice: notice?.sample == true ? nil : notice) }
}

/// Deciding which stop of the slider fits the pace.
enum PaceDecision {
    static let keep = 40 // stretches kept, newest
    static let keepDays = 60
    static let needWalks = 3 // nothing changes before this many stretches…
    static let needSeconds = 480.0 // …and this much walking
    static let margin = 0.15 // km/h past the halfway point between two stops before the speed moves on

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

    static func span(_ s: Double) -> String {
        let s = Int(s.rounded())
        return s < 60 ? "\(s) s" : "\(s / 60) min" + (s % 60 > 0 ? " \(s % 60) s" : "")
    }

    static func many(_ n: Int,
                     _ word: String) -> String
    {
        "\(n) \(word)\(n == 1 ? "" : word.hasSuffix("ch") ? "es" : "s")"
    }

    static let needs = "at least \(span(needSeconds)) of walking in \(many(needWalks, "stretch"))"

    /// "That fits Normal, the speed in use." or what the speed changes to.
    static func fit(_ kmh: Double, current: Double, same: String, change: String) -> String {
        let stops = Settings.speedPresets, cur = stopIndex(current), to = stop(for: kmh, current: cur)
        return to == cur ? "That fits \(stops[cur].label), the speed in use\(same)"
            : "\(change) the speed changes from \(stops[cur].label) to \(stops[to].label)."
    }

    /// What the developer section says about the measuring (the web's `stateText`; diagnostics stay in English).
    static func state(on: Bool, data: PaceData, current: Double) -> String {
        if !on { return "Off. Turn on “Adjust to how I walk”, or log a walk below (that turns it on)." }
        if data.walks.isEmpty { return "Nothing recorded yet." }
        let head = "\(span(data.walks.reduce(0) { $0 + $1.s })) of walking in \(many(data.walks.count, "stretch"))\(data.dev ? " (logged here)" : "")"
        guard let usual = usualKmh(data.walks, dev: data.dev) else { return "\(head). A change needs \(needs)." }
        return "\(head), usual pace \(String(format: "%.1f", usual)) km/h. " + fit(
            usual,
            current: current,
            same: ".",
            change: "At the next start"
        )
    }
}

/// The measuring, kept on the device, by the days of the phone's own clock (a simulated time is not kept). The app feeds it location fixes (`feed`) and asks it once at the start whether the walking
/// speed should change (`check`).
@Observable
final class WalkPace {
    static let key = "santiago.walkpace.v1"
    private(set) var data: PaceData
    @ObservationIgnored private var tracker = PaceTracker()
    /// The speed `check` gave, until the settings have it.
    @ObservationIgnored private var ownSpeed: Double?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, tools: Bool = TestingTools.areIn) {
        self.defaults = defaults
        let kept = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(PaceData.self, from: $0) } ?? PaceData()
        data = tools ? kept : kept.measured
    }

    /// At the start: a notice about a speed that is no longer the one in use has nothing to say.
    func dropStaleNotice(on: Bool, current: Double) {
        if let n = data.notice, n.sample != true, !on || n.to != current { closeNotice() }
    }

    private static func day(_ now: Date) -> Int {
        Int(now.timeIntervalSince1970 / 86_400)
    }

    /// A location fix, while "Adjust to how I walk" is on.
    func feed(_ location: CLLocation, now: Date = Date()) {
        guard location.horizontalAccuracy >= 0 else { return }
        let fix = PaceFix(coordinate: location.coordinate, accuracy: location.horizontalAccuracy,
                          speed: location.speed >= 0 ? location.speed : nil,
                          time: location.timestamp.timeIntervalSince1970)
        keep(tracker.fix(fix), now: now)
    }

    /// The app goes to the background: the stretch under way ends here.
    func pause(now: Date = Date()) {
        keep(tracker.stop(), now: now)
    }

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
        ownSpeed = stops[to].kmh
        save()
        return stops[to].kmh
    }

    /// The settings went from `old` to `new`, wherever that was done: switched off, or a speed set by hand, deletes what was
    /// measured (apps/web/src/walk-pace.ts). The speed the check or the testing tools set is theirs.
    func settingsChanged(from old: Settings, to new: Settings) {
        guard (old.autoSpeed && !new.autoSpeed) || old.walkKmh != new.walkKmh else { return }
        if new.walkKmh == ownSpeed, new.autoSpeed { ownSpeed = nil; return }
        forget()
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

    // MARK: Developer options

    /// Logs a walk of `metres` at a speed straight away, in the stretches a real one would have been kept as; it replaces
    /// what was recorded. False when it has no length.
    @discardableResult
    func log(metres: Double, kmh: Double, now: Date = Date()) -> Bool {
        guard metres > 0, kmh > 0 else { return false }
        let seconds = metres / (kmh / 3.6), parts = (seconds / PaceTracker.maxSeconds).rounded(.up)
        func r1(_ x: Double) -> Double {
            max(0.1, (x * 10).rounded() / 10)
        }
        tracker.drop()
        data = PaceData(
            walks: Array(
                repeating: .init(d: Self.day(now), s: r1(seconds / parts), m: r1(metres / parts)),
                count: Int(parts)
            ),
            notice: data.notice,
            dev: true
        )
        save()
        return true
    }

    /// The notice with sample text: from the speed in use to the one next to it.
    func showSample(current kmh: Double) {
        let stops = Settings.speedPresets, i = PaceDecision.stopIndex(kmh)
        data.notice = .init(from: stops[i].kmh, to: stops[i < stops.count - 1 ? i + 1 : i - 1].kmh, sample: true)
        save()
    }

    /// Deletes the walks and leaves the notice.
    func deleteWalks() {
        data.walks = []
        data.dev = false
        tracker.drop()
        save()
    }

    private func save() {
        if let d = try? JSONEncoder().encode(data) { defaults.set(d, forKey: Self.key) }
    }
}
