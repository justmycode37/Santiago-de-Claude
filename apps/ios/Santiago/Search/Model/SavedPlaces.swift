import Foundation
import Observation

/// What a saved place is to you: your home, your work, or one you starred.
nonisolated enum SavedRole: String, Codable, Sendable, CaseIterable, Identifiable {
    case home, work, fav
    var id: String { rawValue }
    var name: String { self == .home ? "Home" : self == .work ? "Work" : "Saved" }
}

/// The symbols a starred place can have.
nonisolated enum SavedIcon {
    static let star = "star.fill"
    /// Each with what VoiceOver calls it.
    private static let names: KeyValuePairs<String, String.LocalizationValue> = [
        star: "Star", "heart.fill": "Heart", "person.fill": "Person", "figure.2.and.child.holdinghands": "Family",
        "graduationcap.fill": "School",
        "book.fill": "Book", "cross.fill": "Health", "dumbbell.fill": "Gym", "figure.pool.swim": "Swimming",
        "fork.knife": "Food",
        "cup.and.saucer.fill": "Café", "cart.fill": "Groceries", "bag.fill": "Shopping", "music.note": "Music",
        "leaf.fill": "Nature",
        "mountain.2.fill": "Mountains", "tram.fill": "Tram", "bus.fill": "Bus", "airplane": "Airport",
        "bed.double.fill": "Bed", "pawprint.fill": "Animals",
        "flag.fill": "Flag",
    ]
    static let all = names.map(\.key)
    /// How a stored symbol is drawn: thin, as every symbol of the app.
    static func outline(_ symbol: String) -> String {
        symbol.replacingOccurrences(of: ".fill", with: "")
    }
    static func name(_ symbol: String)
        -> String
    {
        String(localized: names.first { $0.key == symbol }?.value ?? "Symbol")
    }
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

    /// What a saved place is called: the name you gave it, else its own.
    var label: String { name ?? p.title }
}

