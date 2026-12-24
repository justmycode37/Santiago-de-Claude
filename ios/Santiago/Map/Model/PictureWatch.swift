import Foundation

/// Whether the pictures of the satellite map fail to come: asked for from the network, and for a while not one is there.
nonisolated struct PictureWatch {
    enum Answer { case nothing, say, lookAgain }

    /// So many seconds without a single one. (A slow network brings the first sooner.)
    static let patience = 6.0
    /// When the first was asked for since the last one that came.
    private var since: Double?
    /// It was said: not again until the network brings one.
    private var isSaid = false
    /// None had come, but nobody saw the map: it is waited for anew once it is seen (`seen`).
    private var isPutOff = false

    /// One was asked for. → whether it is to be looked at after `patience`.
    mutating func asked(at now: Double) -> Bool {
        guard since == nil, !isSaid else { return false }
        since = now
        return true
    }

    mutating func came(fromNetwork: Bool) {
        (since, isPutOff) = (nil, false)
        if fromNetwork { isSaid = false }
    }

    /// - Parameter isSeen: not behind another page, and the app is in front
    mutating func look(at now: Double, isSeen: Bool) -> Answer {
        guard let since, now - since >= Self.patience else { return .nothing }
        if !isSeen {
            (self.since, isPutOff) = (nil, true)
            return .nothing
        }
        // (much later the app stood still meanwhile, and nothing could come)
        if now - since >= 3 * Self.patience {
            self.since = now
            return .lookAgain
        }
        (self.since, isSaid) = (nil, true)
        return .say
    }

    /// The map is seen again. MapLibre need not ask anew for what is missing. → whether it is to be looked at after `patience`.
    mutating func seen(at now: Double) -> Bool {
        guard isPutOff else { return false }
        isPutOff = false
        return asked(at: now)
    }
}
