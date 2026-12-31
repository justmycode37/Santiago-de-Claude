import Foundation

/// Which coach to take on a train ride, chosen once for the whole ride, and together with the trains before and after it
/// (ways/ride.rs): among the coaches that suit you (your class, open, a wheelchair space when you need
/// one, in the part of a dividing train that goes where you get off), the one with the shortest walk to its door where
/// you get on plus from its door where you get off. Crowding does not take part: the open forecast is one figure per
/// class for the whole train, which cannot tell two coaches apart.
nonisolated struct CoachPlan: Decodable, Sendable {
    typealias Door = TrainLayout.Door
    struct End: Hashable, Decodable, Sendable { var idx: Int; var door: Door?; var seconds: Int? }
    enum Missing: String, Decodable,
        Sendable { case portion, travelClass = "class", wheelchair, unreachable, unmatched }
    enum Weighed: String, Decodable, Sendable { case walkIn = "in", walkOut = "out" }
    /// Not a coach of your class but the nearest door of the train: of its coaches, over the timetable's sectors, or of
    /// four coaches where the way reaches the platform.
    enum Nearest: String, Decodable, Sendable { case formation, sectors, arrival }
    /// How the train was laid for the nearest door.
    struct Lay: Decodable, Sendable { var sectors: [String]; var around: Station3D.XY?; var maxLen: Double? }

    var coachID: String?
    var board: End?
    var alight: End?
    /// Why no coach is known to be right.
    var missing: Missing?
    /// The walks the choice weighed.
    var weighed: [Weighed] = []
    var nearest: Nearest?
    var lay: Lay?

    private enum CodingKeys: String, CodingKey { case coachID = "coach", board, alight, missing, weighed, nearest, lay }
}

/// Chooses coaches; an answer is worked out once per ride and settings.
nonisolated final class CoachPlanner: Sendable {
    struct Settings: Sendable {
        var travelClass = 2
        var prefs = StationRouter.Prefs()
        var key: String {
            "\(travelClass)\(prefs.wheelchair ? "w" : "")\(prefs.stepFree ? "s" : "")\(prefs.fewerStairs ? "f" : "")\(prefs.noEscalators ? "e" : "")|\(prefs.walkKmh)|\(prefs.day ?? "")"
        }
    }

    private let formation: @Sendable (StationTrain) async -> TrainFormationStore.Got
    private let loadModel: @Sendable (String) async -> Station3D.Model?
    private let plans: AnswerCache<Answer>
    /// Seconds after which a question that could not be answered may be asked again.
    private static let retryS = 3.0

    private struct Rides: Encodable { var cls: Int; var prefs: StationRouter.Prefs; var trains: [Train] }
    private struct Train: Encodable {
        var formation: TrainFormation.Engine?, section: String?, through: Bool, board: End, alight: End
    }
    private struct End: Encodable {
        var station: UInt64?, uic: String, ref: String, sectors: String, walk: StationRouter.Endpoint?
    }
    /// What to say of a train where you get on, and where you get off.
    private struct Plans: Decodable { var board: CoachPlan?, alight: CoachPlan? }
    /// `again`: a formation could not be read now.
    private struct Answer: Sendable { var plans: Plans?; var again: Bool }

    init(now: @escaping @Sendable () -> Date = { Date() },
         formation: @escaping @Sendable (StationTrain) async -> TrainFormationStore
             .Got = { await TrainFormationStore.shared.formation(of: $0) },
         loadModel: @escaping @Sendable (String) async -> Station3D.Model?)
    {
        self.formation = formation; self.loadModel = loadModel
        plans = .init(now: now)
    }

    /// The coach and the doors of a ride, chosen together with the trains before and after it; nil when nothing is known.
    func plan(_ t: StationTrain, _ s: Settings) async -> CoachPlan? {
        guard t.isTrain else { return nil }
        let row = t.chain.isEmpty ? [t] : t.chain
        let answer = await plans.value(
            "\(row.map(\.id).joined(separator: ">"))|\(t.id)|\(s.key)",
            keep: { $0.again ? Self.retryS : .infinity }
        ) { [self] in await ask(t, in: row, s) }
        return t.role == .board ? answer.plans?.board : answer.plans?.alight
    }

    private func ask(_ t: StationTrain, in row: [StationTrain], _ s: Settings) async -> Answer {
        var trains: [Train] = [], again = false
        for r in row {
            let got = await formation(r), known = got.formation != nil
            if got.missing == .failed { again = true }
            trains.append(Train(
                formation: got.formation.map(TrainFormation.Engine.init), section: r.section, through: r.through,
                board: await end(r.board, isNeeded: known || r.id == t.id),
                alight: await end(r.alight, isNeeded: known && r.through)
            ))
        }
        var prefs = s.prefs
        prefs.day = prefs.day ?? StationRouter.today()
        let rides = Rides(cls: s.travelClass, prefs: prefs, trains: trains)
        let all: [Plans]? = Rules.ask(.ways, ["ride": rides])
        return Answer(plans: row.firstIndex(where: { $0.id == t.id }).flatMap { all?[$0] }, again: again)
    }

    private func end(_ e: StationTrain.End, isNeeded: Bool) async -> End {
        var model: Station3D.Model?
        if isNeeded, let key = e.key { model = await loadModel(key) }
        return End(station: model?.opened?.id, uic: e.uic, ref: e.ref, sectors: e.sectors,
                   walk: model.flatMap { e.walk?.endpoint(in: $0) })
    }
}
