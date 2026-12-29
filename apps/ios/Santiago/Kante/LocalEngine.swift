import Foundation
import Synchronization

/// The engine in the app: answers questions as the server does, with the server's live data. What is to be done when is said by its session, the same in
/// every app (engine/rust/crates/client/src/session.rs); here are the network, and the files that are kept for the time without it.
actor LocalEngine {
    enum Answer: Equatable, Sendable {
        /// `isLive`: with the server's live data, not by the timetable alone.
        case done(Data, isLive: Bool), refused(Int, String)
        /// Something is missing that cannot be had now: a file, or live data (unless `alone`).
        case none
        /// The timetable is still on its way.
        case notYet
        /// All that is missing are the ways for few stairs and none.
        case noWays(Ways)
        /// Only the server can answer this.
        case servers
    }
    /// The ways for few stairs and none: `held`, they are missing and are not being loaded.
    enum Ways: Int, Sendable { case held, loading, there }
    /// `asleep`: nobody asked for a while; it has given its memory back, and opens with the next question.
    enum State: Int, Sendable { case closed, open, asleep }
    /// What it is made of; the tests bring their own.
    struct Parts: Sendable {
        var server: URL
        /// Where its files are kept.
        var folder: URL
        /// With what was noted at another start, and the time.
        var session: @Sendable (Data?, Int64) -> any EngineSession
        /// Asks the server, and tells when its answer begins to come.
        var get: @Sendable (URLRequest, @Sendable () -> Void) async throws -> (Data, HTTPURLResponse)
        /// The same for the timetable, and tells how much of it is here (0 to 1), where that is known.
        var getLarge: (@Sendable (URLRequest, @escaping @Sendable (Double) -> Void) async throws
            -> (Data, HTTPURLResponse))?
        var clock: @Sendable () -> Double = { AppClock.shared.steadyNow }
        /// There is memory for it now.
        var hasRoom: @Sendable () -> Bool = { true }
        /// There is too little for the next question, though it is open.
        var isShort: @Sendable () -> Bool = { false }
        /// There is storage for what it unpacks. (Without, it would keep all of that in memory.)
        var hasStorage: @Sendable () -> Bool = { true }
        /// Why it is not open, or did not answer.
        var log: @Sendable (String) -> Void = { _ in }

        var now: Int64 { Int64(clock() * 1000) }
    }

    private static let filesMost = 4000, filesSpare = 500, dayS = 86400.0

    private let queue = DispatchSerialQueue(label: "kante.engine", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let parts: Parts
    private let said = Mutex(State.closed)
    nonisolated var state: State { said.withLock { $0 } }
    /// Questions can be asked.
    nonisolated var isReady: Bool { state != .closed }
    /// Tells what it is from now on.
    nonisolated let states: AsyncStream<State>
    private let tellState: AsyncStream<State>.Continuation
    /// Whether it can answer, and why not.
    private let watch = Mutex(EngineWatch())
    nonisolated var stand: EngineStand { watch.withLock { $0.stand } }
    /// Tells that from now on (the last of it: what was between nobody needs).
    nonisolated let stands: AsyncStream<EngineStand>
    private let tellStand: AsyncStream<EngineStand>.Continuation
    /// Why it cannot say yet where the stairs are; nil: it can, or nobody has asked.
    nonisolated var ways: EngineStand? { watch.withLock { $0.ways } }
    /// Tells that from now on.
    nonisolated let waysNews: AsyncStream<EngineStand?>
    private let tellWays: AsyncStream<EngineStand?>.Continuation
    /// Who waits until it is open, or cannot be.
    private var patient: [UInt64: AsyncStream<Void>.Continuation] = [:]
    /// When the server was asked last because somebody waits; in seconds.
    private var triedAt = -Double.infinity
    /// In Low Data Mode too the timetable is loaded: somebody said so.
    private var mayLoad = false
    /// So are the ways without stairs, until the app ends.
    private var mayLoadWays = false

    /// The app has yet to say whether it opens it (`isInFront`): who asks without a server waits for that.
    private var isSoon = true, isNeeded = false
    private var pause: Task<Void, Never>?, early: [UInt64: AsyncStream<Void>.Continuation] = [:]
    private var session: (any EngineSession)?
    private var isGoing = false, waking: Task<Void, Never>?
    private var waiting: [UInt64: CheckedContinuation<Answer, Never>] = [:], ids: UInt64 = 0
    private var opening: [UInt64: AsyncStream<Void>.Continuation] = [:]
    private var coming: [String: Task<EngineFile, Never>] = [:]

    init(_ parts: Parts) {
        self.parts = parts
        (states, tellState) = AsyncStream.makeStream()
        (stands, tellStand) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        (waysNews, tellWays) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// The app is in front: it is got ready. In the background it is given up, with its memory: iOS ends the apps with much of it first.
    /// - Parameter leftAlone: it ended the app too often, and stays closed
    func isInFront(_ on: Bool, leftAlone: Bool = false) {
        // (there may be room now: a new one starts at once)
        if on, session != nil, !isReady, watch.withLock({ $0.lacksStorage }), parts.hasStorage() {
            dropSession()
        }
        if on, session == nil {
            session = parts.session(try? Data(contentsOf: noted), parts.now)
        }
        // (told again while it is open, nothing changes)
        if !on || !isReady { see { $0.front(on, leftAlone: leftAlone) } }
        tell { $0.front(on, $1) }
        for signal in early.values { signal.finish() }
        (isSoon, isNeeded, pause, early) = (false, false, nil, [:])
    }
    /// Before `isInFront`: so long goes by, unless somebody asks who has no server.
    func notYet(_ s: Double) async {
        isSoon = true
        guard !isNeeded else { return }
        let pause = Task { _ = try? await Task.sleep(for: .seconds(s)) }
        self.pause = pause
        await withTaskCancellationHandler { await pause.value } onCancel: { pause.cancel() }
    }
    /// The phone has too little memory: it gives back what it can, and is closed until the app comes to the front again if that was not enough.
    func memoryIsShort() {
        tell { $0.memoryIsShort($1) }
        // (told twice, it is closed)
        if state == .open, parts.isShort() { tell { $0.memoryIsShort($1) } }
    }
    /// It should be open but is not, for want of a connection perhaps. `atOnce`: the phone has one again.
    func again(atOnce: Bool = false) {
        tell { $0.again(online: atOnce, $1) }
    }
    /// Somebody wants it to try once more: there may be room for it by now. As at the start of the app.
    func startAgain() {
        guard state == .closed, stand != .away, !stand.isComing else { return }
        tell { $0.front(false, $1) }
        dropSession()
        triedAt = -.infinity
        isInFront(true)
    }
    private func dropSession() {
        for id in Array(waiting.keys) { give(id, .none) }
        session = nil
        see { $0.begins() }
    }
    /// In Low Data Mode: the timetable is loaded all the same, this once, and with it where the stairs are.
    func load() {
        mayLoad = true
        loadWays()
        again(atOnce: true)
    }
    /// The same for where the stairs are. The session asks for that with the next question that needs it.
    func loadWays() {
        mayLoadWays = true
        see { $0.loadsWays() }
    }

    private func see(_ what: (inout EngineWatch) -> Void) {
        let (old, new, waysWere, ways) = watch.withLock { w in
            let old = w.stand, ways = w.ways
            what(&w)
            return (old, w.stand, ways, w.ways)
        }
        if waysWere != ways { tellWays.yield(ways) }
        guard old != new else { return }
        tellStand.yield(new)
        guard !new.isComing else { return }
        for signal in patient.values { signal.finish() }
        patient = [:]
    }
    /// Waits while it is being opened or its timetable is on the way, at most `s` seconds. Where the server did not answer it is asked again, so often.
    /// - Returns: `ready`, or why there will be no answer now
    func comes(within s: Double, tries: Int = 1) async -> EngineStand {
        let end = parts.clock() + s
        var left = tries
        while !Task.isCancelled {
            // (before the page is drawn: who has no server does not wait for that)
            if isSoon { isNeeded = true; pause?.cancel() }
            if stand == .offline, left > 0, session != nil {
                left -= 1
                // (many ask at the same time, and again and again: what was asked just now is for all of them)
                let wait = min(Self.tryS - (parts.clock() - triedAt), end - parts.clock())
                if wait > 0 {
                    for _ in 0 ..< Int((wait * 10).rounded(.up)) where stand == .offline && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
                if stand == .offline, !Task.isCancelled, parts.clock() < end {
                    triedAt = parts.clock()
                    again(atOnce: true)
                    // (the session is told, and asks for the release beside this)
                    for _ in 0 ..< 20 where stand == .offline { try? await Task.sleep(for: .milliseconds(20)) }
                }
            }
            let rest = end - parts.clock()
            guard stand.isComing, rest > 0 else { break }
            ids += 1
            let id = ids, signal = AsyncStream<Void>.makeStream()
            patient[id] = signal.continuation
            let timer = Task {
                guard (try? await Task.sleep(for: .seconds(rest))) != nil else { return }
                signal.continuation.yield()
                signal.continuation.finish()
            }
            var events = signal.stream.makeAsyncIterator()
            let isOver = await events.next() != nil
            timer.cancel()
            patient[id] = nil
            // (it may have had another cause for a moment, and be on its way again: then there is still time)
            if isOver { break }
        }
        return stand
    }
    /// The server is not asked more often than this for those who wait (seconds).
    static let tryS = 5.0

    /// The engine may have fallen asleep since the place was chosen.
    func prepare(_ request: Data) {
        if state == .open, parts.isShort() { return }
        tell { $0.prepare(request, wakes: false, $1) }
    }

    /// - Parameter alone: the server does not answer, so by the timetable alone where there is no live data
    func ask(_ method: String, _ request: Data, alone: Bool,
             opened: AsyncStream<Void>.Continuation? = nil) async -> Answer
    {
        defer { opened?.finish() }
        ids += 1
        let id = ids
        if alone, isSoon {
            isNeeded = true
            pause?.cancel()
            let signal = AsyncStream<Void>.makeStream()
            early[id] = signal.continuation
            var events = signal.stream.makeAsyncIterator()
            _ = await events.next()
            early[id] = nil
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                guard session != nil, !Task.isCancelled else { return answer.resume(returning: .none) }
                if state == .open { opened?.finish() } else { opening[id] = opened }
                waiting[id] = answer
                // (closed, it leaves the question to the server)
                if state == .open, parts.isShort() { memoryIsShort() }
                tell { $0.ask(id, method, request, alone: alone, $1) }
            }
        } onCancel: { Task { await self.cancel(id) } }
    }
    private func cancel(_ id: UInt64) {
        guard waiting[id] != nil else { return }
        give(id, .none)
        tell { $0.cancel(id, $1) }
    }
    private func give(_ id: UInt64, _ answer: Answer) {
        opening.removeValue(forKey: id)?.finish()
        waiting.removeValue(forKey: id)?.resume(returning: answer)
    }

    /// Tells the session what happened, and does what follows from it.
    private func tell(_ what: (any EngineSession, Int64) -> Void) {
        guard let session else { return }
        what(session, parts.now)
        guard !isGoing else { return }
        isGoing = true
        Task { await go() }
    }
    private func go() async {
        waking?.cancel()
        while let session {
            switch session.next(parts.now) {
            case .wait(let till):
                isGoing = false
                see { $0.rests() }
                guard till >= 0 else { return }
                let ms = max(0, till - parts.now)
                waking = Task { [weak self] in
                    guard (try? await Task.sleep(for: .milliseconds(ms))) != nil else { return }
                    await self?.tell { _, _ in }
                }
                return
            // (what happened meanwhile is told first)
            case .more: await Task.yield()
            case .get(let id, let path, let etag, let pauseS, let diskOnly): get(id, path, etag, pauseS, diskOnly)
            case .drop(let path):
                see { $0.drops(path) }
                place(path).map { try? FileManager.default.removeItem(at: $0) }
            case .note(let what): Self.keep(what, at: noted)
            case .room:
                let memory = parts.hasRoom(), storage = parts.hasStorage()
                see { $0.room(memory: memory, storage: storage) }
                session.room(memory: memory, storage: storage)
            case .said(let id, let answer):
                if case .noWays(let ways) = answer { see { $0.waysAre(ways) } }
                give(id, answer)
            case .state(let state): now(state)
            case .ways(let ways): see { $0.waysAre(ways) }
            case .tidy(let release):
                // (looked up now: a newer release may be on its way)
                let folder = parts.folder,
                    there = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                Task.detached(priority: .utility) { Self.tidy(folder, release, there ?? []) }
            case .log(let what):
                // (it was full only while the timetable was unpacked)
                if what.hasSuffix("too little storage is free") { see { $0.room(memory: true, storage: false) } }
                parts.log(what)
            case .ended:
                self.session = nil
                now(.closed)
                for id in waiting.keys { give(id, .none) }
            }
        }
        isGoing = false
    }
    private func now(_ state: State) {
        said.withLock { $0 = state }
        if state != .closed { mayLoad = false }
        see { $0.now(state) }
        if state == .open {
            for signal in opening.values { signal.finish() }
            opening.removeAll()
        }
        tellState.yield(state)
    }

    // MARK: Files

    private func get(_ id: UInt64, _ path: String, _ etag: String, _ pauseS: Double, _ diskOnly: Bool) {
        // (one for what is kept here loads nothing: that it is not here is no news)
        if !diskOnly {
            latest[path] = id
            see { $0.asks(path) }
        }
        gets += 1
        Task { [weak asks = session] in
            defer { gets -= 1 }
            let file = await fetched(path, etag, pauseS, diskOnly)
            // (one that ended has no use for it, and a new one counts from the start)
            guard let asks, session === asks else { return }
            // (only where it could be kept, not `notKept`: else it would be loaded again and again)
            let isNews = diskOnly ? file.code == 200 : latest[path] == id
            if !diskOnly, isNews { latest[path] = nil }
            let isLate = isNews && EngineWatch.isBase(path) && file.code == 200 && watch.withLock { $0.isLate }
            // (one from before the app was away may end after it was asked for anew: how that ended says nothing any more)
            if isNews { see { $0.got(path, file) } }
            tell { $0.got(id, file, $1) }
            // (it had given up waiting for it: now it is kept here)
            if isLate { tell { $0.again(online: true, $1) } }
        }
    }
    private func fetched(_ path: String, _ etag: String, _ pauseS: Double, _ diskOnly: Bool) async -> EngineFile {
        // A private question cannot start or join a network fetch, even when a file is locked or missing.
        if diskOnly { return await Self.onDisk(place(path)) ?? EngineFile(code: 0, data: Data()) }
        var r = URLRequest(
            url: parts.server.appending(path: path),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: pauseS
        )
        r.allowsConstrainedNetworkAccess = Self.isSmall(path) || mayLoad && EngineWatch.isBase(path)
            || mayLoadWays && EngineWatch.isWays(path)
        if !etag.isEmpty { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        guard let at = place(path) else { return await Self.asked(r, parts) }
        var tells: (@Sendable (Double) -> Void)?
        if EngineWatch.isBase(path) {
            tells = { [weak self] part in Task { [weak self] in await self?.came(path, part) } }
        }
        // (these are only loaded to be kept, and are read from here)
        let isRead = EngineWatch.isWays(path) || path.contains("/shapes/")
        // (as the timetable: only a line on which nothing comes ends them)
        if isRead { tells = { _ in } }
        // (asked for again while it is on its way: the one download answers both)
        let load = coming[path] ?? Task<EngineFile, Never> { [r, tells] in
            defer { coming[path] = nil }
            return await Self.kept(at, or: r, parts, came: tells)
        }
        coming[path] = load
        return await load.value
    }
    /// How many files are asked for.
    private(set) var gets = 0
    /// The last request for each path that is on its way.
    private var latest: [String: UInt64] = [:]
    /// Nothing more happens by itself: the session waits, and no file is asked for. (What the tests wait for.)
    var isAtRest: Bool { !isGoing && gets == 0 }
    /// Nothing is on its way for it now.
    var isSettled: Bool { coming.isEmpty }
    private func came(_ path: String, _ part: Double) {
        // (told late, after the file itself)
        if coming[path] != nil { see { $0.came(part) } }
    }
    /// In Low Data Mode too: which release there is, and the delays of now.
    private nonisolated static func isSmall(_ path: String) -> Bool {
        path == EngineWatch.release || path == "live/now"
    }
    @concurrent private nonisolated static func kept(_ at: URL, or r: URLRequest, _ parts: Parts,
                                                     came: (@Sendable (Double) -> Void)?) async -> EngineFile
    {
        if let file = await onDisk(at) { return file }
        let file = await asked(r, parts, came: came)
        if file.code == 200, !keep(file.data, at: at) {
            parts.log("A file could not be kept")
            return EngineFile(code: EngineFile.notKept, data: file.data)
        }
        return file
    }
    @concurrent private nonisolated static func onDisk(_ at: URL?) async -> EngineFile? {
        if var at, let data = try? Data(contentsOf: at) {
            // (when it was used last, for `tidy`: to the day)
            if let used = try? at.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(used) > dayS
            {
                var now = URLResourceValues()
                now.contentModificationDate = Date()
                try? at.setResourceValues(now)
            }
            return EngineFile(code: 200, data: data)
        }
        return nil
    }
    /// (away from the engine's own thread: a long question may keep that busy, and what came is not newer for it)
    @concurrent private nonisolated static func asked(_ r: URLRequest, _ parts: Parts,
                                                      came part: (@Sendable (Double) -> Void)? = nil) async
        -> EngineFile
    {
        do {
            let came = Mutex(parts.now)
            let (data, said) = if let part, let large = parts.getLarge {
                try await large(r, part)
            } else { try await parts.get(r) { came.withLock { $0 = parts.now } } }
            let date = said.value(forHTTPHeaderField: "Date").flatMap { try? Date($0, strategy: httpDate) }
            return EngineFile(
                code: said.statusCode,
                data: data,
                etag: said.value(forHTTPHeaderField: "ETag") ?? "",
                date: date.map { Int64($0.timeIntervalSince1970) } ?? 0,
                came: came.withLock { $0 }
            )
        } catch {
            // (not which file: that tells where one is)
            parts.log("A file did not come: \((error as? URLError)?.code.rawValue ?? 0)")
            return EngineFile(
                code: 0,
                data: Data(),
                isHeldBack: (error as? URLError)?.networkUnavailableReason == .constrained
            )
        }
    }
    private static let httpDate = Date.VerbatimFormatStyle(
        format: "\(weekday: .abbreviated), \(day: .twoDigits) \(month: .abbreviated) \(year: .defaultDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits) GMT",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian)
    )
    .parseStrategy

    /// Which release it had last.
    private nonisolated var noted: URL { parts.folder.appending(path: "release.json") }
    /// Where a file of a release is kept; nil for the others.
    private func place(_ path: String) -> URL? {
        guard path.hasPrefix("client/"), path.dropFirst(7).contains("/") else { return nil }
        return parts.folder.appending(path: path.dropFirst(7))
    }

    /// (which parts of the map there are tells where one was: not to be read while the phone is locked. What the engine unpacks, `*.kept`, is the timetable
    /// as everybody has it, and iOS may read on in that.)
    #if os(iOS)
        private static let safely: Data.WritingOptions = [.atomic, .completeFileProtection]
    #else
        private static let safely: Data.WritingOptions = .atomic
    #endif
    /// Whole or not at all. False on a full disk: it is loaded again another time.
    @discardableResult
    private nonisolated static func keep(_ data: Data, at: URL) -> Bool {
        try? FileManager.default.createDirectory(at: at.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: at, options: safely)) != nil
    }

    /// What the server said of itself last.
    nonisolated var meta: Data? { try? Data(contentsOf: parts.folder.appending(path: "meta")) }
    nonisolated func keep(meta: Data) {
        Self.keep(meta, at: parts.folder.appending(path: "meta"))
    }

    /// Other releases go, and of very many pieces of the map those not used for the longest time.
    private nonisolated static func tidy(_ folder: URL, _ release: String, _ there: [URL]) {
        let files = FileManager.default
        for f in there
            where ![release, "release.json", "meta"].contains(f.lastPathComponent) { try? files.removeItem(at: f) }
        var all: [(URL, Date)] = []
        let walk = files.enumerator(
            at: folder.appending(path: release),
            includingPropertiesForKeys: [.contentModificationDateKey]
        )
        while let f = walk?.nextObject() as? URL {
            // (the lines and the ways without stairs are few, and are loaded all or not at all)
            guard f.pathExtension == "bin", f.lastPathComponent != "base.bin",
                  !["shapes", "footpaths"].contains(f.deletingLastPathComponent().lastPathComponent) else { continue }
            let used = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            all.append((f, used ?? .distantPast))
        }
        guard all.count > filesMost else { return }
        for (f, _) in all.sorted(by: { $0.1 < $1.1 }).prefix(all.count - filesMost + filesSpare) {
            try? files.removeItem(at: f)
        }
    }
}
