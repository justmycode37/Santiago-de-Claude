import Foundation
import os

/// The most bytes a request may unpack to: read by `TileFeed.web`, and set for each source or list (`$bytes.withValue`).
nonisolated enum TileLimit {
    @TaskLocal static var bytes = TileFeed.largest
}

/// Where a part of the world gets its tiles from: an address and a decoder.
nonisolated protocol TileSource: Sendable {
    /// The name of its folder on the disk, and the version of what the decoder writes: a new one starts afresh.
    var name: String { get }
    var version: Int { get }
    /// Bytes kept on the disk.
    var limit: Int { get }
    /// Maximum unpacked response body size accepted from the network, bytes (enforced while streaming).
    var maxBytes: Int { get }
    /// What is read from the disk stays there and is only read when it is looked at: for tiles that are kept as they are, and looked at away
    /// from the main thread first.
    var isMapped: Bool { get }
    /// A tile takes long to decode: it is not to keep the others waiting.
    var isSlow: Bool { get }
    /// Whether handing this tile to its consumer counts against the per-frame GPU upload byte budget.
    var countsTowardUpload: Bool { get }
    /// Primary network host used for per-host concurrency accounting and host-wide rate-limit pauses ("" when unspecified).
    var networkHost: String { get }
    /// Whether this source paints the ground texture itself (so urgent bare-ground fetches get brief pipe priority over bulk 3D meshes).
    var isGround: Bool { get }
    /// Whether this source is the terrain mesh (`LandSource`), whose non-essential network bytes yield behind bare ground.
    var isLand: Bool { get }
    /// Whether the HTTP response uses `Content-Encoding: gzip` (~2:1, e.g. swisstopo `.pbf` vector tiles) so `data.count` is ~2x wire bytes.
    var isCompressedOnWire: Bool { get }
    /// Answers that mean "there is nothing here".
    var empty: Set<Int> { get }
    /// A file that is always there. The service says 403 for "no such tile" and for "not now" alike: the first is only believed
    /// while this one is to be had.
    func proof(_ key: TileKey) -> URL?
    /// It was not to be had.
    func refused(_ key: TileKey)
    /// Fast O(1) check whether `inside(_:)` has this tile without decompressing it.
    func hasInside(_ key: TileKey) -> Bool
    /// Whether tiles returned by `inside(_:)` are written into the disk `TileShelf` (false for fallback overviews that must never overwrite/shadow disk).
    var cachesInside: Bool { get }
    /// What the service would send, from the app itself: then nothing is asked of the network.
    func inside(_ key: TileKey) -> Data?
    /// nil: there is no such tile.
    func url(_ key: TileKey) async throws -> URL?
    /// Runs on a thread of its own. nil: there is nothing in it.
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob?
}

nonisolated extension TileSource {
    var limit: Int { 200_000_000 }
    var maxBytes: Int { 40_000_000 }
    var isMapped: Bool { false }
    var isSlow: Bool { false }
    var countsTowardUpload: Bool { true }
    var networkHost: String { "" }
    var isGround: Bool { false }
    var isLand: Bool { false }
    var isCompressedOnWire: Bool { false }
    var empty: Set<Int> { [204, 403, 404] }
    func proof(_ key: TileKey) -> URL? {
        nil
    }
    func refused(_ key: TileKey) {}
    func hasInside(_ key: TileKey) -> Bool {
        false
    }
    var cachesInside: Bool { true }
    func inside(_ key: TileKey) -> Data? {
        nil
    }
}

/// Loads the tiles of all parts of the world, the nearest first: from the disk, or from the network, decoded and kept.
/// Local tiles (disk and bundled) run in their own lane and never wait behind the network; slow sources (`isSlow`) keep
/// separate decoders and never take more than half of any lane or host gate so land and ground stay unimpeded.
/// Nothing of it happens in a frame but handing over what is ready, at most `uploads` bytes at a time.
final class TileFeed {
    /// The service has too much to do and says when to come again.
    nonisolated struct Busy: Error { var seconds: Double }
    /// The unpacked network response exceeded the source's byte ceiling while streaming.
    nonisolated struct TooLarge: Error {}
    typealias Fetch = @concurrent @Sendable (URL) async throws -> (Data, Int)
    /// A tile, or nil for "there is nothing".
    typealias Take = (TileKey, TileBlob?) -> Void

    struct Counts { var disk = 0, network = 0, decoded = 0, empty = 0, failed = 0, bytes = 0 }

    static let uploads = 1_000_000
    /// No tile is nearly as large, bytes: what is comes from somebody else.
    fileprivate nonisolated static let largest = 40_000_000
    /// Local lane (disk + bundled) never waits behind network transfers; network lane multiplexes HTTP/2 and tightens in Low Data Mode.
    private static let maxLocal = 24, maxLocalSlow = 12
    private static let maxNetwork = 24, maxNetworkConstrained = 6
    /// Per-host `3d.geo.admin.ch` caps (16 = 8f+8s normally; 10 = 8f+2s + land byte budget while ground is bare; see `docs/map-3d.md`).
    private static let host3DFastCap = 8, host3DSlowCap = 8, host3DBareGroundSlowCap = 2
    private static let host3DCap = host3DFastCap + host3DSlowCap,
                       host3DBareGroundCap = host3DFastCap + host3DBareGroundSlowCap
    private static let defaultGroundWireBytes = 80_000, defaultLandTileBytes = 65_000
    /// Share of each arriving urgent ground tile's wire bytes credited back to the land byte ledger during ongoing bare ground (prevents pan/flight starvation).
    static let defaultLandGroundCredit = 0.5
    var landGroundCredit = TileFeed.defaultLandGroundCredit

    nonisolated let fetch: Fetch
    private let folder: URL, clock: () -> Double
    private var sources: [(shelf: TileShelf, source: any TileSource, take: Take)] = []
    private var shelves: [String: TileShelf] = [:]
    private var queue = TileQueue()
    /// What is on its way, and who waits for it: two parts that want the same tile of the same service (the ground, the names and the trees all read
    /// the map's own) load and decode it once.
    private struct Load: Hashable { var shelf: String, key: TileKey }
    private var loads: [Load: (
        task: Task<Loaded, Never>,
        jobs: [TileQueue.Job],
        isLocal: Bool,
        isSlow: Bool,
        host: String,
        landEstBytes: Int
    )] = [:]
    /// Active non-local loads that serve at least one `isGround` source (<= 8 entries, empty once ground finishes) for O(1) urgency checks.
    private var groundLoads: Set<Load> = []
    /// First-look terrain column under camera middle required by `WorldRenderer.isClear` (always exempt from the bare-ground land byte cap).
    var essentialLand: Set<TileKey> = []
    /// Network terrain size telemetry for the bare-ground land byte cap (<= 202 z6..z9 overview tiles; local/shelf reads are never throttled or charged).
    private var overviewLandBytes: [TileKey: Int] = [:]
    private var landLevelBytes: [Int: (total: Int, count: Int)] = [:]
    private var groundWireSamples: (total: Int, count: Int) = (0, 0)
    private var landLookDeliveredBytes = 0, landInFlightBytes = 0
    private var localRunning = 0, localSlowRunning = 0
    private var netRunning = 0, netSlowRunning = 0
    private var hostRunning: [String: Int] = [:], hostSlowRunning: [String: Int] = [:]
    private var networkHosts: [String] = []
    private var ready: [(job: TileQueue.Job, blob: TileBlob?, rank: Float)] = []
    private var retry: Task<Void, Never>?, urgentGroundTimer: Task<Void, Never>?, isPumping = false
    /// A warm start should ask the network for nothing it will not need. Two gates stand in the network lane for that, and only in the first moments after the
    /// first wish (since the start, or since `rest()`): afterwards they are gone, and nothing is looked through for them any more.
    ///
    /// Gate A holds everything but land while fine land (`level > 9`) kept from an earlier look comes in: against the coarse heights before it, other tiles are wished for.
    /// Gate B holds the farther tiles of an `isSlow` source (`BuildingSource`) while nearer ones of its own come from the disk: they may fill the limit already.
    private struct Gate {
        var isShut = false, storeBusy = false
        /// The frame of the last word from the part, and the one in which everything was there: it wishes anew in that one, and then the gate opens.
        var frame = -1, settled = -1
        var isJustSettled: Bool { isShut && settled >= 0 && settled == frame }

        /// - Returns: whether everything has just come
        mutating func heard(isLoading: Bool, storeBusy: Bool, frame: Int) -> Bool {
            (self.storeBusy, self.frame) = (storeBusy, frame)
            if isLoading || isShut && storeBusy { (isShut, settled) = (true, -1); return false }
            guard isShut, settled < 0 else { return false }
            settled = frame
            return true
        }

