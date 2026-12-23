import Foundation

/// Which stations have a 3D model, and loading them. The ten models (Bern, Europaplatz, Wankdorf, Brünnen Westside,
/// Bümpliz Nord, Zürich HB, Basel SBB, Luzern, Lausanne, Genève) are fetched from the deployed web app the first time
/// they are opened and kept on disk (`Caches/stations3d/`); the index of stop ids is built in, as
/// `stations3d/index.js` has it.
///
/// For the journey screens: `Station3DCatalog.hasModel(stationID:)` takes the engine's station id
/// ("st:Parentch:1:sloid:7000"), a UIC number ("8507000") or a station's name, and `modelKey(for:)` gives the model's
/// key for `Station3DScreen(stationID:)`.
nonisolated enum Station3DCatalog {
    static let baseURL = URL(string: "https://justmycode37.github.io/Santiago-de-Claude/stations3d/")!

    /// Every stop id that belongs to a modelled complex → the model's key (stations3d/index.js).
    static let index: [String: String] = [
        "8507000": "bern", "8507785": "bern", "8571357": "bern", "8576646": "bern", "8579748": "bern", "8579896": "bern",
        "8581351": "bern", "8588990": "bern",
        "8504108": "europaplatz", "8507082": "europaplatz", "8580939": "europaplatz",
        "8516161": "wankdorf", "8590129": "wankdorf", "8595543": "wankdorf",
        "8516154": "bruennen", "8582262": "bruennen",
        "8504489": "buempliz-nord", "8579523": "buempliz-nord",
        "8503000": "zurich", "8587348": "zurich", "8587349": "zurich", "8591067": "zurich", "8591367": "zurich",
        "8591368": "zurich",
        "8500010": "basel", "8500146": "basel", "8578143": "basel",
        "8505000": "luzern", "8508450": "luzern", "8508492": "luzern",
        "8501120": "lausanne", "8592050": "lausanne",
        "8501008": "geneve", "8587057": "geneve",
    ]

    /// The models, by key, with their names as the station is called and the main station's UIC number.
    struct Entry: Hashable, Sendable, Identifiable {
        let key: String
        let name: String
        let uic: String
        var id: String { key }
    }
    static let entries: [Entry] = [
        Entry(key: "bern", name: "Bern", uic: "8507000"),
        Entry(key: "europaplatz", name: "Bern Europaplatz", uic: "8504108"),
        Entry(key: "wankdorf", name: "Bern Wankdorf", uic: "8516161"),
        Entry(key: "bruennen", name: "Bern Brünnen Westside", uic: "8516154"),
        Entry(key: "buempliz-nord", name: "Bern Bümpliz Nord", uic: "8504489"),
        Entry(key: "zurich", name: "Zürich HB", uic: "8503000"),
        Entry(key: "basel", name: "Basel SBB", uic: "8500010"),
        Entry(key: "luzern", name: "Luzern", uic: "8505000"),
        Entry(key: "lausanne", name: "Lausanne", uic: "8501120"),
        Entry(key: "geneve", name: "Genève", uic: "8501008"),
    ]

    /// Other names the stations go by (folded: lower case, no accents), for lookups by name.
    private static let aliases: [String: String] = [
        "bern": "bern", "bern bahnhof": "bern", "berne": "bern", "bern hb": "bern", "bern hbf": "bern",
        "bern europaplatz": "europaplatz", "europaplatz": "europaplatz", "bern europaplatz bahnhof": "europaplatz",
        "bern wankdorf": "wankdorf", "wankdorf": "wankdorf", "bern wankdorf bahnhof": "wankdorf",
        "bern brunnen westside": "bruennen", "bern brunnen westside bahnhof": "bruennen", "brunnen westside": "bruennen",
        "bern bumpliz nord": "buempliz-nord", "bumpliz nord": "buempliz-nord",
        "zurich hb": "zurich", "zurich": "zurich", "zurich hauptbahnhof": "zurich", "zurich bahnhofquai hb": "zurich",
        "zurich bahnhofplatz hb": "zurich", "zurich bahnhofstrasse hb": "zurich",
        "basel sbb": "basel", "basel": "basel", "basel bahnhof sbb": "basel",
        "luzern": "luzern", "lucerne": "luzern", "luzern bahnhof": "luzern",
        "lausanne": "lausanne", "lausanne gare": "lausanne",
        "geneve": "geneve", "geneva": "geneve", "genf": "geneve", "geneve gare cornavin": "geneve", "geneve cornavin": "geneve",
        "ginevra": "geneve",
    ]

    /// "st:Parentch:1:sloid:7000" → "8507000"; a UIC number stays as it is; anything else nil.
    static func uic(of stationID: String) -> String? {
        let s = stationID.trimmingCharacters(in: .whitespaces)
        if let r = s.range(of: #"sloid:(\d{1,5})$"#, options: .regularExpression) {
            let digits = s[r].dropFirst("sloid:".count)
            if let n = Int(digits) { return String(8_500_000 + n) }
        }
        if s.count == 7, s.allSatisfy(\.isNumber) { return s }
        // "ch:1:sloid:7000:3:7" (a quay) or "8507000:0:7" style ids: the station part
        if let r = s.range(of: #"^85\d{5}"#, options: .regularExpression) { return String(s[r]) }
        return nil
    }

    /// The model's key for a station id, UIC number, model key or name; nil when the station has no model.
    static func modelKey(for stationID: String) -> String? {
        if entries.contains(where: { $0.key == stationID }) { return stationID }
        if let u = uic(of: stationID), let key = index[u] { return key }
        return aliases[fold(stationID)]
    }

    static func hasModel(stationID: String) -> Bool { modelKey(for: stationID) != nil }

    static func entry(for stationID: String) -> Entry? {
        guard let key = modelKey(for: stationID) else { return nil }
        return entries.first { $0.key == key }
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

/// Loads station models and their 3D companions: memory first, then the disk cache, then the web app. A model on disk
/// is used at once and fetched again in the background once it is a week old.
nonisolated final class Station3DLoader: @unchecked Sendable {
    static let shared = Station3DLoader()

    enum LoadError: LocalizedError {
        case unknownStation(String)
        case download(String)
        var errorDescription: String? {
            switch self {
            case .unknownStation(let s): return "There is no 3D model of \(s)."
            case .download(let s): return "The station model could not be loaded (\(s))."
            }
        }
    }

    private let lock = NSLock()
    private var models: [String: Station3D.Model] = [:]
    private var solids: [String: Station3D.Solid] = [:]
    private let session: URLSession
    private let directory: URL
    private let maxAge: TimeInterval = 7 * 24 * 3600

    init(session: URLSession = .shared, directory: URL? = nil) {
        self.session = session
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("stations3d", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    /// The walking model (`<key>.js`) of a station. Runs off the caller's actor: reading and decoding take a moment.
    @concurrent
    func model(_ key: String) async throws -> Station3D.Model {
        if let m = lock.withLock({ models[key] }) { return m }
        let m = try await load("\(key).js", Station3D.Model.self) { $0.key == key }
        lock.withLock { models[key] = m }
        return m
    }

    /// The 3D companion (`<key>.solid.js`) of a station.
    @concurrent
    func solid(_ key: String) async throws -> Station3D.Solid {
        if let s = lock.withLock({ solids[key] }) { return s }
        let s = try await load("\(key).solid.js", Station3D.Solid.self) { $0.key == key }
        lock.withLock { solids[key] = s }
        return s
    }

    /// The model only when it is already in memory (no waiting): for code that must answer at once.
    func cachedModel(_ key: String) -> Station3D.Model? { lock.withLock { models[key] } }

    /// A station script from the disk cache, else the web app. Only what decodes as the station asked for is used and
    /// kept: a cached file that does not (a page a captive portal served, a cut-off download) is deleted and fetched
    /// again.
    private func load<T: Decodable & Sendable>(_ name: String, _ type: T.Type, isIt: @escaping @Sendable (T) -> Bool) async throws -> T {
        guard Station3DCatalog.entries.contains(where: { name.hasPrefix($0.key + ".") }) else { throw LoadError.unknownStation(name) }
        let file = directory.appendingPathComponent(name)
        if let data = try? Data(contentsOf: file) {
            if let value = try? StationScriptPayload.decode(type, from: data), isIt(value) {
                let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { -$0.timeIntervalSinceNow } ?? 0
                if age > maxAge {
                    Task.detached(priority: .background) { [self] in _ = try? await download(name, type, to: file, isIt: isIt) }
                }
                return value
            }
            try? FileManager.default.removeItem(at: file)
        }
        return try await download(name, type, to: file, isIt: isIt)
    }

    /// Downloads a station script; it is written to the cache only once it decodes as the station asked for.
    private func download<T: Decodable & Sendable>(_ name: String, _ type: T.Type, to file: URL, isIt: @Sendable (T) -> Bool) async throws -> T {
        let url = Station3DCatalog.baseURL.appendingPathComponent(name)
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse {
            if http.statusCode != 200 { throw LoadError.download("HTTP \(http.statusCode)") }
            if let mime = http.mimeType?.lowercased(), mime.contains("html") { throw LoadError.download("not a station file") }
        }
        guard let value = try? StationScriptPayload.decode(type, from: data), isIt(value) else { throw LoadError.download("not a station file") }
        try? data.write(to: file, options: .atomic)
        return value
    }
}
