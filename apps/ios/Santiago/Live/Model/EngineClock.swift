import Foundation

/// The engine's clock as this device sees it: the offset the last answer's `t` shows against the app's clock (`AppClock`), and
/// never going back. Shared by the live vehicles and the tracking, so that a device whose clock is off (or an answer a little old) moves a
/// vehicle and counts a ride's time the same way everywhere.
nonisolated final class EngineClock: @unchecked Sendable {
    private var offset = 0.0, isNoted = false
    private var last = 0.0
    /// The time of the app was changed (Settings › Testing tools): it may go back then.
    private var era = AppClock.shared.era

    /// What the app's clock was corrected by when `offset` was measured.
    private var corrected = AppClock.shared.offset

    init() {}

    #if DEBUG
        /// For the scenes: a trip is looked at as if it were this much later (s).
        nonisolated(unsafe) static var ahead = 0.0
    #else
        private static let ahead = 0.0
    #endif
    /// The clock that times what is asked for: it goes on while the phone sleeps, and does not jump when the time is set.
    static var instant: ContinuousClock.Instant { .now + .seconds(ahead) }

    /// An answer said it was `engine` (unix s) when the device's clock said `device`.
    func note(engine: Double, device: Double) {
        if era != AppClock.shared.era { era = AppClock.shared.era; last = 0 }
        // (its answers tell the second that has begun: up to one behind, half of one on average. The latest of them all is the nearest; a hundredth less with each, as a device's clock goes a little wrong)
        let new = engine - device, was = offset - 0.01
        offset = isNoted && corrected == AppClock.shared.offset && new < was && new > was - 1.5 ? was : new
        isNoted = true
        corrected = AppClock.shared.offset
    }

    /// The engine's clock now (unix s) for the device's `device`; never earlier than it has been.
    func now(device: Double = AppClock.now.timeIntervalSince1970) -> Double {
        if era != AppClock.shared
            .era
        { era = AppClock.shared.era; offset = 0; isNoted = false; last = 0; corrected = AppClock.shared.offset
        }
        last = max(last, device + offset - (AppClock.shared.offset - corrected) + Self.ahead)
        return last
    }
}

nonisolated enum StreamWatch {
    /// A stream that is open but brings nothing for this long counts as broken (seconds).
    static let stallAfter = 40.0

    /// Whether the stream has gone quiet: nothing from the stream itself since it was opened (`started`) or since its last answer.
    /// Answers of the polls running meanwhile are not the stream's.
    static func stalled(lastStream: Date?, started: Date, now: Date) -> Bool {
        now.timeIntervalSince(max(lastStream ?? started, started)) > stallAfter
    }

    /// A stream tells where all are as soon as it is open. One that has not so many seconds later may be stuck, as with a weak network on the way: they are polled meanwhile, so that the map is not
    /// empty until it counts as broken. Not sooner, and not where an answer for the same area is newer than `fresh`: an engine that is slow, as it has much to do, would be asked twice by all.
    static let firstAfter = 7.0, fresh = 15.0
    static func isLate(lastStream: Date?, lastAnswer: Date?, started: Date, now: Date) -> Bool {
        (lastStream ?? .distantPast) < started && now.timeIntervalSince(started) >= firstAfter && now
            .timeIntervalSince(lastAnswer ?? .distantPast) >= fresh
    }

    private static let localS = 2.5
    /// How long until the engine is asked again (s): `usual` after an answer; after failures 2 s, then twice as long each time, up to `usual`.
    /// - Parameter isLocal: the phone answers from its own files, and a miss asks nobody anything: it is tried again soon, as the files are just being loaded
    static func pause(afterFails fails: Int, usual: Double, isLocal: Bool = false) -> Double {
        fails > 0 ? min(usual, isLocal ? localS : .infinity, pow(2, Double(min(fails, 6)))) : usual
    }
}
