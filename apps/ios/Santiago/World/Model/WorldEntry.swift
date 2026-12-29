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
    mutating func ends() {
        (began, view) = (nil, nil)
    }

    /// Other pictures are needed: half a screen further, a level nearer or further away, or looking another way.
    private static func isElsewhere(_ a: MapCamera, _ b: MapCamera) -> Bool {
        let p = LocalFrame(a.middle), q = LocalFrame(b.middle),
            turn = abs((a.bearing - b.bearing).remainder(dividingBy: 360))
        return hypot(p.x - q.x, p.y - q.y) * 512 * pow(2, a.zoom) > Double(min(a.size.width, a.size.height)) / 2 ||
            abs(a.zoom - b.zoom) > 1 || turn > 45
    }
}
