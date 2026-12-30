import Foundation

/// The second notice of each ride: that they have to get off now, as the vehicle comes into their stop. The first one ("Next stop", `TripReminders.syncStops`) tells them to get ready.
/// By the true place of the vehicle where the phone has that, else by the time it is expected there: that one is booked ahead, and so it comes although the app sleeps or was ended.
nonisolated struct GetOffNow: Codable, Sendable, Equatable {
    struct Ride: Codable, Sendable, Equatable {
        /// When it is booked for; taken back; and when it came.
        var fire: Double, isOff = false, came: Double? = nil
        /// It came with the vehicle seen at the stop: that was it.
        var isRight: Bool? = nil
    }
    private(set) var rides: [String: Ride] = [:]

    static let prefix = "santiago.now."
    static func id(_ key: String) -> String {
        prefix + key
    }
    var ids: Set<String> { Set(rides.filter { !$0.value.isOff }.keys.map(Self.id)) }

    static let leadS = 8.0, moveS = 4.0

    /// What is known of a ride that they are to get off.
    struct Look: Encodable, Sendable {
        var key: String, stop: String, line: String
        /// When the vehicle is expected at the stop.
        var arrives: Double
        /// It is wanted, and still ahead of them; they were on it, and have got off at its stop.
        var isAhead: Bool, wasOn: Bool
        /// By its place it is about to halt at their stop; by its place it is far from there still, or they are not in it yet.
        var isThere: Bool, isFar: Bool
    }

    private struct Request: Encodable {
        var state: [String: Ride], looks: [Look], isAnew: Bool, now: Double
    }
    private struct Reply: Decodable {
        struct Order: Decodable {
            struct Notice: Decodable { var key: String, at: Double? }
            var book: Notice?, cancel: Notice?
        }
        var state: [String: Ride], orders: [Order]
    }

    mutating func sync(_ all: [Look], isAnew: Bool = false, now: Double) -> [NoticeOrder] {
        let request = Request(state: rides, looks: all, isAnew: isAnew, now: now)
        guard let reply = Rules.ask(.getOff, ["sync": request], as: Reply.self) else { return [] }
        rides = reply.state
        return reply.orders.map { order in
            if let cancel = order.cancel { return .cancel(Self.id(cancel.key)) }
            let book = order.book!, look = all.first { $0.key == book.key }!
            return .book(Self.notice(look, at: book.at))
        }
    }
    /// One has come since then, now or a moment ago: where iOS shows none the app has to say so itself. (An app that was asleep for longer is too late.)
    func hasCome(since was: GetOffNow, now: Double) -> Bool {
        rides.contains { key, r in r.came.map { now - $0 < Self.moveS } == true && was.rides[key]?.came != r.came }
    }
    /// It has been said that they are to get off this ride now, and nothing has taken that back.
    func isSaid(_ key: String) -> Bool {
        rides[key].map { !$0.isOff && $0.came != nil } == true
    }
    mutating func stop() -> [NoticeOrder] {
        defer { rides = [:] }
        return ids.sorted().map { .cancel($0) }
    }

    private static func notice(_ l: Look, at: Double?) -> TripNotice {
        .init(
            id: id(l.key),
            kind: .stop,
            title: String(localized: "Get off now: \(l.stop)"),
            body: String(localized: "The \(l.line) is at your stop."),
            at: at
        )
    }
}

nonisolated extension TripFollower {
    /// The rides from the one they are on, as the notice at their stop needs them.
    /// - Parameter stands: which vehicle they are in, and the number of the stop at which it stands or has just stood, where that is known (`OwnTracker.stands`)
    func getOffs(wanted: Bool, stands: (id: String, seq: Int)? = nil, now: Double) -> [GetOffNow.Look] {
        let standing = stands.flatMap { step(leaving: $0.id, at: $0.seq) }
        return exits(now: now, standing: standing)?.map { x in
            let r = ride(x.i)
            return .init(key: TripReminders.stopKey(r), stop: r.to.stopName, line: LiveNews.name(r.line),
                         arrives: x.arrives / 1000, isAhead: wanted && x.isAhead, wasOn: wanted && x.wasOn,
                         isThere: x.isThere, isFar: x.isFar)
        } ?? []
    }
}
