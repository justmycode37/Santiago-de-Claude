import Foundation
import Observation

/// The little a place needs to be shown and opened again (apps/web/src/search-history.ts HistoryPlace).
nonisolated struct HistoryPlace: Codable, Hashable, Sendable {
    /// Its own name, else one of the app's words, in the language the app is in now.
    var title: String {
        get { ownName?.shown ?? given }
        set { (given, ownName) = (newValue, nil) }
    }
    private var given: String
    private(set) var ownName: OwnName?
    /// The name as it is kept: the app's words in English.
    var keptName: String { given }
    /// The grey line, without what changes (distance, rating, open now).
    var sub: String
    /// Which icon (a `SearchKind`'s raw value); an unknown one gets the plain pin.
    var kind: String
    /// Where the result came from (a `SearchOrigin`'s raw value).
    var origin: String
    var lat: Double
    var lon: Double
    /// The engine's id ("st:…" a station): a station is planned to as the station.
    var kanteID: String?

    private enum CodingKeys: String, CodingKey {
        case given = "title", ownName, sub, kind, origin, ll, kanteID = "kanteId"
    }

    /// (`ownName`: goes before `title`)
    init(
        title: String = "",
        ownName: OwnName? = nil,
        sub: String,
        kind: String,
        origin: String,
        lat: Double,
        lon: Double,
        kanteID: String? = nil
    ) {
        given = ownName?.english ?? title
        (self.ownName, self.sub, self.kind, self.origin, self.lat, self.lon, self.kanteID) = (
            ownName,
            sub,
            kind,
            origin,
            lat,
            lon,
            kanteID
        )
    }

    var position: LatLon { LatLon(lat: lat, lon: lon) }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        given = try c.decode(String.self, forKey: .given)
        ownName = try c.decodeIfPresent(OwnName.self, forKey: .ownName)
        sub = try c.decode(String.self, forKey: .sub)
        kind = try c.decode(String.self, forKey: .kind)
        origin = try c.decode(String.self, forKey: .origin)
        var ll = try c.nestedUnkeyedContainer(forKey: .ll)
        lon = try ll.decode(Double.self)
        lat = try ll.decode(Double.self)
        kanteID = try c.decodeIfPresent(String.self, forKey: .kanteID)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(given, forKey: .given)
        try c.encodeIfPresent(ownName, forKey: .ownName)
        try c.encode(sub, forKey: .sub)
        try c.encode(kind, forKey: .kind)
        try c.encode(origin, forKey: .origin)
        try c.encode([lon, lat], forKey: .ll)
        try c.encodeIfPresent(kanteID, forKey: .kanteID)
    }

    var rounded: HistoryPlace { cleaned(saved: true) ?? self }

    func cleaned(saved: Bool = false) -> HistoryPlace? {
        struct Clean: Encodable { var p: HistoryPlace, saved: Bool }
        return Rules.ask(.placeStore, ["clean": Clean(p: self, saved: saved)])
    }
}

/// A category of the search ("Restaurants"): its key, its name, and for one typed by name ("dentist") the words.
nonisolated struct HistoryCategory: Codable, Hashable, Sendable {
    var key: String
    var label: String
    var query: String?
}

/// What is recorded: a place, a category, or a trip between two places.
nonisolated enum HistoryItem: Codable, Hashable, Sendable {
    case place(HistoryPlace)
    case category(HistoryCategory)
    case trip(from: HistoryPlace, to: HistoryPlace)

    private enum Keys: String, CodingKey { case k, p, key, label, query, from, to }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(String.self, forKey: .k) {
        case "p": self = .place(try c.decode(HistoryPlace.self, forKey: .p))
        case "c": self = .category(HistoryCategory(
                key: try c.decode(String.self, forKey: .key),
                label: try c.decode(String.self, forKey: .label),
                query: try c.decodeIfPresent(String.self, forKey: .query)
            ))
        case "j": self = .trip(
                from: try c.decode(HistoryPlace.self, forKey: .from),
                to: try c.decode(HistoryPlace.self, forKey: .to)
            )
        default: throw DecodingError.dataCorruptedError(forKey: .k, in: c, debugDescription: "unknown kind")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .place(let p): try c.encode("p", forKey: .k); try c.encode(p, forKey: .p)
        case .category(let g):
            try c.encode("c", forKey: .k); try c.encode(g.key, forKey: .key); try c.encode(g.label, forKey: .label)
            try c.encodeIfPresent(g.query, forKey: .query)
        case .trip(let f, let t): try c.encode("j", forKey: .k); try c.encode(f, forKey: .from); try c.encode(
                t,
                forKey: .to
            )
        }
    }

    /// What an entry is called, as typed text is matched against it.
    var title: String {
        switch self {
        case .place(let p): return p.title
        case .category(let c): return AppText.string(c.label)
        case .trip(let f, let t): return "\(f.title) → \(t.title)"
        }
    }
}

