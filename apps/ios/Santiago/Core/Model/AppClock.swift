import Foundation

/// The app's clock (apps/web/src/now.ts): every feature asks `AppClock.now` instead of `Date()`. It is the phone's own clock, unless a
/// tester runs the app at another time (Settings › Developer mode › "Test: another time") or the phone's clock is off by more
/// than 20 s against the engine's, which it then follows.
///
/// A simulated time goes on running from the moment that was picked, for as long as the app does: the next start is at the real
/// time again. The engine is asked for that time too (`simS`), so timetable, vehicles and walks fit it.
nonisolated final class AppClock: @unchecked Sendable {
    /// Where the time comes from; tests bring their own.
    struct Source: Sendable {
        /// The phone's clock, seconds since 1970.
        var wall: @Sendable () -> Double
        /// Seconds of a clock that is never set and goes on while the phone sleeps.
        var steady: @Sendable () -> Double

        static let device = Source(wall: { Date().timeIntervalSince1970 },
                                   steady: { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 })
    }

    static let shared = AppClock()
    /// The time everything in the app goes by.
    static var now: Date { shared.now }
    /// Posted on the main queue when the clock jumps: a simulated time begins or ends, or the phone's error is found.
    static let changed = Notification.Name("santiago.clock.changed")

    /// The phone's clock is corrected from this error on, in seconds.
    static let skewMin = 20.0
    private static let skewStep = 5.0, engineSamples = 20

    private let source: Source
    private let lock = NSLock()
    private var sim: Double?
    private var skew = 0.0
    private var delays: [Double] = []
    private var least = Double.infinity
    private var given = -Double.infinity
    private var _era = 0

    init(source: Source = .device, at asked: String? = nil) {
        self.source = source
        if let asked, let date = Self.parse(asked) { sim = date.timeIntervalSince1970 - source.wall() }
    }

    // MARK: Reading

    var now: Date { Date(timeIntervalSince1970: seconds) }

    /// Seconds since 1970.
    var seconds: Double { lock.withLock { wallNow } }
    private var wallNow: Double { source.wall() + (sim ?? skew) }

    /// What to add to a moment of the phone's clock (a location fix's time stamp) to have it in the app's.
    var offset: Double { lock.withLock { sim ?? skew } }

    /// How far the phone's clock is off (s), whatever time the app runs at; 0 where it is right, or not known.
    var phoneError: Double { lock.withLock { skew } }

    var isSimulated: Bool { lock.withLock { sim != nil } }

    /// The simulated time for a request to the engine; nil at the real time, where the engine uses its own clock.
    var simS: UInt32? { lock.withLock { sim == nil ? nil : UInt32(max(0, wallNow)) } }

    /// Counts up with every jump. An answer to a request sent in another era says nothing about the clock.
    var era: Int { lock.withLock { _era } }

    /// The engine's clock, never going back; the app's while no answer has come.
    var engineNow: Double {
        lock.withLock {
            guard least.isFinite else { return wallNow }
            given = max(given, source.steady() - least)
            return given
        }
    }

    // MARK: Setting

    /// Runs the app from `date` on.
    func start(at date: Date) {
        set(date.timeIntervalSince1970 - source.wall())
    }

    /// Back to the real time.
    func stop() {
        if isSimulated { set(nil) }
    }

    private func set(_ next: Double?) {
        lock.withLock {
            sim = next
            delays = []; least = .infinity; given = -.infinity
            _era += 1
        }
        announce()
    }

    /// An answer that came at `steady` (now) said the engine's clock was `t`; `sentIn` is the era of its request.
    func note(engine t: Double, steady: Double? = nil, sentIn: Int? = nil) {
        let jumped = lock.withLock { () -> Bool in
            guard t.isFinite, t > 0, (sentIn ?? _era) == _era else { return false }
            delays.append((steady ?? source.steady()) - t)
            if delays.count > Self.engineSamples { delays.removeFirst() }
            least = delays.min() ?? .infinity
            guard sim == nil, least.isFinite else { return false }
            let s = source.steady() - least - source.wall()
            // (once corrected, not dropped at the same edge)
            let next = abs(s) > Self.skewMin - (skew != 0 ? Self.skewStep : 0) ? s : 0
            guard abs(next - skew) > Self.skewStep else { return false }
            skew = next
            return true
        }
        if jumped { announce() }
    }

    /// An answer that took longer than this says nothing about the clock: its time was right somewhere on the way (seconds).
    static let slowest = 5.0
    /// Seconds of the clock that is never set, to say when a request was sent.
    var steadyNow: Double { source.steady() }

    /// The `Date` header of the engine's answer to a request sent at `sent` (`steadyNow`), while the time is the real one.
    func note(header: String?, sent: Double? = nil, steady: Double? = nil, sentIn: Int? = nil) {
        if let sent, (steady ?? source.steady()) - sent > Self.slowest { return }
        guard !isSimulated, let header, let date = Self.httpDate.withLock({ $0.date(from: header) }) else { return }
        note(engine: date.timeIntervalSince1970, steady: steady, sentIn: sentIn)
    }

    private func announce() {
        guard self === Self.shared else { return }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    private struct Guarded<T>: @unchecked Sendable {
        let value: T
        let lock = NSLock()
        func withLock<R>(_ body: (T) -> R) -> R {
            lock.withLock { body(value) }
        }
    }

    private static let httpDate: Guarded<DateFormatter> = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .gmt
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return Guarded(value: f)
    }()

    // MARK: Reading a time that was typed

    /// "2026-11-23T08:00", "2026-11-23 08:00", "2026-11-23": Swiss wall time; with "Z" or "+01:00" the moment itself.
    static func parse(_ text: String) -> Date? {
        let s = text.trimmingCharacters(in: .whitespaces)
        guard let m = s
            .wholeMatch(
                of: #/(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{1,2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?(?:([zZ])|([+-])(\d{2}):?(\d{2}))?)?/#
            )
        else { return nil }
        func n(_ v: Substring?) -> Int {
            v.flatMap { Int($0) } ?? 0
        }
        let parts = DateComponents(
            year: n(m.1),
            month: n(m.2),
            day: n(m.3),
            hour: n(m.4),
            minute: n(m.5),
            second: n(m.6)
        )
        guard parts.hour! < 24, parts.minute! < 60, parts.second! < 60 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = m.7 == nil && m.8 == nil ? TimeZone(identifier: "Europe/Zurich")! : .gmt
        guard let date = calendar.date(from: parts), calendar.component(.month, from: date) == parts.month,
              calendar.component(.day, from: date) == parts.day else { return nil }
        let zone = Double(n(m.9) * 3600 + n(m.10) * 60) * (m.8 == "-" ? -1 : 1)
        return date.addingTimeInterval(-zone)
    }
}
