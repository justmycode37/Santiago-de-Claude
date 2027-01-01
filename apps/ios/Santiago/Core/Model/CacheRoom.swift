import Foundation

/// How much the app keeps in memory of what it can have again (the map's engine has its own limits), by how much memory the iPhone has: on a small one the app is ended when the map, the
/// engine and all that was looked at before come together. A smaller store reads or draws something again, and nothing is missing for it: what is on
/// the screen is held by who shows it. All in bytes; 0: no limit of its own.
nonisolated struct CacheRoom: Equatable, Sendable {
    /// The photos and logos of places, and those of Explore.
    var places = 40_000_000, explore = 32_000_000
    /// The map's icons and its written names. (Drawn again at once where one is missing.)
    var icons = 0, names = 0

    /// 6 GB and more.
    static let large = CacheRoom()
    static let of4 = CacheRoom(
        places: 28_000_000,
        explore: 24_000_000,
        icons: 20_000_000,
        names: 20_000_000
    )
    /// (these have two pixels a point and not three: a picture takes less than half of it)
    static let of3 = CacheRoom(
        places: 18_000_000,
        explore: 16_000_000,
        icons: 12_000_000,
        names: 12_000_000
    )

    /// - Parameter memory: what the system says there is, bytes: always a little less than what the iPhone is sold with
    static func of(memory: UInt64) -> CacheRoom {
        memory > 5_300_000_000 ? large : memory > 3_500_000_000 ? of4 : of3
    }

    static let here = of(memory: ProcessInfo.processInfo.physicalMemory)
}
