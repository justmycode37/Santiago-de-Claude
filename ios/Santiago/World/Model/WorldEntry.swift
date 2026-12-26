import Foundation

/// When the world takes the flat map's place. The flat map is whole by then: what comes instead of it must not be less. What counts is the view as it is now, wherever
/// the wait began: the flat map can be moved all the while.
nonisolated struct WorldEntry: Sendable {
    /// Seconds after which it comes with some of its pictures missing, as long as there is something everywhere, be it coarse.
    var waits = 5.0
    /// Seconds after which it comes however little there is of them, for one and the same view.
    var most = 20.0
    /// Seconds without anything on its way after which nothing more is waited for. (Between a tile that comes and the page made of it nothing is loaded, either.)
    static let quiet = 1.0
    private var began: Double?, heard = 0.0, view: (at: Double, camera: MapCamera)?

    /// Asked in each frame in which the land is there.
    /// - Parameters:
    ///   - isReady: nearly all pictures of the ground and the houses are there
    ///   - isBare: somewhere there is no picture of the ground at all, or only one that is far too coarse
    ///   - isLoading: something is on its way still. (Without a network nothing more comes, and nothing is waited for.)
    mutating func isTime(_ now: Double, _ camera: MapCamera, isReady: Bool, isBare: Bool, isLoading: Bool) -> Bool {
        let from = began ?? now
        began = from
        if view.map({ Self.isElsewhere(camera, $0.camera) }) ?? true { (view, heard) = ((now, camera), now) }
        if isLoading { heard = now }
        return isReady || now - from > waits && !(isBare && now - heard < Self.quiet) || now - (view?.at ?? now) > most
    }

    /// It has come, or is not wanted any more.
    mutating func ends() { (began, view) = (nil, nil) }

    /// Other pictures are needed: half a screen further, a level nearer or further away, or looking another way.
    private static func isElsewhere(_ a: MapCamera, _ b: MapCamera) -> Bool {
        let p = LocalFrame(a.middle), q = LocalFrame(b.middle), turn = abs((a.bearing - b.bearing).remainder(dividingBy: 360))
        return hypot(p.x - q.x, p.y - q.y) * 512 * pow(2, a.zoom) > Double(min(a.size.width, a.size.height)) / 2 || abs(a.zoom - b.zoom) > 1 || turn > 45
    }
}

/// Who may use the network first when a place is looked at in 3D for the first time. The world begins with the flat map's picture on the land (`FlatSight`), so that map's tiles come
/// first, and then the houses nearby, which grow out of it. The world's own ground is made of the same tiles once more, and as long as that picture lies on the land nobody
/// misses it: it waits for both, but for neither longer than `most`, and for the flat map only as long as the network brings its tiles. One that stalls is never whole, and then
/// the world comes with its own ground (`WorldEntry`): that must not have lost time.
nonisolated struct WorldTurns: Sendable {
    /// Seconds.
    static let most = 5.0
    /// Seconds without a new tile of the flat map after which it is not waited for any more. (At 2 Mbit/s the first eight, all at once, take a good second.)
    static let quiet = 1.5
    private enum Turn { case flat, houses, ground }
    private var turn = Turn.flat, since: Double?

    /// The map is looked at from now on: what nobody saw may have waited in vain. (Nobody pays for a map that is not seen: `WorldDoor`.)
    mutating func begin() { (turn, since) = (.flat, nil) }

    /// Asked in each frame in which 3D is wanted.
    /// - Parameters:
    ///   - hasPicture: the flat map's picture lies on the land where the camera is, all of it
    ///   - cameAt: when the network brought the last tile of the flat map
    ///   - isShown: the world is seen
    ///   - hasHouses: none of the houses nearby is still to be loaded
    /// - Returns: seconds the world's own ground still waits at most; nil: it is its turn
    mutating func groundWaits(_ now: Double, hasPicture: Bool, cameAt: Double, isShown: Bool, hasHouses: Bool) -> Double? {
        let from = since ?? now, end = from + Self.most, stalls = min(end, max(from, cameAt) + Self.quiet)
        since = from
        switch turn {
        case .flat where hasPicture: (turn, since) = (.houses, now); return groundWaits(now, hasPicture: true, cameAt: cameAt, isShown: isShown, hasHouses: hasHouses)
        // (seen without that picture, it has nothing but its own)
        case .flat where isShown || now >= stalls, .houses where hasHouses || !hasPicture || now >= end: turn = .ground; return nil
        case .flat: return stalls - now
        case .houses: return end - now
        case .ground: return nil
        }
    }
}
