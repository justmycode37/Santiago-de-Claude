import Foundation

/// Which coach to take on a train ride, chosen once for the whole ride, and together with the trains before and after it
/// (ways/ride.rs): among the coaches that suit you (your class, open, a wheelchair space when you need
/// one, in the part of a dividing train that goes where you get off), the one with the shortest walk to its door where
/// you get on plus from its door where you get off. Crowding does not take part: the open forecast is one figure per
/// class for the whole train, which cannot tell two coaches apart.
nonisolated struct CoachPlan: Sendable {
    typealias Door = TrainLayout.Door
    typealias Missing = StationWire.Missing
    struct End: Hashable, Sendable { var idx: Int; var door: Door?; var seconds: Int? }
    /// How the train was laid for the nearest door.
    struct Lay: Sendable { var sectors: [String]; var around: Station3D.XY?; var maxLen: Double? }

    var coachID: String?
    var board: End?
    var alight: End?
    /// Why no coach is known to be right.
    var missing: Missing?
    /// The walks the choice weighed.
    var weighed: [StationWire.Side] = []
    /// Not a coach of your class but the nearest door of the train: of its coaches, over the timetable's sectors, or of
    /// four coaches where the way reaches the platform.
    var nearest: StationWire.Nearest?
    var lay: Lay?
}

nonisolated extension CoachPlan {
    init(_ p: StationWire.Plan) {
        self.init(
            coachID: p.coach, board: p.board.map(End.init), alight: p.alight.map(End.init), missing: p.missing,
            weighed: p.weighed, nearest: p.nearest,
            lay: p.lay.map { Lay(sectors: $0.sectors, around: $0.around.flatMap(Station3D.XY.from), maxLen: $0.maxLen) }
        )
    }
}

nonisolated extension CoachPlan.End {
    init(_ e: StationWire.At) {
        let door = e.door.flatMap { d in
            Station3D.XY.from(d.xy).flatMap { xy in
                Station3D.XY.from(d.inside).map { CoachPlan.Door(s: d.s, xy: xy, inside: $0, sector: d.sector) }
            }
        }
        self.init(idx: Int(e.idx), door: door, seconds: e.seconds.map(Int.init))
    }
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

    /// `again`: a formation could not be read now.
    private struct Answer: Sendable { var plans: StationWire.Plans?; var again: Bool }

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
        return (t.role == .board ? answer.plans?.board : answer.plans?.alight).map(CoachPlan.init)
    }

    private func ask(_ t: StationTrain, in row: [StationTrain], _ s: Settings) async -> Answer {
        var trains: [StationWire.Train] = [], again = false
        for r in row {
            let got = await formation(r), known = got.formation != nil
            if got.missing == .failed { again = true }
            trains.append(.init(
                alight: await end(r.alight, isNeeded: known && r.through),
                board: await end(r.board, isNeeded: known || r.id == t.id),
                formation: got.formation.map(StationWire.Formation.init), section: r.section, through: r.through
            ))
        }
        let p = s.prefs
        let wishes = StationWire.Wishes(
            day: p.day ?? StationRouter.today(), fewerStairs: p.fewerStairs, noEscalators: p.noEscalators,
            stepFree: p.stepFree, walkKmh: p.walkKmh, wheelchair: p.wheelchair
        )
        let all = StationWire.ride(.init(cls: s.travelClass, prefs: wishes, trains: trains))
        return Answer(plans: row.firstIndex(where: { $0.id == t.id }).flatMap { all?[$0] }, again: again)
    }

    private func end(_ e: StationTrain.End, isNeeded: Bool) async -> StationWire.End {
        var model: Station3D.Model?
        if isNeeded, let key = e.key { model = await loadModel(key) }
        return .init(ref: e.ref, sectors: e.sectors, station: (model?.opened?.id).map { Int($0) }, uic: e.uic,
                     walk: model.flatMap { e.walk?.place(in: $0) })
    }
}
