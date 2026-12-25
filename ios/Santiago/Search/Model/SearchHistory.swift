import Foundation
import Observation

/// The little a place needs to be shown and opened again (src/search-history.ts HistoryPlace).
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

    private enum CodingKeys: String, CodingKey { case given = "title", ownName, sub, kind, origin, lat, lon, kanteID }

    /// (`ownName`: goes before `title`)
    init(title: String = "", ownName: OwnName? = nil, sub: String, kind: String, origin: String, lat: Double, lon: Double, kanteID: String? = nil) {
        given = ownName?.english ?? title
        (self.ownName, self.sub, self.kind, self.origin, self.lat, self.lon, self.kanteID) = (ownName, sub, kind, origin, lat, lon, kanteID)
    }

    var position: LatLon { LatLon(lat: lat, lon: lon) }

    static let maxText = 160
    static let origins = ["address", "gazetteer", "zipcode", "gg25", "kante", "place"]

    /// The place as it is kept: the grey line without what changes, coordinates to about a metre.
    var rounded: HistoryPlace {
        var p = self
        p.sub = HistoryRules.stableSubtitle(sub)
        p.lat = (lat * 1e5).rounded() / 1e5
        p.lon = (lon * 1e5).rounded() / 1e5
        return p
    }

    /// The place if it is as a stored place must be, else nil (`origins`: where it may come from).
    func cleaned(origins allowed: [String] = HistoryPlace.origins) -> HistoryPlace? {
        guard !given.trimmingCharacters(in: .whitespaces).isEmpty, given.count <= Self.maxText, (ownName?.english.count ?? 0) <= Self.maxText,
              !kind.isEmpty, kind.count <= 20, kind.allSatisfy({ $0.isASCII && $0.isLowercase && $0.isLetter }),
              origin.count <= 20, allowed.contains(origin),
              lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        var p = self
        if sub.count > Self.maxText { p.sub = "" }
        if let id = kanteID, id.isEmpty || id.count > 80 { p.kanteID = nil } // (the web keeps the place without it too)
        return p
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
        case "c": self = .category(HistoryCategory(key: try c.decode(String.self, forKey: .key), label: try c.decode(String.self, forKey: .label),
                                                   query: try c.decodeIfPresent(String.self, forKey: .query)))
        case "j": self = .trip(from: try c.decode(HistoryPlace.self, forKey: .from), to: try c.decode(HistoryPlace.self, forKey: .to))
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
        case .trip(let f, let t): try c.encode("j", forKey: .k); try c.encode(f, forKey: .from); try c.encode(t, forKey: .to)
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

    init(item: HistoryItem, id: String, t: Double, s: Double) { self.item = item; self.id = id; self.t = t; self.s = s }

    /// The entry if it is as a stored one must be (an id, a time and a use count that make sense), the item cleaned.
    var sanitized: HistoryEntry? {
        guard !id.isEmpty, id.count <= 40, t.isFinite, t > 0, s.isFinite, s > 0 else { return nil }
        guard let clean = HistoryLog.clean(item) else { return nil }
        return HistoryEntry(item: clean, id: id, t: t, s: min(s, 1000))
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

/// The rules shared by the search history and the saved places.
nonisolated enum HistoryRules {
    /// The same place: the same engine id, or (when one of them has none) the same name within 150 m (an address: 30 m).
    /// Two that are called by the app's words are compared by these: "Memorial" and "Monument" are both "Denkmal" in German.
    static func samePlace(_ a: HistoryPlace, _ b: HistoryPlace) -> Bool {
        if a.ownName != nil, b.ownName != nil { return sameKept(a, b) }
        return same(a, b, a.title, b.title)
    }

    /// The same in every language: for what is taken out of the kept places, so that a change of language never does.
    static func sameKept(_ a: HistoryPlace, _ b: HistoryPlace) -> Bool { same(a, b, a.keptName, b.keptName) }

    private static func same(_ a: HistoryPlace, _ b: HistoryPlace, _ name: String, _ other: String) -> Bool {
        if let x = a.kanteID, let y = b.kanteID { return x == y }
        return Folding.fold(name) == Folding.fold(other)
            && a.position.metres(to: b.position) < (a.origin == "address" || b.origin == "address" ? 30 : 150)
    }

    /// The grey line without what was true only then and there: "Café · 120 m · ★ 4.5 · Open · Kramgasse 12" → "Café · Kramgasse 12".
    static func stableSubtitle(_ sub: String) -> String {
        sub.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { x in
            !x.isEmpty
                && x.range(of: "^\\d+(?:[.,]\\d+)?\\s?k?m$", options: [.regularExpression, .caseInsensitive]) == nil
                && !x.hasPrefix("★")
                && x.range(of: "^(open|closed)(\\s+now)?$", options: [.regularExpression, .caseInsensitive]) == nil
        }.joined(separator: " · ")
    }

    static func words(_ s: String) -> [String] { Folding.anyWords(s) }

    /// Every typed word starts a word of the text ("zur hb" → "Zürich HB").
    static func matches(_ typed: [String], _ text: String) -> Bool {
        let tw = words(text)
        return typed.allSatisfy { w in tw.contains { Folding.starts($0, with: w) } }
    }

    private static var seq = 0
    /// A short unique id from the time and a counter.
    static func newID(_ now: Double) -> String {
        seq = (seq + 1) % 1296
        let c = String(seq, radix: 36)
        return String(Int(now), radix: 36) + String(repeating: "0", count: max(0, 2 - c.count)) + c
    }
}

/// What you searched for: the places you picked, the categories you opened and the trips you planned between two places
/// you picked (src/search-history.ts; docs/search-history.md has the rules). A value type, so the rules can be tested.
nonisolated struct HistoryLog: Sendable {
    var entries: [HistoryEntry] = []

    /// At most this many entries are kept.
    static let maxEntries = 40
    /// The newest this many are never pushed out by older, much-used ones.
    static let keepNewest = 8
    /// A use counts half as much after this long (ms).
    static let halfLife = 30.0 * 24 * 3600e3
    /// Picking the same thing again within this time does not count as another use (only makes it recent).
    static let repeatWindow = 15.0 * 60e3
    /// "Frequent" needs more than one use not long ago: two uses fall below this after 12 days, three after 30.
    static let frequentMin = 1.5

    /// How much an entry is used now: its uses, each counting half as much every half-life.
    static func score(_ e: HistoryEntry, now: Double) -> Double { e.s * pow(0.5, max(0, now - e.t) / halfLife) }

    /// Every kept entry, newest first.
    var list: [HistoryEntry] {
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id).inserted }.sorted { $0.t > $1.t }
    }

    static func clean(_ item: HistoryItem) -> HistoryItem? {
        switch item {
        case .place(let p): return p.rounded.cleaned().map { .place($0) }
        case .category(var c):
            guard !c.key.isEmpty, c.key.count <= 80, !c.label.trimmingCharacters(in: .whitespaces).isEmpty, c.label.count <= HistoryPlace.maxText else { return nil }
            if let q = c.query, q.isEmpty || q.count > HistoryPlace.maxText { c.query = nil }
            return .category(c)
        case .trip(let f, let t):
            guard let a = f.rounded.cleaned(), let b = t.rounded.cleaned(), !HistoryRules.samePlace(a, b) else { return nil }
            return .trip(from: a, to: b)
        }
    }

    private static func same(_ a: HistoryItem, _ b: HistoryItem) -> Bool {
        switch (a, b) {
        case (.place(let x), .place(let y)): return HistoryRules.samePlace(x, y)
        case (.category(let x), .category(let y)): return x.key == y.key
        case (.trip(let f1, let t1), .trip(let f2, let t2)): return HistoryRules.samePlace(f1, f2) && HistoryRules.samePlace(t1, t2)
        default: return false
        }
    }

    private static func keepID(_ p: HistoryPlace, _ old: HistoryPlace) -> HistoryPlace {
        var q = p
        if q.kanteID == nil { q.kanteID = old.kanteID }
        return q
    }

    /// One more use of `item`: it becomes the most recent, and counts once more unless it was used a moment ago. Returns
    /// whether it is one that is kept (not a dropped pin, nor a trip from a place to itself).
    @discardableResult
    mutating func record(_ item: HistoryItem, now: Double) -> Bool {
        guard let clean = Self.clean(item) else { return false }
        var items = list
        var entry: HistoryEntry
        if let i = items.firstIndex(where: { Self.same($0.item, clean) }) {
            let old = items.remove(at: i)
            // what it is now (a newer name), keeping the engine's id when this source has none
            let merged: HistoryItem
            switch (clean, old.item) {
            case (.place(let p), .place(let o)): merged = .place(Self.keepID(p, o))
            case (.trip(let f, let t), .trip(let of, let ot)): merged = .trip(from: Self.keepID(f, of), to: Self.keepID(t, ot))
            default: merged = clean
            }
            entry = HistoryEntry(item: merged, id: old.id, t: max(now, old.t), s: Self.score(old, now: now) + (now - old.t < Self.repeatWindow ? 0 : 1))
        } else {
            entry = HistoryEntry(item: clean, id: HistoryRules.newID(now), t: now, s: 1)
        }
        items.insert(entry, at: 0)
        // too many: the least used go, never the newest few
        while items.count > Self.maxEntries {
            var worst = -1
            for j in Self.keepNewest..<items.count where worst < 0 || Self.score(items[j], now: now) <= Self.score(items[worst], now: now) { worst = j }
            items.remove(at: worst)
        }
        entries = items
        return true
    }

    typealias Filter = (HistoryEntry) -> Bool

    /// The `n` most recent entries.
    func recent(_ n: Int, filter: Filter = { _ in true }) -> [HistoryEntry] { Array(list.filter(filter).prefix(n)) }

    /// The `n` most used entries that are used more than once lately, leaving out those already shown (`except`).
    func frequent(_ n: Int, except: [HistoryEntry] = [], filter: Filter = { _ in true }, now: Double) -> [HistoryEntry] {
        let skip = Set(except.map(\.id))
        return Array(list.filter { filter($0) && !skip.contains($0.id) && Self.score($0, now: now) >= Self.frequentMin }
            .sorted { a, b in
                let x = Self.score(a, now: now), y = Self.score(b, now: now)
                return x != y ? x > y : a.t > b.t
            }.prefix(n))
    }

    /// Entries whose name has every typed word at the start of one of its words ("zur hb", "hb" → "Zürich HB"), most used first.
    func matching(_ typed: String, _ n: Int, filter: Filter = { _ in true }, now: Double) -> [HistoryEntry] {
        let words = HistoryRules.words(typed)
        if words.isEmpty { return [] }
        return Array(list.filter { filter($0) && HistoryRules.matches(words, $0.item.title) }
            .sorted { a, b in
                let x = Self.score(a, now: now), y = Self.score(b, now: now)
                return x != y ? x > y : a.t > b.t
            }.prefix(n))
    }

    /// What was taken out, for `restore`.
    @discardableResult
    mutating func remove(_ id: String) -> [HistoryEntry] { take { $0.id == id } }

    /// Every entry that names the place, the trips from and to it too. What was taken out, for `restore`.
    @discardableResult
    mutating func remove(place: HistoryPlace) -> [HistoryEntry] {
        func isIt(_ p: HistoryPlace) -> Bool { NowTargets.isSame(p, place) }
        return take { e in
            switch e.item {
            case .place(let p): isIt(p)
            case .trip(let f, let t): isIt(f) || isIt(t)
            case .category: false
            }
        }
    }

    private mutating func take(_ isGone: Filter) -> [HistoryEntry] {
        let gone = entries.filter(isGone)
        entries.removeAll(where: isGone)
        return gone
    }

    /// Puts back what was taken out, at its old time and with its uses. What was looked for since stays, and is not there twice.
    mutating func restore(_ gone: [HistoryEntry]) {
        let back = gone.filter { e in !entries.contains { $0.id == e.id || Self.same($0.item, e.item) } }
        entries += back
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
    /// The entries taken out one by one since the last clearing, by their ids.
    @ObservationIgnored private var canComeBack: Set<String> = []
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        log = HistoryLog(entries: Stored.read(HistoryEntry.self, defaults: defaults, key: Self.key).compactMap(\.sanitized))
    }

    /// The phone's clock: what is kept outlives a simulated time.
    static func now() -> Double { Date().timeIntervalSince1970 * 1000 }

    /// A place picked from the search.
    func record(place: HistoryPlace, now: Double = SearchHistory.now()) { record(.place(place), now: now) }

    func record(_ item: HistoryItem, now: Double = SearchHistory.now()) {
        guard isOn(), log.record(item, now: now) else { return }
        save()
    }

    func recent(_ n: Int, filter: @escaping HistoryLog.Filter = { _ in true }) -> [HistoryEntry] { isOn() ? log.recent(n, filter: filter) : [] }

    func frequent(_ n: Int, except: [HistoryEntry] = [], filter: @escaping HistoryLog.Filter = { _ in true }, now: Double = SearchHistory.now()) -> [HistoryEntry] {
        isOn() ? log.frequent(n, except: except, filter: filter, now: now) : []
    }

    func matching(_ typed: String, _ n: Int, filter: @escaping HistoryLog.Filter = { _ in true }, now: Double = SearchHistory.now()) -> [HistoryEntry] {
        isOn() ? log.matching(typed, n, filter: filter, now: now) : []
    }

    /// Both say what was taken out, for `restore`.
    @discardableResult
    func remove(_ id: String) -> [HistoryEntry] { taken(log.remove(id)) }
    @discardableResult
    func remove(place: HistoryPlace) -> [HistoryEntry] { taken(log.remove(place: place)) }

    private func taken(_ gone: [HistoryEntry]) -> [HistoryEntry] {
        canComeBack.formUnion(gone.map(\.id))
        save()
        return gone
    }

    /// "Undo". Nothing comes back once everything was cleared, nor while searches are not remembered.
    func restore(_ gone: [HistoryEntry]) {
        let back = gone.filter { canComeBack.contains($0.id) }
        guard isOn(), !back.isEmpty else { return }
        canComeBack.subtract(back.map(\.id))
        log.restore(back)
        save()
    }

    /// Forgets everything.
    func clear() {
        log.entries = []
        canComeBack = []
        defaults.removeObject(forKey: Self.key)
        defaults.removeObject(forKey: Stored.damaged(Self.key))
        whenCleared()
    }

    /// How many entries are kept (also while the switch is off: Settings offers to clear them).
    var count: Int { log.list.count }

    private func save() { Stored.write(log.entries, defaults: defaults, key: Self.key) }
}

