import Foundation
import Observation

/// What a saved place is to you: your home, your work, or one you starred.
nonisolated enum SavedRole: String, Codable, Sendable, CaseIterable {
    case home, work, fav
    var name: String { self == .home ? "Home" : self == .work ? "Work" : "Saved" }
}

/// The symbols a starred place can have.
nonisolated enum SavedIcon {
    static let star = "star.fill"
    /// Each with what VoiceOver calls it.
    private static let names: KeyValuePairs<String, String.LocalizationValue> = [
        star: "Star", "heart.fill": "Heart", "person.fill": "Person", "figure.2.and.child.holdinghands": "Family", "graduationcap.fill": "School",
        "book.fill": "Book", "cross.fill": "Health", "dumbbell.fill": "Gym", "figure.pool.swim": "Swimming", "fork.knife": "Food",
        "cup.and.saucer.fill": "Café", "cart.fill": "Groceries", "bag.fill": "Shopping", "music.note": "Music", "leaf.fill": "Nature",
        "mountain.2.fill": "Mountains", "tram.fill": "Tram", "bus.fill": "Bus", "airplane": "Airport", "bed.double.fill": "Bed", "pawprint.fill": "Animals",
        "flag.fill": "Flag",
    ]
    static let all = names.map(\.key)
    /// How a stored symbol is drawn: thin, as every symbol of the app.
    static func outline(_ symbol: String) -> String { symbol.replacingOccurrences(of: ".fill", with: "") }
    static func name(_ symbol: String) -> String { String(localized: names.first { $0.key == symbol }?.value ?? "Symbol") }
}

/// A kept place: what it is (as the search history keeps a place), your name for it if you gave one, when it was saved.
nonisolated struct SavedPlace: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var role: SavedRole
    var p: HistoryPlace
    var name: String?
    var t: Double
    /// When a Home or Work was starred (its `t` then): the star, with its name, comes back once the role moves or goes.
    var star: Double?
    /// The symbol you gave a starred place, one of `SavedIcon.all`; nil: the star.
    var icon: String?
    /// Its place among the starred ones once you put them in an order of your own.
    var pos: Int?

    /// The entry if it is as a stored one must be: a name that is too long is left out, and a star no Home or Work has.
    var sanitized: SavedPlace? {
        guard !id.isEmpty, id.count <= 40, t.isFinite, t > 0, let place = p.cleaned(origins: SavedLog.origins) else { return nil }
        var e = self
        e.p = place
        if let n = name, n.trimmingCharacters(in: .whitespaces).isEmpty || n.count > SavedLog.maxName { e.name = nil }
        if let s = star, role == .fav || !s.isFinite || s <= 0 { e.star = nil }
        if let i = icon, !SavedIcon.all.contains(i) { e.icon = nil }
        if let n = pos, n < 0 || n > 10_000 { e.pos = nil }
        return e
    }

    /// What stays of a Home or Work that moves or goes: the star it had before.
    var starOnly: [SavedPlace] {
        guard let star else { return [] }
        return [SavedPlace(id: id, role: .fav, p: p, name: name, t: star, icon: icon, pos: pos)]
    }

    /// What a saved place is called: the name you gave it, else its own.
    var label: String { name ?? p.title }
}

