import Foundation
import Synchronization

/// The engine in the app: answers questions as the server does, with the server's live data (apps/web/src/engine-worker.ts and apps/web/src/local-engine.ts in the web app).
/// Loads the timetable and pieces of the map from the server's `client/` as they are needed, and keeps them for the time without it.
actor LocalEngine {
    /// The server's `client/release.json`.
    struct Release: Codable, Equatable, Sendable { var format: Int, release: String, trips: String, feed: String }
    enum Answer: Equatable, Sendable {
        /// `isLive`: with the server's live data, not by the timetable alone.
        case done(Data, isLive: Bool), refused(Int, String)
        /// Something is missing that cannot be had now.
        case none
        /// Only the server can answer this.
        case servers
        /// There is no live data: only by the timetable (`alone`).
        case noLive
    }
    struct Failure: Error {
        var why: String, isBroken = false
        init(_ why: String) {
            self.why = why
        }
        init(_ r: EngineReply) {
            switch r { case .failed(let s): why = s; case .broken: (why, isBroken) = (
                    "it broke",
                    true
                ); default: why = "\(r)" }
        }
    }
    /// What it is made of; the tests bring their own.
    struct Parts: Sendable {
        var server: URL
        /// Where its files are kept.
        var folder: URL
        var format: Int
        /// With the folder of a release, its name and its file `base`; without that file nil when it is needed.
        var open: @Sendable (URL, String, Data?) throws -> (any EngineCore)?
        var get: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
        var clock: @Sendable () -> Double = { AppClock.shared.steadyNow }
        /// There is memory for it now.
        var hasRoom: @Sendable () -> Bool = { true }
        /// There is storage for what it unpacks. (Without, it would keep all of that in memory.)
        var hasStorage: @Sendable () -> Bool = { true }
        /// So long after the last question it gives back what it can.
        var restS = 5.0
    }

    static let liveS = 25.0, liveOldS = 60.0, noLiveS = 15.0, checkS = 30 * 60.0, againS = 60.0, shortS = 60.0
    /// The live data of a question that had to wait for others may be a little older than when it was asked; and without a server it is not waited for long.
    static let liveLastS = 90.0, aloneS = 0.7
    static let atOnce = 24, rounds = 40, filesMost = 4000, filesSpare = 500

    private let queue = DispatchSerialQueue(label: "kante.engine", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let parts: Parts
    private let ready = Mutex(false)
    /// Questions can be asked.
    nonisolated var isReady: Bool { ready.withLock { $0 } }

    private var core: (any EngineCore)?, release: Release?
    private var isWanted = false, opening: Task<Void, Never>?, checkedAt = -Double.infinity
    private var live = (at: -Double.infinity, etag: "", isThere: false)
    /// How many times it was opened. (What waits for the server holds this, not the engine, which would keep its memory.)
    private var times = 0
    /// The server has files for it, or did not say.
    private var mayOpen = true
    private var refreshing: Task<Bool, Never>?
    private var preparing: Task<Void, Never>?, resting: Task<Void, Never>?
    /// When iOS last said that memory is short.
    private var shortAt = -Double.infinity
    private var coming: [String: Task<Data, any Error>] = [:]
    /// The question it is at.
    private var working: Task<Answer, Never>?

    /// Tells each time that questions can be asked from now on.
    nonisolated let opens: AsyncStream<Void>
    private let tellOpen: AsyncStream<Void>.Continuation

    init(_ parts: Parts) {
        self.parts = parts
        (opens, tellOpen) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    // MARK: Open or not

    /// The app is in front: it is got ready. In the background it is given up, with its memory: iOS ends the apps with much of it first.
    func isInFront(_ on: Bool) async {
        isWanted = on
        if on {
            // (not asked each time what a server has that has nothing for it, nor while it is open)
            if mayOpen && core == nil || parts.clock() - checkedAt > Self.checkS { open() }
            return
        }
        preparing?.cancel()
        working?.cancel()
        await inTurn { if !self.isWanted { self.close() } }
    }
    /// The phone has too little memory: it gives back what it can, and is closed until the app comes to the front again if that was not enough.
    func memoryIsShort() async {
        guard core != nil else { return }
        let isAgain = parts.clock() - shortAt < Self.shortS
        shortAt = parts.clock()
        if isAgain { return await isInFront(false) }
        preparing?.cancel()
        working?.cancel()
        await inTurn { self.rest() }
    }
    private func rest() {
        if case .broken = core?.rest() { broke() }
    }
    private func restSoon() {
        resting?.cancel()
        resting = Task {
            guard (try? await Task.sleep(for: .seconds(parts.restS))) != nil else { return }
            // (a question may have come while it waited for its turn)
            await inTurn { if !Task.isCancelled { self.rest() } }
        }
    }

    private func close() {
        resting?.cancel()
        ready.withLock { $0 = false }
        (core, live) = (nil, (-.infinity, "", false))
    }
    private func open() {
        guard opening == nil else { return }
        opening = Task {
            await start()
            opening = nil
        }
    }
    /// It should be open but is not, for want of a connection perhaps: tried again, once a minute; where the server has nothing for it, as rarely as a new
    /// release is looked for.
    func again(atOnce: Bool = false) {
        if isWanted, core == nil,
           parts.clock() - checkedAt > (!mayOpen ? Self.checkS : atOnce ? 0 : Self.againS) { open() }
    }
    /// It is not to be relied on any more: a new one.
    private func broke() {
        close()
        // (nor is what it unpacked)
        if let release { unkeep(release) }
        if isWanted { open() }
    }

    private func start() async {
        checkedAt = parts.clock()
        mayOpen = true
        guard let next = await newest() else { return }
        guard next.format == parts.format, next.release.wholeMatch(of: #/[0-9a-f]{16}/#) != nil else {
            mayOpen = false
            return await inTurn { self.close() }
        }
        if next == release, core != nil { return }
        guard core != nil || parts.hasRoom() else { return }
        // What it unpacked another time is enough; if that is no good after all, once more with the file.
        var isDone = false
        for isKept in [true, false] where !isDone {
            if isKept, !FileManager.default.fileExists(atPath: kept(next).path(percentEncoded: false)) { continue }
            // (what is on its way still comes when the app leaves the screen, for the next time; nothing is begun)
            guard isWanted else { return }
            guard isKept || parts.hasStorage() else { return mayOpen = false }
            let base = isKept ? nil : try? await file("base", of: next, within: 180)
            guard isKept || base != nil else { return }
            await inTurn {
                guard self.isWanted else { return isDone = true }
                // (it may have become less while the file came)
                guard self.parts.hasRoom() else { return isDone = true }
                // (never two of them in memory)
                self.close()
                do {
                    self.core = try self.parts.open(self.folder(next), next.release, base)
                    guard self.core != nil else { return self.unkeep(next) }
                    (self.release, self.times, isDone) = (next, self.times + 1, true)
                    self.ready.withLock { $0 = true }
                } catch {
                    if base != nil { self.drop("base", of: next) }
                    self.unkeep(next)
                }
            }
        }
        // (a timetable that is no good is not loaded again soon: that is 14 MB each time)
        guard isDone else { return mayOpen = false }
        guard core != nil else { return }
        tellOpen.yield()
        try? JSONEncoder().encode(next).write(to: parts.folder.appending(path: "release.json"), options: Self.safely)
        tidy(next)
    }
    /// The newest release there is (one of format 0: the server has none), or the one of last time when it does not answer.
    private func newest() async -> Release? {
        if let (data, r) = try? await parts.get(request("client/release.json", 6)) {
            // (what is no release is the page of a network that wants a sign-in)
            if r.statusCode == 200, let now = try? JSONDecoder().decode(Release.self, from: data) { return now }
            if r.statusCode == 404 { return Release(format: 0, release: "", trips: "", feed: "") }
        }
        return (try? Data(contentsOf: parts.folder.appending(path: "release.json")))
            .flatMap { try? JSONDecoder().decode(
                Release.self,
                from: $0
            ) }
    }

    // MARK: Questions

    /// - Parameter alone: the server does not answer, so by the timetable alone where there is no live data
    /// - Parameter began: told when it is this question's turn
    func ask(
        _ method: String,
        _ request: Data,
        alone: Bool,
        began: @Sendable () -> Void = {}
    ) async -> Answer {
        preparing?.cancel()
        resting?.cancel()
        defer { restSoon() }
        if parts.clock() - checkedAt > Self.checkS { open() }
        guard isReady else { return .none }
        // (without the server there is hardly any live data either: not waited for long)
        if alone { _ = await Within.seconds(Self.aloneS) { await self.freshLive() } } else {
            guard await freshLive() else { return .noLive }
        }
        // (its turn may come when the app has left the screen, or the live data has gone or is too old)
        return await inTurn {
            guard self.isWanted else { return .none }
            began()
            if self.live.isThere, self.parts.clock() - self.live.at > Self.liveLastS, !self.noLive() { return .none }
            return self.live.isThere || alone ? await self.answer(method, request) : .noLive
        }
    }
    /// Loads and works out ahead what a trip from or to the places of a `PlanRequest` needs. A question stops it.
    func prepare(_ request: Data) {
        preparing?.cancel()
        guard isReady else { return }
        resting?.cancel()
        preparing = Task {
            defer { if !Task.isCancelled { restSoon() } }
            _ = await freshLive()
            await inTurn { if !Task.isCancelled { _ = await self.answer("Prepare", request) } }
        }
    }

    private func answer(_ method: String, _ request: Data) async -> Answer {
        let work = Task { await workOut(method, request) }
        working = work
        defer { working = nil }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
    private func workOut(_ method: String, _ request: Data) async -> Answer {
        guard let core, let release else { return .none }
        for _ in 0 ..< Self.rounds {
            if Task.isCancelled { break }
            switch core.ask(method, request) {
            case .done(let d): return .done(d, isLive: live.isThere)
            case .refused(let code, let said): return .refused(code, said)
            case .wants(let names) where !names.contains("server"):
                do { try await load(names, of: release, into: core) } catch {
                    if (error as? Failure)?.isBroken == true { broke(); return .none }
                    core.giveUp()
                    return .none
                }
            case .broken: broke(); return .none
            case .wants: core.giveUp(); return .servers
            default: core.giveUp(); return .none
            }
        }
        core.giveUp()
        return .none
    }
    private func load(_ names: [String], of release: Release, into core: any EngineCore) async throws {
        var got: [String: Data] = [:], left = names[...]
        try await withThrowingTaskGroup(of: (String, Data?).self) { group in
            func next() {
                if let name = left.popFirst() { group.addTask { (name, try await self.piece(name, of: release)) } }
            }
            for _ in 0 ..< Self.atOnce { next() }
            for try await (name, data) in group { got[name] = data; next() }
        }
        for name in names {
            let said = core.add(name, got[name])
            if case .done = said { continue }
            if !Self.isOfNow(name) { drop(name, of: release) }
            throw Failure(said)
        }
    }

    // One question after the other: the engine has one set of loaded pieces.
    private var isTaken = false, line: [CheckedContinuation<Void, Never>] = []
    private func inTurn<T>(_ body: () async -> T) async -> T {
        if isTaken { await withCheckedContinuation { line.append($0) } } else { isTaken = true }
        defer { if line.isEmpty { isTaken = false } else { line.removeFirst().resume() } }
        return await body()
    }

    // MARK: Live data

    /// The delays and all that, not older than a minute. False: they cannot be had.
    private func freshLive() async -> Bool {
        let age = parts.clock() - live.at
        if age < (live.isThere ? Self.liveS : Self.noLiveS) { return live.isThere }
        let fresh = refreshing ?? Task {
            defer { refreshing = nil }
            return await refresh()
        }
        refreshing = fresh
        // (not waited for while those there are hardly older)
        return live.isThere && age < Self.liveOldS ? true : await fresh.value
    }
    private func refresh() async -> Bool {
        guard core != nil else { return false }
        let was = times
        var asked = request("live/now", 4)
        if live.isThere { asked.setValue(live.etag, forHTTPHeaderField: "If-None-Match") }
        let answer = await Self.got(asked, parts), came = answer?.at ?? parts.clock()
        return await inTurn {
            guard let core = self.core, self.times == was else { return false } // (another one meanwhile)
            if let answer, answer.said.statusCode == 200 {
                // (the server's clock now: what it said, and the time since then)
                let now = answer.said.value(forHTTPHeaderField: "Date")
                    .flatMap { try? Date($0, strategy: Self.httpDate).timeIntervalSince1970 }
                    .map { $0 + self.parts.clock() - came }
                switch core.live(answer.data, now: now) {
                case .done:
                    self.live = (came, answer.said.value(forHTTPHeaderField: "ETag") ?? "", true)
                    return true
                case .broken:
                    self.broke()
                    return false
                default: break
                }
            } else if answer?.said.statusCode == 304, self.live.isThere {
                self.live.at = came
                return true
            } else if (answer?.said.statusCode ?? 500) >= 500, self.live.isThere,
                      self.parts.clock() - self.live.at < Self.liveOldS
            {
                return true // (one request that failed does not take away what is not old yet)
            }
            guard self.noLive() else { return false }
            self.live.at = self.parts.clock()
            // Perhaps the server has another timetable by now.
            if self.parts.clock() - self.checkedAt > 60 { self.open() }
            return false
        }
    }
    /// From here on the timetable alone. False: it broke over that.
    private func noLive() -> Bool {
        if live.isThere, case .broken = core?.live(nil, now: nil) {
            broke()
            return false
        }
        live = (-.infinity, "", false)
        return true
    }
    /// What the server said and when it came: a long question may keep the engine from it for a while, and it is not newer for that.
    @concurrent private nonisolated static func got(_ r: URLRequest, _ parts: Parts) async
        -> (data: Data, said: HTTPURLResponse, at: Double)?
    {
        guard let (data, said) = try? await parts.get(r) else { return nil }
        return (data, said, parts.clock())
    }
    private static let httpDate = Date.VerbatimFormatStyle(
        format: "\(weekday: .abbreviated), \(day: .twoDigits) \(month: .abbreviated) \(year: .defaultDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits) GMT",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian)
    )
    .parseStrategy

    // MARK: Files

    /// (which parts of the map there are tells where one was: not to be read while the phone is locked)
    #if os(iOS)
        private static let safely: Data.WritingOptions = [.atomic, .completeFileProtection]
    #else
        private static let safely: Data.WritingOptions = .atomic
    #endif

    /// What the server said of itself last.
    nonisolated var meta: Data? { try? Data(contentsOf: parts.folder.appending(path: "meta")) }
    nonisolated func keep(meta: Data) {
        try? FileManager.default.createDirectory(at: parts.folder, withIntermediateDirectories: true)
        try? meta.write(to: parts.folder.appending(path: "meta"), options: Self.safely)
    }

    private func request(_ path: String, _ timeout: Double) -> URLRequest {
        URLRequest(
            url: parts.server.appending(path: path),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
    }
    private static func isOfNow(_ name: String) -> Bool {
        name.hasPrefix("live/") || name.hasPrefix("occupancy/")
    }
    private func folder(_ r: Release) -> URL {
        parts.folder.appending(path: r.release)
    }
    private func place(_ name: String, of r: Release) -> URL {
        folder(r).appending(path: "\(name).bin")
    }
    /// What the engine unpacks, in files of its own (`base.kept`, `few.kept`, `step-free.kept`): the timetable as everybody has it, so that iOS may
    /// read on in them while the phone is locked.
    private func kept(_ r: Release) -> URL {
        folder(r).appending(path: "base.kept")
    }
    private func unkeep(_ r: Release) {
        for f in (try? FileManager.default.contentsOfDirectory(at: folder(r), includingPropertiesForKeys: nil)) ?? []
            where ["kept", "sum"].contains(f.pathExtension) { try? FileManager.default.removeItem(at: f) }
    }
    private func drop(_ name: String, of r: Release) {
        try? FileManager.default.removeItem(at: place(name, of: r))
    }

    /// nil: there is none (of what changes with the day; a release has all of its files).
    private func piece(_ name: String, of release: Release) async throws -> Data? {
        guard Self.isOfNow(name) else { return try await file(name, of: release) }
        guard live.isThere else { return nil }
        guard let (data, r) = try? await parts.get(request(name.hasPrefix("live/") ? name : "live/\(name)", 20)) else {
            try Task.checkCancellation()
            live.at = -.infinity // (whether there is any live data still is found out before the next question)
            throw Failure("\(name): not to be had")
        }
        if r.statusCode == 404 { return nil }
        guard r.statusCode == 200 else { throw Failure("\(name): \(r.statusCode)") }
        return data
    }
    /// What is on its way still comes when the question is called off: the next one is likely to need it.
    private func file(_ name: String, of release: Release, within s: Double = 30) async throws -> Data {
        let at = place(name, of: release)
        if let kept = try? Data(contentsOf: at) {
            // (when it was used last, for `tidy`: to the day)
            var at = at
            if let used = try? at.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(used) > 86400
            {
                var now = URLResourceValues()
                now.contentModificationDate = Date()
                try? at.setResourceValues(now)
            }
            return kept
        }
        let load = coming[at.path] ?? Task {
            defer { coming[at.path] = nil }
            let (data, r) = try await parts.get(request("client/\(release.release)/\(name).bin", 20))
            guard r.statusCode == 200 else { throw Failure("\(name): \(r.statusCode)") }
            // (a full disk only means that it is loaded again)
            try? FileManager.default.createDirectory(
                at: at.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: at, options: Self.safely)
            return data
        }
        coming[at.path] = load
        guard let data = await Within.seconds(s, { await load.result })
        else { throw Failure("\(name): not waited for") }
        return try data.get()
    }
    /// Other releases go, and of very many pieces of the map those not used for the longest time.
    private func tidy(_ now: Release) {
        let files = FileManager.default
        for f in (try? files.contentsOfDirectory(at: parts.folder, includingPropertiesForKeys: nil)) ?? [] where ![
            now.release,
            "release.json",
            "meta"
        ].contains(f.lastPathComponent) { try? files.removeItem(at: f) }
        var all: [(URL, Date)] = []
        let walk = files.enumerator(at: folder(now), includingPropertiesForKeys: [.contentModificationDateKey])
        while let f = walk?.nextObject() as? URL {
            guard f.pathExtension == "bin", f.lastPathComponent != "base.bin" else { continue }
            let used = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            all.append((f, used ?? .distantPast))
        }
        guard all.count > Self.filesMost else { return }
        for (f, _) in all.sorted(by: { $0.1 < $1.1 })
            .prefix(all.count - Self.filesMost + Self.filesSpare) { try? files.removeItem(at: f) }
    }
}