/// A kept entry: what it is, when it was last used (ms) and how much it is used (uses, fading with time).
nonisolated struct HistoryEntry: Codable, Hashable, Identifiable, Sendable {
    var item: HistoryItem
    var id: String
    var t: Double
    var s: Double

    private enum Keys: String, CodingKey { case id, t, s }

    init(item: HistoryItem, id: String, t: Double, s: Double) {
        self.item = item; self.id = id; self.t = t; self.s = s
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        item = try HistoryItem(from: decoder)
        id = try c.decode(String.self, forKey: .id)
        t = try c.decode(Double.self, forKey: .t)
        s = try c.decode(Double.self, forKey: .s)
    }

    func encode(to encoder: Encoder) throws {
        try item.encode(to: encoder)
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id); try c.encode(t, forKey: .t); try c.encode(s, forKey: .s)
    }
}

/// Display strings travel only to the on-device rules. The stored names remain language independent.
nonisolated enum HistoryRules {
    static func names(_ places: [HistoryPlace]) -> [String: String] {
        var names: [String: String] = [:]
        for p in places where p.ownName != nil { names[p.keptName] = p.title }
        return names
    }

    static func samePlace(_ a: HistoryPlace, _ b: HistoryPlace) -> Bool {
        struct Pair: Encodable { var a, b: HistoryPlace, names: [String: String] }
        return Rules.ask(.placeStore, ["same": Pair(a: a, b: b, names: names([a, b]))]) ?? false
    }

    static func stableSubtitle(_ sub: String) -> String {
        Rules.ask(.placeStore, ["subtitle": sub])!
    }

    static func newID() -> String {
        String(UInt64.random(in: .min ... .max), radix: 36)
    }

    struct Row: Encodable { var title: String, t: Double?, s: Double? }

    static func select(_ rows: [Row], text: String?, limit: Int, now: Double? = nil) -> [Int] {
        struct Selection: Encodable { var rows: [Row], text: String?, limit: Int, now: Double? }
        guard limit > 0 else { return [] }
        let q = Selection(rows: rows, text: text, limit: limit, now: now)
        return Rules.ask(.placeStore, ["select": q])!
    }
}

/// Rust owns the entire file. Only an absent key can be encoded as a new, empty store.
nonisolated enum PlaceFile: Encodable, Equatable, Sendable {
    case missing, unreadable, text(String)

    init(_ defaults: UserDefaults, key: String) {
        guard let value = defaults.object(forKey: key) else { self = .missing; return }
        guard let data = value as? Data, let raw = String(data: data, encoding: .utf8) else {
            self = .unreadable
            return
        }
        self = .text(raw)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .missing: try c.encodeNil()
        case .text(let raw): try c.encode(raw)
        case .unreadable: throw CocoaError(.fileReadCorruptFile)
        }
    }

    func write(_ defaults: UserDefaults, key: String, replacing previous: PlaceFile) -> Bool {
        guard previous == PlaceFile(defaults, key: key) else { return false }
        switch self {
        case .missing: defaults.removeObject(forKey: key)
        case .text(let raw): defaults.set(Data(raw.utf8), forKey: key)
        case .unreadable: return false
        }
        return true
    }
}

