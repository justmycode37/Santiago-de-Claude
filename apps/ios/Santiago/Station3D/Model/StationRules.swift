import Foundation

/// A station as the shared rules have it open (engine/rust/crates/rules/src/ways.rs). They read its files, keep them and answer by its number for as long as the app
/// runs. Without a number there are no answers.
nonisolated struct StationRules: Sendable {
    let id: UInt64

    private init(_ handle: UInt64) {
        id = handle
    }
    private init?(_ files: StationWire.Published) {
        guard let n = StationWire.open(files) else { return nil }
        id = UInt64(n)
    }
    /// The published files as they are.
    static func open(model: String, solid: String?) -> StationRules? {
        StationRules(.init(model: model, solid: solid))
    }
    /// One plan of a pack of them.
    static func open(layout: String, uic: String) -> StationRules? {
        StationRules(.init(key: uic, layout: layout))
    }
    /// A station that is made here.
    static func open(_ m: Station3D.Model) -> StationRules? {
        StationRouter.load(m).map { StationRules($0) }
    }

    private struct Question<From: Encodable, To: Encodable>: Encodable {
        var id: UInt64, what: String, from: From?, to: To?, prefs: StationRouter.Prefs
        /// The parts a direction is made of, for another language than English.
        var localize: Bool?
    }
    private func ask<Answer: Decodable>(
        _ what: String, _ from: (some Encodable)?, _ to: (some Encodable)?, _ prefs: StationRouter.Prefs,
        directions: Bool = false
    ) -> Answer? {
        var prefs = prefs
        prefs.day = prefs.day ?? StationRouter.today()
        let q = Question(id: id, what: what, from: from, to: to, prefs: prefs, localize: directions ? true : nil)
        return StationRouter.ask(q, directions: directions)
    }
    func way(_ what: String, _ from: StationRouter.Endpoint, _ to: StationRouter.Endpoint,
             _ prefs: StationRouter.Prefs, directions: Bool = false) -> StationRouter.Reply?
    {
        ask(what, from, to, prefs, directions: directions)
    }

    private static let nowhere: StationRouter.Endpoint? = nil

    // MARK: - Floors

    /// A place on a way whose floor is known by its number.
    struct Place: Encodable {
        var xy: Station3D.XY?
        var number: Double
    }
    /// The levels of these places; nil: not sure which.
    func floors(_ places: [Place]) -> [Double?] {
        struct Reply: Decodable { var floors: [Double?] }
        let reply: Reply? = ask("floors", places, Self.nowhere, .init())
        return reply?.floors ?? places.map { _ in nil }
    }

    // MARK: - Closures

    /// What is closed on a day, by its place in the model's lists, and what the station announces.
    struct Closures: Decodable, Sendable {
        var stops: Set<Int> = [], entrances: Set<Int> = [], areas: Set<Int> = []
        var connectors: Set<Int> = [], edges: Set<Int> = []
        var notices: [Station3D.Notice] = []
    }
    func closures(on day: String?) -> Closures {
        struct Reply: Decodable { var closures: Closures }
        let reply: Reply? = ask("closures", Self.nowhere, Self.nowhere, .init(day: day))
        return reply?.closures ?? Closures()
    }

    // MARK: - Vehicles

    struct Standing: Decodable { var layout: TrainLayout?, layouts: [TrainLayout]? }
    /// Where trains, trams and buses stand (`TrainLayout`).
    func vehicles(_ what: String, _ question: some Encodable) -> Standing? {
        ask(what, question, Self.nowhere, .init())
    }

    // MARK: - Doors

    /// A train as an end of a walk, by the doors of each coach in question. `exact`: right at a door, not only in its sector.
    struct TrainEnd: Encodable {
        struct Stop: Encodable {
            // (on a line of its own, or it cannot be left out)
            var uic: String?
            var ref: String
        }
        var stop: Stop, doors: [[TrainLayout.Door]], exact = false
    }
    /// The shortest walk between two coaches and the doors it takes. `rank`: how it compares with others.
    struct DoorWalk: Decodable { var from: Int, to: Int, seconds: Int, rank: Double }
    struct DoorWalks: Decodable { var walks: [[DoorWalk?]], best: [Int]? }
    /// The best doors for a walk to a train, from one, or from train to train: from each coach (or the place) to each.
    func doors(_ from: some Encodable, _ to: some Encodable, _ prefs: StationRouter.Prefs) -> DoorWalks? {
        ask("doors", from, to, prefs)
    }
}

nonisolated extension Station3D.Model {
    /// The station at the rules; nil: they cannot read it.
    var opened: StationRules? { rules ?? StationRouter.prepare(self).rules }

    /// The level of a place whose floor is known by its number (`LevelNumbers`): where two floors share it the one one walks on there, else the lowest of them.
    func level(numbered n: Double, at p: Station3D.XY) -> Double {
        level(numbered: [.init(xy: p, number: n)])[0]
    }
    func level(numbered places: [StationRules.Place]) -> [Double] {
        // (most stations have a number for each floor, and it is the floor's own)
        guard levels.contains(where: { $0.number != $0.id }) else { return places.map(\.number) }
        let known: [Double?] = opened?.floors(places) ?? places.map { _ in nil }
        return zip(places, known).map { p, l in l ?? levels.first(where: { $0.number == p.number })?.id ?? p.number }
    }
}
