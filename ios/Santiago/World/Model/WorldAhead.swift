import Foundation

/// Whether the world is made while another page is on show, so that it is there when the map is opened. Kept on the iPhone.
///
/// It costs some seconds of work at a start. Who never opens the map is not to pay for that, and a phone that ended the app over it does not try again at once.
nonisolated struct WorldAhead: Codable, Equatable, Sendable {
    /// So many starts in a row without a look at the map, and it waits for the next look.
    static let unused = 5

    /// The app's version and build that wrote it.
    var build = ""
    /// Starts since the map was last looked at.
    private(set) var starts = 0
    /// It is being made behind another page. Still set at the next start: the app went meanwhile.
    private(set) var isMaking = false
    private var hasFallen = false

    /// Asked once at each start. (An update ends the app, too: a mark of another build says nothing.)
    mutating func start(build now: String) {
        hasFallen = isMaking && build == now
        (build, isMaking) = (now, false)
        starts += 1
    }

    /// - Parameter isSparing: Low Power Mode is on, or the phone is hot
    func may(isSparing: Bool) -> Bool { !isSparing && !hasFallen && starts <= Self.unused }

    /// - Returns: whether anything is new
    mutating func making(_ now: Bool) -> Bool {
        defer { isMaking = now }
        return now != isMaking
    }

    /// Somebody looks at the map.
    /// - Returns: whether anything is new
    mutating func looked() -> Bool {
        let new = starts != 0 || isMaking
        (starts, isMaking) = (0, false)
        return new
    }
}

extension WorldAhead {
    private static let key = "santiago.world.ahead"
    static func last(in defaults: UserDefaults) -> WorldAhead { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(WorldAhead.self, from: $0) } ?? WorldAhead() }
    func keep(in defaults: UserDefaults) { if let d = try? JSONEncoder().encode(self) { defaults.set(d, forKey: Self.key) } }
}
