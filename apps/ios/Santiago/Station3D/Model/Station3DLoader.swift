import Foundation

/// Loads station models, their 3D companions and the layouts of stations without a model: memory first, then the disk
/// cache, then the web app. A file on disk is used at once and fetched again in the background once it is a week old; the oldest go once there is
/// too much of it (one that is still used is never much older than a week).
nonisolated final class Station3DLoader: Sendable {
    static let shared = Station3DLoader()

    enum LoadError: LocalizedError, Equatable {
        case unknownStation
        case offline
        case download(String)
        var errorDescription: String? {
            switch self {
            case .unknownStation: String(localized: "There is no 3D model of this station.")
            case .offline: String(
                    localized: "The station's 3D model couldn't be loaded. Check your connection and try again."
                )
            case .download(let s): String(
                    localized: "The station's 3D model couldn't be loaded (\(s)). Try again in a moment."
                )
            }
        }
    }

    static let defaultDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(
            "stations3d",
            isDirectory: true
        )

    private struct Layout: Sendable { var model: Station3D.Model; var solid: Station3D.Solid }
    /// A file as it came, and what it says.
    private final class Read<Value: Sendable>: Sendable {
        let text: Data, value: Value
        init(_ text: Data, _ value: Value) {
            (self.text, self.value) = (text, value)
        }
    }
    /// A model whose station the rules have open. That reads both files once more, so it is done once: with the companion as soon as there is one.
    private actor Surveyed {
        let file: Read<Station3D.Model>
        private var last: (solid: Read<Station3D.Solid>?, model: Station3D.Model)?
        init(_ file: Read<Station3D.Model>) {
            self.file = file
        }

        func model(with solid: Read<Station3D.Solid>?) -> Station3D.Model {
            if let last, solid == nil || last.solid === solid { return last.model }
            var m = file.value
            m.solid = solid?.value
            m.rules = StationRules.open(
                model: String(decoding: file.text, as: UTF8.self),
                solid: solid.map { String(decoding: $0.text, as: UTF8.self) }
            )
            last = (solid, m)
            return m
        }
    }
    /// What is loaded or being loaded: a file asked for twice is read once. Few stations are kept in memory.
    private actor Memory<Value: Sendable> {
        // (a journey's stations are read ahead from the first on: too few here, and the first would be gone when it is opened)
        private var tasks = RecentValues<Task<Value, Error>>(limit: 6)
        private var loading: Set<String> = []
        func value(_ key: String,
                   _ make: @escaping @Sendable @concurrent () async throws -> Value) async throws -> Value
        {
            if let t = tasks[key] { return try await t.value }
            let t = Task { try await make() }
            tasks[key] = t
            loading.insert(key)
            defer { loading.remove(key) }
            do { return try await t.value } catch {
                if tasks[key] == t { tasks[key] = nil }
                throw error
            }
        }
        /// (what is being loaded stays: it is waited for)
        func letGo(keeping station: String?) {
            tasks.letGo { $0 == station || loading.contains($0) }
        }
    }
    /// The stations' companions, for their floors. Nobody waits long for them: a model is of use without.
    private actor Floors {
        private enum State { case loading, there(Read<Station3D.Solid>), failed(ContinuousClock.Instant) }
        private var states = RecentValues<State>(limit: 6)
        private var loading: Set<String> = []
        /// So long after it failed it is not asked for again.
        private static let again = Duration.seconds(20)

        func begin(_ key: String, _ make: @escaping @Sendable () async -> Read<Station3D.Solid>?) {
            switch states[key] {
            case .loading, .there: return
            case .failed(let at) where ContinuousClock.now - at < Self.again: return
            case .failed, nil: break
            }
            states[key] = .loading
            loading.insert(key)
            Task {
                let file = await make()
                loading.remove(key)
                states[key] = file.map { .there($0) } ?? .failed(.now)
            }
        }
        /// nil: not there, and `isComing` or not.
        func companion(_ key: String) -> (file: Read<Station3D.Solid>?, isComing: Bool) {
            switch states[key] {
            case .there(let s): (s, false)
            case .loading: (nil, true)
            case .failed, nil: (nil, false)
            }
        }
        func letGo(keeping station: String?) {
            let loading = loading
            states.letGo { $0 == station || loading.contains($0) }
        }
    }
    private let floors = Floors()
    /// So long the model waits for them.
    private static let floorWait = Duration.milliseconds(1500)
    private let models = Memory<Surveyed>()
    private let solids = Memory<Read<Station3D.Solid>>()
    private let layouts = Memory<Layout>()
    private let session: URLSession
    private let directory: URL
    private let maxAge: TimeInterval = 7 * 24 * 3600
    /// Bytes of one file (the largest, Bern's, has 0.6 MB).
    static let maxBytes = 16 << 20
    /// Bytes on disk.
    private let limit: Int
    /// Does what nobody waits for, in the background (a test does it when it likes).
    typealias Later = @Sendable (@escaping @Sendable () async -> Void) -> Void
    private let later: Later

    init(session: URLSession = .shared, directory: URL? = nil, limit: Int = 100 << 20,
         later: @escaping Later = { work in Task.detached(priority: .background) { await work() } })
    {
        self.session = session
        self.later = later
        self.limit = limit
        self.directory = directory ?? Self.defaultDirectory
    }

    /// Lets go of the stations in memory, but for one (its key). They are still on disk.
    func letGo(keeping station: String? = nil) async {
        await models.letGo(keeping: station)
        await solids.letGo(keeping: station)
        await layouts.letGo(keeping: station)
        await floors.letGo(keeping: station)
    }

    /// The walking model (`<key>.js`) of a station, with the floors of its companion where they can be had soon (else one that is asked for later has them); for "rail-<uic>" its layout, which has no walking graph.
    func model(_ key: String) async throws -> Station3D.Model {
        if StationLayout.isKey(key) { return try await layout(key).model }
        await floors.begin(key) { [self] in try? await companion(key) }
        let station = try await surveyed(key)
        let until = ContinuousClock.now + Self.floorWait
        var state = await floors.companion(key)
        while state.isComing, .now < until, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(30))
            state = await floors.companion(key)
        }
        return await station.model(with: state.file)
    }
    private func surveyed(_ key: String) async throws -> Surveyed {
        try await models.value(key) { [self] in
            try await Surveyed(load("\(key).js", key) { data in
                try Read(data, StationScriptPayload.decode(Station3D.Model.self, from: data, key: key))
            })
        }
    }

    /// A station that is drawn: its model with its floors, however long they take.
    func station(_ key: String) async throws -> (model: Station3D.Model, solid: Station3D.Solid) {
        if StationLayout.isKey(key) {
            let plan = try await layout(key)
            return (plan.model, plan.solid)
        }
        async let model = surveyed(key)
        async let floors = companion(key)
        let (station, file) = try await (model, floors)
        return (await station.model(with: file), file.value)
    }

    /// The 3D companion (`<key>.solid.js`) of a station.
    func solid(_ key: String) async throws -> Station3D.Solid {
        if StationLayout.isKey(key) { return try await layout(key).solid }
        return try await companion(key).value
    }
    private func companion(_ key: String) async throws -> Read<Station3D.Solid> {
        try await solids.value(key) { [self] in
            try await load("\(key).solid.js", key) { data in
                try Read(data, StationScriptPayload.decode(Station3D.Solid.self, from: data, key: key))
            }
        }
    }

    private func layout(_ key: String) async throws -> Layout {
        guard let uic = StationLayout.uic(ofKey: key) else { throw LoadError.unknownStation }
        return try await layouts.value(key) { [self] in
            try await load(StationLayout.pack(ofUic: uic), key) { data in
                var (model, solid) = try StationLayout.decode(data, uic: uic)
                model.rules = StationRules.open(layout: String(decoding: data, as: UTF8.self), uic: uic)
                return Layout(model: model, solid: solid)
            }
        }
    }

    /// A station's file as it is, for the map's engine, which reads it itself: "zurich.js", "zurich.solid.js", "layouts/85030.json".
    func file(_ path: String) async throws -> Data {
        let name = (path as NSString).lastPathComponent
        let key = path.hasPrefix("layouts/") ? "rail-\(name.prefix(5))00" : String(name.prefix { $0 != "." })
        return try await load(path, key) { data in
            // (a page of a captive portal, or half a file, is none)
            let first = data.first, last = data.last { $0 > UInt8(ascii: " ") }
            return first != UInt8(ascii: "<") && [UInt8(ascii: "}"), UInt8(ascii: ";")].contains(last) ? data : nil
        }
    }

    /// Reads a station's files ahead, so that its view opens at once.
    func preload(_ key: String) async {
        async let m = try? model(key)
        async let s = try? solid(key)
        _ = await (m, s)
    }

    /// A station's file from the disk cache, else the web app. Only what decodes as the station asked for is used and
    /// kept: a cached file that does not (a page a captive portal served, a cut-off download, numbers no station has) is
    /// deleted and fetched again.
    private func load<T: Sendable>(
        _ path: String,
        _ key: String,
        _ decode: @escaping @Sendable (Data) throws -> T?
    ) async throws -> T {
        guard Station3DCatalog.index.keys.contains(key) || StationLayout.isKey(key)
        else { throw LoadError.unknownStation }
        let file = directory.appendingPathComponent(path.replacingOccurrences(of: "/", with: "-"))
        if let data = try? Data(contentsOf: file) {
            if let value = try? decode(data) {
                let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    .map { -$0.timeIntervalSinceNow } ?? 0
                if age > maxAge { later { [self] in _ = try? await download(path, key, to: file, decode) } }
                Self.markUsed(file)
                return value
            }
            try? FileManager.default.removeItem(at: file)
        }
        return try await download(path, key, to: file, decode)
    }

    /// A file's date of access says when it was used last; that of its change stays the day it was downloaded.
    private static func markUsed(_ file: URL) {
        var file = file, now = URLResourceValues()
        now.contentAccessDate = Date()
        try? file.setResourceValues(now)
    }

    private func download<T: Sendable>(
        _ path: String,
        _ key: String,
        to file: URL,
        _ decode: @Sendable (Data) throws -> T?
    ) async throws -> T {
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(
            for: URLRequest(url: Station3DCatalog.baseURL.appendingPathComponent(path)),
            upTo: Self.maxBytes
        ) } catch let e as URLError where e.code != .cancelled { throw LoadError.offline }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { throw LoadError.unknownStation }
            if http.statusCode != 200 { throw LoadError.download("HTTP \(http.statusCode)") }
        }
        guard let value = try? decode(data) else { throw LoadError.offline }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        tidy(but: [file.lastPathComponent, "\(key).js", "\(key).solid.js"])
        return value
    }

    /// Takes away what was not used for the longest once there is too much, down to four fifths; never the files of the station
    /// that is being loaded, nor the lists of the stations.
    private func tidy(but names: Set<String>) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentAccessDateKey, .contentModificationDateKey],
            names = names.union([Station3DCatalog.fileName])
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys)
        )) ?? []).map { url in
            let v = try? url.resourceValues(forKeys: keys)
            return (
                url: url,
                size: v?.fileSize ?? 0,
                at: max(v?.contentAccessDate ?? .distantPast, v?.contentModificationDate ?? .distantPast)
            )
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        for f in files.sorted(by: { $0.at < $1.at })
            where total > limit / 5 * 4 && !names.contains(f.url.lastPathComponent)
        {
            // (another download may have taken it away already)
            try? FileManager.default.removeItem(at: f.url)
            total -= f.size
        }
    }
}
