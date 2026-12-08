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

    /// Every saved place: Home, Work, then the starred ones in the order you starred them.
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
            return favs <= Self.maxFavs
        }
    }

    func get(_ role: SavedRole) -> SavedPlace? { list.first { $0.role == role } }

    private func isOf(_ e: SavedPlace, _ p: HistoryPlace) -> Bool {
        HistoryRules.samePlace(e.p, p) || (e.name != nil && { var q = e.p; q.title = e.name!; return HistoryRules.samePlace(q, p) }())
    }

    /// The saved entry of a place (the same place as the search history means it), or nil when it is not saved.
    func find(_ p: HistoryPlace) -> SavedPlace? { list.first { isOf($0, p) } }

    /// Saved places whose name, own name or role ("home", "work") has every typed word at the start of one of its words.
    func matching(_ typed: String, _ n: Int) -> [SavedPlace] {
        let words = HistoryRules.words(typed)
        if words.isEmpty { return [] }
        return Array(list.filter { e in
            HistoryRules.matches(words, [e.role == .fav ? "" : e.role.rawValue, e.name ?? "", e.p.title].joined(separator: " "))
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
    /// one), it moves here. Returns whether it was saved.
    @discardableResult
    mutating func setRole(_ role: SavedRole, _ p: HistoryPlace, now: Double) -> Bool {
        guard role != .fav, let clean = p.rounded.cleaned(origins: Self.origins) else { return false }
        var kept = list.filter { $0.role != role && !HistoryRules.samePlace($0.p, clean) }
        kept.append(SavedPlace(id: HistoryRules.newID(now), role: role, p: clean, name: nil, t: now))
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

    /// Forgets one saved place (Home and Work then offer to be set again).
    mutating func remove(_ id: String) { items = list.filter { $0.id != id } }
}

/// The saved places as the app observes them, kept on the device.
@Observable
final class SavedPlaces {
    static let key = "santiago.saved-places.v1"

    private(set) var log: SavedLog
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        log = SavedLog(items: Stored.read(SavedPlace.self, defaults: defaults, key: Self.key).filter { SavedLog.origins.contains($0.p.origin) })
    }

    var list: [SavedPlace] { log.list }
    func get(_ role: SavedRole) -> SavedPlace? { log.get(role) }
    func find(_ p: HistoryPlace) -> SavedPlace? { log.find(p) }
    func matching(_ typed: String, _ n: Int) -> [SavedPlace] { log.matching(typed, n) }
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