/// The places you keep: Home, Work and the ones you star (apps/web/src/saved-places.ts). Unlike the search history they do not
/// depend on "Remember searches": you saved them on purpose, and clearing the history leaves them.
nonisolated struct SavedLog: Sendable {
    private(set) var list: [SavedPlace]
    private(set) var file: PlaceFile
    static let maxFavs = StartupPolicy.maxFavs
    static let maxName = 60

    private struct Change: Encodable {
        var op: String
        var raw: PlaceFile = .missing
        var id: String?
        var role: SavedRole?
        var p: HistoryPlace?
        var now: Double?
        var name, title, icon: String?
        var ids: [String]?
        var entry: SavedPlace?
        var names: [String: String]?
    }

    private struct Reply: Decodable {
        var items: [SavedPlace]
        var raw: String?
    }

    init(file: PlaceFile = .missing) {
        self.file = file
        list = []
        guard file != .missing else { return }
        let reply: Reply? = Rules.ask(.placeStore, ["saved": Change(op: "list", raw: file)])
        if let reply { list = reply.items }
    }

    private func ask<T: Decodable>(_ request: Change) -> T? {
        var q = request
        q.raw = file
        var places = list.map(\.p)
        if let p = q.p { places.append(p) }
        q.names = HistoryRules.names(places)
        return Rules.ask(.placeStore, ["saved": q])
    }

    private mutating func apply(_ request: Change) -> Bool {
        guard let updated: Reply = ask(request) else { return false }
        file = updated.raw.map(PlaceFile.text) ?? .missing
        list = updated.items
        return true
    }

    func get(_ role: SavedRole) -> SavedPlace? {
        list.first { $0.role == role }
    }

    func find(_ p: HistoryPlace) -> SavedPlace? {
        list.isEmpty ? nil : ask(Change(op: "find", p: p))
    }

    func matching(_ typed: String, _ n: Int, roleNames: [SavedRole: String] = [:]) -> [SavedPlace] {
        let rows = list.map { e in
            let role = e.role == .fav ? "" : "\(e.role.rawValue) \(roleNames[e.role] ?? "")"
            let title = [role, e.name ?? "", e.p.title].joined(separator: " ")
            return HistoryRules.Row(title: title, t: nil, s: nil)
        }
        return HistoryRules.select(rows, text: typed, limit: n).map { list[$0] }
    }

    func notSaved() -> (HistoryEntry) -> Bool {
        { e in
            guard case .place(let p) = e.item else { return true }
            return find(p) == nil
        }
    }

    @discardableResult
    mutating func setRole(_ role: SavedRole, _ p: HistoryPlace, now: Double) -> Bool {
        role != .fav && apply(Change(op: "save", id: HistoryRules.newID(), role: role, p: p, now: now))
    }

    @discardableResult
    mutating func addFav(_ p: HistoryPlace, now: Double) -> Bool {
        apply(Change(op: "save", id: HistoryRules.newID(), role: .fav, p: p, now: now))
    }

    @discardableResult
    mutating func rename(_ id: String, _ name: String) -> Bool {
        apply(Change(op: "rename", id: id, name: name))
    }

    @discardableResult
    mutating func retitle(_ p: HistoryPlace, _ title: String) -> Bool {
        apply(Change(op: "retitle", p: p, title: title))
    }

    @discardableResult
    mutating func setIcon(_ id: String, _ icon: String) -> Bool {
        apply(Change(op: "icon", id: id, icon: icon))
    }

    @discardableResult
    mutating func order(_ ids: [String]) -> Bool {
        apply(Change(op: "order", ids: ids))
    }

    @discardableResult
    mutating func restore(_ e: SavedPlace) -> Bool {
        apply(Change(op: "restore", entry: e))
    }

    @discardableResult
    mutating func remove(_ id: String) -> Bool {
        apply(Change(op: "remove", id: id))
    }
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
        log = SavedLog(file: PlaceFile(defaults, key: Self.key))
    }

    var list: [SavedPlace] { log.list }
    var favs: [SavedPlace] { log.list.filter { $0.role == .fav } }
    func get(_ role: SavedRole) -> SavedPlace? {
        log.get(role)
    }
    func find(_ p: HistoryPlace) -> SavedPlace? {
        let log = log // (read also when the answer is known: whoever asks is told of a change)
        if let known = found[p] { return known }
        if found.count > 300 { found = [:] }
        let answer = log.find(p)
        found[p] = .some(answer)
        return answer
    }
    func matching(_ typed: String, _ n: Int) -> [SavedPlace] {
        log.matching(typed, n, roleNames: roleNames())
    }
    func notSaved() -> (HistoryEntry) -> Bool {
        log.notSaved()
    }
    var count: Int { log.list.count }

    @discardableResult
    func setRole(_ role: SavedRole, _ p: HistoryPlace, now: Double = SearchHistory.now()) -> Bool {
        change { $0.setRole(
            role,
            p,
            now: now
        ) }
    }
    @discardableResult
    func addFav(_ p: HistoryPlace, now: Double = SearchHistory.now()) -> Bool {
        change { $0.addFav(p, now: now) }
    }
    @discardableResult
    func rename(_ id: String, _ name: String) -> Bool {
        change { $0.rename(id, name) }
    }
    @discardableResult
    func retitle(_ p: HistoryPlace, _ title: String) -> Bool {
        change { $0.retitle(p, title) }
    }
    @discardableResult
    func setIcon(_ id: String, _ icon: String) -> Bool {
        change { $0.setIcon(id, icon) }
    }
    func order(_ ids: [String]) {
        _ = change { $0.order(ids) }
    }
    func remove(_ id: String) {
        _ = change { $0.remove(id) }
    }
    @discardableResult
    func restore(_ e: SavedPlace) -> Bool {
        change { $0.restore(e) }
    }

    private func change(_ body: (inout SavedLog) -> Bool) -> Bool {
        var copy = log
        guard body(&copy), copy.file.write(defaults, key: Self.key, replacing: log.file) else { return false }
        log = copy
        return true
    }
}
