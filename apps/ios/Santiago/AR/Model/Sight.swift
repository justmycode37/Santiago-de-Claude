import Foundation

/// What the camera read, matched with the stops and departures around: the rules written once for all apps (engine/rust/crates/sight, docs/ar-matching.md).
/// Each `Sight` keeps the stops, the country and the departures it was told. It may be asked from any thread, by one after the other. Where the app was built
/// without the engine's library it answers nothing, and the camera names nothing.
nonisolated final class Sight: Sendable {
    private let camera = Sight.number()

    deinit { let _: Nothing? = ask("forget", Nothing()) }

    func ask<Answer: Decodable>(_ what: String, _ with: some Encodable, as _: Answer.Type = Answer.self) -> Answer? {
        Rules.ask(.sight, Question(camera: camera, ask: what, with: with))
    }
    func tell(_ what: String, _ with: some Encodable) {
        let _: Nothing? = ask(what, with)
    }

    private struct Question<With: Encodable>: Encodable { var camera: Int, ask: String, with: With }
    private struct Nothing: Codable {}

    private static let count = Count()
    private final class Count: @unchecked Sendable {
        let lock = NSLock()
        var last = 0
    }
    private static func number() -> Int {
        count.lock.withLock {
            count.last += 1
            return count.last
        }
    }

    // MARK: Signs

    struct Accuracy: Encodable { var accuracy: Double }
    struct Reach: Decodable { var metres: Double }

    /// A stop near the phone, what stands on the posts of its edges and what leaves from them.
    struct Stop: Encodable, Equatable, Sendable {
        var name: String, distance: Double, edges: [String], services: [Service]
    }
    /// `edge` nil: not known.
    struct Service: Encodable, Equatable, Sendable {
        var edge: Int?
        var lines: [String], destinations: [String]
    }
    struct Stops: Encodable { var stops: [Stop] }

    /// Every stop's name, and the longitude and latitude of each, one after the other.
    struct Country: Encodable { var names: [String], at: [Double] }

    /// `aspect`: the picture's width by its height; `position`: longitude and latitude; `likely`: the stop that is here while no name is read.
    struct Sign: Encodable, Sendable {
        var texts: [SeenText], aspect: Double
        var position: [Double]?
        var likely: Int?
    }

    struct SignRead: Decodable, Sendable {
        /// `stop`: its place among those nearby, or in the country without a position.
        struct Hit: Decodable, Sendable { var stop: Int, score: Double, at: TextBox }
        /// `destination` nil: its label was read.
        struct Edge: Codable, Sendable {
            var edge: Int
            var destination: String?
            var maybe: Bool
        }
        struct Elsewhere: Decodable, Sendable { var hit: Hit, distance: Double }

        var stop: Hit?
        var sure = false, others: [Hit] = []
        var plate: TextBox?
        var edge: Edge?
        var lines = 0
        var elsewhere: Elsewhere?
    }

    struct SignFrame: Encodable {
        struct Hit: Encodable { var id: String, score: Double }
        var at: Double, still: Bool, name: Hit?, others: [Hit], sure: Bool, likely: String?
        var edge: SignRead.Edge?, conflict: Bool, earlier: [String]?
    }

    struct Accumulated: Decodable {
        struct Name: Decodable { var score: Double, at: Double, named: Bool, sure: Bool }
        struct Update: Decodable { var id: String, read: Name }
        var updates: [Update]?, target: String?, acceptEdge: Bool?, candidates: [String]?
    }

    func clearSigns() {
        tell("clearSigns", Nothing())
    }

    func cameraSign(live: Bool, still: Bool, vehicles: Bool, age: Double) -> Bool {
        struct Query: Encodable { var live: Bool, still: Bool, vehicles: Bool, age: Double }
        struct Answer: Decodable { var accept: Bool }
        let answer: Answer? = ask("cameraSign", Query(live: live, still: still, vehicles: vehicles, age: age))
        return answer?.accept == true
    }

    struct SignFix: Encodable, Sendable { var at: Double, accuracy: Double, outside: Double }
    struct Admission: Decodable, Sendable { var keep: [Int], take: [Int], far: Double?, weight: Double }

    /// The station owns its pending text. Only times, accuracy and distance outside its footprint are needed.
    func pendingSigns(times: [Double], now: Double, fix: SignFix? = nil, far: Double? = nil) -> Admission? {
        struct Query: Encodable { var times: [Double], now: Double, fix: SignFix?, far: Double? }
        return ask("pendingSigns", Query(times: times, now: now, fix: fix, far: far))
    }

    func repeatSign(_ key: String, at: Double, now: Double, seen: inout [String: Double]) -> Bool {
        struct Query: Encodable { var key: String, at: Double, now: Double, seen: [String: Double] }
        struct Answer: Decodable { var repeated: Bool, seen: [String: Double] }
        guard let answer: Answer = ask("repeatSign", Query(key: key, at: at, now: now, seen: seen)) else { return true }
        seen = answer.seen
        return answer.repeated
    }

    // MARK: Displays

    struct Departure: Encodable, Hashable, Sendable { var line: String, destination: String, vias: [String] = [] }
    /// `wanted`: which of them one waits for; `before`: its stops before one gets off.
    struct Departures: Encodable {
        var departures: [Departure], wanted: Int, before: [String] = [], at: Double? = nil
        var boarding: Boarding? = nil
    }
    struct Boarding: Encodable {
        struct Run: Encodable {
            var planned: Bool, pickup: Bool, departs: Bool, servesTo: Bool?
            var live: Bool, etaS: Double?, state: String?
        }
        let at: Double?
        let complete: Bool
        let runs: [Run]
    }
    /// For each departure a name of what its display shows, the same for the same display.
    struct Displays: Decodable { var displays: [String?] }

    struct Vehicle: Encodable { var texts: [SeenText], vehicle: TextBox, score: Double, others: [TextBox] }
    /// The text on a vehicle's display, and how far the picture can be trusted.
    struct Display: Codable, Sendable { var texts: [SeenText], quality: Double }

    struct Shown: Decodable, Sendable {
        enum Kind: String, Decodable, Sendable { case nothing, outOfService, wanted, other, unlisted, unclear }
        var shows: Kind, sure: Double
        /// For each display it can be, all departures that have it.
        var departures: [[Int]]
        /// The stop where the wanted line ends too early.
        var endsBefore: Int?
    }
}

/// As the rules write them: [x, y, width, height], and [text, how sure, x, y, width, height].
nonisolated extension TextBox: Codable {
    init(from d: Decoder) throws {
        var c = try d.unkeyedContainer()
        self.init(try c.decode(Double.self), try c.decode(Double.self), try c.decode(Double.self),
                  try c.decode(Double.self))
    }
    func encode(to e: Encoder) throws {
        var c = e.unkeyedContainer()
        for v in [x, y, w, h] { try c.encode(v) }
    }
}
nonisolated extension SeenText: Codable {
    init(from d: Decoder) throws {
        var c = try d.unkeyedContainer()
        text = try c.decode(String.self)
        score = try c.decode(Double.self)
        box = TextBox(try c.decode(Double.self), try c.decode(Double.self), try c.decode(Double.self),
                      try c.decode(Double.self))
    }
    func encode(to e: Encoder) throws {
        var c = e.unkeyedContainer()
        try c.encode(text)
        for v in [score, box.x, box.y, box.w, box.h] { try c.encode(v) }
    }
}
