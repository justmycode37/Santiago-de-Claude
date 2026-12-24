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
    /// A tile takes long to decode: it is not to keep the others waiting.
    var isSlow: Bool { get }
    /// Answers that mean "there is nothing here".
    var empty: Set<Int> { get }
    /// A file that is always there. The service says 403 for "no such tile" and for "not now" alike: the first is only believed
    /// while this one is to be had.
    func proof(_ key: TileKey) -> URL?
    /// It was not to be had.
    func refused(_ key: TileKey)
    /// What the service would send, from the app itself: then nothing is asked of the network.
    func inside(_ key: TileKey) -> Data?
    /// nil: there is no such tile.
    func url(_ key: TileKey) async throws -> URL?
    /// Runs on a thread of its own. nil: there is nothing in it.
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob?
}

nonisolated extension TileSource {
    var limit: Int { 200_000_000 }
    var isMapped: Bool { false }
    var isSlow: Bool { false }
    var empty: Set<Int> { [204, 403, 404] }
    func proof(_ key: TileKey) -> URL? { nil }
    func refused(_ key: TileKey) {}
    func inside(_ key: TileKey) -> Data? { nil }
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

    static let uploads = 1_000_000
    /// No tile is nearly as large, bytes: what is comes from somebody else.
    private nonisolated static let largest = 40_000_000

    nonisolated let fetch: Fetch
    private let folder: URL, clock: () -> Double
    private var sources: [(shelf: TileShelf, source: any TileSource, take: Take)] = []
    private var queue = TileQueue()
    /// What is on its way, and who waits for it: two parts that want the same tile of the same service (the ground, the names and the trees all read
    /// the map's own) load and decode it once.
    private struct Load: Hashable { var shelf: String, key: TileKey }
    private var loads: [Load: (task: Task<Loaded, Never>, jobs: [TileQueue.Job])] = [:]
    private var ready: [(job: TileQueue.Job, blob: TileBlob?)] = []
    private var retry: Task<Void, Never>?, isPumping = false
    private let network = TileGate(6), decoders = TileGate(2), slow = TileGate(2), proofs = TileProofs()
    private(set) var counts = Counts()
    /// Something is ready: the world wants a frame.
    var arrived: () -> Void = {}

    init(folder: URL? = nil, clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, fetch: @escaping Fetch = TileFeed.web) {
        (self.fetch, self.clock) = (fetch, clock)
        self.folder = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "World", directoryHint: .isDirectory)
    }

    private nonisolated static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = nil // (kept decoded, by `TileShelf`)
        c.timeoutIntervalForRequest = 20
        c.httpMaximumConnectionsPerHost = 6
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

    /// - Parameter take: gets each tile that was wished for, once, in a frame. The part keeps it; the feed forgets it.
    /// - Returns: the number to wish with
    func add(_ source: any TileSource, take: @escaping Take) -> Int {
        sources.append((TileShelf(folder: folder, name: source.name, version: source.version, limit: source.limit), source, take))
        if source.isSlow { queue.slow.insert(sources.count - 1) }
        return sources.count - 1
    }

    /// What a part wants from now on and does not have: in place of what it wanted before.
    func want(_ source: Int, _ list: [TileQueue.Wish]) {
        // (what already waits to be handed over is not asked for again)
        let here = Set(ready.lazy.filter { $0.job.source == source }.map(\.job.key))
        queue.want(source, here.isEmpty ? list : list.filter { !here.contains($0.key) })
        cancel()
        // (after the frame, once for all parts)
        guard !isPumping else { return }
        isPumping = true
        Task { isPumping = false; pump() }
    }

    /// Nobody sees the world: nothing more is loaded for it.
    func rest() {
        queue.rest()
        cancel()
        retry?.cancel()
        retry = nil
    }

    /// Nobody waits for it any more: it is not loaded to its end.
    private func cancel() {
        for job in queue.unwanted {
            queue.cancelled(job)
            let what = Load(shelf: sources[job.source].shelf.name, key: job.key)
            guard var load = loads[what] else { continue }
            load.jobs.removeAll { $0 == job }
            if load.jobs.isEmpty { load.task.cancel() }
            loads[what] = load.jobs.isEmpty ? nil : load
        }
    }

    /// How many tiles the last frame was handed.
    private(set) var delivered = 0
    /// Hands over what is ready, in a frame. - Returns: whether there is more
    @discardableResult func deliver(_ most: Int = TileFeed.uploads) -> Bool {
        var bytes = 0, n = 0
        while n < ready.count, bytes == 0 || bytes + (ready[n].blob?.bytes ?? 0) <= most {
            let (job, blob) = ready[n]
            bytes += blob?.bytes ?? 0
            n += 1
            sources[job.source].take(job.key, blob)
        }
        ready.removeFirst(n)
        delivered = n
        return !ready.isEmpty
    }

    /// Something is being loaded, or waits to be handed over.
    var isBusy: Bool { !queue.running.isEmpty || !ready.isEmpty }

    /// It was asked for in vain, and has not come since. (It is asked for again.)
    func hasFailed(_ job: TileQueue.Job) -> Bool { queue.hasFailed(job) }

    /// After the network comes back.
    func again() { queue.again(); pump() }

    private func pump() {
        for job in queue.start(now: clock()) {
            let (shelf, source, _) = sources[job.source], what = Load(shelf: shelf.name, key: job.key), fetch = self.fetch, decoders = source.isSlow ? slow : decoders
            if loads[what] != nil { loads[what]?.jobs.append(job); continue }
            let task = Task { [network, proofs] in await Self.load(job.key, shelf, source, fetch, network, decoders, proofs) }
            loads[what] = (task, [job])
            Task { [weak self] in
                let out = await task.value
                // (given up in the meantime, and perhaps begun anew)
                guard let self, let load = loads[what], load.task == task else { return }
                loads[what] = nil
                finished(load.jobs, out)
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

    /// - Parameter jobs: all that waited for it
    private func finished(_ jobs: [TileQueue.Job], _ out: Loaded) {
        let outcome: TileQueue.Outcome, blob: TileBlob?
        // (something else can come in its place: that is asked for in a frame, and others may be on their way for long. Not after each further try.)
        var isNews = false
        switch out {
        case let .tile(b, decoded):
            if decoded { counts.network += 1; counts.decoded += 1 } else { counts.disk += 1 }
            counts.bytes += b.bytes
            (outcome, blob) = (.tile, b)
        case .empty:
            counts.empty += 1
            (outcome, blob) = (.empty, nil)
        case .failed:
            counts.failed += 1
            isNews = jobs.contains { !queue.hasFailed($0) }
            (outcome, blob) = (.failed, nil)
        case let .busy(seconds):
            counts.failed += 1
            (outcome, blob) = (.busy(seconds), nil)
        }
        for job in jobs where queue.finish(job, outcome, now: clock()) { ready.append((job, blob)); arrived() }
        pump()
        // (what waited for this one goes on without it, also on a map that stands still)
        if isNews || !isBusy { arrived() }
    }

    private nonisolated enum Loaded: Sendable { case tile(TileBlob, decoded: Bool), empty, failed, busy(Double) }

    @concurrent private nonisolated static func load(_ key: TileKey, _ shelf: TileShelf, _ source: any TileSource, _ fetch: Fetch, _ network: TileGate, _ decoders: TileGate, _ proofs: TileProofs) async -> Loaded {
        switch shelf.read(key, isMapped: source.isMapped) {
        case let .tile(blob): return .tile(blob, decoded: false)
        case .empty, .broken: return .empty
        case nil: break
        }
        do {
            if let data = source.inside(key) {
                return try await keep(decoders.run { try source.decode(data, key) }, key, shelf, isMapped: source.isMapped)
            }
            guard let url = try await source.url(key) else { return .empty }
            let (data, status) = try await network.run { try await fetch(url) }
            if source.empty.contains(status) {
                guard await proofs.holds(source.proof(key), fetch) else { source.refused(key); return .failed }
                shelf.write(key, nil)
                return .empty
            }
            guard status == 200, data.count <= largest else { return .failed }
            // (once it is here it is decoded and kept, wanted or not)
            let blob: TileBlob?
            do { blob = try await decoders.run(always: true) { try source.decode(data, key) } } catch let e where !(e is CancellationError) {
                // (a tile that cannot be read is the same one again in a minute: it is left out for a day, not loaded over and over)
                shelf.write(key, nil, isBroken: true)
                return .empty
            }
            return keep(blob, key, shelf, isMapped: source.isMapped)
        } catch let e as Busy { return .busy(e.seconds) } catch { return .failed }
    }

    /// Writes it, and goes on with the file where that may be read from: what is mapped from the disk the system can take back at any time, what was just decoded it cannot.
    private nonisolated static func keep(_ blob: TileBlob?, _ key: TileKey, _ shelf: TileShelf, isMapped: Bool) -> Loaded {
        shelf.write(key, blob)
        guard let blob else { return .empty }
        if isMapped, case let .tile(kept) = shelf.read(key, isMapped: true) { return .tile(kept, decoded: true) }
        return .tile(blob, decoded: true)
    }
}

/// Whether a service answers at all, asked every few minutes.
actor TileProofs {
    private var known: [URL: (holds: Bool, until: Date)] = [:]

    func holds(_ url: URL?, _ fetch: TileFeed.Fetch) async -> Bool {
        guard let url else { return true }
        if let k = known[url], k.until > Date() { return k.holds }
        let holds = (try? await fetch(url))?.1 == 200
        known[url] = (holds, Date().addingTimeInterval(holds ? 300 : 20))
        return holds
    }
}

/// Lets a few through at a time, in the order they came.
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

/// The decoded tiles of one source on the disk. An empty file: there is nothing there; one of a single byte: it could not be read.
nonisolated final class TileShelf: Sendable {
    enum Kept { case tile(TileBlob), empty, broken }

    /// Of its folder: the source's, with the version.
    let name: String
    private let folder: URL, limit: Int
    private let written = OSAllocatedUnfairLock(initialState: Int.max / 2)
    /// How long "there is nothing" is believed, seconds: a service sometimes says so in passing.
    private static let emptyFor = 14 * 86400.0, brokenFor = 86400.0

    init(folder: URL, name: String, version: Int, limit: Int) {
        self.name = "\(name)-\(version)"
        self.folder = folder.appending(path: self.name, directoryHint: .isDirectory)
        self.limit = limit
        // (what an older version of the app wrote goes, not in the frame that asks for this)
        let mine = self.folder.lastPathComponent
        Task.detached(priority: .utility) {
            for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                where old.lastPathComponent.hasPrefix(name + "-") && old.lastPathComponent != mine && Int(old.lastPathComponent.dropFirst(name.count + 1)) != nil {
                try? FileManager.default.removeItem(at: old)
            }
        }
    }

    private func file(_ k: TileKey) -> URL { folder.appending(path: "\(k.level)-\(k.x)-\(k.y)", directoryHint: .notDirectory) }

    func read(_ k: TileKey, isMapped: Bool = false) -> Kept? {
        let file = file(k)
        // (mapped, the disk would be read where the bytes are first looked at: on the main thread, in a frame)
        guard let data = try? Data(contentsOf: file, options: isMapped ? .alwaysMapped : []) else { return nil }
        let at = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
        if data.count < 2 {
            return Date().timeIntervalSince(at) < (data.isEmpty ? Self.emptyFor : Self.brokenFor) ? (data.isEmpty ? .empty : .broken) : nil
        }
        guard let blob = try? TileBlob(data) else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        // (the date says when it was last of use: the oldest go first)
        if Date().timeIntervalSince(at) > 86400 { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path) }
        return .tile(blob)
    }

    func write(_ k: TileKey, _ blob: TileBlob?, isBroken: Bool = false) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? (blob?.data ?? Data(count: isBroken ? 1 : 0)).write(to: file(k), options: .atomic)
        let full = written.withLock { n in
            n += blob?.bytes ?? 0
            guard n > limit / 10 else { return false }
            n = 0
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
        for f in files.sorted(by: { $0.at < $1.at }) where total > limit / 5 * 4 {
            try? FileManager.default.removeItem(at: f.url)
            total -= f.size
        }
    }
}
