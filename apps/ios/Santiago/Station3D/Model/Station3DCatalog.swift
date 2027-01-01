import Foundation

/// Which stations have a 3D model (some 235) and which only a layout (platforms, tracks and stairs as mapped, some
/// 1,800): the lists of the deployed web app (`stations3d/index.js`, `stations3d/layouts/index.js`). A copy is built in
/// for the first start; a newer one is fetched once a week and kept on disk.
///
/// `modelKey(for:)` takes the engine's station id ("st:Parentch:1:sloid:7000"), a UIC number ("8507000"), a key or a
/// station's name; `viewKey(for:)` also gives the layout ("rail-8500016") of a station without a model.
nonisolated enum Station3DCatalog {
    static let baseURL = URL(string: "https://justmycode37.github.io/Santiago-de-Claude/stations3d/")!

    struct Entry: Codable, Hashable, Sendable, Identifiable {
        let key: String
        let name: String
        /// The main station's number.
        let uic: String
        var id: String { key }
    }

    struct Lists: Codable, Sendable {
        var models: [Entry] = []
        /// Every stop that belongs to a modelled complex → the model's key.
        var uics: [String: String] = [:]
        /// The stations with a layout.
        var layouts: [String] = []
    }

    /// The lists with their look-ups.
    final class Index: Sendable {
        let lists: Lists
        let keys: Set<String>
        let layouts: Set<String>
        private let names: [String: String]
        init(_ lists: Lists) {
            self.lists = lists
            keys = Set(lists.uics.values)
            layouts = Set(lists.layouts)
            names = Dictionary(
                lists.models.map { (Station3DCatalog.fold($0.name), $0.key) },
                uniquingKeysWith: { a, _ in a }
            )
        }
        func key(named name: String) -> String? {
            guard let model = Station.model(name) else { return nil }
            return names[model.folded] ?? model.keys.first(where: keys.contains)
        }
    }

    /// The lists, read from disk by whoever needs them first.
    final class Shelf: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Index?
        private let read: @Sendable () -> Lists
        init(read: @escaping @Sendable () -> Lists) {
            self.read = read
        }

        var index: Index {
            lock.withLock {
                if let current { return current }
                let i = Index(read())
                current = i
                return i
            }
        }
        /// The lists if they are read by now: for the main actor, which does not wait for them.
        var ready: Index? {
            guard lock.try() else { return nil }
            defer { lock.unlock() }
            return current
        }
        /// Reads them, off the main actor, before something on it needs them.
        @concurrent func warm() async {
            _ = index
        }
        func put(_ i: Index) {
            lock.withLock { current = i }
        }
    }
    private static let shelf = Shelf { read(refreshedFile) ?? bundled() }

    static var index: Index { shelf.index }
    static var ready: Index? { shelf.ready }
    static func warm() async {
        await shelf.warm()
    }

    static var entries: [Entry] { index.lists.models }

    static func uic(of stationID: String) -> String? {
        Station.uic(of: stationID)
    }

    /// The model's key for a station id, UIC number, model key or name; nil when the station has no model.
    static func modelKey(for station: String, in i: Index = Station3DCatalog.index) -> String? {
        if i.keys.contains(station) { return station }
        if let u = uic(of: station) { return i.lists.uics[u] }
        return i.key(named: station)
    }

    static func hasModel(stationID: String) -> Bool {
        modelKey(for: stationID) != nil
    }

    /// The key of a station's layout ("rail-8500016"), for a station without a model.
    static func layoutKey(for station: String) -> String? {
        guard let u = StationLayout.uic(ofKey: station) ?? uic(of: station),
              index.layouts.contains(u) else { return nil }
        return StationLayout.key(uic: u)
    }

    /// The model whose levels the map shows, or one of the few plans (`places.json`, which the map's engine reads too).
    static func levelsKey(for station: String) -> String? {
        modelKey(for: station) ?? layoutKey(for: station).flatMap { plansWithLevels.contains($0) ? $0 : nil }
    }
    private static let plansWithLevels: Set<String> = {
        let rows = MapFiles.own("app:stations3d/places.json").flatMap { try? JSONSerialization.jsonObject(with: $0) }
        return Set((rows as? [[Any]] ?? []).compactMap { $0.first as? String }.filter(StationLayout.isKey))
    }()

    /// What the 3D view can show of a station: its model, else its layout.
    static func viewKey(for station: String) -> String? {
        modelKey(for: station) ?? layoutKey(for: station)
    }

    static func entry(for station: String, in i: Index = Station3DCatalog.index) -> Entry? {
        guard let key = modelKey(for: station, in: i) else { return nil }
        return i.lists.models.first { $0.key == key }
    }

    static func fold(_ s: String) -> String {
        Station.model(s)?.folded ?? s
    }

    // MARK: - The lists

    private static func read(_ url: URL?) -> Lists? {
        guard let url, let data = try? Data(contentsOf: url), let l = try? JSONDecoder().decode(Lists.self, from: data),
              !l.uics.isEmpty else { return nil }
        return l
    }

    private static func bundled() -> Lists {
        let name = "station3d-index"
        var url = Bundle.main.url(forResource: name, withExtension: "json") ?? Bundle.main.url(
            forResource: name,
            withExtension: "json",
            subdirectory: "Data/Station3D"
        )
        #if DEBUG
            if url == nil,
               let dir = ProcessInfo.processInfo
                   .environment["SANTIAGO_RESOURCES"] { url = URL(fileURLWithPath: "\(dir)/Station3D/\(name).json") }
        #endif
        return read(url) ?? Lists()
    }

    /// (beside the stations' files)
    static let fileName = "index.json"
    private static var refreshedFile: URL { Station3DLoader.defaultDirectory.appendingPathComponent(fileName) }

    /// Reads the site's lists when ours are a week old. A model we have no name for yet is found by its number.
    @concurrent
    static func refresh(session: URLSession = .shared, maxAge: TimeInterval = 7 * 24 * 3600) async {
        let file = refreshedFile
        if let made = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           -made.timeIntervalSinceNow < maxAge { return }
        func get<T: Decodable>(_ path: String, _ type: T.Type) async -> T? {
            // (the lists have 16 kB)
            guard let (data, r) = try? await session.data(
                for: URLRequest(url: baseURL.appendingPathComponent(path)),
                upTo: 4 << 20
            ), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try? StationScriptPayload.decode(type, from: data)
        }
        guard let uics = await get("index.js", [String: String].self), let layouts = await get(
                  "layouts/index.js",
                  [String].self
              ),
              let lists = merged(uics: uics, layouts: layouts, into: index.lists),
              let data = try? JSONEncoder().encode(lists) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: file, options: .atomic)
        shelf.put(Index(lists))
    }

    /// The site's lists, checked: keys and numbers of the right form only (they become file names).
    static func merged(uics: [String: String], layouts: [String], into old: Lists) -> Lists? {
        func isUIC(_ s: String) -> Bool {
            s.range(of: #"^\d{7}$"#, options: .regularExpression) != nil
        }
        let uics = uics.filter { isUIC($0.key) && $0.value.range(
            of: #"^[a-z0-9][a-z0-9-]*$"#,
            options: .regularExpression
        ) != nil }
        guard !uics.isEmpty else { return nil }
        let keys = Set(uics.values)
        return Lists(models: old.models.filter { keys.contains($0.key) }, uics: uics, layouts: layouts.filter(isUIC))
    }
}