nonisolated struct HistoryLog: Sendable {
    private(set) var entries: [HistoryEntry]
    private(set) var file: PlaceFile
    var list: [HistoryEntry] { entries }
    static let maxEntries = StartupPolicy.maxHistory
    static let halfLife = StartupPolicy.halfLifeMs
    static let frequentMin = 1.5

    private struct Change: Encodable {
        var op: String
        var raw: PlaceFile = .missing
        var enabled = true
        var id: String?
        var item: HistoryItem?
        var now: Double?
        var p: HistoryPlace?
        var gone: [HistoryEntry]?
        var names: [String: String]?
    }

    private struct Reply: Decodable {
        var items, gone: [HistoryEntry]
        var raw: String?
    }

    init(file: PlaceFile = .missing) {
        self.file = file
        entries = []
        guard file != .missing else { return }
        let reply: Reply? = Rules.ask(.placeStore, ["history": Change(op: "list", raw: file)])
        if let reply { entries = reply.items }
    }

    static func score(_ e: HistoryEntry, now: Double) -> Double {
        Rules.ask(.placeStore, ["score": ["s": e.s, "t": e.t, "now": now]])!
    }

    private mutating func apply(_ request: Change) -> [HistoryEntry]? {
        var q = request
        q.raw = file
        if q.item != nil || q.p != nil {
            func places(_ item: HistoryItem) -> [HistoryPlace] {
                switch item {
                case .place(let p): [p]
                case .trip(let from, let to): [from, to]
                case .category: []
                }
            }
            var all = entries.flatMap { places($0.item) }
            if let p = q.p { all.append(p) }
            if let item = q.item { all += places(item) }
            q.names = HistoryRules.names(all)
        }
        guard let reply: Reply = Rules.ask(.placeStore, ["history": q]) else { return nil }
        file = reply.raw.map(PlaceFile.text) ?? .missing
        entries = reply.items
        return reply.gone
    }

    @discardableResult
    mutating func record(_ item: HistoryItem, now: Double) -> Bool {
        apply(Change(op: "record", id: HistoryRules.newID(), item: item, now: now)) != nil
    }

    typealias Filter = (HistoryEntry) -> Bool

    func recent(_ n: Int, filter: Filter = { _ in true }) -> [HistoryEntry] {
        Array(entries.filter(filter).prefix(n))
    }

    private func select(_ rows: [HistoryEntry], _ n: Int, _ now: Double, text: String? = nil) -> [HistoryEntry] {
        let input = rows.map { HistoryRules.Row(title: $0.item.title, t: $0.t, s: $0.s) }
        return HistoryRules.select(input, text: text, limit: n, now: now).map { rows[$0] }
    }

    func frequent(_ n: Int, except: [HistoryEntry] = [], filter: Filter = { _ in
        true
    }, now: Double) -> [HistoryEntry] {
        let skip = Set(except.map(\.id))
        return select(entries.filter { filter($0) && !skip.contains($0.id) }, n, now)
    }

    func matching(_ typed: String, _ n: Int, filter: Filter = { _ in true }, now: Double) -> [HistoryEntry] {
        select(entries.filter(filter), n, now, text: typed)
    }

    @discardableResult
    mutating func remove(_ id: String) -> [HistoryEntry] {
        apply(Change(op: "remove", id: id)) ?? []
    }

    @discardableResult
    mutating func remove(place: HistoryPlace) -> [HistoryEntry] {
        apply(Change(op: "forget", p: place)) ?? []
    }

    @discardableResult
    mutating func restore(_ gone: [HistoryEntry]) -> Bool {
        apply(Change(op: "restore", gone: gone)) != nil
    }
}

/// The history as the app observes it, kept on the device (UserDefaults). Whether anything is kept is the settings'
/// "Remember searches" switch: off, nothing new is kept and nothing is offered; what is kept stays until it is cleared.
@Observable
final class SearchHistory {
    static let key = "santiago.search-history.v1"