        mutating func look(isLoading: Bool) {
            if isLoading || isShut && storeBusy { (isShut, settled) = (true, -1); return }
            // (without a part that speaks up there is nothing to wait for)
            if isShut, frame < 0 || settled >= 0 { (isShut, settled) = (false, -1) }
        }
    }
    /// How long the gates may be shut, seconds from the first wish on.
    static let landGateLimit = 0.25, slowGateLimit = 0.35
    private var landGate = Gate(), slowGates: [Int: Gate] = [:]
    private var startedAt: Double?, gateTimer: Task<Void, Never>?
    /// Bounds bare-ground pipe trimming if a single ground request hangs (seconds after the last urgent ground tile arrived).
    var groundPriorityTimeout = 2.0
    private var urgentGroundActive = false, urgentGroundTimedOut = false, urgentGroundLastProgress = 0.0
    private var urgentGroundTimerDeadline: Double?
    /// Whether visible 3D ground still has bare areas; when false, urgent-ground pipe trimming ends immediately.
    var isGroundBare = true {
        didSet {
            guard isGroundBare != oldValue else { return }
            if !isGroundBare {
                urgentGroundActive = false
                urgentGroundTimedOut = false
                urgentGroundTimer?.cancel()
                urgentGroundTimer = nil
                urgentGroundTimerDeadline = nil
                guard !isPumping else { return }
                isPumping = true
                Task { isPumping = false; pump() }
            }
        }
    }
    /// The world's own ground is made of the same tiles as the flat map, from the same servers. While it is not its turn (`WorldTurns`) none of them is asked for there, and the
    /// buildings keep all their seats; what is on the disk comes all the same.
    var holdsMapTiles = false { didSet { if oldValue, !holdsMapTiles { pumpSoon() } } }
    private static let mapHosts: Set<String> = ["vectortiles.geo.admin.ch", "wmts.geo.admin.ch"]
    /// Some of them are wanted, and wait for that.
    var isHolding: Bool { holdsMapTiles && queue.hasWaiting { job, _ in
        Self.mapHosts.contains(self.sources[job.source].source.networkHost)
    } }
    private let network = HostNetworkGate(total: TileFeed.maxNetwork)
    private let decodePool: DecodePool
    private let proofs = TileProofs()
    private(set) var counts = Counts()
    /// Monotonic counter incremented by `rest()` so delayed callbacks (e.g. `GroundMaker.flushPendingScan`) drop work from before a rest.
    private(set) var restCount = 0
    /// Something is ready: the world wants a frame.
    var arrived: () -> Void = {}
    /// Low Data Mode: lowers network concurrency to respect constrained links.
    var isConstrained = false {
        didSet {
            guard isConstrained != oldValue else { return }
            let cap = isConstrained ? Self.maxNetworkConstrained : Self.maxNetwork
            Task { await network.setLimit(cap) }
        }
    }

    /// Cache directory shared with companion disk caches.
    var folderURL: URL { folder }

    /// - Parameter pool: another one than all feeds' only for tests that take its places
    init(
        folder: URL? = nil,
        clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
        pool: DecodePool = .shared,
        fetch: @escaping Fetch = TileFeed.web
    ) {
        (self.fetch, self.clock, decodePool) = (fetch, clock, pool)
        self.folder = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(
            path: "World",
            directoryHint: .isDirectory
        )
    }

    /// Streaming delegate that counts unpacked bytes chunk-by-chunk on a shared HTTP/2 `URLSession` and cancels immediately above the ceiling.
    nonisolated final class BoundedSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private final class Entry: @unchecked Sendable {
            let limit: Int
            var data = Data()
            var response: URLResponse?
            var continuation: CheckedContinuation<(Data, Int), any Error>?
            init(limit: Int) {
                self.limit = limit
            }
        }
        private let entries = OSAllocatedUnfairLock(initialState: [Int: Entry]())

        /// Number of tracked in-flight entries (exposed for tests to verify zero post-completion cancellation leaks).
        var activeEntryCount: Int { entries.withLock(\.count) }

