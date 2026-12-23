import Foundation
import os

/// Where a part of the world gets its tiles from: an address and a decoder.
nonisolated protocol TileSource: Sendable {
    /// The name of its folder on the disk, and the version of what the decoder writes: a new one starts afresh.
    var name: String { get }
    var version: Int { get }
    /// Bytes kept on the disk.
    var limit: Int { get }
    /// What is read from the disk stays there and is only read when it is looked at: for tiles that are kept as they are, and looked at away
    /// from the main thread first.
    var isMapped: Bool { get }
    /// Answers that mean "there is nothing here".
    var empty: Set<Int> { get }
    /// A file that is always there. The service says 403 for "no such tile" and for "not now" alike: the first is only believed
    /// while this one is to be had.
    func proof(_ key: TileKey) -> URL?
    /// It was not to be had.
    func refused(_ key: TileKey)
    /// Fast O(1) check for whether `inside(_:)` has this tile without decompressing it.
    func hasInside(_ key: TileKey) -> Bool
    /// What the service would send, from the app itself: then nothing is asked of the network.
    func inside(_ key: TileKey) -> Data?
    /// nil: there is no such tile.
    func url(_ key: TileKey) async throws -> URL?
    /// Runs on a thread of its own. nil: there is nothing in it.
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob?
    /// Whether handing this tile to its consumer counts against the per-frame GPU upload byte budget.
    var countsTowardUpload: Bool { get }
    /// Heavy decoders (Draco buildings) cap their share of decoder slots so terrain and vector tiles never starve behind them.
    var isHeavyDecode: Bool { get }
}

nonisolated extension TileSource {
    var limit: Int { 200_000_000 }
    var isMapped: Bool { false }
    var empty: Set<Int> { [204, 403, 404] }
    func proof(_ key: TileKey) -> URL? { nil }
    func refused(_ key: TileKey) {}
    func hasInside(_ key: TileKey) -> Bool { false }
    func inside(_ key: TileKey) -> Data? { nil }
    var countsTowardUpload: Bool { true }
    var isHeavyDecode: Bool { false }
}

/// Loads the tiles of all parts of the world, the nearest first: from the disk, or from the network, decoded and kept.
/// Nothing of it happens in a frame but handing over what is ready, at most `uploads` bytes at a time.
final class TileFeed {
    /// The service has too much to do and says when to come again.
    nonisolated struct Busy: Error { var seconds: Double }
    typealias Fetch = @concurrent @Sendable (URL) async throws -> (Data, Int)
    /// A tile, or nil for "there is nothing".
    typealias Take = (TileKey, TileBlob?) -> Void

    struct Counts { var disk = 0, network = 0, decoded = 0, empty = 0, failed = 0, bytes = 0 }

    nonisolated struct TraceEvent: Sendable {
        enum Kind: Sendable {
            case started, diskHit, diskEmpty, bundled
            case netQueued, netBegin, netEnd(status: Int, bytes: Int)
            case decodeQueued, decodeBegin, decodeEnd, diskWritten
            case ready, delivered, cancelled, failed
        }
        var time: Double
        var source: String
        var key: TileKey
        var kind: Kind
    }

    static let uploads = 1_000_000
    /// No tile is nearly as large, bytes: what is comes from somebody else.
    private nonisolated static let largest = 40_000_000
    /// Concurrency caps for the fast path: local reads never wait behind network transfers.
    private static let maxLocal = 24
    private static let maxNetwork = 24
    private static let maxNetworkConstrained = 6

    private struct ShelfID: Hashable { var name: String, version: Int }
    private struct SharedKey: Hashable { var name: String, version: Int, key: TileKey }
    private final class SharedLoad {
        var task: Task<Void, Never>?
        var subscribers: Set<TileQueue.Job> = []
        init() {}
    }

    let fetch: Fetch
    private let folder: URL, clock: () -> Double
    private var sources: [(shelf: TileShelf, source: any TileSource, take: Take)] = []
    private var shelves: [ShelfID: TileShelf] = [:]
    private var queue = TileQueue()
    /// Legacy per-job tasks (used when `WorldLoadMode.legacy == true`).
    private var tasks: [TileQueue.Job: Task<Void, Never>] = [:]
    /// Fast-path deduplicated in-flight loads keyed by `(source.name, source.version, tileKey)`.
    private var sharedLoads: [SharedKey: SharedLoad] = [:]
    private var jobLane: [TileQueue.Job: Bool] = [:] // true = local, false = network
    private var localRunning = 0, netRunning = 0
    private var ready: [(job: TileQueue.Job, blob: TileBlob?, rank: Float)] = []
    private var retry: Task<Void, Never>?, isPumping = false

