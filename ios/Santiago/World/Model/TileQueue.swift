import Foundation

/// One tile of one of the world's sources.
nonisolated struct TileKey: Hashable, Sendable {
    var level: Int32, x: Int32, y: Int32
    init(_ level: Int, _ x: Int, _ y: Int) { (self.level, self.x, self.y) = (Int32(level), Int32(x), Int32(y)) }
}

/// What to load next, of all sources together: the logic of `TileFeed`, without a clock, a network or a disk.
nonisolated struct TileQueue: Sendable {
    struct Job: Hashable, Sendable { var source: Int, key: TileKey }
    struct Wish: Sendable {
        var key: TileKey
        /// Small ones first, across all sources: how far away it is, in the measure of `rank(…)`.
        var rank: Float
    }
    enum Outcome: Sendable { case tile, empty, failed }

    /// How many are loaded at a time.
    var most = 10
    private var wishes: [Job: Float] = [:]
    private(set) var running: Set<Job> = []
    private var failed: [Job: (tries: Int, until: Double)] = [:]

    /// What a source wants from now on, in place of what it wanted: only tiles it does not have.
    mutating func want(_ source: Int, _ list: [Wish]) {
        wishes = wishes.filter { $0.key.source != source }
        for w in list { wishes[Job(source: source, key: w.key)] = w.rank }
    }

    /// The jobs to start now.
    mutating func start(now: Double) -> [Job] {
        guard running.count < most else { return [] }
        let next = wishes.filter { !running.contains($0.key) && (failed[$0.key]?.until ?? 0) <= now }
            .sorted { ($0.value, $0.key.source, $0.key.key.x, $0.key.key.y) < ($1.value, $1.key.source, $1.key.key.x, $1.key.key.y) }
            .prefix(most - running.count).map(\.key)
        running.formUnion(next)
        return next
    }

    /// Those that are loaded and that nobody wants any more.
    var unwanted: [Job] { running.filter { wishes[$0] == nil } }

    /// - Returns: whether it is still wanted
    mutating func finish(_ job: Job, _ outcome: Outcome, now: Double) -> Bool {
        running.remove(job)
        switch outcome {
        case .tile, .empty:
            failed[job] = nil
            return wishes.removeValue(forKey: job) != nil
        case .failed:
            let tries = (failed[job]?.tries ?? 0) + 1
            // 2, 4, 8, 16, 30 seconds and no longer: somebody is looking at the gap
            failed[job] = (tries, now + min(30, pow(2, Double(tries))))
            return false
        }
    }

    mutating func cancelled(_ job: Job) { running.remove(job) }

    /// When something that failed is to be asked for again.
    var nextTry: Double? { failed.filter { wishes[$0.key] != nil && !running.contains($0.key) }.map(\.value.until).min() }

    /// The network is back: what failed is asked for at once.
    mutating func again() { failed = [:] }

    /// How soon a tile is needed: nearness, a little less for the edges of the screen, more in the direction the camera goes.
    /// - Parameters:
    ///   - away: metres from the eye
    ///   - side: 0 in the middle of the screen … 1 at its edge or beyond
    ///   - ahead: -1 … 1, how much the camera moves towards it
    static func rank(away: Double, side: Double = 0, ahead: Double = 0) -> Float { Float(away * (1 + 0.5 * min(1, side)) * (1 - 0.3 * ahead)) }
}
