import Foundation

/// The engine's clock without its jumps: with each answer that is another one by up to two seconds (its time comes in whole ones, and some answers are longer on their way), and at 40 m/s that is 80 m. A fix, and what is
/// drawn, go by this one: it goes over into what the answers say within a minute, and never back.
nonisolated struct OwnClock: Sendable {
    private var ahead: Double?, at = 0.0, last = -Double.infinity
    /// Seconds in which it goes over, and from how many on it is another time altogether.
    private static let over = 40.0, other = 12.0

    init() {}

    /// - Parameters:
    ///   - engine: the engine's clock as the last answer has it
    ///   - device: the device's
    mutating func now(_ engine: Double, device: Double) -> Double {
        let to = engine - device
        if let was = ahead, abs(to - was) < Self.other {
            ahead = was + (to - was) * min(1, max(0, device - at) / Self.over)
        } else { (ahead, last) = (to, -.infinity) }
        at = device
        last = max(last, device + ahead!)
        return last
    }
}
