import Foundation

/// The widgets' names for the system: the app has them drawn again by these.
nonisolated enum OutsideKind { static let departures = "departures", places = "places", nextTrip = "next-trip" }

/// A stop as a widget needs it: its number, which gives the engine's id of it, and its name.
nonisolated struct OutsideStop: Codable, Hashable, Sendable {
    /// "8507000"
    var uic: String
    var name: String

    /// Seven digits, a stop's number.
    static func isNumber(_ s: String) -> Bool {
        s.count == 7 && s.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// How the engine may know it: a stop that is not part of a larger station has its id without "Parent".
    var stations: [String] {
        guard let n = Int(uic), n > 8_500_000, n < 8_600_000 else { return [] }
        return ["st:Parentch:1:sloid:\(n - 8_500_000)", "st:ch:1:sloid:\(n - 8_500_000)"]
    }
    var link: OutsideLink { .board(uic) }
}

/// A saved place as the widgets and the shortcuts name it. Where it is stays in the app: a tap opens the app with its id.
nonisolated struct OutsidePlace: Codable, Hashable, Identifiable, Sendable {
    enum Role: String, Codable, Sendable { case home, work, star }
    /// Home and Work are known by what they are, so that a widget goes along when they move.
    static let home = "home", work = "work"
    var id: String
    var role: Role
    /// "Home", or what you call it.
    var title: String
    /// The place itself, where the title does not say it.
    var detail: String
    /// An SF Symbol.
    var symbol: String

    var link: OutsideLink { role == .home ? .home : role == .work ? .work : .saved(id) }
}

/// What the app tells the widgets, the controls and the shortcuts: all of it already in the app's language.
nonisolated struct OutsideState: Codable, Equatable, Sendable {
    var words: OutsideWords
    var share: ShareWords
    /// The engine's address; empty where it is switched off.
    var engine: String
    /// The saved places: Home, Work, then the starred ones in their order.
    var places: [OutsidePlace]
    /// The app's language is written from right to left.
    var isRightToLeft = false

    /// Before the app was ever opened: the texts in the phone's language, and nothing saved.
    static var none: OutsideState { OutsideState(words: .own, share: .own, engine: OwnServer.address, places: []) }
}

/// What an earlier version of the app wrote is still read after an update: a text it did not have comes in the phone's language until the app
/// has been opened, and the places and the other texts stay.
nonisolated extension OutsideState {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            words: Self.filled(.own, c.readable(byName: String.self, forKey: .words)),
            share: Self.filled(.own, c.readable(byName: String.self, forKey: .share)),
            engine: (try? c.decode(String.self, forKey: .engine)) ?? OwnServer.address,
            places: c.readable(forKey: .places),
            isRightToLeft: (try? c.decode(Bool.self, forKey: .isRightToLeft)) ?? false
        )
    }

    /// The texts of today's version, with those that were written in place of its own.
    private static func filled<T: Codable>(_ own: T, _ written: [String: String]?) -> T {
        guard let written, let data = try? JSONEncoder().encode(own), let all = try? JSONDecoder().decode(
                  [String: String].self,
                  from: data
              ),
              let mixed = try? JSONEncoder().encode(all.merging(written) { $1 }) else { return own }
        return (try? JSONDecoder().decode(T.self, from: mixed)) ?? own
    }
}

/// A place shared from another app that waits for Santiago to be opened.
nonisolated struct SharedWaiting: Codable, Equatable, Sendable {
    var title: String?
    var text: String?
    var url: String?
    var at: Date
}

