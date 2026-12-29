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
        /// Only the server can answer this.
        case servers
    }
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
        var clock: @Sendable () -> Double = { AppClock.shared.steadyNow }
        /// There is memory for it now.
        var hasRoom: @Sendable () -> Bool = { true }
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
    }

    /// The app is in front: it is got ready. In the background it is given up, with its memory: iOS ends the apps with much of it first.
    func isInFront(_ on: Bool) {
        if on, session == nil {
            session = parts.session(try? Data(contentsOf: noted), parts.now)
        }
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
    }
    /// It should be open but is not, for want of a connection perhaps. `atOnce`: the phone has one again.
    func again(atOnce: Bool = false) {
        tell { $0.again(online: atOnce, $1) }
    }
    /// The engine may have fallen asleep since the place was chosen.
    func prepare(_ request: Data) {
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
            case .drop(let path): place(path).map { try? FileManager.default.removeItem(at: $0) }
            case .note(let what): Self.keep(what, at: noted)
            case .room: session.room(memory: parts.hasRoom(), storage: parts.hasStorage())
            case .said(let id, let answer): give(id, answer)
            case .state(let state): now(state)
            case .tidy(let release):
                // (looked up now: a newer release may be on its way)
                let folder = parts.folder,
                    there = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                Task.detached(priority: .utility) { Self.tidy(folder, release, there ?? []) }
            case .log(let what): parts.log(what)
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
        if state == .open {
            for signal in opening.values { signal.finish() }
            opening.removeAll()
        }
        tellState.yield(state)
    }

    // MARK: Files

    private func get(_ id: UInt64, _ path: String, _ etag: String, _ pauseS: Double, _ diskOnly: Bool) {
        Task { [weak asks = session] in
            let file = await fetched(path, etag, pauseS, diskOnly)
            // (one that ended has no use for it, and a new one counts from the start)
            guard let asks, session === asks else { return }
            tell { $0.got(id, file, $1) }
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
        if !etag.isEmpty { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        guard let at = place(path) else { return await Self.asked(r, parts) }
        let load = coming[path] ?? Task { [r] in
            defer { coming[path] = nil }
            return await Self.kept(at, or: r, parts)
        }
        coming[path] = load
        return await load.value
    }
    @concurrent private nonisolated static func kept(_ at: URL, or r: URLRequest, _ parts: Parts) async -> EngineFile {
        if let file = await onDisk(at) { return file }
        let file = await asked(r, parts)
        if file.code == 200 { keep(file.data, at: at) }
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
    @concurrent private nonisolated static func asked(_ r: URLRequest, _ parts: Parts) async -> EngineFile {
        do {
            let came = Mutex(parts.now)
            let (data, said) = try await parts.get(r) { came.withLock { $0 = parts.now } }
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
            return EngineFile(code: 0, data: Data())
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
    /// Whole or not at all. (A full disk only means that it is loaded again.)
    private nonisolated static func keep(_ data: Data, at: URL) {
        try? FileManager.default.createDirectory(at: at.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: at, options: safely)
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
            // (the lines are few, and are loaded all or not at all)
            guard f.pathExtension == "bin", f.lastPathComponent != "base.bin",
                  f.deletingLastPathComponent().lastPathComponent != "shapes" else { continue }
            let used = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            all.append((f, used ?? .distantPast))
        }
        guard all.count > filesMost else { return }
        for (f, _) in all.sorted(by: { $0.1 < $1.1 }).prefix(all.count - filesMost + filesSpare) {
            try? files.removeItem(at: f)
        }
    }
}