        func fetch(_ url: URL, maxBytes: Int, on session: URLSession) async throws -> (Data, Int) {
            let task = session.dataTask(with: url)
            let id = task.taskIdentifier
            // Pre-register before `withTaskCancellationHandler` so an early `onCancel` removes this entry
            // while a post-completion `onCancel` sees it already gone (no separate `cancelled` set, zero leak).
            entries.withLock { $0[id] = Entry(limit: maxBytes) }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    let alreadyCancelled: Bool = entries.withLock { dict in
                        guard let entry = dict[id] else { return true }
                        entry.continuation = cont
                        return false
                    }
                    if alreadyCancelled {
                        task.cancel()
                        cont.resume(throwing: CancellationError())
                    } else {
                        task.resume()
                    }
                }
            } onCancel: {
                let cont: CheckedContinuation<(Data, Int), any Error>? = self.entries.withLock { dict in
                    dict.removeValue(forKey: id)?.continuation
                }
                task.cancel()
                cont?.resume(throwing: CancellationError())
            }
        }

        nonisolated func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            let id = dataTask.taskIdentifier
            let headerLength: Int64? = (response as? HTTPURLResponse).flatMap { http in
                guard http.value(forHTTPHeaderField: "Content-Encoding") == nil,
                      let raw = http.value(forHTTPHeaderField: "Content-Length")?.trimmingCharacters(in: .whitespaces),
                      let n = Int64(raw), n >= 0 else { return nil }
                return n
            }
            let expected = max(response.expectedContentLength, headerLength ?? -1)
            let rejected: CheckedContinuation<(Data, Int), any Error>? = entries.withLock { dict in
                guard let entry = dict[id] else { return nil }
                if expected > Int64(entry.limit) {
                    dict.removeValue(forKey: id)
                    return entry.continuation
                }
                entry.response = response
                if expected > 0 { entry.data.reserveCapacity(min(Int(expected), min(entry.limit, 1_048_576))) }
                return nil
            }
            if let rejected {
                completionHandler(.cancel)
                rejected.resume(throwing: TooLarge())
            } else {
                completionHandler(.allow)
            }
        }

        nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let id = dataTask.taskIdentifier
            let rejected: CheckedContinuation<(Data, Int), any Error>? = entries.withLock { dict in
                guard let entry = dict[id] else { return nil }
                if entry.data.count + data.count > entry.limit {
                    dict.removeValue(forKey: id)
                    return entry.continuation
                }
                entry.data.append(data)
                return nil
            }
            if let rejected {
                dataTask.cancel()
                rejected.resume(throwing: TooLarge())
            }
        }

        nonisolated func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didCompleteWithError error: (any Error)?
        ) {
            let id = task.taskIdentifier
            guard let entry = entries.withLock({ $0.removeValue(forKey: id) }),
                  let cont = entry.continuation else { return }
            if let error {
                cont.resume(throwing: error)
                return
            }
            let http = entry.response as? HTTPURLResponse, status = http?.statusCode ?? 0
            if let seconds = TileFeed.pause(status, http?.value(forHTTPHeaderField: "Retry-After")) {
                cont.resume(throwing: Busy(seconds: seconds))
            } else {
                cont.resume(returning: (entry.data, status))
            }
        }
    }

    nonisolated static func makeSession(configuration: URLSessionConfiguration)
        -> (session: URLSession, delegate: BoundedSessionDelegate)
    {
        let delegate = BoundedSessionDelegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        return (session, delegate)
    }

    private nonisolated static let sharedSession: (session: URLSession, delegate: BoundedSessionDelegate) = {
        let c = URLSessionConfiguration.default
        c.urlCache = nil // (kept decoded, by `TileShelf`)
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 120
        c.httpMaximumConnectionsPerHost = 6
        c.httpAdditionalHeaders = ["User-Agent": "MapClient/1.0"]
        return makeSession(configuration: c)
    }()

    nonisolated static func download(
        _ url: URL,
        maxBytes: Int,
        using pair: (session: URLSession, delegate: BoundedSessionDelegate)? = nil
    ) async throws -> (Data, Int) {
        let target = pair ?? sharedSession
        return try await target.delegate.fetch(url, maxBytes: maxBytes, on: target.session)
    }

    nonisolated static let web: Fetch = { url in
        try await TileFeed.download(url, maxBytes: TileLimit.bytes)
    }
    /// How long an answer asks for quiet: 429, or 503 with a time. (A date instead of seconds: half a minute.)
    nonisolated static func pause(_ status: Int, _ after: String?) -> Double? {
        guard status == 429 || status == 503 && after != nil else { return nil }
        return after.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            .flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 30
    }

    /// - Parameter take: gets each tile that was wished for, once, in a frame. The part keeps it; the feed forgets it.
    /// - Returns: the number to wish with
    func add(_ source: any TileSource, take: @escaping Take) -> Int {
        let shelfKey = "\(source.name)-\(source.version)"
        let shelf: TileShelf
        if let existing = shelves[shelfKey] {
            shelf = existing
        } else if source.isLand {
            let created = TileShelf(folder: folder, name: source.name, version: source.version,
                                    limit: source.limit)
            { [weak self] in
                Task { @MainActor [weak self] in self?.onLandShelfScanReady() }
            }
            shelves[shelfKey] = created
            shelf = created
        } else {
            let created = TileShelf(folder: folder, name: source.name, version: source.version, limit: source.limit)
            shelves[shelfKey] = created
            shelf = created
        }
        sources.append((shelf, source, take))
        let idx = sources.count - 1
        if source.isSlow { queue.slow.insert(idx) }
        if source.isGround { queue.urgentGroundSources.insert(idx) }
        if !source.networkHost.isEmpty { queue.host[idx] = source.networkHost }
        if !networkHosts.contains(source.networkHost) { networkHosts.append(source.networkHost) }
        return idx
    }

    /// What a part wants from now on and does not have: in place of what it wanted before.
    func want(_ source: Int, _ list: [TileQueue.Wish]) {
        // (what already waits to be handed over is not asked for again)
        let here = Set(ready.lazy.filter { $0.job.source == source }.map(\.job.key))
        queue.want(source, here.isEmpty ? list : list.filter { !here.contains($0.key) })
        cancel()
        if startedAt == nil, !list.isEmpty,
           sources[source].source.isLand || sources[source].source.isSlow { startGates() }
        // (after the frame, once for all parts)
        guard !isPumping else { return }
        isPumping = true
        Task { isPumping = false; pump() }
    }

    /// Nobody sees the world: nothing more is loaded for it.
    func rest() {
        restCount += 1
        queue.rest()
        cancel()
        retry?.cancel()
        retry = nil
        urgentGroundTimer?.cancel()
        urgentGroundTimer = nil
        urgentGroundTimerDeadline = nil
        urgentGroundActive = false
        urgentGroundTimedOut = false
        gateTimer?.cancel()
        (gateTimer, startedAt) = (nil, nil)
        landGate = Gate()
        slowGates.removeAll(keepingCapacity: true)
        for s in sources { s.shelf.looksAnew() }
        groundLoads.removeAll(keepingCapacity: true)
        landInFlightBytes = 0
        landLookDeliveredBytes = 0
        landLevelBytes.removeAll(keepingCapacity: true)
        groundWireSamples = (0, 0)
    }

    private func isEssentialLand(_ key: TileKey) -> Bool {
        key.level <= 9 || essentialLand.contains(key)
    }

    /// Running mean size of terrain tiles at `key.level` for this look, falling back to coarser loaded levels / bundled overview tile size.
    private func estimatedLandBytes(for key: TileKey) -> Int {
        let level = Int(key.level)
        if let s = landLevelBytes[level], s.count > 0 { return max(1024, s.total / s.count) }
        var l = level - 1
        while l >= LandTree.first {
            if let s = landLevelBytes[l], s.count > 0 { return max(1024, s.total / s.count) }
            if l <= 9, let sz = overviewLandBytes[LandGrid.parent(key, up: level - l)] { return max(1024, sz) }
            l -= 1
        }
        return Self.defaultLandTileBytes
    }

    private func releaseLane(isLocal: Bool, isSlow: Bool, host: String, landEstBytes: Int) {
        if isLocal {
            localRunning = max(0, localRunning - 1)
            if isSlow { localSlowRunning = max(0, localSlowRunning - 1) }
        } else {
            netRunning = max(0, netRunning - 1)
            if isSlow { netSlowRunning = max(0, netSlowRunning - 1) }
            hostRunning[host] = max(0, (hostRunning[host] ?? 0) - 1)
            if isSlow { hostSlowRunning[host] = max(0, (hostSlowRunning[host] ?? 0) - 1) }
            if landEstBytes > 0 { landInFlightBytes = max(0, landInFlightBytes - landEstBytes) }
        }
    }

    /// Nobody waits for it any more: it is not loaded to its end.
    private func cancel() {
        for job in queue.unwanted {
            queue.cancelled(job)
            let what = Load(shelf: sources[job.source].shelf.name, key: job.key)
            guard var load = loads[what] else { continue }
            load.jobs.removeAll { $0 == job }
            if load.jobs.isEmpty {
                load.task.cancel()
                loads[what] = nil
                groundLoads.remove(what)
                releaseLane(
                    isLocal: load.isLocal,
                    isSlow: load.isSlow,
                    host: load.host,
                    landEstBytes: load.landEstBytes
                )
            } else {
                loads[what] = load
                if !load.jobs.contains(where: { sources[$0.source].source.isGround }) { groundLoads.remove(what) }
            }
        }
    }

    /// How many tiles the last frame was handed.
    private(set) var delivered = 0
    /// Hands over what is ready, in a frame, highest priority first, bin-packing up to `most` GPU upload bytes.
    /// - Returns: whether there is more
    @discardableResult func deliver(_ most: Int = TileFeed.uploads) -> Bool {
        guard !ready.isEmpty else { delivered = 0; return false }
        var batch = ready
        ready = []
        if batch.count > 1 { batch.sort { $0.rank < $1.rank } }
        var bytes = 0, count = 0, kept: [(job: TileQueue.Job, blob: TileBlob?, rank: Float)] = []
        for item in batch {
            let src = sources[item.job.source]
            let cost = src.source.countsTowardUpload ? (item.blob?.bytes ?? 0) : 0
            if cost == 0 || bytes == 0 || bytes + cost <= most {
                bytes += cost
                count += 1
                src.take(item.job.key, item.blob)
            } else {
                kept.append(item)
            }
        }
        if !kept.isEmpty { ready = kept + ready }
        delivered = count
        return !ready.isEmpty
    }

    /// Something is being loaded, or waits to be handed over.
    var isBusy: Bool { !queue.running.isEmpty || !ready.isEmpty }

    /// Whether the disk shelf for `source` is still completing its initial background scan (exposed for tests).
    func isShelfScanning(_ source: Int) -> Bool {
        sources[source].shelf.isScanning
    }

    /// Waits for all queued asynchronous disk writes across registered shelves to finish writing and clear `pending`.
    func flushShelves() {
        for s in sources { s.shelf.flush() }
    }

    /// It was asked for in vain and has not come since, or its service wants no questions and it is not on the disk. (It is asked for again.)
    func hasFailed(_ job: TileQueue.Job) -> Bool {
        queue.hasFailed(job) || queue.isPaused(job) && !isLocalJob(job)
    }
    /// There may be such tiles: else nobody has to look for them.
    var hasFailures: Bool { queue.hasFailures }

    /// After the network comes back.
    func again() {
        queue.again(); pump()
    }

    private func isLocalJob(_ job: TileQueue.Job) -> Bool {
        let (shelf, source, _) = sources[job.source]
        if loads[Load(shelf: shelf.name, key: job.key)] != nil { return true }
        return source.hasInside(job.key) || shelf.isOnDisk(job.key) == true
    }

    /// A tile was found to be on the disk (the look into its folder ended just then) after the local lane had been filled.
    private var foundLate = false
    /// For the network lane. What belongs in the local one, and has room there, was not known when that was filled: the feed goes round once more, or it would
    /// be loaded by neither, and on a still map nobody asks again.
    private func isRemoteJob(_ job: TileQueue.Job) -> Bool {
        guard isLocalJob(job) else { return true }
        if localRunning < Self.maxLocal,
           !sources[job.source].source.isSlow || localSlowRunning < Self.maxLocalSlow { foundLate = true }
        return false
    }

    private func isGated(_ limit: Double) -> Bool {
        startedAt.map { clock() - $0 < limit } ?? false
    }

    private func startGates() {
        startedAt = clock()
        gateTimer?.cancel()
        // (whatever was held goes out then, though no frame comes and nothing else ends)
        gateTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.landGateLimit + 0.005))
            guard !Task.isCancelled, let self else { return }
            let wasShut = landGate.isShut
            pump()
            if wasShut { arrived() }
            try? await Task.sleep(for: .seconds(Self.slowGateLimit - Self.landGateLimit))
            guard !Task.isCancelled else { return }
            pump()
        }
    }

    private func pumpSoon() {
        guard !isPumping else { return }
        isPumping = true
        Task { isPumping = false; pump() }
    }

    /// In the one frame after the kept fine land has come: the parts wish anew, against its heights, before the network is asked.
    var isLocalLandJustSettled: Bool { landGate.isJustSettled }
    /// Kept fine land is coming in, and the gate has not run out.
    var isWarmLandLoading: Bool { landGate.isShut && landGate.settled < 0 && isGated(Self.landGateLimit) }
    /// In the one frame after the kept tiles of `source` that can be seen have come.
    func isLocalSlowJustSettled(source: Int) -> Bool {
        slowGates[source]?.isJustSettled ?? false
    }

    /// The ground still looks for heights: the gate stays shut for one more frame.
    func deferLocalLandSettle() {
        landGate.settled = -1
    }

    private func onLandShelfScanReady() {
        if landGate.isShut { pumpSoon() }
    }

    /// Fine land comes from the disk; or the land that comes with the app does, and finer land kept from an earlier look will follow. (Not the land beside the picture: nothing is wished for by its heights, and it comes last.)
    private var isWarmLandComing: Bool {
        guard sources.contains(where: { $0.source.isLand && $0.shelf.hadFineOrScanning }) else { return false }
        func counts(_ job: TileQueue.Job) -> Bool {
            let (shelf, source, _) = sources[job.source]
            guard source.isLand else { return false }
            return job.key.level > 9 ? shelf.isOnDisk(job.key) == true : shelf.hadFineOrScanning && isLocalJob(job)
        }
        return loads.values.contains { $0.isLocal && $0.jobs.contains { sources[$0.source].source.isLand } }
            || ready.contains { counts($0.job) } || queue
            .hasWaiting { job, rank in rank < TileQueue.lateRank && counts(job) }
    }

    /// From `LandPart`, once a frame.
    func updateLocalLandState(storeBusy: Bool, frame: Int) {
        guard isGated(Self.landGateLimit) else {
            if landGate.isShut { landGate = Gate(); pumpSoon() }
            return
        }
        if landGate.heard(isLoading: isWarmLandComing, storeBusy: storeBusy, frame: frame) { pumpSoon() }
    }

    /// The rank of the nearest tile of `source` that can be seen and comes from the disk.
    private func minLocalVisibleRank(for source: Int) -> Float? {
        let shelf = sources[source].shelf
        guard shelf.hadFineOrScanning else { return nil }
        var best = TileQueue.offscreenRank
        for load in loads.values where load.isLocal {
            for job in load.jobs where job.source == source { best = min(best, queue.rank(of: job) ?? 0) }
        }
        for item in ready
            where item.job.source == source && item.rank < best && shelf
            .isOnDisk(item.job.key) == true { best = item.rank }
        if let waiting = queue
            .minWaitingRank(matching: { job, rank in
                job.source == source && rank < best && shelf.isOnDisk(job.key) == true
            }) { best = waiting }
        return best < TileQueue.offscreenRank ? best : nil
    }

    /// From `BuildingPart`, once a frame.
    func updateLocalSlowState(source: Int, storeBusy: Bool, frame: Int) {
        guard isGated(Self.slowGateLimit) else {
            if !slowGates.isEmpty { slowGates.removeAll(); pumpSoon() }
            return
        }
        if slowGates[source, default: Gate()].heard(
            isLoading: minLocalVisibleRank(for: source) != nil,
            storeBusy: storeBusy,
            frame: frame
        ) { pumpSoon() }
    }

    private func pump() {
        let now = clock()
        // 1. Local lane (disk + bundled + shared in-flight): stored tiles never wait behind network transfers or host rate-limit pauses.
        let localFree = max(0, Self.maxLocal - localRunning)
        let localSlowFree = max(0, Self.maxLocalSlow - localSlowRunning)
        if localFree > 0 {
            for job in queue.start(
                now: now,
                upTo: localFree,
                maxSlow: localSlowFree,
                ignorePause: true,
                matching: { self.isLocalJob($0) }
            ) {
                start(job, isLocal: true)
            }
        }
        // (the gates of a warm start; see `Gate`)
        if isGated(Self.landGateLimit) { landGate.look(isLoading: isWarmLandComing) } else { landGate = Gate() }
        let holdNonLandNet = landGate.isShut
        var slowGate: [Int: Float] = [:]
        if isGated(Self.slowGateLimit) {
            for idx in sources.indices where sources[idx].source.isSlow {
                let nearest = minLocalVisibleRank(for: idx)
                slowGates[idx, default: Gate()].look(isLoading: nearest != nil)
                // (all are read, and on their way to the GPU: none goes out until the part has wished anew)
                if slowGates[idx]?.isShut == true { slowGate[idx] = nearest ?? 0 }
            }
        } else if !slowGates.isEmpty { slowGates.removeAll() }
        // 2. Network lane: per-host seats with bare-ground trim and land byte budget on `3d.geo.admin.ch` (see `docs/map-3d.md`).
        let mayTrim = !isConstrained && isGroundBare && !holdsMapTiles
        let activeUrgentGround = mayTrim ? groundLoads.count { what in
            loads[what].map { load in
                !load.isLocal && load.jobs.contains { job in
                    sources[job.source].source.isGround && (queue.rank(of: job) ?? .infinity) < TileQueue
                        .urgentGroundRank
                }
            } ?? false
        } : 0
        let queuedUrgentGround = mayTrim ? queue.runnableUrgentGroundCount(now: now) { !self.isLocalJob($0) } : 0
        let rawUrgentGround = (activeUrgentGround + queuedUrgentGround) > 0
        let hasUrgentGround: Bool
        if rawUrgentGround {
            if !urgentGroundActive {
                urgentGroundActive = true
                urgentGroundTimedOut = false
                urgentGroundLastProgress = now
                landLookDeliveredBytes = 0
                landLevelBytes.removeAll(keepingCapacity: true)
                groundWireSamples = (0, 0)
            }
            let deadline = urgentGroundLastProgress + groundPriorityTimeout
            let remaining = deadline - now
            if !urgentGroundTimedOut, remaining > 0 {
                hasUrgentGround = true
                if urgentGroundTimerDeadline != deadline {
                    urgentGroundTimer?.cancel()
                    urgentGroundTimerDeadline = deadline
                    let waitSeconds = max(0.005, remaining + 0.002)
                    urgentGroundTimer = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(waitSeconds))
                        guard !Task.isCancelled, let self else { return }
                        self.urgentGroundTimerDeadline = nil
                        self.pump()
                    }
                }
            } else {
                urgentGroundTimedOut = true
                hasUrgentGround = false
                urgentGroundTimer?.cancel()
                urgentGroundTimer = nil
                urgentGroundTimerDeadline = nil
            }
        } else {
            hasUrgentGround = false
            urgentGroundActive = false
            urgentGroundTimedOut = false
            urgentGroundTimer?.cancel()
            urgentGroundTimer = nil
            urgentGroundTimerDeadline = nil
        }
        let netCap = isConstrained ? Self.maxNetworkConstrained : Self.maxNetwork
        for host in networkHosts where !(holdsMapTiles && Self.mapHosts.contains(host)) {
            let globalFree = max(0, netCap - netRunning)
            guard globalFree > 0 else { break }
            let fullHostCap: Int
            if host == "3d.geo.admin.ch" { fullHostCap = min(netCap, isConstrained ? 4 : Self.host3DCap) }
            else if host.isEmpty { fullHostCap = netCap }
            else { fullHostCap = min(netCap, isConstrained ? 3 : 8) }
            let hostCap = (host == "3d.geo.admin.ch" && hasUrgentGround) ? min(netCap, Self.host3DBareGroundCap) :
                fullHostCap
            let hRunning = hostRunning[host] ?? 0
            let hSlow = hostSlowRunning[host] ?? 0
            let hFast = max(0, hRunning - hSlow)
            let gateFree = max(0, min(globalFree, fullHostCap - hRunning))
            guard gateFree > 0 else { continue }
            let hostSlowCap = (hasUrgentGround && host == "3d.geo.admin.ch") ? Self.host3DBareGroundSlowCap : max(
                1,
                hostCap / 2
            )
            let fastCap = max(0, hostCap - hostSlowCap)
            let hostMaxSlow = max(0, min(gateFree, hostSlowCap - hSlow, max(1, netCap / 2) - netSlowRunning))
            let hasSlow = sources.contains { $0.source.networkHost == host && $0.source.isSlow }
            let hostMinSlow = hasSlow ? max(
                0,
                min(
                    hostMaxSlow,
                    (hasUrgentGround && host == "3d.geo.admin.ch" ? hostSlowCap : max(1, hostCap / 4)) - hSlow
                )
            ) : 0
            // Never let pre-existing fast or slow transfers from before a trim starve the other lane's reserved seats, while staying within `fullHostCap`.
            let fastFree = max(0, min(gateFree, fastCap - hFast))
            let normalFree = max(0, min(gateFree, hostCap - hRunning))
            let hostMaxFast = max(fastFree, normalFree)
            let hostFree = min(gateFree, max(normalFree, fastFree + hostMinSlow))
            guard hostFree > 0 else { continue }
            let capLandBytes = hasUrgentGround && host == "3d.geo.admin.ch"
            if !capLandBytes {
                for job in queue.start(
                    now: now,
                    upTo: hostFree,
                    maxFast: hostMaxFast,
                    maxSlow: hostMaxSlow,
                    minSlow: hostMinSlow,
                    maxRankBySource: slowGate,
                    matching: {
                        self.sources[$0.source].source.networkHost == host
                            && (!holdNonLandNet || self.sources[$0.source].source.isLand)
                            && self.isRemoteJob($0)
                    }
                ) {
                    start(job, isLocal: false)
                }
            } else {
                let remainingGround = activeUrgentGround + queuedUrgentGround
                let meanGroundWire = groundWireSamples.count > 0 ? max(
                    16_384,
                    groundWireSamples.total / groundWireSamples.count
                ) : Self.defaultGroundWireBytes
                let landBudget = remainingGround * meanGroundWire
                var landAllowance = max(0, landBudget - (landLookDeliveredBytes + landInFlightBytes))
                var remFree = hostFree, remFast = hostMaxFast, remSlow = hostMaxSlow, remMinSlow = hostMinSlow
                // Refill seats freed when non-essential land exceeds the updated allowance so essential/smaller tiles start in the same pump.
                while remFree > 0 {
                    let picked = queue.start(
                        now: now,
                        upTo: remFree,
                        maxFast: remFast,
                        maxSlow: remSlow,
                        minSlow: remMinSlow,
                        maxRankBySource: slowGate,
                        matching: { job in
                            guard self.sources[job.source].source.networkHost == host,
                                  !holdNonLandNet || self.sources[job.source].source.isLand,
                                  self.isRemoteJob(job) else { return false }
                            if self.sources[job.source].source.isLand, !self.isEssentialLand(job.key) {
                                return self.estimatedLandBytes(for: job.key) <= landAllowance
                            }
                            return true
                        }
                    )
                    guard !picked.isEmpty else { break }
                    var startedAny = false, cancelledAny = false
                    for job in picked {
                        let src = sources[job.source].source
                        if src.isLand, job.key.level > 9 {
                            let est = estimatedLandBytes(for: job.key)
                            if !isEssentialLand(job.key), est > landAllowance {
                                queue.cancelled(job)
                                cancelledAny = true
                                continue
                            }
                            landAllowance = max(0, landAllowance - est)
                        }
                        start(job, isLocal: false)
                        startedAny = true
                        remFree -= 1
                        if src.isSlow {
                            remSlow = max(0, remSlow - 1)
                            remMinSlow = max(0, remMinSlow - 1)
                        } else {
                            remFast = max(0, remFast - 1)
                        }
                    }
                    if !cancelledAny || !startedAny { break }
                }
            }
        }

        if foundLate {
            foundLate = false
            if !isPumping {
                isPumping = true
                Task { isPumping = false; pump() }
            }
        }

        retry?.cancel()
        retry = nil
        if let at = queue.nextTry {
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0.1, at - (self?.clock() ?? at))))
                if !Task.isCancelled { self?.pump() }
            }
        }
    }

    private func start(_ job: TileQueue.Job, isLocal: Bool) {
        let (shelf, source, _) = sources[job.source]
        let what = Load(shelf: shelf.name, key: job.key)
        if let existing = loads[what] {
            loads[what]?.jobs.append(job)
            if !existing.isLocal, source.isGround { groundLoads.insert(what) }
            return
        }
        let rank = queue.rank(of: job) ?? 1e6
        let isSlow = source.isSlow, host = source.networkHost
        let landEstBytes = (!isLocal && source.isLand && job.key.level > 9) ? estimatedLandBytes(for: job.key) : 0
        if isLocal {
            localRunning += 1
            if isSlow { localSlowRunning += 1 }
        } else {
            netRunning += 1
            if isSlow { netSlowRunning += 1 }
            hostRunning[host, default: 0] += 1
            if isSlow { hostSlowRunning[host, default: 0] += 1 }
            if source.isGround { groundLoads.insert(what) }
            if landEstBytes > 0 { landInFlightBytes += landEstBytes }
        }
        let fetch = self.fetch
        let task = Task { [network, decodePool, proofs] in
            await Self.load(job.key, rank, shelf, source, fetch, network, decodePool, proofs)
        }
        loads[what] = (task, [job], isLocal, isSlow, host, landEstBytes)
        Task { [weak self] in
            let out = await task.value
            // (given up in the meantime, and perhaps begun anew)
            guard let self, let load = loads[what], load.task == task else { return }
            loads[what] = nil
            groundLoads.remove(what)
            releaseLane(isLocal: load.isLocal, isSlow: load.isSlow, host: load.host, landEstBytes: load.landEstBytes)
            finished(load.jobs, out)
        }
    }

    /// - Parameter jobs: all that waited for it
    private func finished(_ jobs: [TileQueue.Job], _ out: Loaded) {
        let outcome: TileQueue.Outcome, blob: TileBlob?, fromNetwork: Bool, rawBytes: Int
        // (something else can come in its place: that is asked for in a frame, and others may be on their way for long. Not after each further try.)
        var isNews = false
        switch out {
        case let .tile(b, decoded, net, raw):
            if decoded { counts.network += 1; counts.decoded += 1 } else { counts.disk += 1 }
            counts.bytes += b.bytes
            (outcome, blob, fromNetwork, rawBytes) = (.tile, b, net, raw)
        case let .empty(net):
            counts.empty += 1
            (outcome, blob, fromNetwork, rawBytes) = (.empty, nil, net, 0)
        case .failed, .unavailable, .busy:
            counts.failed += 1
            isNews = jobs.contains { !queue.hasFailed($0) }
            (blob, fromNetwork, rawBytes) = (nil, true, 0)
            outcome = switch out {
            case .unavailable: .unavailable; case let .busy(seconds): .busy(seconds); default: .failed
            }
        }
        let now = clock()
        let groundProgressed: Bool = switch outcome { case .tile, .empty: true; default: false }
        if rawBytes > 0, let first = jobs.first, sources[first.source].source.isLand {
            // `3d.geo.admin.ch` serves `.terrain` uncompressed (no Content-Encoding: gzip), so `rawBytes` equals wire bytes.
            if first.key.level <= 9 {
                overviewLandBytes[first.key] = rawBytes
            } else if fromNetwork {
                let lvl = Int(first.key.level)
                let cur = landLevelBytes[lvl] ?? (0, 0)
                landLevelBytes[lvl] = (cur.total + rawBytes, cur.count + 1)
                if urgentGroundActive, !urgentGroundTimedOut { landLookDeliveredBytes += rawBytes }
            }
        }
        if fromNetwork, groundProgressed, urgentGroundActive, !urgentGroundTimedOut,
           jobs
               .contains(where: {
                   sources[$0.source].source.isGround && (queue.rank(of: $0) ?? .infinity) < TileQueue.urgentGroundRank
               })
        {
            urgentGroundLastProgress = now
            let estWire: Int
            if rawBytes > 0 {
                // Only `isCompressedOnWire` sources (e.g. gzipped `.pbf` vector tiles, ~2:1) halve `rawBytes`; JPEGs stay unhalved.
                let compressed = jobs.contains { sources[$0.source].source.isCompressedOnWire }
                estWire = (compressed && rawBytes >= 4096) ? rawBytes / 2 : rawBytes
                groundWireSamples = (groundWireSamples.total + estWire, groundWireSamples.count + 1)
            } else {
                estWire = groundWireSamples
                    .count > 0 ? max(16_384, groundWireSamples.total / groundWireSamples.count) : Self
                    .defaultGroundWireBytes
            }
            landLookDeliveredBytes = max(0, landLookDeliveredBytes - Int(Double(estWire) * landGroundCredit))
        }
        var notify = false
        for job in jobs {
            let rank = queue.rank(of: job) ?? 1e6
            if queue.finish(job, outcome, now: now, fromNetwork: fromNetwork) {
                ready.append((job, blob, rank))
                notify = true
            }
        }
        if notify { arrived() }
        pump()
        // (what waited for this one goes on without it, also on a map that stands still)
        if isNews || !isBusy { arrived() }
    }

    private nonisolated enum Loaded: Sendable { case tile(TileBlob, decoded: Bool, fromNetwork: Bool, rawBytes: Int),
                                                     empty(fromNetwork: Bool), failed, unavailable, busy(Double)
    }

    @concurrent private nonisolated static func load(
        _ key: TileKey, _ rank: Float, _ shelf: TileShelf, _ source: any TileSource,
        _ fetch: @escaping Fetch, _ network: HostNetworkGate, _ decodePool: DecodePool, _ proofs: TileProofs
    ) async -> Loaded {
        switch shelf.read(key, isMapped: source.isMapped) {
        case let .tile(blob):
            let overviewBytes = (source.isLand && key.level <= 9) ? (source.inside(key)?.count ?? blob.bytes) : 0
            return .tile(blob, decoded: false, fromNetwork: false, rawBytes: overviewBytes)
        case .empty, .broken: return .empty(fromNetwork: false)
        case nil: break
        }
        do {
            if let data = source.inside(key) {
                let blob = try await decodePool.run(rank: rank, isSlow: source.isSlow) { try source.decode(data, key) }
                if !source.cachesInside {
                    return blob
                        .map { .tile($0, decoded: false, fromNetwork: false, rawBytes: data.count) } ??
                        .empty(fromNetwork: false)
                }
                return keep(blob, key, shelf, isMapped: source.isMapped, fromNetwork: false, rawBytes: data.count)
            }
            guard let url = try await source.url(key) else { return .empty(fromNetwork: false) }
            let host = url.host ?? ""
            let ceiling = min(largest, source.maxBytes)
            let (data, status) = try await network.run(host: host, rank: rank, isSlow: source.isSlow) {
                try await TileLimit.$bytes.withValue(ceiling) { try await fetch(url) }
            }
            if source.empty.contains(status) {
                guard await proofs.holds(source.proof(key), fetch) else { source.refused(key); return .failed }
                shelf.writeAsync(key, nil)
                return .empty(fromNetwork: true)
            }
            if status == 503 { return .unavailable }
            guard status == 200, data.count <= ceiling else { return .failed }
            // (once it is here it is decoded and kept, wanted or not)
            let blob: TileBlob?
            do { blob = try await decodePool.run(rank: rank, isSlow: source.isSlow, always: true) { try source.decode(
                data,
                key
            ) } } catch let e where !(e is CancellationError) {
                // (a tile that cannot be read is the same one again in a minute: it is left out for a day, not loaded over and over)
                shelf.writeAsync(key, nil, isBroken: true)
                return .empty(fromNetwork: true)
            }
            return keep(blob, key, shelf, isMapped: source.isMapped, fromNetwork: true, rawBytes: data.count)
        } catch let e as Busy { return .busy(e.seconds) } catch { return .failed }
    }

    /// Writes it, and for mapped sources (`land`) goes on with the mapped file so the system can purge it;
    /// for non-mapped sources writes asynchronously so delivery never waits on atomic disk writes.
    private nonisolated static func keep(
        _ blob: TileBlob?,
        _ key: TileKey,
        _ shelf: TileShelf,
        isMapped: Bool,
        fromNetwork: Bool,
        rawBytes: Int
    ) -> Loaded {
        if isMapped {
            shelf.write(key, blob)
            guard let blob else { return .empty(fromNetwork: fromNetwork) }
            if case let .tile(kept) = shelf.read(key, isMapped: true) { return .tile(
                kept,
                decoded: true,
                fromNetwork: fromNetwork,
                rawBytes: rawBytes
            ) }
            return .tile(blob, decoded: true, fromNetwork: fromNetwork, rawBytes: rawBytes)
        }
        shelf.writeAsync(key, blob)
        return blob
            .map { .tile($0, decoded: true, fromNetwork: fromNetwork, rawBytes: rawBytes) } ??
            .empty(fromNetwork: fromNetwork)
    }
}

