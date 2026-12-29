import Foundation

/// Whether the world is made while another page is on show, so that it is there when the map is opened. Kept on the iPhone.
///
/// It costs some seconds of work at a start. Who never opens the map is not to pay for that, and a phone that ended the app over it does not try again at once.
nonisolated struct WorldAhead: Codable, Equatable, Sendable {
    /// So many starts in a row without a look at the map, and it waits for the next look.
    static let unused = 5
    /// So many times in a row the app went over it, and this build does not try any more.
    static let most = 2

    /// The app's version and build that wrote it.
    private(set) var build = ""
    /// Starts since the map was last looked at.
    private(set) var starts = 0
    /// It is being made behind another page. Still set at the next start: the app went meanwhile.
    private(set) var isMaking = false
    /// How many times in a row that was so, with none between that came to its end.
    private(set) var falls = 0
    /// The map was looked at in the start before this one.
    private(set) var wasUsed = false
    private var hasFallen = false

    /// Once in each start that somebody sees. (An update ends the app, too: a mark of another build says nothing.)
    mutating func start(build now: String) {
        if build != now { falls = 0 }
        hasFallen = isMaking && build == now
        if hasFallen { falls += 1 }
        wasUsed = starts == 0 && !build.isEmpty
        (build, isMaking) = (now, false)
        starts += 1
    }

    /// - Parameter isSparing: Low Power Mode is on, or the phone is hot
    func may(isSparing: Bool) -> Bool {
        !isSparing && !hasFallen && falls < Self.most && starts <= Self.unused
    }

    /// - Returns: whether anything is new
    mutating func making(_ now: Bool) -> Bool {
        defer { isMaking = now }
        return now != isMaking
    }

    /// It came to its end, and the app is still there. (A start that leaves it says nothing about it, nor does what somebody then has made by opening the map.)
    /// - Returns: whether anything is new
    mutating func made() -> Bool {
        guard isMaking, !hasFallen, falls < Self.most else { return false }
        defer { falls = 0 }
        return falls != 0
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
    static func last(in defaults: UserDefaults) -> WorldAhead {
        defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(
                WorldAhead.self,
                from: $0
            ) } ?? WorldAhead()
    }
    func keep(in defaults: UserDefaults) {
        if let d = try? JSONEncoder().encode(self) { defaults.set(d, forKey: Self.key) }
    }
}
