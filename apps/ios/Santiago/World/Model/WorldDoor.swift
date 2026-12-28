import Foundation
import os

/// Between the world and the network: closed, it has only what is in the app and on the disk. For a map nobody looks at no data is spent that somebody pays for.
nonisolated final class WorldDoor: Sendable {
    struct Closed: Error {}
    /// What the iPhone says of its network: Low Data Mode, and mobile data.
    struct Path: Equatable, Sendable { var isConstrained = false, isExpensive = false }

    private let state = OSAllocatedUnfairLock(initialState: false), web: TileFeed.Fetch
    init(_ web: @escaping TileFeed.Fetch = TileFeed.web) {
        self.web = web
    }

    var isOpen: Bool { state.withLock { $0 } }
    /// - Returns: whether it was closed until now, and what failed can be had
    func open(_ now: Bool) -> Bool {
        state.withLock { was in defer { was = now }; return now && !was }
    }

    var fetch: TileFeed.Fetch {
        { [state, web] url in
            guard state.withLock({ $0 }) else { throw Closed() }
            return try await web(url)
        }
    }

    /// - Parameters:
    ///   - isAway: nobody looks at the map
    ///   - path: nil: not known yet
    ///   - isUsed: the map was looked at in this start or the one before
    static func isOpen(isAway: Bool, path: Path?, isUsed: Bool) -> Bool {
        guard isAway else { return true }
        guard let path, !path.isConstrained else { return false }
        return !path.isExpensive || isUsed
    }
}
