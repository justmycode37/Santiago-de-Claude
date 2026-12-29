import Foundation

// What the watch does with what the iPhone says (docs/watch.md, "Between iPhone and watch"), without a screen: `WatchModel` shows it.

/// What has come: the last letter, and what was said of the trip after it.
nonisolated struct WatchHeard: Equatable, Sendable {
    private(set) var letter: WatchNews?
    /// (only one that is newer than the letter)
    private(set) var word: WatchTripWord?
    /// Goes up with each that counted. An ask remembers it.
    private(set) var count = 0

    /// The two together: of the trip the newer one counts.
    var news: WatchNews? {
        guard var n = letter, let word else { return letter }
        n.trip = word.trip
        // (its rides are of the trip before, or of another way than the one they are on by now: the right ones come with the next letter)
        if word.trip.map({ !$0.isSameWay(as: letter?.trip) }) ?? true { n.journeys.removeAll(where: \.isFollowed) }
        return n
    }

    /// An older letter that comes late does not count, and one that is older than the word leaves that as it is.
    /// - Parameter asked: `count` when it was asked for, where it is an answer. With nothing heard since then it is the newest whatever its time says: the iPhone's clock may
    ///   have been set back, or its app installed anew.
    /// - Returns: whether it counts
    mutating func hear(_ new: WatchNews, asked: Int? = nil) -> Bool {
        let isNewest = asked == count
        guard isNewest || new.at >= letter?.at ?? 0 else { return false }
        letter = new
        if isNewest || new.at >= word?.at ?? 0 { word = nil }
        count += 1
        return true
    }
    mutating func hear(_ new: WatchTripWord) -> Bool {
        guard new.at >= max(letter?.at ?? 0, word?.at ?? 0) else { return false }
        word = new
        count += 1
        return true
    }
}

/// Keeps it for the next start, in the app's own defaults, and tells the complications what they need of it (`OutsideStore`). What the iPhone names no longer is
/// gone here too. Before the watch is unlocked for the first time after a restart nothing can be read or written, and watchOS may start the app before that: what is
/// heard until then waits.
nonisolated struct WatchInbox {
    let store: OutsideStore
    let own: UserDefaults
    private(set) var heard = WatchHeard()
    private(set) var isRead = false

    init(store: OutsideStore, own: UserDefaults) {
        (self.store, self.own) = (store, own)
    }

    private static let wordKey = "word.v1"

    /// Reads what is kept, once that can be done, and takes what has waited.
    /// - Returns: nil: not now, or it was read before; else whether the complications are to be drawn again
    mutating func open() -> Bool? {
        guard !isRead, store.isOpen else { return nil }
        isRead = true
        let early = heard
        heard = WatchHeard()
        if let letter: WatchNews = read(WatchNews.key) { _ = heard.hear(letter) }
        if let word: WatchTripWord = read(Self.wordKey) { _ = heard.hear(word) }
        store.lock?.leave()
        let isNews = early.letter.flatMap { take($0) } ?? false
        if let word = early.word { _ = take(word) }
        return isNews
    }

    /// - Returns: nil: it does not count, or waits; else whether the complications are to be drawn again
    mutating func take(_ new: WatchNews, asked: Int? = nil) -> Bool? {
        let old = heard.letter
        guard heard.hear(new, asked: asked), isRead else { return nil }
        keep()
        var isNews = store.tell(new.state)
        for stop in Set(old?.stops ?? []).subtracting(new.stops) { store.forgetBoard(of: stop.uic) }
        if store.lastStop != new.last {
            // (without one the history was cleared: nothing stays of what was looked at)
            if let last = new.last { store.remember(last) } else { store.forgetStops() }
            isNews = true
        }
        store.tellFaces(new, was: old, isNews: isNews)
        return isNews
    }
    /// - Returns: whether it counts
    mutating func take(_ new: WatchTripWord) -> Bool {
        guard heard.hear(new), isRead else { return false }
        keep()
        return true
    }

    private func read<T: Decodable>(_ key: String) -> T? {
        own.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func keep() {
        func write<T: Encodable>(_ value: T?, _ key: String) {
            guard let value else { return own.removeObject(forKey: key) }
            // (what cannot be written leaves what is there)
            if let data = try? JSONEncoder().encode(value) { own.set(data, forKey: key) }
        }
        write(heard.letter, WatchNews.key)
        write(heard.word, Self.wordKey)
    }
}
