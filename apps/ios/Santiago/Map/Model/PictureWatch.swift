import Foundation

/// Whether the pictures of the satellite map fail to come: not one is there of what is on the screen, and for a while none has come.
///
/// It goes by the single pictures, as the map's requests say too little: one from the cache is asked for from the network as well, and
/// that request only goes out when the picture runs out, an hour later; and one the map no longer wants is given up without a word.
nonisolated struct PictureWatch {
    enum Answer: Equatable { case nothing, say, lookAgain(after: Double) }

    /// A square of the map: at zoom 0 there is one, at each further one four times as many.
    struct Tile: Hashable {
        var x: Int, y: Int, z: Int

        /// - Parameter point: a place on the map, 0…1 from the west and from the north
        func holds(_ point: SIMD2<Double>) -> Bool {
            let n = Double(1 << z)
            return Int((point.x * n).rounded(.down)) == x && Int((point.y * n).rounded(.down)) == y
        }
    }

    /// So many seconds without a single one. (A slow network brings the first sooner.)
    static let patience = 6.0
    /// A picture so many zooms coarser than what is missing is still one; any coarser and only a blur is seen.
    private static let coarser = 2
    /// So many are remembered.
    private static let most = 3000

    /// Those that came, and since when the others are waited for.
    private var there: Set<Tile> = [], missing: [Tile: Double] = [:]
    /// When the last one came.
    private var cameAt = -Double.infinity
    /// When it is looked at next.
    private var due: Double?
    /// It was said: not again until the network brings one.
    private var isSaid = false
    /// None had come, but nobody saw the map: it is waited for anew once it is seen (`seen`).
    private var isPutOff = false

    /// One was asked for from the network. → whether it is to be looked at after `patience`.
    mutating func asked(_ tile: Tile, at now: Double) -> Bool {
        guard !there.contains(tile) else { return false }
        if missing.count >= Self.most { missing = [:] }
        missing[tile] = now
        return begin(now)
    }

    /// One did not come. → whether it is to be looked at after `patience`.
    mutating func failed(_ tile: Tile, at now: Double) -> Bool {
        guard !there.contains(tile), missing[tile] == nil else { return false }
        return asked(tile, at: now)
    }

    mutating func came(_ tile: Tile, at now: Double, fromNetwork: Bool) {
        if there.count >= Self.most { there = [] }
        there.insert(tile)
        missing[tile] = nil
        cameAt = now
        if fromNetwork { isSaid = false }
    }

    private mutating func begin(_ now: Double) -> Bool {
        guard due == nil, !isSaid, !isPutOff else { return false }
        due = now + Self.patience
        return true
    }

    /// - Parameters:
    ///   - isSeen: not behind another page, and the app is in front
    ///   - screen: places all over what is seen of the map
    mutating func look(at now: Double, isSeen: Bool, screen: [SIMD2<Double>]) -> Answer {
        guard let due, now >= due else { return .nothing }
        self.due = nil
        if !isSeen {
            isPutOff = true
            return .nothing
        }
        // (much later the app stood still meanwhile, and nothing could come)
        if now - due >= 2 * Self.patience {
            missing = missing.mapValues { _ in now }
            return again(after: Self.patience, now)
        }
        let open = missing.filter { t in screen.contains(where: t.key.holds) }
        guard let since = open.values.min(), let zoom = open.keys.map(\.z).max() else { return .nothing }
        if there
            .contains(where: { t in t.z >= zoom - Self.coarser && screen.contains(where: t.holds) }) { return .nothing }
        let left = max(since, cameAt) + Self.patience - now
        if left > 0 { return again(after: left, now) }
        isSaid = true
        return .say
    }

    private mutating func again(after s: Double, _ now: Double) -> Answer {
        due = now + s
        return .lookAgain(after: s)
    }

    /// The map is seen again. MapLibre need not ask anew for what is missing. → whether it is to be looked at after `patience`.
    mutating func seen(at now: Double) -> Bool {
        guard isPutOff else { return false }
        isPutOff = false
        missing = missing.mapValues { _ in now }
        return !missing.isEmpty && begin(now)
    }
}
