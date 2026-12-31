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

    /// A correction from here on is a jump of the clock; a smaller one only an answer a little early or late (s).
    static let jumpS = 5.0
    /// All its jumps together (s): who keeps moments of this clock moves them by what it has grown (`TrackingStore.followClock`).
    private(set) var jumped = 0.0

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
        let before = offset - (AppClock.shared.offset - corrected)
        offset = isNoted && corrected == AppClock.shared.offset && new < was && new > was - 1.5 ? was : new
        if abs(offset - before) > Self.jumpS { jumped += offset - before }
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

/// Both modes ask the local engine. Only a public viewport may load additional data.
nonisolated extension FeedWire {
    static func select(publicView: Bool, current: Mode) -> Selection {
        select(.init(active: true, connected: true, current: current, publicView: publicView))
            ?? Selection(cancel: current != .cached, mode: .cached)
    }

    static func polled(failures: UInt32, ok: Bool, empty: Bool) -> Delay {
        poll(.init(empty: empty, failures: failures, ok: ok))
            ?? Delay(failures: 0, waitMs: StartupPolicy.vehiclePollMs)
    }
}
