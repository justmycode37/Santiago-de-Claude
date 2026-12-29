import Foundation

/// What one of several questions asked side by side brought. As a child of a task group it has to be a type of its own: with a tuple of a text and a `Result` the
/// optimised app loses most of the answers and mostly crashes (Swift 6.3; a debug build and its tests show nothing of it, `scripts/dev.sh starts` does).
nonisolated struct NowAnswer<Value: Sendable>: Sendable {
    let id: String
    let result: Result<Value, any Error>
}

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
        // (what the engine on this device missed may be there the next time, unless it cannot open at all)
        let e = error as? KanteError, passes = e?.reason != .refused && e?.canRetry != false
        missed = passes ? missed + 1 : max(missed + 1, Self.saidAt)
        again = passes && missed <= Self.pausesS.count ? secs + Self.pausesS[missed - 1] : nil
    }

    var isFailing: Bool { missed > 0 }
    /// Without a connection there is nothing to wait for.
    func isSaid(isOnline: Bool = true) -> Bool {
        missed >= Self.saidAt || (isFailing && !isOnline)
    }
    func isDue(_ secs: Double) -> Bool {
        again.map { $0 <= secs } ?? false
    }

    /// Seconds until the first of them is asked again, `most` at most. (Never none at all: whoever waits for it looks again and again.)
    static func pause(_ all: some Sequence<NowRetry>, at secs: Double, most: Double) -> Double {
        all.compactMap(\.again).min().map { min(most, max(0.2, $0 - secs)) } ?? most
    }

    private static let start = ContinuousClock.now
    static func clock() -> Double {
        start.duration(to: .now) / .seconds(1)
    }
}
