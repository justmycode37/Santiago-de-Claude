import Foundation

/// Whether the pictures of the satellite map fail to come: asked for from the network, and for a while not one is there.
nonisolated struct PictureWatch {
    /// So many seconds without a single one. (A slow network brings the first sooner.)
    static let patience = 6.0
    /// When the first was asked for since the last one that came.
    private var since: Double?
    /// It was said: not again until the network brings one.
    private var isSaid = false

    /// → whether it is to be looked at again after `patience`.
    mutating func asked(at now: Double) -> Bool {
        guard since == nil, !isSaid else { return false }
        since = now
        return true
    }

    mutating func came(fromNetwork: Bool) {
        since = nil
        if fromNetwork { isSaid = false }
    }

    /// → whether it is to be said now.
    mutating func isDue(at now: Double) -> Bool {
        guard let since, now - since >= Self.patience else { return false }
        self.since = nil
        // (much later the app was away meanwhile, and nothing could come)
        isSaid = now - since < 3 * Self.patience
        return isSaid
    }
}
