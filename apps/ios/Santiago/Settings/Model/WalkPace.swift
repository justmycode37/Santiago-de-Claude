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
    private struct Request: Encodable { var state: String?, fix: SensorFix? }
    private struct Reply: Decodable { var state: String?, stretch: PaceStretch? }
    private var state: String?

    init() {}

    private mutating func update(_ fix: SensorFix?) -> [PaceStretch] {
        let reply: Reply? = Rules.ask(.motion, ["measure": Request(state: state, fix: fix)])
        state = reply?.state
        return reply?.stretch.map { [$0] } ?? []
    }

    mutating func fix(_ f: PaceFix) -> [PaceStretch] {
        update(SensorFix(f.coordinate, time: f.time * 1000, accuracy: f.accuracy, speed: f.speed))
    }

    mutating func stop() -> [PaceStretch] {
        update(nil)
    }

    mutating func drop() {
        state = nil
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
    struct Limits: Decodable { var maxSeconds: Double, needSeconds: Double, needWalks: Int }
    private struct Sample: Encodable { var walks: [PaceData.Walk], dev: Bool }
    private struct Preset: Encodable { var stops: [Double], kmh: Double, current: Int? }
    private struct Record: Encodable { var walks: [PaceData.Walk], day: Int, stretch: PaceStretch }

    static var limits: Limits? { Rules.ask(.motion, ["limits": [String: Int]()]) }

    static func record(_ stretch: PaceStretch, day: Int, walks: [PaceData.Walk]) -> [PaceData.Walk]? {
        Rules.ask(.motion, ["record": Record(walks: walks, day: day, stretch: stretch)])
    }

    static func usualKmh(_ walks: [PaceData.Walk], dev: Bool = false) -> Double? {
        Rules.ask(.motion, ["usual": Sample(walks: walks, dev: dev)])
    }

    static func stopIndex(_ kmh: Double) -> Int {
        let preset = Preset(stops: Settings.speedPresets.map(\.kmh), kmh: kmh, current: nil)
        return Rules.ask(.motion, ["preset": preset]) ?? 0
    }

    static func stop(for kmh: Double, current: Int) -> Int {
        let preset = Preset(stops: Settings.speedPresets.map(\.kmh), kmh: kmh, current: current)
        return Rules.ask(.motion, ["preset": preset]) ?? current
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

    static var needs: String {
        guard let limits else { return "the local engine" }
        return "at least \(span(limits.needSeconds)) of walking in \(many(limits.needWalks, "stretch"))"
    }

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
        for stretch in stretches {
            guard let walks = PaceDecision.record(stretch, day: Self.day(now), walks: data.walks) else { return }
            data.walks = walks
            data.dev = false
        }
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
        guard metres > 0, kmh > 0, let limits = PaceDecision.limits else { return false }
        let seconds = metres / (kmh / 3.6), parts = (seconds / limits.maxSeconds).rounded(.up)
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
