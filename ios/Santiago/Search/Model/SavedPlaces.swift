import Foundation
import Observation

/// What a saved place is to you: your home, your work, or one you starred.
nonisolated enum SavedRole: String, Codable, Sendable, CaseIterable {
    case home, work, fav
    var name: String { self == .home ? "Home" : self == .work ? "Work" : "Saved" }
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

    /// The entry if it is as a stored one must be: a name that is too long is left out, and a star no Home or Work has.
    var sanitized: SavedPlace? {
        guard !id.isEmpty, id.count <= 40, t.isFinite, t > 0, let place = p.cleaned(origins: SavedLog.origins) else { return nil }
        var e = self
        e.p = place
        if let n = name, n.trimmingCharacters(in: .whitespaces).isEmpty || n.count > SavedLog.maxName { e.name = nil }
        if let s = star, role == .fav || !s.isFinite || s <= 0 { e.star = nil }
        return e
    }

    /// What stays of a Home or Work that moves or goes: the star it had before.
    var starOnly: [SavedPlace] {
        guard let star else { return [] }
        return [SavedPlace(id: id, role: .fav, p: p, name: name, t: star)]
    }

    /// What a saved place is called: the name you gave it, else its own.
    var label: String { name ?? p.title }
}

/// The places you keep: Home, Work and the ones you star (src/saved-places.ts). Unlike the search history they do not
/// depend on "Remember searches": you saved them on purpose, and clearing the history leaves them.
nonisolated struct SavedLog: Sendable {
    var items: [SavedPlace] = []

    /// At most this many starred places.
    static let maxFavs = 30
    static let maxName = 60
    /// A spot picked on the map is a place too (origin "pin"), unlike in the search history.
    static let origins = HistoryPlace.origins + ["pin"]

    /// Every saved place: Home, Work, then the starred ones in the order you starred them. (Two over the limit: the stars
    /// that may come back from under Home and Work.)
    var list: [SavedPlace] {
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
        return out.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0.t < $1.t }.filter { e in
            if e.role != .fav { return true }
            favs += 1
            return favs <= Self.maxFavs + 2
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
        return Array(list.filter { e in
            HistoryRules.matches(words, [e.role == .fav ? "" : "\(e.role.rawValue) \(roleNames[e.role] ?? "")", e.name ?? "", e.p.title].joined(separator: " "))
        }.prefix(n))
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
        kept.append(SavedPlace(id: HistoryRules.newID(now), role: role, p: clean, name: star == nil ? nil : was?.name, t: now, star: star))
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

    /// Forgets one saved place (Home and Work then offer to be set again); a Home or Work that was starred is starred again.
    mutating func remove(_ id: String) { items = list.flatMap { $0.id == id ? $0.starOnly : [$0] } }
}

/// The saved places as the app observes them, kept on the device.
@Observable
final class SavedPlaces {
    static let key = "santiago.saved-places.v1"

    private(set) var log: SavedLog
    /// What the app calls Home and Work in its language ("Zuhause", "Domicile"), for typed text.
    @ObservationIgnored var roleNames: () -> [SavedRole: String] = { [:] }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        log = SavedLog(items: Stored.read(SavedPlace.self, defaults: defaults, key: Self.key).compactMap(\.sanitized))
    }

    var list: [SavedPlace] { log.list }
    func get(_ role: SavedRole) -> SavedPlace? { log.get(role) }
    func find(_ p: HistoryPlace) -> SavedPlace? { log.find(p) }
    func matching(_ typed: String, _ n: Int) -> [SavedPlace] { log.matching(typed, n, roleNames: roleNames()) }
    func notSaved() -> (HistoryEntry) -> Bool { log.notSaved() }
    var count: Int { log.list.count }

    @discardableResult
    func setRole(_ role: SavedRole, _ p: HistoryPlace, now: Double = SearchHistory.now()) -> Bool { change { $0.setRole(role, p, now: now) } }
    @discardableResult
    func addFav(_ p: HistoryPlace, now: Double = SearchHistory.now()) -> Bool { change { $0.addFav(p, now: now) } }
    @discardableResult
    func rename(_ id: String, _ name: String) -> Bool { change { $0.rename(id, name) } }
    func remove(_ id: String) { _ = change { $0.remove(id); return true } }

    private func change(_ body: (inout SavedLog) -> Bool) -> Bool {
        var copy = log
        let ok = body(&copy)
        if ok { log = copy; Stored.write(log.items, defaults: defaults, key: Self.key) }
        return ok
    }
}