    private(set) var log: HistoryLog
    /// Whether searches are remembered now (Settings › Search history).
    @ObservationIgnored var isOn: () -> Bool = { true }
    /// Whatever else would tell of the searches goes with them (the pictures in memory).
    @ObservationIgnored var whenCleared: () -> Void = {}
    /// The entries taken out one by one since the last clearing, by their ids, each with whether searches were remembered then.
    @ObservationIgnored private var canComeBack: [String: Bool] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        log = HistoryLog(file: PlaceFile(defaults, key: Self.key))
    }

    /// The phone's clock: what is kept outlives a simulated time.
    static func now() -> Double {
        Date().timeIntervalSince1970 * 1000
    }

    /// A place picked from the search.
    func record(place: HistoryPlace, now: Double = SearchHistory.now()) {
        record(.place(place), now: now)
    }

    func record(_ item: HistoryItem, now: Double = SearchHistory.now()) {
        guard isOn() else { return }
        var updated = log
        if updated.record(item, now: now) { save(updated) }
    }

    func recent(_ n: Int, filter: @escaping HistoryLog.Filter = { _ in true }) -> [HistoryEntry] {
        isOn() ? log.recent(
            n,
            filter: filter
        ) : []
    }

    func frequent(
        _ n: Int,
        except: [HistoryEntry] = [],
        filter: @escaping HistoryLog.Filter = { _ in true },
        now: Double = SearchHistory.now()
    ) -> [HistoryEntry] {
        isOn() ? log.frequent(n, except: except, filter: filter, now: now) : []
    }

    func matching(
        _ typed: String,
        _ n: Int,
        filter: @escaping HistoryLog.Filter = { _ in true },
        now: Double = SearchHistory.now()
    ) -> [HistoryEntry] {
        isOn() ? log.matching(typed, n, filter: filter, now: now) : []
    }

    /// Both say what was taken out, for `restore`.
    @discardableResult
    func remove(_ id: String) -> [HistoryEntry] {
        var updated = log
        let gone = updated.remove(id)
        return taken(gone, updated)
    }
    @discardableResult
    func remove(place: HistoryPlace) -> [HistoryEntry] {
        var updated = log
        let gone = updated.remove(place: place)
        return taken(gone, updated)
    }

    private func taken(_ gone: [HistoryEntry], _ updated: HistoryLog) -> [HistoryEntry] {
        guard !gone.isEmpty, save(updated) else { return [] }
        for e in gone { canComeBack[e.id] = isOn() }
        return gone
    }

    /// "Undo". Nothing comes back once everything was cleared, nor once searches are no longer remembered. What was kept unseen all along, and went
    /// with a place that was taken away meanwhile, is kept again.
    func restore(_ gone: [HistoryEntry]) {
        let back = gone.filter { e in canComeBack[e.id].map { !$0 || isOn() } == true }
        guard !back.isEmpty else { return }
        var updated = log
        guard updated.restore(back), save(updated) else { return }
        for e in back { canComeBack[e.id] = nil }
    }

    /// Forgets everything.
    func clear() {
        log = HistoryLog()
        canComeBack = [:]
        defaults.removeObject(forKey: Self.key)
        defaults.removeObject(forKey: Stored.damaged(Self.key))
        whenCleared()
    }

    /// How many entries are kept (also while the switch is off: Settings offers to clear them).
    var count: Int { log.list.count }

    @discardableResult
    private func save(_ updated: HistoryLog) -> Bool {
        guard updated.file.write(defaults, key: Self.key, replacing: log.file) else { return false }
        log = updated
        return true
    }
}

/// A list kept in UserDefaults as `{ "v": 1, "items": [...] }`; an item that is not as it must be is left out. What cannot be read at
/// all is put aside before a new list takes its place.
nonisolated enum Stored {
    private struct Box<T: Codable>: Codable { var v = 1; var items: [T] }
    private struct Lossy<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: Decoder) throws {
            value = try? T(from: decoder)
        }
    }
    private struct LossyBox<T: Decodable>: Decodable { var items: [Lossy<T>] }

    static func read<T: Decodable>(_ type: T.Type, defaults: UserDefaults, key: String) -> [T] {
        guard let data = defaults.data(forKey: key) else { return [] }
        guard let box = try? JSONDecoder().decode(LossyBox<T>.self, from: data) else {
            defaults.set(data, forKey: damaged(key))
            return []
        }
        return box.items.compactMap(\.value)
    }

    /// The same for a list that is kept bare, `[...]`. Where one item cannot be read, the list is put aside as it was, and the others stay.
    static func readBare<T: Decodable>(_ type: T.Type, defaults: UserDefaults, key: String) -> [T] {
        guard let data = defaults.data(forKey: key) else { return [] }
        let items = try? JSONDecoder().decode([Lossy<T>].self, from: data), good = items?.compactMap(\.value) ?? []
        if good.count != items?.count { defaults.set(data, forKey: damaged(key)) }
        return good
    }

    static func damaged(_ key: String) -> String {
        key + ".damaged"
    }

    static func write<T: Codable>(_ items: [T], defaults: UserDefaults, key: String) {
        if let data = try? JSONEncoder().encode(Box(items: items)) { defaults.set(data, forKey: key) }
    }
}