/// The places you keep: Home, Work and the ones you star (src/saved-places.ts). Unlike the search history they do not
/// depend on "Remember searches": you saved them on purpose, and clearing the history leaves them.
nonisolated struct SavedLog: Sendable {
    var items: [SavedPlace] = [] { didSet { rebuild() } }
    /// Every saved place: Home, Work, then the starred ones in your order, else as you starred them.
    private(set) var list: [SavedPlace] = []
    /// Pre-tokenized folded words for each saved place (name + title + english role).
    private var baseWords: [[String]] = []

    init(items: [SavedPlace] = []) {
        self.items = items
        rebuild()
    }

    private mutating func rebuild() {
        let sorted = Self.listed(items)
        list = sorted
        baseWords = sorted.map { e in
            var w: [String] = []
            if e.role != .fav { w.append(e.role.rawValue) }
            if let name = e.name { w.append(contentsOf: HistoryRules.words(name)) }
            w.append(contentsOf: HistoryRules.words(e.p.title))
            return w
        }
    }

    /// At most this many starred places.
    static let maxFavs = 30
    static let maxName = 60
    /// A spot picked on the map is a place too (origin "pin"), unlike in the search history.
    static let origins = HistoryPlace.origins + ["pin"]

    /// The entries in order, each place once. (Two over the limit: the stars that may come back from under Home and Work.)
    private static func listed(_ items: [SavedPlace]) -> [SavedPlace] {
        var ids = Set<String>(), roles = Set<SavedRole>()
        var out: [SavedPlace] = []
        for e in items {
            if ids.contains(e.id) || (e.role != .fav && roles.contains(e.role)) { continue } // one Home, one Work
            if out.contains(where: { HistoryRules.samePlace($0.p, e.p) }) { continue }       // one place, one entry
            ids.insert(e.id)
            roles.insert(e.role)
            out.append(e)
        }
        func rank(_ e: SavedPlace) -> Int { SavedRole.allCases.firstIndex(of: e.role)! }
        var favs = 0
        return out.sorted { a, b in
            rank(a) != rank(b) ? rank(a) < rank(b) : a.role == .fav ? (a.pos ?? .max, a.t) < (b.pos ?? .max, b.t) : a.t < b.t
        }.filter { e in
            if e.role != .fav { return true }
            favs += 1
            return favs <= maxFavs + 2
        }
    }

    func get(_ role: SavedRole) -> SavedPlace? { list.first { $0.role == role } }

    private func isOf(_ e: SavedPlace, _ p: HistoryPlace) -> Bool {
        HistoryRules.samePlace(e.p, p) || (e.name != nil && { var q = e.p; q.title = e.name!; return HistoryRules.samePlace(q, p) }())
    }

    /// The saved entry of a place (the same place as the search history means it), or nil when it is not saved.
    func find(_ p: HistoryPlace) -> SavedPlace? { list.first { isOf($0, p) } }

    /// Saved places whose name, own name or role ("home", "work", and what the app calls them in its language: `roleNames`)
    /// has every typed word at the start of one of its words.
    func matching(_ typed: String, _ n: Int, roleNames: [SavedRole: String] = [:]) -> [SavedPlace] {
        let words = HistoryRules.words(typed)
        if words.isEmpty { return [] }
        if PerfFlags.useOld {
            return Array(list.filter { e in
                HistoryRules.matches(words, [e.role == .fav ? "" : "\(e.role.rawValue) \(roleNames[e.role] ?? "")", e.name ?? "", e.p.title].joined(separator: " "))
            }.prefix(n))
        }
        var out: [SavedPlace] = []
        let homeExtra = roleNames[.home].map(HistoryRules.words) ?? []
        let workExtra = roleNames[.work].map(HistoryRules.words) ?? []
        for i in list.indices {
            let e = list[i]
            let bw = baseWords[i]
            let extra = e.role == .home ? homeExtra : e.role == .work ? workExtra : []
            let ok = words.allSatisfy { w in
                bw.contains { Folding.starts($0, with: w) } || extra.contains { Folding.starts($0, with: w) }
            }
            if ok {
                out.append(e)
                if out.count >= n { break }
            }
        }
        return out
    }

    /// For the history's lists: an entry that is not a saved place. A saved place that is also recent is offered once, as saved.
    func notSaved() -> (HistoryEntry) -> Bool {
        let saved = list
        return { e in
            guard case .place(let p) = e.item else { return true }
            return !saved.contains { self.isOf($0, p) }
        }
    }

    /// Makes `p` your Home or Work, in place of the one before. One place is saved once: were it starred (or your other
    /// one), it moves here and keeps its star and its name for later. Returns whether it was saved.
    @discardableResult
    mutating func setRole(_ role: SavedRole, _ p: HistoryPlace, now: Double) -> Bool {
        guard role != .fav, let clean = p.rounded.cleaned(origins: Self.origins) else { return false }
        let all = list, was = all.first { HistoryRules.samePlace($0.p, clean) }
        let star = was.flatMap { $0.role == .fav ? $0.t : $0.star }
        var kept = all.filter { !HistoryRules.samePlace($0.p, clean) }.flatMap { $0.role == role ? $0.starOnly : [$0] }
        kept.append(SavedPlace(id: HistoryRules.newID(now), role: role, p: clean, name: star == nil ? nil : was?.name, t: now, star: star,
                               icon: star == nil ? nil : was?.icon, pos: star == nil ? nil : was?.pos))
        items = kept
        return true
    }

    /// Stars `p`. False when it is saved already (starred, or your Home or Work) or when `maxFavs` are.
    @discardableResult
    mutating func addFav(_ p: HistoryPlace, now: Double) -> Bool {
        guard let clean = p.rounded.cleaned(origins: Self.origins) else { return false }
        let current = list
        if current.contains(where: { HistoryRules.samePlace($0.p, clean) }) || current.filter({ $0.role == .fav }).count >= Self.maxFavs { return false }
        items = current + [SavedPlace(id: HistoryRules.newID(now), role: .fav, p: clean, name: nil, t: now)]
        return true
    }

    /// Your own name for a saved place; blank (or its own name) takes yours away.
    @discardableResult
    mutating func rename(_ id: String, _ name: String) -> Bool {
        var all = list
        guard let i = all.firstIndex(where: { $0.id == id }) else { return false }
        let n = String(name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(Self.maxName))
        all[i].name = (!n.isEmpty && n != all[i].p.title) ? n : nil
        items = all
        return true
    }

    /// A place kept before its name was known (a pin just dropped) is called what stands there.
    @discardableResult
    mutating func retitle(_ p: HistoryPlace, _ title: String) -> Bool {
        var all = list
        guard let i = all.firstIndex(where: { HistoryRules.samePlace($0.p, p) }) else { return false }
        all[i].p.title = title
        guard all[i].sanitized != nil else { return false }
        items = all
        return true
    }

    /// A symbol of your own for a starred place; the star takes it away.
    @discardableResult
    mutating func setIcon(_ id: String, _ icon: String) -> Bool {
        var all = list
        guard SavedIcon.all.contains(icon), let i = all.firstIndex(where: { $0.id == id }) else { return false }
        all[i].icon = icon == SavedIcon.star ? nil : icon
        items = all
        return true
    }

    /// Puts the starred places in this order (their ids); one that is not named goes after them.
    mutating func order(_ ids: [String]) {
        items = list.map { e in
            guard e.role == .fav else { return e }
            var e = e
            e.pos = ids.firstIndex(of: e.id)
            return e
        }
    }

    /// Undoes `remove`: the entry is as it was, with its name, symbol and place in the order. False when it cannot be:
    /// the place is saved again, another one is Home (or Work) by now, or `maxFavs` are starred.
    @discardableResult
    mutating func restore(_ e: SavedPlace) -> Bool {
        let rest = list.filter { $0.id != e.id } // (the star that stood in for a Home that went)
        if rest.contains(where: { HistoryRules.samePlace($0.p, e.p) || (e.role != .fav && $0.role == e.role) }) { return false }
        if e.role == .fav, rest.count(where: { $0.role == .fav }) >= Self.maxFavs { return false }
        items = rest + [e]
        return true
    }

    /// Forgets one saved place (Home and Work then offer to be set again); a Home or Work that was starred is starred again.
    mutating func remove(_ id: String) { items = list.flatMap { $0.id == id ? $0.starOnly : [$0] } }
}

