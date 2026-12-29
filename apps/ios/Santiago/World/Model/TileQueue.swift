import Foundation

/// One tile of one of the world's sources.
nonisolated struct TileKey: Hashable, Sendable {
    var level: Int32, x: Int32, y: Int32
    init(_ level: Int, _ x: Int, _ y: Int) {
        (self.level, self.x, self.y) = (Int32(level), Int32(x), Int32(y))
    }
    init(level: Int32, x: Int32, y: Int32) {
        (self.level, self.x, self.y) = (level, x, y)
    }
}

/// What to load next, of all sources together: the logic of `TileFeed`, without a clock, a network or a disk.
nonisolated struct TileQueue: Sendable {
    struct Job: Hashable, Sendable { var source: Int, key: TileKey }
    struct Wish: Equatable, Sendable {
        var key: TileKey
        /// Small ones first, across all sources: how far away it is, in the measure of `rank(…)`.
        var rank: Float
    }
    /// `busy`: the service asks for so many seconds without a question. `unavailable`: bare 503 without Retry-After.
    enum Outcome: Sendable { case tile, empty, failed, unavailable, busy(Double) }

    /// How many are loaded at a time.
    var most = 10
    /// Sources whose tiles take long to decode, and how many of theirs are loaded at a time: the others always have places left. (Fifty houses' tiles would otherwise
    /// hold all of them for seconds, and what the land and its picture still lack, nearer or not, would wait behind them.)
    var slow: Set<Int> = [], mostSlow = 5
    /// Optional network host per source; a 429/503 pause on one source pauses every source sharing the same host.
    var host: [Int: String] = [:]
    /// Sources that paint the ground itself (`TileSource.isGround`), plus the rank cutoff for urgent bare-ground pipe priority (roots, coarse covers, and near bare pages).
    static let urgentGroundRank: Float = 150
    /// Ranks at or above this threshold mark speculative off-screen prefetch (e.g. `BuildingChoice.round`)
    /// that must wait until no visible tile (`rank < offscreenRank`) is running or runnable.
    static let offscreenRank: Float = 1_000_000
    /// From here on up to `offscreenRank`: what is needed for the picture and is not seen in it itself (`LandAround`). It comes after everything that is seen.
    static let lateRank: Float = 900_000
    var urgentGroundSources: Set<Int> = []
    private var wishes: [Job: Float] = [:]
    /// Subset of `wishes` belonging to `urgentGroundSources` with `rank < urgentGroundRank` so `TileFeed.pump()` checks ground urgency in O(1) without scanning all wishes.
    private var urgentGroundWishes: [Job: Float] = [:]
    private(set) var running: Set<Job> = []
    private var failed: [Job: (tries: Int, until: Double)] = [:]
    /// Until when a source is asked nothing.
    private var pauses: [Int: Double] = [:]
    /// Consecutive bare 503s per host; pauses the host starting at 2 s once three occur in a row (at most once per pause).
    private var hostUnavailable: [String: Int] = [:]
    private var hostPauseBegan: [String: Double] = [:]
    private var startedAt: [Job: Double] = [:]

    private func hostKey(for source: Int) -> String {
        if let h = host[source], !h.isEmpty { return h }
        return "#\(source)"
    }

    private mutating func pauseHost(of source: Int, until: Double) {
        if let h = host[source], !h.isEmpty {
            for (src, srcHost) in host where srcHost == h { pauses[src] = max(pauses[src] ?? 0, until) }
        } else {
            pauses[source] = max(pauses[source] ?? 0, until)
        }
    }

    /// What a source wants from now on, in place of what it wanted: only tiles it does not have.
    mutating func want(_ source: Int, _ list: [Wish]) {
        wishes = wishes.filter { $0.key.source != source }
        for w in list { wishes[Job(source: source, key: w.key)] = w.rank }
        if urgentGroundSources.contains(source) {
            urgentGroundWishes = urgentGroundWishes.filter { $0.key.source != source }
            for w in list
                where w.rank < Self.urgentGroundRank { urgentGroundWishes[Job(source: source, key: w.key)] = w.rank }
        }
    }

    /// Nothing is wanted any more, by nobody.
    mutating func rest() {
        wishes = [:]; urgentGroundWishes = [:]
    }

    /// Current priority rank of a wanted job, if still queued.
    func rank(of job: Job) -> Float? {
        wishes[job]
    }

    /// True when at least one queued (not yet running) wish satisfies `keep`.
    func hasWaiting(matching keep: (Job, Float) -> Bool) -> Bool {
        for (job, rank) in wishes where !running.contains(job) {
            if keep(job, rank) { return true }
        }
        return false
    }

    /// Smallest priority rank among queued (not yet running) wishes satisfying `keep`, or nil if none.
    func minWaitingRank(matching keep: (Job, Float) -> Bool) -> Float? {
        var best: Float?
        for (job, rank) in wishes where !running.contains(job) {
            guard keep(job, rank) else { continue }
            if best.map({ rank < $0 }) ?? true { best = rank }
        }
        return best
    }

    /// Number of queued urgent ground jobs matching `keep` (O(1) scan over `urgentGroundWishes`).
    func runnableUrgentGroundCount(now: Double, matching keep: (Job) -> Bool) -> Int {
        guard !urgentGroundWishes.isEmpty else { return 0 }
        var n = 0
        for job in urgentGroundWishes.keys
            where !running
            .contains(job) && (failed[job]?.until ?? 0) <= now && (pauses[job.source] ?? 0) <= now && keep(job)
        {
            n += 1
        }
        return n
    }

    /// The jobs to start now (used by unit tests and single-lane callers).
    mutating func start(now: Double) -> [Job] {
        let room = max(0, most - running.count)
        let slowRoom = max(0, mostSlow - running.count { slow.contains($0.source) })
        return start(now: now, upTo: room, maxSlow: slowRoom) { _ in true }
    }

    /// True when at least one visible tile (`rank < offscreenRank`) is currently running or runnable.
    func hasVisibleWork(now: Double, ignorePause: Bool = false, matching keep: (Job) -> Bool = { _ in true }) -> Bool {
        for job in running where wishes[job].map({ $0 < Self.offscreenRank }) ?? false { return true }
        for (job, rank) in wishes where rank < Self.offscreenRank {
            if !running.contains(job), (failed[job]?.until ?? 0) <= now,
               (pauses[job.source] ?? 0) <= now || (ignorePause && keep(job))
            {
                return true
            }
        }
        return false
    }

    /// Starts up to `room` queued jobs matching `keep`, capping `slow` sources at `slowRoom` (and optionally fast sources at `fastRoom`)
    /// so fast sources (land, ground) and reserved slow sources (near buildings) never starve each other during cap transitions.
    /// Speculative off-screen jobs (`rank >= offscreenRank`) wait until all visible work (`rank < offscreenRank`) is done or backing off.
    /// Optional `maxRankBySource` holds queued jobs of a source with `rank >= cap` without reading `queue` re-entrantly inside `keep`.
    mutating func start(
        now: Double,
        upTo room: Int,
        maxFast fastRoom: Int? = nil,
        maxSlow slowRoom: Int,
        minSlow: Int = 0,
        ignorePause: Bool = false,
        maxRankBySource: [Int: Float] = [:],
        matching keep: (Job) -> Bool
    ) -> [Job] {
        pauses = pauses.filter { $0.value > now }
        guard room > 0 else { return [] }
        let allowOffscreen = !hasVisibleWork(now: now, ignorePause: ignorePause, matching: keep)
        func isBefore(_ a: (job: Job, rank: Float), _ b: (job: Job, rank: Float)) -> Bool {
            (
                a.rank,
                a.job.key.level,
                a.job.key.x,
                a.job.key.y,
                a.job.source
            ) < (b.rank, b.job.key.level, b.job.key.x, b.job.key.y, b.job.source)
        }
        // (a few of a thousand, after every tile that comes: they are picked, not all of them sorted)
        func pick(_ limit: Int, isSlow: Bool) -> [(job: Job, rank: Float)] {
            var next: [(job: Job, rank: Float)] = []
            guard limit > 0 else { return next }
            for (job, rank) in wishes where slow.contains(job.source) == isSlow {
                if !allowOffscreen, rank >= Self.offscreenRank { continue }
                if let cap = maxRankBySource[job.source], rank >= cap { continue }
                let w = (job: job, rank: rank)
                if next.count == limit, !isBefore(w, next[limit - 1]) { continue }
                guard !running.contains(job), (failed[job]?.until ?? 0) <= now,
                      (ignorePause || pauses[job.source] == nil), keep(job) else { continue }
                if next.count == limit { next.removeLast() }
                next.insert(w, at: next.firstIndex { isBefore(w, $0) } ?? next.count)
            }
            return next
        }
        let fastPicked = pick(min(room, fastRoom ?? room), isSlow: false)
        let slowPicked = pick(min(room, slowRoom), isSlow: true)
        let reserved = min(room, max(0, minSlow), slowPicked.count)
        let keptSlow = Array(slowPicked.prefix(reserved))
        let rest = (fastPicked + slowPicked.dropFirst(reserved)).sorted(by: isBefore).prefix(max(0, room - reserved))
        let next = (keptSlow + rest).sorted(by: isBefore).map(\.job)
        running.formUnion(next)
        for job in next { startedAt[job] = now }
        return next
    }

    /// Those that are loaded and that nobody wants any more.
    var unwanted: [Job] { running.filter { wishes[$0] == nil } }

    /// - Parameter fromNetwork: true only when the answer came from the network (local/disk hits must not clear a host's bare-503 streak)
    /// - Returns: whether it is still wanted
    @discardableResult mutating func finish(_ job: Job, _ outcome: Outcome, now: Double,
                                            fromNetwork: Bool = true) -> Bool
    {
        running.remove(job)
        let started = startedAt.removeValue(forKey: job) ?? now
        switch outcome {
        case .tile, .empty:
            failed[job] = nil
            urgentGroundWishes[job] = nil
            if fromNetwork {
                let key = hostKey(for: job.source)
                hostUnavailable[key] = 0
                hostPauseBegan[key] = nil
            }
            return wishes.removeValue(forKey: job) != nil
        case .failed:
            let tries = (failed[job]?.tries ?? 0) + 1
            // 2, 4, 8, 16, 30 seconds and no longer: somebody is looking at the gap
            failed[job] = (tries, now + min(30, pow(2, Double(tries))))
            return false
        case .unavailable:
            let tries = (failed[job]?.tries ?? 0) + 1
            failed[job] = (tries, now + min(30, pow(2, Double(tries))))
            let key = hostKey(for: job.source)
            // Count at most one escalation per pause: ignore answers while paused or from requests started before the pause began.
            if (pauses[job.source] ?? 0) <= now, started > (hostPauseBegan[key] ?? -.infinity) {
                let streak = (hostUnavailable[key] ?? 0) + 1
                hostUnavailable[key] = streak
                if streak >= 3 {
                    hostPauseBegan[key] = now
                    pauseHost(of: job.source, until: now + min(30, pow(2, Double(streak - 2))))
                }
            }
            return false
        case let .busy(seconds):
            let tries = (failed[job]?.tries ?? 0) + 1
            failed[job] = (tries, now + min(30, pow(2, Double(tries))))
            pauseHost(of: job.source, until: now + min(300, max(2, seconds)))
            return false
        }
    }

    mutating func cancelled(_ job: Job) {
        running.remove(job)
        startedAt[job] = nil
    }

    /// When something that failed is to be asked for again.
    var nextTry: Double? {
        let some = Set(wishes.keys.lazy.map(\.source))
        return (failed.filter { wishes[$0.key] != nil && !running.contains($0.key) }.map { max(
            $0.value.until,
            pauses[$0.key.source] ?? 0
        ) } + pauses.filter { some.contains($0.key) }.map(\.value)).min()
    }

    /// It was asked for in vain, and has not come since.
    func hasFailed(_ job: Job) -> Bool {
        failed[job] != nil
    }
    /// Its service is asked nothing for now, and it was not on its way before.
    func isPaused(_ job: Job) -> Bool {
        pauses[job.source] != nil && !running.contains(job)
    }
    /// Some have failed, or have to wait for their service.
    var hasFailures: Bool { !failed.isEmpty || !pauses.isEmpty }

    /// The network is back: what failed is asked for at once.
    mutating func again() {
        failed = [:]
    }

    /// How soon a tile is needed: nearness, a little less for the edges of the screen, more in the direction the camera goes.
    /// - Parameters:
    ///   - away: metres from the eye
    ///   - side: 0 in the middle of the screen … 1 at its edge or beyond
    ///   - ahead: -1 … 1, how much the camera moves towards it
    static func rank(away: Double, side: Double = 0, ahead: Double = 0) -> Float {
        Float(away * (1 + 0.5 * min(
            1,
            side
        )) * (1 - 0.3 * ahead))
    }
}
