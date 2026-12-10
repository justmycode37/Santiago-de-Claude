import Foundation

/// The engine's clock as this device sees it: the offset the last answer's `t` shows against the device's clock, and never going
/// back. Shared by the live vehicles and the tracking, so that a device whose clock is off (or an answer a little old) moves a
/// vehicle and counts a ride's time the same way everywhere.
nonisolated final class EngineClock: @unchecked Sendable {
    private var offset = 0.0
    private var last = 0.0

    init() {}

    /// An answer said it was `engine` (unix s) when the device's clock said `device`.
    func note(engine: Double, device: Double) { offset = engine - device }

    /// The engine's clock now (unix s) for the device's `device`; never earlier than it has been.
    func now(device: Double = Date().timeIntervalSince1970) -> Double {
        last = max(last, device + offset)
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
}