/// A list kept in UserDefaults as `{ "v": 1, "items": [...] }`; an item that is not as it must be is left out. What cannot be read at
/// all is put aside before a new list takes its place, and stays there for a month.
nonisolated enum Stored {
    private struct Box<T: Codable>: Codable { var v = 1; var items: [T] }
    private struct Lossy<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
    private struct LossyBox<T: Decodable>: Decodable { var items: [Lossy<T>] }

    static func read<T: Decodable>(_ type: T.Type, defaults: UserDefaults, key: String, now: Double = Date().timeIntervalSince1970) -> [T] {
        dropOldCopy(defaults, key, now: now)
        guard let data = defaults.data(forKey: key) else { return [] }
        guard let box = try? JSONDecoder().decode(LossyBox<T>.self, from: data) else {
            putAside(data, defaults, key, now: now)
            return []
        }
        return box.items.compactMap(\.value)
    }

    /// The same for a list that is kept bare, `[...]`. Where one item cannot be read, the list is put aside as it was, and the others stay.
    static func readBare<T: Decodable>(_ type: T.Type, defaults: UserDefaults, key: String, now: Double = Date().timeIntervalSince1970) -> [T] {
        dropOldCopy(defaults, key, now: now)
        guard let data = defaults.data(forKey: key) else { return [] }
        let items = try? JSONDecoder().decode([Lossy<T>].self, from: data), good = items?.compactMap(\.value) ?? []
        if good.count != items?.count { putAside(data, defaults, key, now: now) }
        return good
    }

    static func damaged(_ key: String) -> String { key + ".damaged" }

    /// How long a copy stays (s), and since when it is there.
    private static let copyS = 30 * 86_400.0
    private static func since(_ key: String) -> String { damaged(key) + ".since" }

    /// What was kept under `key` and cannot be read, before something else takes its place.
    static func putAside(_ data: Data, _ defaults: UserDefaults, _ key: String, now: Double = Date().timeIntervalSince1970) {
        defaults.set(data, forKey: damaged(key))
        defaults.set(now, forKey: since(key))
    }
    /// As a store is made: its copy goes once its time is up. (One from before the time was kept with it counts from now, and so does one from a
    /// time that is still to come.)
    static func dropOldCopy(_ defaults: UserDefaults, _ key: String, now: Double = Date().timeIntervalSince1970) {
        let at = (defaults.object(forKey: since(key)) as? Double) ?? .infinity
        if defaults.object(forKey: damaged(key)) == nil {
            if at != .infinity { defaults.removeObject(forKey: since(key)) }
        } else if !(at <= now) {
            defaults.set(now, forKey: since(key))
        } else if now - at > copyS {
            dropCopy(defaults, key)
        }
    }
    static func dropCopy(_ defaults: UserDefaults, _ key: String) {
        for k in [damaged(key), since(key)] { defaults.removeObject(forKey: k) }
    }

    static func write<T: Codable>(_ items: [T], defaults: UserDefaults, key: String) {
        if let data = try? JSONEncoder().encode(Box(items: items)) { defaults.set(data, forKey: key) }
    }
}
