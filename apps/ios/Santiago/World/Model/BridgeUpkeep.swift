import Foundation

/// What a square's bridges were made of, and when that is looked at again: with other land under them, or when something nobody told of before stands for some of them.
nonisolated struct BridgeUpkeep {
    /// The land's tiles it was made on, and the bridges of this square something else may stand for.
    private(set) var land: [TileKey] = [], without: Set<UInt32> = []
    /// Whether what is only seen near by is in it.
    private(set) var isWhole = false
    /// As of which land, without which, and whether for near by, it was last looked at.
    private(set) var version = -1, asked: Set<UInt32> = [], isWholeAsked = false
    private var tries = 0
    /// When this square was last looked at (`-.infinity` before its first look), used to check longest-waiting due squares first.
    private(set) var looked = -Double.infinity
    /// Whether this square is currently in arena-failure backoff (`tries > 0`).
    var isBackedOff: Bool { tries > 0 }

    /// Advances the last-checked land version without waking or re-meshing when no land change since `self.version` overlapped this square.
    mutating func catchUp(to version: Int) {
        self.version = version
    }

    /// Metres from the eye within which it is made with all there is to see near by, a little before that is seen; and beyond which it is plain again, or whoever flies over a town would leave all of that behind.
    static let whole = 2300.0, plain = 3000.0
    /// Whether it is to have all of that so far away: between the two it stays as it is, and is not made again at every step.
    func wantsAll(_ away: Double) -> Bool {
        away < (isWholeAsked ? Self.plain : Self.whole)
    }

    /// Whether something else is wanted of it than when it was last looked at.
    func isOther(_ without: Set<UInt32>, isWhole: Bool = true) -> Bool {
        without != asked || isWhole != isWholeAsked
    }

    /// Seconds until it is to be looked at; nil: all is as it was.
    func wait(_ version: Int, _ without: Set<UInt32>, isWhole: Bool = true, now: Double,
              isSettled: Bool = false) -> Double?
    {
        let isNew = isOther(without, isWhole: isWhole)
        guard version != self.version || isNew else { return nil }
        if tries == 0, isSettled || isNew { return 0 }
        // (land comes tile by tile: once a second is enough, and a little sooner where there is nothing yet)
        return max(0, looked + (tries > 0 ? min(16, Double(1 << tries)) : land.isEmpty ? 0.25 : 1) - now)
    }

    /// It was looked at, with this land under it (none: it waits for the next). - Returns: whether it has to be made
    mutating func look(_ version: Int, _ land: [TileKey], _ without: Set<UInt32>, isWhole: Bool = true,
                       now: Double) -> Bool
    {
        (self.version, asked, isWholeAsked, looked) = (version, without, isWhole, now)
        return !land.isEmpty && (land != self.land || without != self.without || isWhole != self.isWhole)
    }
    /// It is there.
    mutating func made(_ version: Int, _ land: [TileKey], _ without: Set<UInt32>, isWhole: Bool = true) {
        (self.version, asked, isWholeAsked, self.land, self.without, self.isWhole, tries) = (
            version,
            without,
            isWhole,
            land,
            without,
            isWhole,
            0
        )
    }
    /// There was no room for it: what is there stays, and it is tried again, after ever longer.
    mutating func failed(now: Double) {
        (version, looked, tries) = (-1, now, min(4, tries + 1))
    }
}