/// The saved places as the app observes them, kept on the device.
@Observable
final class SavedPlaces {
    static let key = "santiago.saved-places.v1"

    private(set) var log: SavedLog { didSet { found = [:] } }
    /// What `find` answered since the last change: the rows ask for the same places at every letter typed.
    @ObservationIgnored private var found: [HistoryPlace: SavedPlace?] = [:]
    /// What the app calls Home and Work in its language ("Zuhause", "Domicile"), for typed text.
    @ObservationIgnored var roleNames: () -> [SavedRole: String] = { [:] }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        log = SavedLog(items: Stored.read(SavedPlace.self, defaults: defaults, key: Self.key).compactMap(\.sanitized))
    }

    var list: [SavedPlace] { log.list }
    var favs: [SavedPlace] { log.list.filter { $0.role == .fav } }
    func get(_ role: SavedRole) -> SavedPlace? { log.get(role) }
    func find(_ p: HistoryPlace) -> SavedPlace? {
        let log = log // (read also when the answer is known: whoever asks is told of a change)
        if let known = found[p] { return known }
        if found.count > 300 { found = [:] }
        let answer = log.find(p)
        found[p] = .some(answer)
        return answer
    }
    func matching(_ typed: String, _ n: Int) -> [SavedPlace] { log.matching(typed, n, roleNames: roleNames()) }
    func notSaved() -> (HistoryEntry) -> Bool { log.notSaved() }
    var count: Int { log.list.count }

    @discardableResult
    func setRole(_ role: SavedRole, _ p: HistoryPlace, now: Double = SearchHistory.now()) -> Bool { change { $0.setRole(role, p, now: now) } }
    @discardableResult
    func addFav(_ p: HistoryPlace, now: Double = SearchHistory.now()) -> Bool { change { $0.addFav(p, now: now) } }
    @discardableResult
    func rename(_ id: String, _ name: String) -> Bool { change { $0.rename(id, name) } }
    @discardableResult
    func retitle(_ p: HistoryPlace, _ title: String) -> Bool { change { $0.retitle(p, title) } }
    @discardableResult
    func setIcon(_ id: String, _ icon: String) -> Bool { change { $0.setIcon(id, icon) } }
    func order(_ ids: [String]) { _ = change { $0.order(ids); return true } }
    func remove(_ id: String) { _ = change { $0.remove(id); return true } }
    @discardableResult
    func restore(_ e: SavedPlace) -> Bool { change { $0.restore(e) } }

    private func change(_ body: (inout SavedLog) -> Bool) -> Bool {
        var copy = log
        let ok = body(&copy)
        if ok { log = copy; Stored.write(log.items, defaults: defaults, key: Self.key) }
        return ok
    }
}
