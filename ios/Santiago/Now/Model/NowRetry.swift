import Foundation

/// A question of the Now page that had no answer: when it is asked again by itself, and when that is said. The first time is no news, one answer is easily lost: the page waits on.
/// After the last pause it is asked in the page's usual rhythm.
nonisolated struct NowRetry: Equatable, Sendable {
    /// Seconds before it is asked again, after the first miss and after the second.
    static let pausesS = [2.0, 6.0]
    /// So many misses in a row are said.
    static let saidAt = 2

    private(set) var missed = 0
    private var again: Double?

    /// - Parameters:
    ///   - error: a refusal stays one, asked again or not: it is said at once
    ///   - secs: a clock that only runs forward (`clock`)
    mutating func miss(_ error: any Error, at secs: Double) {
        let passes = [nil, .down].contains((error as? KanteError)?.reason)
        missed = passes ? missed + 1 : max(missed + 1, Self.saidAt)
        again = passes && missed <= Self.pausesS.count ? secs + Self.pausesS[missed - 1] : nil
    }

    var isFailing: Bool { missed > 0 }
    /// Without a connection there is nothing to wait for.
    func isSaid(isOnline: Bool = true) -> Bool { missed >= Self.saidAt || (isFailing && !isOnline) }
    func isDue(_ secs: Double) -> Bool { again.map { $0 <= secs } ?? false }

    /// Seconds until the first of them is asked again, `most` at most. (Never none at all: whoever waits for it looks again and again.)
    static func pause(_ all: some Sequence<NowRetry>, at secs: Double, most: Double) -> Double {
        all.compactMap(\.again).min().map { min(most, max(0.2, $0 - secs)) } ?? most
    }

    private static let start = ContinuousClock.now
    static func clock() -> Double { start.duration(to: .now) / .seconds(1) }
}
