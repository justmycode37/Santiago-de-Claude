import Foundation

/// The last answers for the cards, kept on the device for when there is no connection. They tell where you go and where you were: they are deleted with the
/// search history and with the permission to know where you are.
nonisolated struct NowKept: Codable, Sendable {
    struct Answer: Codable, Sendable {
        var options: [NowOption]
        var asked: Double
        var from: LatLon
        /// Where to: Home and Work keep their card when they move.
        var to: End

        /// Its times are some that a card can say. A walk starts whenever it is looked at: there it is how long it takes that counts.
        var isSound: Bool {
            let times = 0 ... Double(UInt32.max), counts = 0 ... Int(Int32.max),
                delays = Int(Int32.min) ... Int(Int32.max), month = 30 * 86_400.0
            return times.contains(asked) && options.allSatisfy { o in
                times.contains(o.leave) && times
                    .contains(o.arrive) && (!o.isWalk || abs(o.arrive - o.leave) <= month) && delays
                    .contains(o.late) && counts.contains(o.changes)
            }
        }
    }
    var answers: [String: Answer] = [:]

    /// Where a way goes.
    struct End: Codable, Hashable, Sendable {
        var at: LatLon
        var kanteID: String?

        init(_ p: HistoryPlace) {
            (at, kanteID) = (p.position, p.kanteID)
        }

        /// Two spots nearer than this are one, in metres.
        static let sameM = 25.0
        /// A way to the one is a way to the other.
        func isSame(_ e: End) -> Bool {
            kanteID == e.kanteID && at.metres(to: e.at) < Self.sameM
        }
    }

    static let key = "santiago.now.v1"
    /// Not kept longer than this: a walk never "leaves".
    static let maxS = Double(StartupPolicy.boardKeepS)

    static func read(_ defaults: UserDefaults) -> NowKept {
        var kept = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(NowKept.self, from: $0) } ?? NowKept()
        kept.answers = kept.answers.filter { $0.value.isSound }
        return kept
    }

    /// (where you were to about 10 m, as the map keeps it: "Leave in" is asked for anew 200 m further on)
    mutating func write(_ defaults: UserDefaults, now: Double) {
        func rounded(_ v: Double) -> Double {
            (v * 1e4).rounded() / 1e4
        }
        answers = answers.mapValues { a in
            var a = a
            a.from = LatLon(lat: rounded(a.from.lat), lon: rounded(a.from.lon))
            return a
        }
        answers = answers
            .filter { abs(now - $0.value.asked) < Self.maxS && NowOption.next($0.value.options, now: now) != nil }
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// As the app is opened: an answer whose last connection has gone says nothing any more, and goes from the device now, not only with the
    /// next `write`; so does one that is too old, a walk too.
    static func dropGone(_ defaults: UserDefaults, now: Double) {
        var kept = read(defaults)
        let all = kept.answers.count
        kept.answers = kept.answers.filter { abs(now - $0.value.asked) < maxS && NowOption.next(
            $0.value.options,
            now: now
        ) != nil }
        if kept.answers.count < all, let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: key) }
    }

    /// How many times they were deleted since the app started: who has them in memory lets go of them too.
    @MainActor private(set) static var deletions = 0

    /// What was made of them outside the app goes with them (`NowStore`).
    @MainActor static var whenForgotten: () -> Void = {}

    @MainActor static func forget(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        deletions += 1
        whenForgotten()
    }
}