    // Legacy FIFO gates (kept unchanged for A/B benchmarks).
    private let legacyNetwork = TileGate(6), legacyDecoders = TileGate(2)
    // Fast-path priority-ordered gates.
    private let fastNetwork = HostNetworkGate(total: TileFeed.maxNetwork)
    private let fastDecoders: PriorityGate
    private let heavyDecoders: PriorityGate
    private let proofs = TileProofs()
    private(set) var counts = Counts()
    /// Something is ready: the world wants a frame.
    var arrived: () -> Void = {}
    /// Optional timeline tracer (nil in production: zero overhead).
    var onTrace: (@Sendable (TraceEvent) -> Void)?
    /// Low Data Mode: reduces network concurrency and disables prefetching.
    var isConstrained = false {
        didSet {
            guard isConstrained != oldValue else { return }
            let cap = isConstrained ? Self.maxNetworkConstrained : Self.maxNetwork
            Task { await fastNetwork.setLimit(cap) }
        }
    }

    /// Cache root shared with companion caches (pre-baked GPU land meshes, rendered ground pages).
    var folderURL: URL { folder }

    init(folder: URL? = nil, clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, fetch: @escaping Fetch = TileFeed.web) {
        (self.fetch, self.clock) = (fetch, clock)
        self.folder = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "World", directoryHint: .isDirectory)
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let slots = max(2, min(6, cores - 2))
        fastDecoders = PriorityGate(slots)
        // Reserve decoder slots for terrain/vector/tree tiles so heavy Draco buildings never block them.
        heavyDecoders = PriorityGate(max(1, slots - 2))
    }

    private nonisolated static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = nil // (kept decoded, by `TileShelf`)
        c.timeoutIntervalForRequest = 20
        c.httpMaximumConnectionsPerHost = 16
        c.httpAdditionalHeaders = ["User-Agent": "MapClient/1.0"]
        return URLSession(configuration: c)
    }()

    nonisolated static let web: Fetch = { url in
        let (data, answer) = try await session.data(from: url)
        let http = answer as? HTTPURLResponse, status = http?.statusCode ?? 0
        if let seconds = TileFeed.pause(status, http?.value(forHTTPHeaderField: "Retry-After")) { throw Busy(seconds: seconds) }
        return (data, status)
    }

    /// How long an answer asks for quiet: 429, or 503 with a time. (A date instead of seconds: half a minute.)
    nonisolated static func pause(_ status: Int, _ after: String?) -> Double? {
        guard status == 429 || status == 503 && after != nil else { return nil }
        return after.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 30
    }

    private nonisolated static let warmed = OSAllocatedUnfairLock(initialState: false)

    /// Pre-warms DNS, TCP, TLS, and HTTP/2 connections to swisstopo before 3D opens. Never called in Low Data Mode.
    nonisolated static func warmConnections() {
        let go = warmed.withLock { w in guard !w else { return false }; w = true; return true }
        guard go else { return }
        let urls = [
            "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/layer.json",
            "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/6/33/22.pbf",
        ].compactMap(URL.init(string:))
        Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                for u in urls {
                    group.addTask {
                        var req = URLRequest(url: u)
                        req.httpMethod = "HEAD"
                        req.timeoutInterval = 8
                        _ = try? await session.data(for: req)
                    }
                }
            }
        }
    }

    /// - Parameter take: gets each tile that was wished for, once, in a frame. The part keeps it; the feed forgets it.
    /// - Returns: the number to wish with
    func add(_ source: any TileSource, take: @escaping Take) -> Int {
        let sid = ShelfID(name: source.name, version: source.version)
        let shelf: TileShelf
        if !WorldLoadMode.legacy, let existing = shelves[sid] {
            shelf = existing
        } else {
            shelf = TileShelf(folder: folder, name: source.name, version: source.version, limit: source.limit)
            shelves[sid] = shelf
        }
        sources.append((shelf, source, take))
        return sources.count - 1
    }

    /// What a part wants from now on and does not have: in place of what it wanted before.
    func want(_ source: Int, _ list: [TileQueue.Wish]) {
        // (what already waits to be handed over is not asked for again)
        let here = Set(ready.lazy.filter { $0.job.source == source }.map(\.job.key))
        queue.want(source, here.isEmpty ? list : list.filter { !here.contains($0.key) })
        for job in queue.unwanted {
            cancel(job)
            queue.cancelled(job)
            onTrace?(TraceEvent(time: clock(), source: sources[job.source].source.name, key: job.key, kind: .cancelled))
        }
        // (after the frame, once for all parts)
        guard !isPumping else { return }
        isPumping = true
        Task { isPumping = false; pump() }
    }

    /// Nobody sees the world: nothing more is loaded for it.
    func rest() {
        queue.rest()
        for job in queue.unwanted {
            cancel(job)
            queue.cancelled(job)
        }
        retry?.cancel()
        retry = nil
    }

    private func cancel(_ job: TileQueue.Job) {
        if let t = tasks.removeValue(forKey: job) {
            t.cancel()
            return
        }
        if let isLocal = jobLane.removeValue(forKey: job) {
            if isLocal { localRunning = max(0, localRunning - 1) } else { netRunning = max(0, netRunning - 1) }
        }
        let s = sources[job.source].source
        let sk = SharedKey(name: s.name, version: s.version, key: job.key)
        if let load = sharedLoads[sk] {
            load.subscribers.remove(job)
            if load.subscribers.isEmpty {
                sharedLoads[sk] = nil
                load.task?.cancel()
            }
        }
    }

    /// How many tiles the last frame was handed.
    private(set) var delivered = 0
    /// Hands over what is ready, in a frame. - Returns: whether there is more
    @discardableResult func deliver(_ most: Int = TileFeed.uploads) -> Bool {
        if WorldLoadMode.legacy {
            var bytes = 0, n = 0
            while n < ready.count, bytes == 0 || bytes + (ready[n].blob?.bytes ?? 0) <= most {
                let (job, blob, _) = ready[n]
                bytes += blob?.bytes ?? 0
                n += 1
                onTrace?(TraceEvent(time: clock(), source: sources[job.source].source.name, key: job.key, kind: .delivered))
                sources[job.source].take(job.key, blob)
            }
            ready.removeFirst(n)
            delivered = n
            return !ready.isEmpty
        }

        guard !ready.isEmpty else { delivered = 0; return false }
        if ready.count > 1 {
            for i in ready.indices {
                if let r = queue.rank(of: ready[i].job) { ready[i].rank = r }
            }
            ready.sort { $0.rank < $1.rank }
        }
        var bytes = 0, count = 0, kept: [(job: TileQueue.Job, blob: TileBlob?, rank: Float)] = []
        for item in ready {
            let src = sources[item.job.source]
            let cost = src.source.countsTowardUpload ? (item.blob?.bytes ?? 0) : 0
            if cost == 0 || bytes == 0 || bytes + cost <= most {
                bytes += cost
                count += 1
                onTrace?(TraceEvent(time: clock(), source: src.source.name, key: item.job.key, kind: .delivered))
                src.take(item.job.key, item.blob)
            } else {
                kept.append(item)
            }
        }
        ready = kept
        delivered = count
        return !ready.isEmpty
    }

    /// Something is being loaded, or waits to be handed over.
    var isBusy: Bool { !queue.running.isEmpty || !ready.isEmpty }

    /// After the network comes back.
    func again() { queue.again(); pump() }

    private func isLocalJob(_ job: TileQueue.Job) -> Bool {
        let (shelf, source, _) = sources[job.source]
        return source.hasInside(job.key) || shelf.isOnDisk(job.key) == true
    }

    private func pump() {
        let now = clock()
        if WorldLoadMode.legacy {
            for job in queue.start(now: now) {
                let (shelf, source, _) = sources[job.source], fetch: Fetch = fetch
                let trace: (@Sendable (TraceEvent) -> Void)? = onTrace
                trace?(TraceEvent(time: now, source: source.name, key: job.key, kind: .started))
                tasks[job] = Task { [legacyNetwork, legacyDecoders, proofs, weak self] in
                    let out = await Self.loadLegacy(job.key, shelf, source, fetch, legacyNetwork, legacyDecoders, proofs, trace)
                    guard !Task.isCancelled else { return }
                    self?.finishedLegacy(job, out)
                }
            }
        } else {
            // 1. Local lane (disk + bundled): stored tiles never wait behind network ones.
            let localFree = max(0, Self.maxLocal - localRunning)
            if localFree > 0 {
                for job in queue.start(now: now, upTo: localFree, matching: { self.isLocalJob($0) }) {
                    startFast(job, isLocal: true, now: now)
                }
            }
            // 2. Network lane: multiplexed HTTP/2, capped in Low Data Mode.
            let netCap = isConstrained ? Self.maxNetworkConstrained : Self.maxNetwork
            let netFree = max(0, netCap - netRunning)
            if netFree > 0 {
                for job in queue.start(now: now, upTo: netFree, matching: { !self.isLocalJob($0) }) {
                    startFast(job, isLocal: false, now: now)
                }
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

    private func startFast(_ job: TileQueue.Job, isLocal: Bool, now: Double) {
        let (shelf, source, _) = sources[job.source], fetch: Fetch = fetch
        let trace: (@Sendable (TraceEvent) -> Void)? = onTrace
        let rank = queue.rank(of: job) ?? 1e6
        jobLane[job] = isLocal
        if isLocal { localRunning += 1 } else { netRunning += 1 }
        trace?(TraceEvent(time: now, source: source.name, key: job.key, kind: .started))

        let sk = SharedKey(name: source.name, version: source.version, key: job.key)
        if let existing = sharedLoads[sk] {
            existing.subscribers.insert(job)
            return
        }
        let load = SharedLoad()
        load.subscribers.insert(job)
        sharedLoads[sk] = load
        let decoderGate = source.isHeavyDecode ? heavyDecoders : fastDecoders
        load.task = Task { [fastNetwork, decoderGate, proofs, weak self] in
            let out = await Self.loadFast(job.key, rank, shelf, source, fetch, fastNetwork, decoderGate, proofs, trace)
            guard !Task.isCancelled else { return }
            self?.finishedFast(sk, out)
        }
    }

    private func finishedLegacy(_ job: TileQueue.Job, _ out: Loaded) {
        tasks[job] = nil
        let rank = queue.rank(of: job) ?? 0
        switch out {
        case let .tile(blob, decoded):
            if decoded { counts.network += 1; counts.decoded += 1 } else { counts.disk += 1 }
            counts.bytes += blob.bytes
            if queue.finish(job, .tile, now: clock()) {
                onTrace?(TraceEvent(time: clock(), source: sources[job.source].source.name, key: job.key, kind: .ready))
                ready.append((job, blob, rank)); arrived()
            }
        case .empty:
            counts.empty += 1
            if queue.finish(job, .empty, now: clock()) {
                onTrace?(TraceEvent(time: clock(), source: sources[job.source].source.name, key: job.key, kind: .ready))
                ready.append((job, nil, rank)); arrived()
            }
        case .failed:
            counts.failed += 1
            onTrace?(TraceEvent(time: clock(), source: sources[job.source].source.name, key: job.key, kind: .failed))
            _ = queue.finish(job, .failed, now: clock())
        case let .busy(seconds):
            counts.failed += 1
            onTrace?(TraceEvent(time: clock(), source: sources[job.source].source.name, key: job.key, kind: .failed))
            _ = queue.finish(job, .busy(seconds), now: clock())
        }
        pump()
        // (what waited for this one goes on without it, also on a map that stands still)
        if !isBusy { arrived() }
    }

    private func finishedFast(_ sk: SharedKey, _ out: Loaded) {
        guard let load = sharedLoads.removeValue(forKey: sk) else { return }
        let now = clock()
        var counted = false
        var notify = false
        for job in load.subscribers {
            if let isLocal = jobLane.removeValue(forKey: job) {
                if isLocal { localRunning = max(0, localRunning - 1) } else { netRunning = max(0, netRunning - 1) }
            }
            let rank = queue.rank(of: job) ?? 0
            switch out {
            case let .tile(blob, decoded):
                if !counted {
                    if decoded { counts.network += 1; counts.decoded += 1 } else { counts.disk += 1 }
                    counts.bytes += blob.bytes
                    counted = true
                }
                if queue.finish(job, .tile, now: now) {
                    onTrace?(TraceEvent(time: now, source: sources[job.source].source.name, key: job.key, kind: .ready))
                    ready.append((job, blob, rank)); notify = true
                }
            case .empty:
                if !counted { counts.empty += 1; counted = true }
                if queue.finish(job, .empty, now: now) {
                    onTrace?(TraceEvent(time: now, source: sources[job.source].source.name, key: job.key, kind: .ready))
                    ready.append((job, nil, rank)); notify = true
                }
            case .failed:
                if !counted { counts.failed += 1; counted = true }
                onTrace?(TraceEvent(time: now, source: sources[job.source].source.name, key: job.key, kind: .failed))
                _ = queue.finish(job, .failed, now: now)
            case let .busy(seconds):
                if !counted { counts.failed += 1; counted = true }
                onTrace?(TraceEvent(time: now, source: sources[job.source].source.name, key: job.key, kind: .failed))
                _ = queue.finish(job, .busy(seconds), now: now)
            }
        }
        if notify { arrived() }
        pump()
        if !isBusy { arrived() }
    }

    private nonisolated enum Loaded: Sendable { case tile(TileBlob, decoded: Bool), empty, failed, busy(Double) }

    @concurrent private nonisolated static func loadLegacy(_ key: TileKey, _ shelf: TileShelf, _ source: any TileSource, _ fetch: @escaping Fetch, _ network: TileGate, _ decoders: TileGate, _ proofs: TileProofs, _ trace: (@Sendable (TraceEvent) -> Void)?) async -> Loaded {
        let emit: @Sendable (TraceEvent.Kind) -> Void = { kind in
            if let trace { trace(TraceEvent(time: ProcessInfo.processInfo.systemUptime, source: source.name, key: key, kind: kind)) }
        }
        switch shelf.read(key, isMapped: source.isMapped) {
        case let .tile(blob): emit(.diskHit); return .tile(blob, decoded: false)
        case .empty, .broken: emit(.diskEmpty); return .empty
        case nil: break
        }
        do {
            if let data = source.inside(key) {
                emit(.bundled)
                emit(.decodeQueued)
                let blob = try await decoders.run {
                    emit(.decodeBegin)
                    let b = try source.decode(data, key)
                    emit(.decodeEnd)
                    return b
                }
                let loaded = keep(blob, key, shelf, isMapped: source.isMapped)
                emit(.diskWritten)
                return loaded
            }
            guard let url = try await source.url(key) else { return .empty }
            emit(.netQueued)
            let (data, status) = try await network.run {
                emit(.netBegin)
                let r = try await fetch(url)
                emit(.netEnd(status: r.1, bytes: r.0.count))
                return r
            }
            if source.empty.contains(status) {
                guard await proofs.holds(source.proof(key), fetch) else { source.refused(key); return .failed }
                shelf.write(key, nil)
                emit(.diskWritten)
                return .empty
            }
            guard status == 200, data.count <= largest else { return .failed }
            // (once it is here it is decoded and kept, wanted or not)
            let blob: TileBlob?
            emit(.decodeQueued)
            do {
                blob = try await decoders.run(always: true) {
                    emit(.decodeBegin)
                    let b = try source.decode(data, key)
                    emit(.decodeEnd)
                    return b
                }
            } catch let e where !(e is CancellationError) {
                // (a tile that cannot be read is the same one again in a minute: it is left out for a day, not loaded over and over)
                shelf.write(key, nil, isBroken: true)
                emit(.diskWritten)
                return .empty
            }
            let loaded = keep(blob, key, shelf, isMapped: source.isMapped)
            emit(.diskWritten)
            return loaded
        } catch let e as Busy { return .busy(e.seconds) } catch { return .failed }
    }

    @concurrent private nonisolated static func loadFast(_ key: TileKey, _ rank: Float, _ shelf: TileShelf, _ source: any TileSource, _ fetch: @escaping Fetch, _ network: HostNetworkGate, _ decoders: PriorityGate, _ proofs: TileProofs, _ trace: (@Sendable (TraceEvent) -> Void)?) async -> Loaded {
        let emit: @Sendable (TraceEvent.Kind) -> Void = { kind in
            if let trace { trace(TraceEvent(time: ProcessInfo.processInfo.systemUptime, source: source.name, key: key, kind: kind)) }
        }
        switch shelf.read(key, isMapped: source.isMapped) {
        case let .tile(blob): emit(.diskHit); return .tile(blob, decoded: false)
        case .empty, .broken: emit(.diskEmpty); return .empty
        case nil: break
        }
        do {
            if let data = source.inside(key) {
                emit(.bundled)
                emit(.decodeQueued)
                let blob = try await decoders.run(rank: rank) {
                    emit(.decodeBegin)
                    let b = try source.decode(data, key)
                    emit(.decodeEnd)
                    return b
                }
                let loaded = keepFast(blob, key, shelf, isMapped: source.isMapped)
                emit(.diskWritten)
                return loaded
            }
            guard let url = try await source.url(key) else { return .empty }
            emit(.netQueued)
            let host = url.host ?? ""
            let (data, status) = try await network.run(host: host, rank: rank) {
                emit(.netBegin)
                let r = try await fetch(url)
                emit(.netEnd(status: r.1, bytes: r.0.count))
                return r
            }
            if source.empty.contains(status) {
                guard await proofs.holds(source.proof(key), fetch) else { source.refused(key); return .failed }
                shelf.writeAsync(key, nil)
                emit(.diskWritten)
                return .empty
            }
            guard status == 200, data.count <= largest else { return .failed }
            // (once it is here it is decoded and kept, wanted or not)
            let blob: TileBlob?
            emit(.decodeQueued)
            do {
                blob = try await decoders.run(rank: rank, always: true) {
                    emit(.decodeBegin)
                    let b = try source.decode(data, key)
                    emit(.decodeEnd)
                    return b
                }
            } catch let e where !(e is CancellationError) {
                shelf.writeAsync(key, nil, isBroken: true)
                emit(.diskWritten)
                return .empty
            }
            let loaded = keepFast(blob, key, shelf, isMapped: source.isMapped)
            emit(.diskWritten)
            return loaded
        } catch let e as Busy { return .busy(e.seconds) } catch { return .failed }
    }

    private nonisolated static func keepFast(_ blob: TileBlob?, _ key: TileKey, _ shelf: TileShelf, isMapped: Bool) -> Loaded {
        if isMapped { return keep(blob, key, shelf, isMapped: true) }
        shelf.writeAsync(key, blob)
        return blob.map { .tile($0, decoded: true) } ?? .empty
    }

    /// Writes it, and goes on with the file where that may be read from: what is mapped from the disk the system can take back at any time, what was just decoded it cannot.
    private nonisolated static func keep(_ blob: TileBlob?, _ key: TileKey, _ shelf: TileShelf, isMapped: Bool) -> Loaded {
        shelf.write(key, blob)
        guard let blob else { return .empty }
        if isMapped, case let .tile(kept) = shelf.read(key, isMapped: true) { return .tile(kept, decoded: true) }
        return .tile(blob, decoded: true)
    }
}

/// Whether a service answers at all, asked every few minutes. Coalesces concurrent checks for the same URL.
actor TileProofs {
    private var known: [URL: (holds: Bool, until: Date)] = [:]
    private var inFlight: [URL: Task<Bool, Never>] = [:]

    func holds(_ url: URL?, _ fetch: @escaping TileFeed.Fetch) async -> Bool {
        guard let url else { return true }
        if let k = known[url], k.until > Date() { return k.holds }
        if let task = inFlight[url] { return await task.value }
        let task = Task { (try? await fetch(url))?.1 == 200 }
        inFlight[url] = task
        let holds = await task.value
        inFlight[url] = nil
        known[url] = (holds, Date().addingTimeInterval(holds ? 300 : 20))
        return holds
    }
}

/// Lets a few through at a time, in the order they came (legacy gate).
actor TileGate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ n: Int) { free = n }

    /// - Parameter always: also for a task that is cancelled by now
    nonisolated func run<T: Sendable>(always: Bool = false, _ work: @Sendable () async throws -> T) async throws -> T {
        await enter()
        do {
            if !always { try Task.checkCancellation() }
            let out = try await work()
            await leave()
            return out
        } catch {
            await leave()
            throw error
        }
    }

    private func enter() async {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
    }
    private func leave() { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
}

/// Priority-ordered concurrency gate with cancellation-safe wakeups.
actor PriorityGate {
    private var free: Int
    private var nextID: UInt64 = 0
    private var waiting: [(id: UInt64, rank: Float, cont: CheckedContinuation<Bool, Never>)] = []
    init(_ n: Int) { free = max(1, n) }

    nonisolated func run<T: Sendable>(rank: Float, always: Bool = false, _ work: @Sendable () async throws -> T) async throws -> T {
        let ok = await enter(rank: rank, always: always)
        guard ok else { throw CancellationError() }
        do {
            if !always { try Task.checkCancellation() }
            let out = try await work()
            await leave()
            return out
        } catch {
            await leave()
            throw error
        }
    }

    private func enter(rank: Float, always: Bool) async -> Bool {
        if !always, Task.isCancelled { return false }
        if free > 0 { free -= 1; return true }
        let id = nextID
        nextID &+= 1
        if always {
            return await withCheckedContinuation { cont in
                if free > 0 { free -= 1; cont.resume(returning: true) } else { waiting.append((id, rank, cont)) }
            }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if Task.isCancelled {
                    cont.resume(returning: false)
                } else if free > 0 {
                    free -= 1
                    cont.resume(returning: true)
                } else {
                    waiting.append((id, rank, cont))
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

    private func leave() {
        if let best = waiting.indices.min(by: { (waiting[$0].rank, waiting[$0].id) < (waiting[$1].rank, waiting[$1].id) }) {
            let w = waiting.remove(at: best)
            w.cont.resume(returning: true)
        } else {
            free += 1
        }
    }
}

/// Priority-ordered network gate that respects both global and per-host concurrency caps for polite HTTP/2 multiplexing.
actor HostNetworkGate {
    private var totalLimit: Int
    private var activeTotal = 0
    private var activeHost: [String: Int] = [:]
    private var nextID: UInt64 = 0
    private var waiting: [(id: UInt64, host: String, rank: Float, cont: CheckedContinuation<Bool, Never>)] = []

    init(total: Int) { totalLimit = max(1, total) }

    func setLimit(_ limit: Int) {
        totalLimit = max(1, limit)
        drain()
    }

    private func cap(for host: String) -> Int {
        let perHost = host == "3d.geo.admin.ch" ? 16 : 8
        return min(totalLimit, perHost)
    }

    private func canRun(_ host: String) -> Bool {
        activeTotal < totalLimit && (activeHost[host] ?? 0) < cap(for: host)
    }

    nonisolated func run<T: Sendable>(host: String, rank: Float, _ work: @Sendable () async throws -> T) async throws -> T {
        let ok = await enter(host: host, rank: rank)
        guard ok else { throw CancellationError() }
        do {
            try Task.checkCancellation()
            let out = try await work()
            await leave(host: host)
            return out
        } catch {
            await leave(host: host)
            throw error
        }
    }

    private func enter(host: String, rank: Float) async -> Bool {
        if Task.isCancelled { return false }
        if canRun(host) {
            activeTotal += 1
            activeHost[host, default: 0] += 1
            return true
        }
        let id = nextID
        nextID &+= 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if Task.isCancelled {
                    cont.resume(returning: false)
                } else if canRun(host) {
                    activeTotal += 1
                    activeHost[host, default: 0] += 1
                    cont.resume(returning: true)
                } else {
                    waiting.append((id, host, rank, cont))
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

    private func leave(host: String) {
        activeTotal = max(0, activeTotal - 1)
        let n = (activeHost[host] ?? 1) - 1
        if n <= 0 { activeHost[host] = nil } else { activeHost[host] = n }
        drain()
    }

    private func drain() {
        while activeTotal < totalLimit {
            var bestIdx: Int?
            for i in waiting.indices where canRun(waiting[i].host) {
                if let b = bestIdx {
                    if (waiting[i].rank, waiting[i].id) < (waiting[b].rank, waiting[b].id) { bestIdx = i }
                } else {
                    bestIdx = i
                }
            }
            guard let i = bestIdx else { break }
            let w = waiting.remove(at: i)
            activeTotal += 1
            activeHost[w.host, default: 0] += 1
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
        var written: Set<TileKey> = []
        var gen: UInt64 = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func read(_ k: TileKey) -> TileShelf.Kept? { state.withLock { $0.pending[k]?.kept } }
    func has(_ k: TileKey) -> Bool { state.withLock { $0.pending[k] != nil || $0.written.contains(k) } }

    func stage(_ k: TileKey, _ kept: TileShelf.Kept) -> UInt64 {
        state.withLock { s in
            s.gen &+= 1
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

    func forget(_ k: TileKey) {
        state.withLock { s in _ = s.written.remove(k) }
    }
}

/// The decoded tiles of one source on the disk. An empty file: there is nothing there; one of a single byte: it could not be read.
nonisolated final class TileShelf: Sendable {
    enum Kept: Sendable { case tile(TileBlob), empty, broken }

    private struct State {
        var index: Set<TileKey> = []
        var indexReady = false
        var dirReady = false
        var written = 0
    }

    private let folder: URL, limit: Int
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let journal: ShelfJournal
    /// How long "there is nothing" is believed, seconds: a service sometimes says so in passing.
    private static let emptyFor = 14 * 86400.0, brokenFor = 86400.0

    init(folder: URL, name: String, version: Int, limit: Int) {
        self.folder = folder.appending(path: "\(name)-\(version)", directoryHint: .isDirectory)
        self.limit = limit
        self.journal = ShelfJournal.forFolder(self.folder)
        let myFolder = self.folder
        let mine = myFolder.lastPathComponent
        if FileManager.default.fileExists(atPath: myFolder.path) {
            // Existing warm cache: scan keys off the main thread so lookups avoid ENOENT syscalls.
            Task.detached(priority: .userInitiated) { [weak self] in
                var found: Set<TileKey> = []
                if let names = try? FileManager.default.contentsOfDirectory(atPath: myFolder.path) {
                    found.reserveCapacity(names.count)
                    for n in names { if let k = Self.parseKey(n) { found.insert(k) } }
                }
                let scanned = found
                self?.state.withLock { s in
                    s.index.formUnion(scanned)
                    s.indexReady = true
                    s.dirReady = true
                }
            }
        } else {
            // Cold cache: folder does not exist yet, so index is immediately known empty.
            state.withLock { $0.indexReady = true }
        }
        // (what an older version of the app wrote goes, not in the frame that asks for this)
        Task.detached(priority: .utility) {
            for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                where old.lastPathComponent.hasPrefix(name + "-") && old.lastPathComponent != mine && Int(old.lastPathComponent.dropFirst(name.count + 1)) != nil {
                try? FileManager.default.removeItem(at: old)
            }
        }
    }

    private static func parseKey(_ name: String) -> TileKey? {
        var parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let l = Int(parts.removeFirst()), let x = Int(parts.removeFirst()), let y = Int(parts.removeFirst()) else { return nil }
        return TileKey(l, x, y)
    }

    private func file(_ k: TileKey) -> URL { folder.appending(path: "\(k.level)-\(k.x)-\(k.y)", directoryHint: .notDirectory) }

    /// Fast O(1) cache presence hint: true = known on disk or staged, false = known absent, nil = scan still running.
    func isOnDisk(_ k: TileKey) -> Bool? {
        if journal.has(k) { return true }
        return state.withLock { s in s.indexReady ? s.index.contains(k) : nil }
    }

    func read(_ k: TileKey, isMapped: Bool = false) -> Kept? {
        if let staged = journal.read(k) { return staged }
        let skip = !journal.has(k) && state.withLock { s in s.indexReady && !s.index.contains(k) }
        if skip { return nil }
        let file = file(k)
        // (mapped, the disk would be read where the bytes are first looked at: on the main thread, in a frame)
        guard let data = try? Data(contentsOf: file, options: isMapped ? .alwaysMapped : []) else {
            journal.forget(k)
            _ = state.withLock { $0.index.remove(k) }
            return nil
        }
        let at = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
        if data.count < 2 {
            return Date().timeIntervalSince(at) < (data.isEmpty ? Self.emptyFor : Self.brokenFor) ? (data.isEmpty ? .empty : .broken) : nil
        }
        guard let blob = try? TileBlob(data) else {
            try? FileManager.default.removeItem(at: file)
            journal.forget(k)
            _ = state.withLock { $0.index.remove(k) }
            return nil
        }
        // (the date says when it was last of use: the oldest go first)
        if Date().timeIntervalSince(at) > 86400 { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path) }
        return .tile(blob)
    }

    /// Synchronous write (used by legacy mode).
    func write(_ k: TileKey, _ blob: TileBlob?, isBroken: Bool = false) {
        writeNow(k, blob, isBroken: isBroken)
    }

    /// Non-blocking write: immediately visible via `journal`, persisted atomically on a background utility task.
    func writeAsync(_ k: TileKey, _ blob: TileBlob?, isBroken: Bool = false) {
        let kept: Kept = blob.map(Kept.tile) ?? (isBroken ? .broken : .empty)
        let gen = journal.stage(k, kept)
        _ = state.withLock { $0.index.insert(k) }
        Task.detached(priority: .utility) { [self] in
            self.writeNow(k, blob, isBroken: isBroken)
            self.journal.complete(k, gen: gen)
        }
    }

    private func writeNow(_ k: TileKey, _ blob: TileBlob?, isBroken: Bool) {
        let needDir = state.withLock { !$0.dirReady }
        if needDir {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            state.withLock { $0.dirReady = true }
        }
        try? (blob?.data ?? Data(count: isBroken ? 1 : 0)).write(to: file(k), options: .atomic)
        let full = state.withLock { s -> Bool in
            s.index.insert(k)
            s.written += blob?.bytes ?? 0
            guard s.written > limit / 10 else { return false }
            s.written = 0
            return true
        }
        if full { tidy() }
    }

    /// Takes the oldest away once there is too much, down to four fifths.
    private func tidy() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []).map { url in
            let v = try? url.resourceValues(forKeys: keys)
            return (url: url, size: v?.fileSize ?? 0, at: v?.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        var removed: [TileKey] = []
        for f in files.sorted(by: { $0.at < $1.at }) where total > limit / 5 * 4 {
            try? FileManager.default.removeItem(at: f.url)
            if let k = Self.parseKey(f.url.lastPathComponent) { removed.append(k) }
            total -= f.size
        }
        if !removed.isEmpty {
            let gone = removed
            for k in gone { journal.forget(k) }
            state.withLock { s in for k in gone { s.index.remove(k) } }
        }
    }
}
