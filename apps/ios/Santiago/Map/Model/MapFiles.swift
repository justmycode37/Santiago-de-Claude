import Foundation

/// The map's files on this phone, for tunnels, mountains and abroad. Which are kept, on which shelf and for how long, and which go when the app may
/// not know the position any more, is decided in Rust (engine/rust/crates/rules/src/map_files.rs). Here are the folders and the door to the network.
///
/// All that loads files of the map does it through `file`: what is there is not loaded again, and what two ask for at once is loaded once. A shelf is a
/// folder, a file has the date it was loaded, and an empty one says that there is no such tile. What comes with the app (`app:…`, a file of `data/`) is read from there.
nonisolated final class MapFiles: @unchecked Sendable {
    typealias Shelf = MapFilesWire.Shelf
    /// - Parameter since: only if it has changed since then; 304: it has not
    typealias Web = @concurrent @Sendable (_ url: URL, _ since: Date?) async throws -> (Data, Int)

    private let root: URL, others: [URL], web: Web, now: @Sendable () -> Date
    private let policy = MapFilesWire.policy(.init(located: true))
    /// The shelves that tell where somebody was. (Without the rules none is known to be harmless.)
    private let told: [Shelf] = MapFilesWire.policy(.init(located: false))?.forget
        ?? [.common, .seen, .journey, .place, .located]

    /// Of all that follows, and of what is moved or deleted on the shelves.
    private let lock = NSLock()
    /// The app may know the position. (Until it is said that it may not: what is loaded at the start is round the last one.)
    private var isLocated = true
    /// Its shelf is there, though nothing may lie on it.
    private var isMarked = false
    /// How often it was forgotten: what was asked for before does not come to its shelves any more.
    private var forgotten = 0
    private var loads: [String: Load] = [:]
    private var askedAgain: Set<String> = []
    /// (much at first: with the first file it is looked whether there is too much)
    private var written = Int.max / 2

    /// - Parameter others: folders with what was made of these files. They go with the shelves that tell of a place.
    init(root: URL, others: [URL] = [], now: @escaping @Sendable () -> Date = { Date() }, web: @escaping Web) {
        (self.root, self.others, self.now, self.web) = (root, others, now, web)
    }

    // MARK: Asked for

    private struct Found { var url: URL, data: Data, at: Date }

    /// On its way, for so many.
    private final class Load: @unchecked Sendable {
        var task: Task<(Data, Int), any Error>?
        var waiting = 1
    }

    /// The file and the service's answer; 204: there is no such tile.
    @concurrent func file(_ url: URL) async throws -> (Data, Int) {
        if url.scheme == "app" {
            let address = url.absoluteString
            if let own = Self.own(address) { return (own, 200) }
            // (the models of the stations come from the web app, and stay on the phone for a while)
            guard address.hasPrefix(Self.stations) else { return (Data(), 404) }
            do { return (try await Station3DLoader.shared.file(String(address.dropFirst(Self.stations.count))), 200) }
            catch Station3DLoader.LoadError.unknownStation { return (Data(), 404) }
        }
        let (isLocated, since) = lock.withLock { (self.isLocated, forgotten) }
        guard let kept = MapFilesWire.file(.init(address: url.absoluteString, located: isLocated))
        else { return try await web(url, nil) }
        guard let found = find(kept.name) else { return try await load(url, kept, since: since) }
        let age = now().timeIntervalSince(found.at)
        if age < 0 || age > Double(kept.oldAfterS), lock.withLock({ askedAgain.insert(kept.name).inserted }) {
            // (what the next one gets who asks for it; without a network the old one stays)
            Task.detached(priority: .utility) { [self] in
                _ = try? await load(url, kept, instead: found, since: since)
            }
        }
        return Self.answer(found.data)
    }

    private static let stations = "app:stations3d/"

    /// A file that came with the app, or its bytes from one to before another: `app:vehicles3d/sbb-ic2000.bin#0-4096`.
    static func own(_ address: String, in app: Bundle = .main) -> Data? {
        let parts = address.dropFirst("app:".count).split(separator: "#", maxSplits: 1),
            span = parts.count > 1 ? parts[1].split(separator: "-").compactMap { UInt64($0) } : []
        guard let path = parts.first, !path.contains(".."), let folder = app.resourceURL else { return nil }
        // (Xcode puts a file of the app's own folders beside all others)
        let file = [
            folder.appending(path: String(path)),
            folder.appending(path: folder.appending(path: String(path)).lastPathComponent)
        ]
        .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let file else { return nil }
        guard parts.count > 1 else { return try? Data(contentsOf: file) }
        guard span.count == 2, span[0] < span[1], let open = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? open.close() }
        guard (try? open.seek(toOffset: span[0])) != nil else { return nil }
        return try? open.read(upToCount: Int(span[1] - span[0]))
    }

    /// The file, if it is on the phone: nothing is loaded for it.
    func here(_ url: URL) -> Data? {
        let isLocated = lock.withLock { self.isLocated }
        return MapFilesWire.file(.init(address: url.absoluteString, located: isLocated)).flatMap { find($0.name)?.data }
    }

    private static func answer(_ data: Data) -> (Data, Int) {
        (data, data.isEmpty ? 204 : 200)
    }

    private func folder(_ shelf: Shelf) -> URL {
        root.appending(path: shelf.rawValue, directoryHint: .isDirectory)
    }
    private func find(_ name: String) -> Found? {
        for shelf in policy?.shelves ?? [] {
            let url = folder(shelf).appending(path: name, directoryHint: .notDirectory)
            if let at = Self.date(url), let data = try? Data(contentsOf: url) {
                return Found(url: url, data: data, at: at)
            }
        }
        return nil
    }
    private static func date(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// Whoever asks for what is on its way already waits for that; when nobody waits any more it is given up.
    private func load(_ url: URL, _ kept: MapFilesWire.Kept, instead old: Found? = nil,
                      since: Int) async throws -> (Data, Int)
    {
        let load = lock.withLock { () -> Load in
            if let l = loads[kept.name] { l.waiting += 1; return l }
            let l = Load()
            loads[kept.name] = l
            l.task = Task.detached(priority: old == nil ? .userInitiated : .utility) { [self] in
                defer { lock.withLock { end(l, kept.name) } }
                return try await fetch(url, kept, instead: old, since: since)
            }
            return l
        }
        guard let task = lock.withLock({ load.task }) else { throw CancellationError() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: {
            let isUnwanted = lock.withLock { () -> Bool in
                load.waiting -= 1
                if load.waiting == 0 { end(load, kept.name) }
                return load.waiting == 0
            }
            if isUnwanted { task.cancel() }
        }
    }
    private func end(_ load: Load, _ name: String) {
        if loads[name] === load { loads[name] = nil }
    }

    private func fetch(_ url: URL, _ kept: MapFilesWire.Kept, instead old: Found?,
                       since: Int) async throws -> (Data, Int)
    {
        // (it may have come between the look and the turn)
        if old == nil, let found = find(kept.name) { return Self.answer(found.data) }
        let (data, status) = try await web(url, old?.at)
        if let old, status == 304 {
            lock.withLock { touch(old.url) }
            return Self.answer(old.data)
        }
        let isNothing = policy?.nothing.contains(UInt32(max(0, status))) == true
        guard status == 200 || isNothing else { return (data, status) }
        let file = isNothing ? Data() : data
        put(file, kept.name, on: old.flatMap { Shelf(rawValue: $0.url.deletingLastPathComponent().lastPathComponent) }
            ?? kept.shelf, since: since)
        return Self.answer(file)
    }

    // MARK: The shelves

    /// Which tiles there are tells where somebody was: they are not to be read while the phone is locked. They can still come then: a journey is
    /// followed with the phone in the pocket.
    #if os(iOS)
        private static let safely: Data.WritingOptions = .completeFileProtectionUnlessOpen
    #else
        private static let safely: Data.WritingOptions = []
    #endif
    private static let new = "new-", left = "gone-"

    /// Makes the folder, which is in no backup. With it comes a sign that there may be something from before it (`gone`).
    func open() {
        lock.withLock { makeRoot() }
    }
    private func makeRoot() {
        let files = FileManager.default
        guard !files.fileExists(atPath: root.path) else { return }
        try? files.createDirectory(
            at: root.appending(path: Self.left + "before"),
            withIntermediateDirectories: true
        )
        #if !os(Linux)
            var values = URLResourceValues(), folder = root
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        #endif
    }
    private func names(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }
    private func touch(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: file.path)
    }

    /// Whole or not at all. On a full disk it is loaded again another time.
    private func put(_ data: Data, _ name: String, on shelf: Shelf, since: Int) {
        let fresh = root.appending(path: Self.new + UUID().uuidString)
        lock.withLock { makeRoot() }
        defer { try? FileManager.default.removeItem(at: fresh) }
        guard (try? data.write(to: fresh, options: Self.safely)) != nil else { return }
        let isTooMuch = lock.withLock { () -> Bool in
            guard since == forgotten || !told.contains(shelf) else { return false }
            let folder = folder(shelf)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            touch(fresh)
            guard rename(fresh.path, folder.appending(path: name).path) == 0 else { return false }
            written += data.count
            guard let most = policy?.trimAfterBytes, written >= most else { return false }
            written = 0
            return true
        }
        if isTooMuch { Task.detached(priority: .utility) { [self] in trim() } }
    }

    private func trim() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let held = (policy?.shelves ?? []).flatMap { shelf in
            ((try? FileManager.default.contentsOfDirectory(
                at: folder(shelf),
                includingPropertiesForKeys: Array(keys)
            )) ?? []).compactMap { f -> MapFilesWire.Held? in
                guard let v = try? f.resourceValues(forKeys: keys) else { return nil }
                return .init(bytes: v.fileSize ?? 0, name: f.lastPathComponent, shelf: shelf,
                             time: v.contentModificationDate?.timeIntervalSince1970 ?? 0)
            }
        }
        for g in MapFilesWire.trim(held) ?? [] {
            try? FileManager.default.removeItem(at: folder(g.shelf).appending(path: g.name))
        }
    }

    // MARK: Kept ahead

    /// All of these are to lie on a shelf of their own, and nothing else there. One after the other: the service is for everybody.
    /// - Parameter isDear: nothing is to be asked for now
    @concurrent func keep(_ wanted: [MapFilesWire.Wanted], on shelf: Shelf,
                          isDear: @Sendable () -> Bool = { false }) async -> MapFilesWire.Outcome
    {
        let since = lock.withLock { forgotten }, folder = folder(shelf)
        guard let policy else { return .failed }
        var failures = 0
        for w in wanted where !FileManager.default.fileExists(atPath: folder.appending(path: w.name).path) {
            guard !Task.isCancelled, let url = URL(string: w.address) else { return .failed }
            var here = find(w.name)?.data
            if here == nil {
                if isDear() { return .dear }
                let kept = MapFilesWire.Kept(name: w.name, oldAfterS: 0, shelf: shelf)
                let answer = try? await load(url, kept, since: since)
                if let answer, !policy.again.contains(UInt32(max(0, answer.1))) {
                    guard answer.1 == 200 || answer.1 == 204 else { continue }
                    here = answer.0
                }
            }
            // (it was there for another reason, or came for one)
            if let here, !FileManager.default.fileExists(atPath: folder.appending(path: w.name).path) {
                put(here, w.name, on: shelf, since: since)
            }
            if !FileManager.default.fileExists(atPath: folder.appending(path: w.name).path) {
                failures += 1
                if failures >= Int(policy.failures) { return .failed }
            }
        }
        guard failures == 0, !Task.isCancelled else { return .failed }
        let names = Set(wanted.map(\.name))
        lock.withLock {
            guard since == forgotten || !told.contains(shelf) else { return }
            let to = MapFilesWire.policy(.init(located: isLocated))?.leftovers.map { self.folder($0) }
            if let to { try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true) }
            for n in self.names(in: folder) where !names.contains(n) {
                let file = folder.appending(path: n)
                if let to, rename(file.path, to.appending(path: n).path) == 0 { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
        return .done
    }

    // MARK: Forgotten

    /// The app knows where they are.
    func located() {
        lock.withLock {
            isLocated = true
            guard !isMarked else { return }
            isMarked = true
            // (from here on something may tell of it)
            makeRoot()
            try? FileManager.default.createDirectory(at: folder(.located), withIntermediateDirectories: true)
        }
    }

    /// The app may not know the position any more: the shelves that tell of it leave their place at once and as a whole. `sweep` deletes them, now or
    /// at the next start.
    func forget() {
        lock.withLock {
            (isLocated, isMarked) = (false, false)
            forgotten += 1
            let files = FileManager.default,
                there = told.map { folder($0) }.filter { files.fileExists(atPath: $0.path) }
            // (before there were shelves, the others were there already)
            let isFirst = !files.fileExists(atPath: root.path)
            if isFirst { makeRoot() }
            for from in there + (isFirst || !there.isEmpty ? others : []) where files.fileExists(atPath: from.path) {
                let to = root.appending(path: Self.left + UUID().uuidString)
                if rename(from.path, to.path) != 0 { try? files.removeItem(at: from) }
            }
        }
    }

    /// What is left of shelves that went. Their empty folders stay, until what others kept of the map is cleared too (`cleared`).
    var gone: [String] { names(in: root).filter { $0.hasPrefix(Self.left) } }
    func sweep() {
        for n in gone {
            let folder = root.appending(path: n)
            for f in names(in: folder) { try? FileManager.default.removeItem(at: folder.appending(path: f)) }
        }
    }
    /// - Parameter before: `gone`, before that was begun: what was forgotten meanwhile is still to be cleared
    func cleared(_ before: [String]) {
        for n in before { try? FileManager.default.removeItem(at: root.appending(path: n)) }
    }
}

extension MapFiles {
    /// The app's. (Not among the caches, which iOS clears when it likes.)
    nonisolated static let shared = MapFiles(
        root: .applicationSupportDirectory.appending(path: "MapFiles"),
        others: before
    ) { url, since in
        #if DEBUG
            if UserDefaults.standard
                .bool(forKey: "santiago.map.offline") { throw URLError(.notConnectedToInternet) }
        #endif
        return try await load(url, since: since)
    }
    /// What versions before this one kept of the map in folders of their own: the world in 3D its tiles, and the map library its cache and packs.
    nonisolated static let before: [URL] = [
        .cachesDirectory.appending(path: "World"),
        .applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "").appending(path: ".mapbox")
    ]

    private nonisolated static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = nil // (they are kept on the shelves)
        c.timeoutIntervalForRequest = 20
        c.httpMaximumConnectionsPerHost = 6
        c.httpAdditionalHeaders = ["User-Agent": "MapClient/1.0"]
        return URLSession(configuration: c)
    }()
    private nonisolated static let httpDate = Date.VerbatimFormatStyle(
        format: "\(weekday: .abbreviated), \(day: .twoDigits) \(month: .abbreviated) \(year: .defaultDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits) GMT",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian)
    )
    /// - Parameter since: only if it has changed since then; 304: it has not
    @concurrent private nonisolated static func load(_ url: URL, since: Date?) async throws -> (Data, Int) {
        var ask = URLRequest(url: url)
        if let since { ask.setValue(since.formatted(httpDate), forHTTPHeaderField: "If-Modified-Since") }
        let (data, answer) = try await session.data(for: ask)
        return (data, (answer as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