/// What the app, its widgets and its share sheet have in common: a few values in the app group's defaults. A build that is not signed for
/// the group has none; each then has its own, so the app goes on as ever and the widgets show what they can without it.
nonisolated struct OutsideStore: @unchecked Sendable {
    static let group = "group.app.omniroute.santiago"
    /// A shared place waits this long.
    static let waitsS = 900.0
    /// Before the first unlock a widget asks again after this long.
    static let lockedS = 300.0

    let defaults: UserDefaults
    /// The app and its extensions see the same values.
    let isShared: Bool
    /// Before the first unlock after a restart nothing is read, and above all nothing written.
    let lock: (any KeptLock)?

    init(defaults: UserDefaults, isShared: Bool = true, lock: (any KeptLock)? = nil) {
        (
            self.defaults,
            self.isShared,
            self.lock
        ) = (defaults, isShared, lock)
    }

    /// What is kept here can be read now. Where not, a widget says so and asks again soon.
    var isOpen: Bool { lock.map { $0.state == .open } ?? true }

    static let shared: OutsideStore = {
        // (without the group `UserDefaults(suiteName:)` would give one that nobody else reads)
        guard let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
              let d = UserDefaults(suiteName: group)
        else {
            return OutsideStore(defaults: .standard, isShared: false, lock: FirstUnlock.own)
        }
        return OutsideStore(defaults: d, lock: FirstUnlock.group(group, in: folder, defaults: d))
    }()

    private enum Key { static let state = "outside.state.v1", stop = "outside.stop.v1", board = "outside.board.v2.",
                                  waiting = "outside.waiting.v1", indexed = "outside.indexed.v1"
    }

    func read<T: Decodable>(_ key: String) -> T? {
        !isOpen ? nil : defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(
                T.self,
                from: $0
            ) }
    }
    func write<T: Encodable>(_ value: T?, _ key: String) {
        guard isOpen else { return }
        if let value,
           let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }

    /// What the app said last; nil before it was opened (or without the group, in an extension).
    var told: OutsideState? { read(Key.state) }
    var state: OutsideState { told ?? .none }
    /// Whether it is news.
    @discardableResult
    func tell(_ s: OutsideState) -> Bool {
        guard isOpen, told != s else { return false }
        write(s, Key.state)
        return true
    }

    /// The stop whose board was opened last: what a widget without a stop of its own shows.
    var lastStop: OutsideStop? { read(Key.stop) }
    func remember(_ stop: OutsideStop) {
        write(stop, Key.stop)
    }
    /// Whatever tells which stops were looked at: it goes with the search history.
    func forgetStops() {
        guard isOpen else { return }
        for key in [Key.stop, Self.oldBoards] + boardKeys { defaults.removeObject(forKey: key) }
    }

    /// The places Spotlight has; nil: never given any.
    var indexed: [OutsidePlace]? { read(Key.indexed) }
    func index(_ places: [OutsidePlace]) {
        write(places, Key.indexed)
    }

    // MARK: The boards the widgets have

    static let maxBoards = 6
    /// (all boards in one value, as the first builds had them: two widgets that wrote at once lost one)
    private static let oldBoards = "outside.boards.v1"
    private var boardKeys: [String] { defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(Key.board) } }
    func board(of uic: String) -> KeptBoard? {
        read(Key.board + uic)
    }
    func forgetBoard(of uic: String) {
        write(KeptBoard?.none, Key.board + uic)
    }
    /// All but those of these stops.
    func forgetBoards(but kept: Set<String>) {
        guard isOpen else { return }
        for key in boardKeys where !kept.contains(String(key.dropFirst(Key.board.count))) {
            defaults.removeObject(forKey: key)
        }
    }
    /// Keeps a stop's board, each under a key of its own, and of the others the newest.
    func keep(_ board: KeptBoard, of uic: String) {
        guard isOpen else { return }
        let key = Key.board + uic
        write(board, key)
        if defaults.object(forKey: Self.oldBoards) != nil { defaults.removeObject(forKey: Self.oldBoards) }
        let others = boardKeys.filter { $0 != key }
        guard others.count >= Self.maxBoards else { return }
        func tried(_ key: String) -> Date {
            (read(key) as KeptBoard?)?.tried ?? .distantPast
        }
        for (old, _) in others.map({ ($0, tried($0)) }).sorted(by: { $0.1 < $1.1 })
            .prefix(others.count + 1 - Self.maxBoards) { defaults.removeObject(forKey: old) }
    }

    // MARK: A shared place

    func wait(_ s: SharedWaiting) {
        write(s, Key.waiting)
    }
    var hasWaiting: Bool { (read(Key.waiting) as SharedWaiting?) != nil }
    /// The place that waits, once; nil where it came too long ago.
    func takeWaiting(now: Date) -> SharedWaiting? {
        guard let s: SharedWaiting = read(Key.waiting) else { return nil }
        write(Optional<SharedWaiting>.none, Key.waiting)
        return abs(now.timeIntervalSince(s.at)) <= Self.waitsS ? s : nil
    }
}
