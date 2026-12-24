import Foundation

/// When the world takes the flat map's place. The flat map is whole by then: what comes instead of it must not be less.
nonisolated struct WorldEntry: Sendable {
    /// Seconds after which it comes with some of its pictures missing, as long as there is something everywhere, be it coarse.
    var waits = 5.0
    /// Seconds after which it comes however little there is of them.
    var most = 20.0

    /// - Parameters:
    ///   - seconds: since the land is there
    ///   - isReady: nearly all pictures of the ground and the houses are there
    ///   - isBare: somewhere there is no picture of the ground at all, or only one that is far too coarse
    ///   - isLoading: something is on its way still. (Without a network nothing more comes, and nothing is waited for.)
    func isTime(after seconds: Double, isReady: Bool, isBare: Bool, isLoading: Bool) -> Bool {
        isReady || seconds > waits && !(isBare && isLoading) || seconds > most
    }
}
