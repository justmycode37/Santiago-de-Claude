import Foundation

/// The network while a journey is followed. In and out of tunnels it comes and goes: a short gap is not worth a line on the page, and the live
/// times are asked for as soon as it is back, but not at every flicker.
nonisolated struct NetworkWatch: Sendable {
    typealias Instant = ContinuousClock.Instant

    /// So long without a network is said (s), and so long lies at least between a request and the one for its return.
    var offlineS = 10.0, askS = 5.0
    private var goneAt: Instant?, askedAt: Instant?
    /// It is back, and nothing has been asked or heard since.
    private var isBack = false

    mutating func look(isOnline: Bool, at t: Instant) {
        if !isOnline { (goneAt, isBack) = (goneAt ?? t, false) }
        else if goneAt != nil { (goneAt, isBack) = (nil, true) }
    }
    func isOffline(at t: Instant) -> Bool {
        goneAt.map { t - $0 >= .seconds(offlineS) } ?? false
    }

    /// The live times are to be asked for because it is back.
    func isDue(at t: Instant) -> Bool {
        isBack && askedAt.map { t - $0 >= .seconds(askS) } ?? true
    }
    mutating func asked(at t: Instant) {
        (askedAt, isBack) = (t, false)
    }
    /// What was under way when it came back has brought an answer after all.
    mutating func answered() {
        isBack = false
    }
}