/// Whether a service answers at all, asked every few minutes. Coalesces concurrent checks for the same URL.
actor TileProofs {
    private var known: [URL: (holds: Bool, until: Date)] = [:]
    private var inFlight: [URL: Task<Bool, Never>] = [:]

    /// Proof endpoints (`layer.json`, `tiles.json`, `tileset.json`, small sample tiles) never exceed 2 MB.
    static let maxBytes = 2_000_000

    func holds(_ url: URL?, _ fetch: @escaping TileFeed.Fetch) async -> Bool {
        guard let url else { return true }
        if let k = known[url], k.until > Date() { return k.holds }
        if let task = inFlight[url] { return await task.value }
        let task = Task {
            await TileLimit.$bytes.withValue(Self.maxBytes) {
                guard let (data, status) = try? await fetch(url) else { return false }
                return status == 200 && data.count <= Self.maxBytes
            }
        }
        inFlight[url] = task
        let holds = await task.value
        inFlight[url] = nil
        known[url] = (holds, Date().addingTimeInterval(holds ? 300 : 20))
        return holds
    }
}

/// Unified priority-weighted decode pool shared by fast (land, vector, photo, glyph) and slow (building, tree) sources.
/// Fast bursts use up to `total` cores while slow decodes cap at `maxSlow`, always reserving fast seats so slow Draco decodes
/// never block terrain/ground while avoiding thread oversubscription when both lanes run together.
/// Fast ones go first, but not without end: on a long flight one is always waiting, and after `mostPast` of them a slow one has its turn.
actor DecodePool {
    /// The one of all feeds: the threads are theirs together. With one for each feed every one of them left a thread, and two at once left none.
    /// (The cores are counted once, at the first feed. On an iPhone they stay as many; a Mac that shuts some off to save power only has a decode more waiting.)
    nonisolated static let shared: DecodePool = {
        let s = sizing(cores: ProcessInfo.processInfo.activeProcessorCount)
        return DecodePool(total: s.total, maxSlow: s.maxSlow)
    }()

    nonisolated let total: Int, maxSlow: Int
    /// So many fast ones go past a slow one that waits.
    nonisolated static let mostPast = 8
    private var activeFast = 0, activeSlow = 0
    /// How many have, since the last slow one went in.
    private var past = 0
    private var nextID: UInt64 = 0
    private var waiting: [(id: UInt64, rank: Float, isSlow: Bool, cont: CheckedContinuation<Bool, Never>)] = []
    /// How many wait for a place.
    var waits: (fast: Int, slow: Int) { let slow = waiting.count { $0.isSlow }; return (waiting.count - slow, slow) }

    init(total: Int, maxSlow: Int) {
        self.total = max(1, total)
        self.maxSlow = max(1, min(self.total - 1, maxSlow))
    }

    /// By the number of cores: one is always left. All of Swift's tasks share as many threads as there are cores, and a decode holds its thread from its first to its last byte:
    /// with one on each of them nothing else goes on, not even a timer. (On a single core there is none to leave: one at a time.) One slot is always kept for the fast ones while the slow ones are busy, where there are two.
    nonisolated static func sizing(cores: Int) -> (total: Int, maxSlow: Int) {
        let total = max(1, min(6, cores - 1))
        let maxSlow = max(1, min(4, total - max(1, total / 3)))
        return (total, maxSlow)
    }

    private func canRun(isSlow: Bool) -> Bool {
        guard activeFast + activeSlow < total else { return false }
        if isSlow {
            guard activeSlow < maxSlow else { return false }
            if waiting.contains(where: { !$0.isSlow }) { return false }
        }
        return true
    }

    private func take(isSlow: Bool) {
        if isSlow { activeSlow += 1 } else { activeFast += 1 }
        past = isSlow || !waiting.contains(where: \.isSlow) ? 0 : past + 1
    }

    /// - Parameter always: also for a task that is cancelled by now
    nonisolated func run<T: Sendable>(
        rank: Float,
        isSlow: Bool = false,
        always: Bool = false,
        _ work: @Sendable () async throws -> T
    ) async throws -> T {
        let ok = await enter(rank: rank, isSlow: isSlow, always: always)
        guard ok else { throw CancellationError() }
        do {
            if !always { try Task.checkCancellation() }
            let out = try await work()
            await leave(isSlow: isSlow)
            return out
        } catch {
            await leave(isSlow: isSlow)
            throw error
        }
    }

    private func enter(rank: Float, isSlow: Bool, always: Bool) async -> Bool {
        if !always, Task.isCancelled { return false }
        if canRun(isSlow: isSlow) {
            take(isSlow: isSlow)
            return true
        }
        let id = nextID
        nextID &+= 1
        if always {
            return await withCheckedContinuation { cont in
                if canRun(isSlow: isSlow) {
                    take(isSlow: isSlow)
                    cont.resume(returning: true)
                } else {
                    waiting.append((id, rank, isSlow, cont))
                }
            }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if Task.isCancelled {
                    cont.resume(returning: false)
                } else if canRun(isSlow: isSlow) {
                    take(isSlow: isSlow)
                    cont.resume(returning: true)
                } else {
                    waiting.append((id, rank, isSlow, cont))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UInt64) {
        if let i = waiting.firstIndex(where: { $0.id == id }) {
            let w = waiting.remove(at: i)
            w.cont.resume(returning: false)
            drain()
        }
    }

    private func leave(isSlow: Bool) {
        if isSlow { activeSlow = max(0, activeSlow - 1) } else { activeFast = max(0, activeFast - 1) }
        drain()
    }

    private func drain() {
        func best(isSlow: Bool) -> Int? {
            waiting.indices.filter { waiting[$0].isSlow == isSlow }.min { (waiting[$0].rank, waiting[$0].id) < (
                waiting[$1].rank,
                waiting[$1].id
            ) }
        }
        while activeFast + activeSlow < total {
            // Wake waiting fast tasks first so fast terrain/ground never sits behind slow buildings; a slow one that is due takes one place, never more.
            let due = activeSlow == 0 && past >= Self.mostPast ? best(isSlow: true) : nil
            guard let i = due ?? best(isSlow: false) ?? (activeSlow < maxSlow ? best(isSlow: true) : nil) else { break }
            let w = waiting.remove(at: i)
            take(isSlow: w.isSlow)
            w.cont.resume(returning: true)
        }
    }
}

/// Priority-ordered network gate respecting global and per-host HTTP/2 caps while reserving half of every host for fast (non-`isSlow`) tiles.
actor HostNetworkGate {
    private var totalLimit: Int
    private var activeTotal = 0, activeSlowTotal = 0
    private var activeHost: [String: Int] = [:], activeSlowHost: [String: Int] = [:]
    private var nextID: UInt64 = 0
    private var waiting: [(
        id: UInt64,
        host: String,
        rank: Float,
        isSlow: Bool,
        cont: CheckedContinuation<Bool, Never>
    )] = []

    init(total: Int) {
        totalLimit = max(1, total)
    }

    func setLimit(_ limit: Int) {
        totalLimit = max(1, limit)
        drain()
    }

    private func cap(for host: String) -> Int {
        let perHost = host == "3d.geo.admin.ch" ? 16 : 8
        return min(totalLimit, perHost)
    }

    private func canRun(host: String, isSlow: Bool) -> Bool {
        let hostCap = cap(for: host)
        guard activeTotal < totalLimit, (activeHost[host] ?? 0) < hostCap else { return false }
        if isSlow {
            guard activeSlowTotal < max(1, totalLimit / 2),
                  (activeSlowHost[host] ?? 0) < max(1, hostCap / 2) else { return false }
        }
        return true
    }

    private func take(host: String, isSlow: Bool) {
        activeTotal += 1
        activeHost[host, default: 0] += 1
        if isSlow {
            activeSlowTotal += 1
            activeSlowHost[host, default: 0] += 1
        }
    }

    nonisolated func run<T: Sendable>(
        host: String,
        rank: Float,
        isSlow: Bool,
        _ work: @Sendable () async throws -> T
    ) async throws -> T {
        let ok = await enter(host: host, rank: rank, isSlow: isSlow)
        guard ok else { throw CancellationError() }
        do {
            try Task.checkCancellation()
            let out = try await work()
            await leave(host: host, isSlow: isSlow)
            return out
        } catch {
            await leave(host: host, isSlow: isSlow)
            throw error
        }
    }

    private func enter(host: String, rank: Float, isSlow: Bool) async -> Bool {
        if Task.isCancelled { return false }
        if canRun(host: host, isSlow: isSlow) {
            take(host: host, isSlow: isSlow)
            return true
        }
        let id = nextID
        nextID &+= 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if Task.isCancelled {
                    cont.resume(returning: false)
                } else if canRun(host: host, isSlow: isSlow) {
                    take(host: host, isSlow: isSlow)
                    cont.resume(returning: true)
                } else {
                    waiting.append((id, host, rank, isSlow, cont))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UInt64) {
        if let i = waiting.firstIndex(where: { $0.id == id }) {
            let w = waiting.remove(at: i)
            w.cont.resume(returning: false)
        }
    }

    private func leave(host: String, isSlow: Bool) {
        activeTotal = max(0, activeTotal - 1)
        let n = (activeHost[host] ?? 1) - 1
        activeHost[host] = n <= 0 ? nil : n
        if isSlow {
            activeSlowTotal = max(0, activeSlowTotal - 1)
            let s = (activeSlowHost[host] ?? 1) - 1
            activeSlowHost[host] = s <= 0 ? nil : s
        }
        drain()
    }

    private func drain() {
        while activeTotal < totalLimit {
            var bestIdx: Int?
            for i in waiting.indices where canRun(host: waiting[i].host, isSlow: waiting[i].isSlow) {
                if let b = bestIdx {
                    if (waiting[i].rank, waiting[i].id) < (waiting[b].rank, waiting[b].id) { bestIdx = i }
                } else {
                    bestIdx = i
                }
            }
            guard let i = bestIdx else { break }
            let w = waiting.remove(at: i)
            take(host: w.host, isSlow: w.isSlow)
            w.cont.resume(returning: true)
        }
    }
}

/// Shared background write journal per cache folder so async disk writes never block delivery yet are immediately visible across `TileShelf` instances.
private nonisolated final class ShelfJournal: Sendable {
    private static let journals = OSAllocatedUnfairLock(initialState: [String: ShelfJournal]())

    static func forFolder(_ folder: URL) -> ShelfJournal {
        let key = folder.path
        return journals.withLock { map in
            if let existing = map[key] { return existing }
            let created = ShelfJournal()
            map[key] = created
            return created
        }
    }

    private struct State {
        var pending: [TileKey: (gen: UInt64, kept: TileShelf.Kept)] = [:]
        var latest: [TileKey: UInt64] = [:]
        var written: Set<TileKey> = []
        var gen: UInt64 = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Serializes disk mutations (write, remove, tidy) per folder so overlapping writes or remove-during-write never land out of order.
    private let ioQueue = DispatchQueue(label: "santiago.shelf.io", qos: .utility)

    func read(_ k: TileKey) -> TileShelf.Kept? {
        state.withLock { $0.pending[k]?.kept }
    }
    func has(_ k: TileKey) -> Bool {
        state.withLock { $0.pending[k] != nil || $0.written.contains(k) }
    }
    var isEmpty: Bool { state.withLock { $0.pending.isEmpty && $0.written.isEmpty } }
    func isCurrent(_ k: TileKey, gen: UInt64) -> Bool {
        state.withLock { $0.latest[k] == gen }
    }

    /// Atomically snapshots staged state, presence, and generation before a disk read so a miss never cancels a concurrent `writeAsync`.
    func snapshotRead(_ k: TileKey) -> (staged: TileShelf.Kept?, has: Bool, gen: UInt64) {
        state.withLock { s in
            (s.pending[k]?.kept, s.pending[k] != nil || s.written.contains(k), s.gen)
        }
    }

    /// Removes `k` from `written` only if untouched since `scanGen` and no write is pending, without bumping `latest[k]`.
    func forgetIfUnchanged(_ k: TileKey, before scanGen: UInt64) -> Bool {
        state.withLock { s in
            guard s.pending[k] == nil, (s.latest[k] ?? 0) <= scanGen else { return false }
            _ = s.written.remove(k)
            return true
        }
    }

    func stage(_ k: TileKey, _ kept: TileShelf.Kept) -> UInt64 {
        state.withLock { s in
            s.gen &+= 1
            s.latest[k] = s.gen
            s.pending[k] = (s.gen, kept)
            s.written.insert(k)
            return s.gen
        }
    }

    func complete(_ k: TileKey, gen: UInt64) {
        state.withLock { s in
            if s.pending[k]?.gen == gen { s.pending[k] = nil }
        }
    }

    /// What was staged could not be written: it is not there, unless something newer is on its way.
    func failed(_ k: TileKey, gen: UInt64) {
        state.withLock { s in
            guard s.latest[k] == gen else { return }
            s.pending[k] = nil
            _ = s.written.remove(k)
        }
    }

    @discardableResult func forget(_ k: TileKey) -> UInt64 {
        state.withLock { s in
            s.gen &+= 1
            s.latest[k] = s.gen
            s.pending[k] = nil
            _ = s.written.remove(k)
            return s.gen
        }
    }

    var currentGen: UInt64 { state.withLock { $0.gen } }

    /// Atomically forgets `k` only if no write is pending and `k` was not touched after `scanGen`; returns the new generation if claimed for eviction, else nil.
    func claimEviction(_ k: TileKey, before scanGen: UInt64) -> UInt64? {
        state.withLock { s in
            guard s.pending[k] == nil, (s.latest[k] ?? 0) <= scanGen else { return nil }
            s.gen &+= 1
            s.latest[k] = s.gen
            _ = s.written.remove(k)
            return s.gen
        }
    }

    func asyncIO(_ work: @escaping @Sendable () -> Void) {
        ioQueue.async(execute: work)
    }
    func syncIO(_ work: () -> Void) {
        ioQueue.sync(execute: work)
    }
}

/// The decoded tiles of one source on the disk. An empty file: there is nothing there; one of a single byte: it could not be read.
nonisolated final class TileShelf: Sendable {
    enum Kept: Sendable { case tile(TileBlob), empty, broken }

    private struct State {
        var index: Set<TileKey> = []
        var indexReady = false
        /// Something finer than the overview (`level > 9`) is there; and was there before this look at the map.
        var hasFine = false, hadFine = false
        var dirReady = false
        var isTidying = false
        /// Starts high so the very first write in any session triggers `tidy()` asynchronously, trimming existing oversized folders and enforcing limits across small sessions.
        var written = Int.max / 2
    }

    /// Of its folder: the source's, with the version.
    let name: String
    private let folder: URL, limit: Int
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let journal: ShelfJournal
    /// How long "there is nothing" is believed, seconds: a service sometimes says so in passing.
    private static let emptyFor = 14 * 86400.0, brokenFor = 86400.0

    init(folder: URL, name: String, version: Int, limit: Int, onIndexReady: (@Sendable () -> Void)? = nil) {
        self.name = "\(name)-\(version)"
        self.folder = folder.appending(path: self.name, directoryHint: .isDirectory)
        self.limit = limit
        self.journal = ShelfJournal.forFolder(self.folder)
        let myFolder = self.folder
        let mine = myFolder.lastPathComponent
        // Never touch the filesystem on the calling (main) thread: scan asynchronously in the background.
        Task.detached(priority: .userInitiated) { [weak self] in
            var found: Set<TileKey> = []
            var foundFine = false
            let exists: Bool
            if let names = try? FileManager.default.contentsOfDirectory(atPath: myFolder.path) {
                exists = true
                found.reserveCapacity(names.count)
                for n in names {
                    if let k = Self.parseKey(n) {
                        found.insert(k)
                        if k.level > 9 { foundFine = true }
                    }
                }
            } else {
                exists = false
            }
            let scanned = found
            let scannedFine = foundFine
            self?.state.withLock { s in
                if exists { s.index.formUnion(scanned); s.dirReady = true }
                if scannedFine { (s.hasFine, s.hadFine) = (true, true) }
                s.indexReady = true
            }
            onIndexReady?()
        }
        // (what an older version of the app wrote goes, not in the frame that asks for this)
        Task.detached(priority: .utility) {
            for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                where old.lastPathComponent.hasPrefix(name + "-") && old
                .lastPathComponent != mine && Int(old.lastPathComponent.dropFirst(name.count + 1)) != nil
            {
                try? FileManager.default.removeItem(at: old)
            }
        }
    }

    private static func parseKey(_ name: String) -> TileKey? {
        var parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let l = Int32(parts.removeFirst()), let x = Int32(parts.removeFirst()),
              let y = Int32(parts.removeFirst()) else { return nil }
        return TileKey(level: l, x: x, y: y)
    }

    private func file(_ k: TileKey) -> URL {
        folder.appending(
            path: "\(k.level)-\(k.x)-\(k.y)",
            directoryHint: .notDirectory
        )
    }

    /// Fast O(1) presence hint: true = known on disk or staged, false = known absent, nil = initial scan still running.
    var isScanning: Bool { state.withLock { !$0.indexReady } && journal.isEmpty }
    /// Something finer than the overview was there before this look at the map, or that is not known yet. (What the network brings since does not count: no gate on a first start.)
    var hadFineOrScanning: Bool { state.withLock { !$0.indexReady || $0.hadFine } }
    /// What came up to now is from before from now on.
    func looksAnew() {
        state.withLock { $0.hadFine = $0.hasFine }
    }
    func isOnDisk(_ k: TileKey) -> Bool? {
        if journal.has(k) { return true }
        return state.withLock { s in s.indexReady ? s.index.contains(k) : nil }
    }

    func read(_ k: TileKey, isMapped: Bool = false) -> Kept? {
        let snap = journal.snapshotRead(k)
        if let staged = snap.staged { return staged }
        let skip = !snap.has && state.withLock { s in s.indexReady && !s.index.contains(k) }
        if skip { return nil }
        let file = file(k)
        // (mapped, the disk would be read where the bytes are first looked at: on the main thread, in a frame)
        guard let data = try? Data(contentsOf: file, options: isMapped ? .alwaysMapped : []) else {
            if journal.forgetIfUnchanged(k, before: snap.gen) {
                _ = state.withLock { $0.index.remove(k) }
            }
            return nil
        }
        let at = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ??
            .distantPast
        if data.count < 2 {
            return Date()
                .timeIntervalSince(at) < (data.isEmpty ? Self.emptyFor : Self.brokenFor) ?
                (data.isEmpty ? .empty : .broken) : nil
        }
        guard let blob = try? TileBlob(data) else {
            if let gen = journal.claimEviction(k, before: snap.gen) {
                _ = state.withLock { $0.index.remove(k) }
                journal.syncIO {
                    guard journal.isCurrent(k, gen: gen) else { return }
                    try? FileManager.default.removeItem(at: file)
                    _ = state.withLock { $0.index.remove(k) }
                }
            }
            return nil
        }
        // (the date says when it was last of use: the oldest go first)
        if Date().timeIntervalSince(at) > 86400 { try? FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: file.path
        ) }
        return .tile(blob)
    }

    /// Removes a damaged or stale entry from disk, the journal, and the presence index.
    /// Serializes against pending `writeAsync` tasks and bumps the key generation so stale writes never resurrect it.
    func remove(_ k: TileKey) {
        let gen = journal.forget(k)
        _ = state.withLock { $0.index.remove(k) }
        journal.syncIO {
            guard journal.isCurrent(k, gen: gen) else { return }
            try? FileManager.default.removeItem(at: file(k))
            _ = state.withLock { $0.index.remove(k) }
        }
    }

    /// Synchronous atomic write (used for mapped tiles that immediately reopen via mmap).
    func write(_ k: TileKey, _ blob: TileBlob?, isBroken: Bool = false) {
        let kept: Kept = blob.map(Kept.tile) ?? (isBroken ? .broken : .empty)
        let gen = journal.stage(k, kept)
        journal.syncIO {
            self.writeNow(k, blob, isBroken: isBroken, gen: gen)
            self.journal.complete(k, gen: gen)
        }
    }

    /// Non-blocking write: immediately visible via `journal`, persisted atomically on the folder's serial utility queue.
    func writeAsync(_ k: TileKey, _ blob: TileBlob?, isBroken: Bool = false) {
        let kept: Kept = blob.map(Kept.tile) ?? (isBroken ? .broken : .empty)
        let gen = journal.stage(k, kept)
        journal.asyncIO { [self] in
            self.writeNow(k, blob, isBroken: isBroken, gen: gen)
            self.journal.complete(k, gen: gen)
        }
    }

    /// Waits for all queued `writeAsync` operations on this shelf's serial queue to finish writing and clear `pending`.
    func flush() {
        journal.syncIO {}
    }

    private func writeNow(_ k: TileKey, _ blob: TileBlob?, isBroken: Bool, gen: UInt64) {
        guard journal.isCurrent(k, gen: gen) else { return }
        let needDir = state.withLock { !$0.dirReady }
        if needDir {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            state.withLock { $0.dirReady = true }
        }
        do { try (blob?.data ?? Data(count: isBroken ? 1 : 0)).write(to: file(k), options: .atomic) } catch {
            // (no room, or the folder is gone: said to be here, it would be looked for on the disk instead of being fetched. What was there before still is.)
            journal.failed(k, gen: gen)
            state.withLock { $0.dirReady = false }
            return
        }
        let stillCurrent = journal.isCurrent(k, gen: gen)
        let shouldTidy = state.withLock { s -> Bool in
            if stillCurrent {
                s.index.insert(k)
                if k.level > 9 { s.hasFine = true }
            }
            s.written += blob?.bytes ?? 0
            guard s.written > limit / 10, !s.isTidying else { return false }
            s.written = 0
            s.isTidying = true
            return true
        }
        // Run directory scan and eviction off the write path so synchronous mapped-tile writes never block behind `tidy()`.
        if shouldTidy {
            Task.detached(priority: .background) { [self] in self.tidy() }
        }
    }

    /// Takes the oldest away once there is too much, down to four fifths, without blocking concurrent writes or losing freshly staged keys.
    private func tidy() {
        defer { state.withLock { $0.isTidying = false } }
        let scanGen = journal.currentGen
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: Array(keys)
        )) ?? []).map { url in
            let v = try? url.resourceValues(forKeys: keys)
            return (url: url, size: v?.fileSize ?? 0, at: v?.contentModificationDate ?? .distantPast)
        }
        var total = 0
        var valid: [(url: URL, key: TileKey, size: Int, at: Date)] = []
        valid.reserveCapacity(files.count)
        for f in files {
            if let k = Self.parseKey(f.url.lastPathComponent) {
                total += f.size
                valid.append((f.url, k, f.size, f.at))
            } else if Date().timeIntervalSince(f.at) > 3600 {
                // What no key names is never read. (Not what is new: a tile being written lies here under another name until it is whole, "14-1-1.sb-…", and would be lost.)
                try? FileManager.default.removeItem(at: f.url)
            }
        }
        guard total > limit else { return }
        for f in valid.sorted(by: { $0.at < $1.at }) where total > limit / 5 * 4 {
            guard let gen = journal.claimEviction(f.key, before: scanGen) else { continue }
            var evicted = false
            journal.syncIO {
                guard journal.isCurrent(f.key, gen: gen) else { return }
                try? FileManager.default.removeItem(at: f.url)
                _ = state.withLock { $0.index.remove(f.key) }
                evicted = true
            }
            if evicted { total -= f.size }
        }
    }
}
