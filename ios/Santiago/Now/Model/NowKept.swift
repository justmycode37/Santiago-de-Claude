import Foundation

/// The last answers for the cards, kept on the device for when there is no connection. They tell where you go: they are deleted with the
/// search history.
nonisolated struct NowKept: Codable, Sendable {
    struct Answer: Codable, Sendable { var options: [NowOption]; var asked: Double; var from: LatLon }
    var answers: [String: Answer] = [:]

    static let key = "santiago.now.v1"
    /// Not kept longer than this: a walk never "leaves".
    static let maxS = 12 * 3600.0

    static func read(_ defaults: UserDefaults) -> NowKept {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(NowKept.self, from: $0) } ?? NowKept()
    }

    mutating func write(_ defaults: UserDefaults, now: Double) {
        answers = answers.filter { abs(now - $0.value.asked) < Self.maxS && NowOption.next($0.value.options, now: now) != nil }
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// As the store is made: an answer whose last connection has gone says nothing any more, and goes from the device now, not only with the
    /// next `write`. One a card would still show without a connection (a walk, however old) stays until then.
    static func dropGone(_ defaults: UserDefaults, now: Double) {
        var kept = read(defaults)
        let all = kept.answers.count
        kept.answers = kept.answers.filter { NowOption.next($0.value.options, now: now) != nil }
        if kept.answers.count < all, let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: key) }
    }

    /// How many times they were deleted since the app started: who has them in memory lets go of them too.
    @MainActor private(set) static var deletions = 0

    @MainActor static func forget(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        deletions += 1
    }
}
