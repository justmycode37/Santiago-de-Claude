import Foundation

/// Which coach to take on a train ride, chosen once for the whole ride, and together with the trains before and after it
/// (train-layout.ts, "planCoach"): among the coaches that suit you (your class, open, a wheelchair space when you need
/// one, in the part of a dividing train that goes where you get off), the one with the shortest walk to its door where
/// you get on plus from its door where you get off. Crowding does not take part: the open forecast is one figure per
/// class for the whole train, which cannot tell two coaches apart.
nonisolated struct CoachPlan: Sendable {
    typealias Door = TrainLayout.Door
    struct End: Hashable, Sendable { var idx: Int; var door: Door?; var seconds: Int? }
    enum Missing: String, Sendable { case portion, travelClass = "class", wheelchair, unreachable, unmatched }
    enum Weighed: String, Sendable { case walkIn = "in", walkOut = "out" }
    /// Not a coach of your class but the nearest door of the train: of its coaches, over the timetable's sectors, or of
    /// four coaches where the way reaches the platform.
    enum Nearest: String, Sendable { case formation, sectors, arrival }
    /// How the train was laid for the nearest door.
    struct Lay: Sendable { var sectors: [String]; var around: Station3D.XY?; var maxLen: Double? }

    var coachID: String?
    var board: End?
    var alight: End?
    var missing: Missing?
    /// The walks the choice weighed.
    var weighed: [Weighed] = []
    var nearest: Nearest?
    var lay: Lay?

    /// The candidate with the shortest walk in plus out. A side weighed for some candidates rules out those it has no
    /// way for; a side weighed for none does not count. Ties: the shorter walk in, then the order given.
    struct Candidate: Hashable, Sendable, Encodable { var id: String; var inS: Double?; var outS: Double? }
    static func pick(_ cands: [Candidate]) -> String? {
        let input = cands.map { c in
            Candidate(id: c.id, inS: c.inS.map { $0.isFinite ? $0 : -1 }, outS: c.outS.map { $0.isFinite ? $0 : -1 })
        }
        return Rules.ask(.formation, ["pick": input])
    }
}

/// Chooses coaches; an answer is worked out once per ride and settings.
nonisolated final class CoachPlanner: Sendable {
    typealias Endpoint = StationRouter.Endpoint
    typealias Door = TrainLayout.Door

    struct Settings: Sendable {
        var travelClass = 2
        var prefs = StationRouter.Prefs()
        var key: String {
            "\(travelClass)\(prefs.wheelchair ? "w" : "")\(prefs.stepFree ? "s" : "")\(prefs.fewerStairs ? "f" : "")\(prefs.noEscalators ? "e" : "")|\(prefs.walkKmh)|\(prefs.day ?? "")"
        }
    }

    private let formation: @Sendable (StationTrain) async -> TrainFormationStore.Got
    private let loadModel: @Sendable (String) async -> Station3D.Model?
    private struct Planned: Sendable { var plan: CoachPlan?; var again = false }
    private let plans: AnswerCache<Planned>
    private let chains: AnswerCache<[String: CoachPlan]?>
    /// Seconds after which a question that could not be answered may be asked again.
    private static let retryS = 3.0
    private struct Chain: Encodable {
        var counts: [Int]
        var first, last: [Double?]?
        var changes: [[[Double?]]?]
    }
    private struct Nearest: Encodable { var coaches: [TrainCoach]?; var section: Bool; var missing: String? }
    private struct Options: Decodable { var indices: [Int]; var maxLen: Double }

    init(now: @escaping @Sendable () -> Date = { Date() },
         formation: @escaping @Sendable (StationTrain) async -> TrainFormationStore
             .Got = { await TrainFormationStore.shared.formation(of: $0) },
         loadModel: @escaping @Sendable (String) async -> Station3D.Model?)
    {
        self.formation = formation; self.loadModel = loadModel
        plans = .init(now: now); chains = .init(now: now)
    }

    /// The coach for a ride; nil when its formation is not known.
    func plan(_ t: StationTrain, _ settings: Settings) async -> CoachPlan? {
        await plans
            .value("\(t.id)|\(settings.key)",
                   keep: { $0.again ? Self.retryS : $0.plan != nil ? .infinity : 0 })
            { [self] in
                guard t.chain.count > 1 else { return Planned(plan: await single(t, settings)) }
                let ch = t.chain
                let all = await chains.value(
                    "\(ch.map(\.id).joined(separator: ">"))|\(settings.key)",
                    keep: { $0 == nil ? Self.retryS : .infinity }
                ) { [self] in
                    await chainPlan(ch, settings)
                }
                if let p = all?[t.id] { return Planned(plan: p) }
                return Planned(plan: await single(t, settings), again: all == nil)
            }.plan
    }

    // MARK: - One stop of the way

    private typealias Pick = TrainFormation.Pick
    private struct Stage: Sendable {
        var t: StationTrain; var atB: [TrainCoach]; var atA: [TrainCoach]?; var picks: [Pick]
    }
    private enum Staged: Sendable { case ready(Stage), missing(CoachPlan.Missing), later, unknown }

    private func stage(_ ride: StationTrain, _ s: Settings) async -> Staged {
        let t = ride.with(role: .board), f = await formation(t), at = TrainFormationStore.coaches(f, at: t)
        guard let atB = at.coaches else { return at.missing == .failed ? .later : .unknown }
        let atA = t.through ? TrainFormationStore.coaches(f, at: t.with(role: .alight)).coaches : nil
        guard let fit = TrainFormation.selection(atB, travelClass: s.travelClass,
                                                 wheelchair: s.prefs.wheelchair, alight: atA) else { return .unknown }
        if let missing = fit.missing.flatMap(CoachPlan.Missing.init(rawValue:)) { return .missing(missing) }
        return .ready(Stage(t: ride, atB: atB, atA: atA, picks: fit.matches))
    }

    private struct Walk { var door: Door; var seconds: Int; var rank: Double }

    /// A train as an end of a walk: the doors of these coaches.
    private static func train(_ end: StationTrain.End, _ layout: TrainLayout, _ coaches: [Int],
                              exact: Bool = false) -> StationRules.TrainEnd
    {
        .init(stop: .init(uic: end.uic, ref: end.ref), doors: coaches.map { layout.doors(of: $0) }, exact: exact)
    }

    private static func stop(_ end: StationTrain.End, _ d: Door) -> Endpoint {
        .stop(StationRouter.StopRef(uic: end.uic, ref: end.ref, sector: d.sector, at: d.xy))
    }

    private func laid(_ end: StationTrain.End,
                      _ coaches: [TrainCoach]) async -> (model: Station3D.Model, layout: TrainLayout)?
    {
        guard let key = end.key, let model = await loadModel(key), let layout = TrainLayout.layout(
            model,
            ref: end.ref,
            coaches: coaches
        ), !layout.guessed
        else { return nil }
        return (model, layout)
    }

    /// One end of the ride in its station's model: the best door of each coach asked for, for the walk to it or from it.
    private struct Side { var layout: TrainLayout; var best: [Walk?] }

    private func side(
        _ end: StationTrain.End,
        _ coaches: [TrainCoach],
        _ indices: [Int],
        into: Bool,
        anchor: Anchor?,
        _ s: Settings
    ) async -> Side? {
        guard let anchor, let (model, layout) = await laid(end, coaches) else { return nil }
        let place = anchor.endpoint(in: model), train = Self.train(end, layout, indices)
        guard let found = into ? model.opened?.doors(place, train, s.prefs)
            : model.opened?.doors(train, place, s.prefs)
        else { return Side(layout: layout, best: indices.map { _ in nil }) }
        let walks: [StationRules.DoorWalk?] = into ? found.walks[0] : found.walks.map { $0[0] }
        let best = zip(indices, walks).map { idx, walk in
            walk.map { w in
                Walk(door: layout.doors(of: idx)[into ? w.to : w.from], seconds: w.seconds, rank: w.rank)
            }
        }
        return Side(layout: layout, best: best)
    }

    private enum Anchor: Sendable {
        case point(Station3DPoint), endpoint(Endpoint)
        func endpoint(in model: Station3D.Model) -> Endpoint {
            switch self { case .point(let p): p.endpoint(in: model); case .endpoint(let e): e }
        }
    }

    /// Where the walk to the train starts: at the door of the train you come from, when its coach is known.
    private func anchorIn(_ t: StationTrain, _ s: Settings) async -> Anchor? {
        if var via = t.board.via, via.alight.key == t.board.key {
            let chain = !via.chain.isEmpty ? via.chain : t.chain.contains { $0.id == via.id } ? t.chain : []
            via.chain = chain; via.role = .alight
            if let door = await plan(via, s)?.alight?.door { return .endpoint(Self.stop(via.alight, door)) }
        }
        return t.board.walk.map(Anchor.point)
    }

    private func end(
        _ e: StationTrain.End,
        _ coaches: [TrainCoach],
        _ layout: TrainLayout?,
        _ idx: Int,
        _ door: Door?,
        _ seconds: Int?
    ) async -> CoachPlan.End {
        if let door { return .init(idx: idx, door: door, seconds: seconds) }
        let L = if let layout { layout as TrainLayout? } else { await laid(e, coaches)?.layout }
        return .init(idx: idx, door: L?.doors(of: idx).first, seconds: seconds)
    }

    private static func weighed(_ i: Bool,
                                _ o: Bool) -> [CoachPlan.Weighed]
    {
        (i ? [.walkIn] : []) + (o ? [.walkOut] : [])
    }

    // MARK: - One train

    private func single(_ t: StationTrain, _ s: Settings) async -> CoachPlan? {
        guard t.isTrain, t.through || t.role != .alight else { return nil }
        let st: Stage
        switch await stage(t, s) {
        case .ready(let x): st = x
        case .missing(let m): return CoachPlan(missing: m)
        case .later, .unknown: return nil
        }
        let sideB = await side(t.board, st.atB, st.picks.map(\.i), into: true, anchor: anchorIn(t, s), s)
        var sideA: Side?
        if t.through, let atA = st.atA { sideA = await side(
            t.alight,
            atA,
            st.picks.map(\.ia),
            into: false,
            anchor: t.alight.walk.map(Anchor.point),
            s
        ) }
        let cands = st.picks.enumerated().map { k, p in
            CoachPlan.Candidate(
                id: p.id,
                inS: sideB.map { $0.best[k]?.rank ?? .infinity },
                outS: sideA.map { $0.best[k]?.rank ?? .infinity }
            )
        }
        let weighed = Self.weighed(sideB != nil, sideA != nil)
        guard let id = CoachPlan.pick(cands),
              let k = st.picks.firstIndex(where: { $0.id == id })
        else { return CoachPlan(
            missing: .unreachable,
            weighed: weighed
        ) }
        let p = st.picks[k], b = sideB?.best[k], a = sideA?.best[k]
        var out = CoachPlan(
            coachID: id,
            board: await end(t.board, st.atB, sideB?.layout, p.i, b?.door, b?.seconds),
            weighed: weighed
        )
        if let atA = st.atA,
           p.ia >= 0 { out.alight = await end(t.alight, atA, sideA?.layout, p.ia, a?.door, a?.seconds) }
        return out
    }

    // MARK: - Trains in a row

    private struct Hop { var from: Door; var to: Door; var seconds: Int; var rank: Double }
    /// `walks`: by the places of both coaches in the picks.
    private struct Change { var LA: TrainLayout; var LB: TrainLayout; var walks: [[Hop?]] }

    /// The walks of a change from each coach that may be got off to each that may be got on.
    private func change(_ a: Stage, _ b: Stage, _ s: Settings) async -> Change? {
        guard let key = a.t.alight.key, key == b.t.board.key, let model = await loadModel(key),
              let LA = TrainLayout.layout(model, ref: a.t.alight.ref, coaches: a.atA), let LB = TrainLayout.layout(
                  model,
                  ref: b.t.board.ref,
                  coaches: b.atB
              ),
              !LA.guessed, !LB.guessed else { return nil }
        let off = a.picks.map(\.ia), on = b.picks.map(\.i)
        let found = model.opened?.doors(Self.train(a.t.alight, LA, off), Self.train(b.t.board, LB, on), s.prefs)
        let walks: [[Hop?]] = off.indices.map { i in
            on.indices.map { j in
                guard let w = found?.walks[i][j] else { return nil }
                return Hop(from: LA.doors(of: off[i])[w.from], to: LB.doors(of: on[j])[w.to],
                           seconds: w.seconds, rank: w.rank)
            }
        }
        return Change(LA: LA, LB: LB, walks: walks)
    }

    /// The coaches of trains that follow each other with a change between, all walks added up; empty: to be planned one
    /// by one; nil: a formation could not be read now.
    private func chainPlan(_ chain: [StationTrain], _ s: Settings) async -> [String: CoachPlan]? {
        var ready: [Stage] = [], later = false
        for t in chain {
            switch await stage(t, s) {
            case .ready(let x) where x.atA != nil: ready.append(x)
            case .later: later = true
            default: return [:]
            }
        }
        if later { return nil }
        let S = ready, n = S.count
        async let firstSide = side(
            S[0].t.board,
            S[0].atB,
            S[0].picks.map(\.i),
            into: true,
            anchor: S[0].t.board.walk.map(Anchor.point),
            s
        )
        async let lastSide = side(
            S[n - 1].t.alight,
            S[n - 1].atA!,
            S[n - 1].picks.map(\.ia),
            into: false,
            anchor: S[n - 1].t.alight.walk.map(Anchor.point),
            s
        )
        var changes: [Change?] = []
        for k in 0 ..< (n - 1) { changes.append(await change(S[k], S[k + 1], s)) }
        let first = await firstSide, last = await lastSide
        let costs = Chain(
            counts: S.map { $0.picks.count },
            first: first.map { $0.best.map { $0?.rank } },
            last: last.map { $0.best.map { $0?.rank } },
            changes: changes.map { $0?.walks.map { row in row.map { $0?.rank } } }
        )
        guard let indices: [Int] = Rules.ask(.formation, ["chain": costs]) else { return [:] }
        var out: [String: CoachPlan] = [:]
        for k in 0 ..< n {
            let st = S[k], at = indices[k], p = st.picks[at]
            let before = k > 0 ? changes[k - 1] : nil, after = k < n - 1 ? changes[k] : nil
            let inW = k == 0 ? first?.best[at] : nil, outW = k == n - 1 ? last?.best[at] : nil
            let chIn = k > 0 ? before?.walks[indices[k - 1]][at] : nil,
                chOut = k < n - 1 ? after?.walks[at][indices[k + 1]] : nil
            out[st.t.id] = CoachPlan(
                coachID: p.id,
                board: await end(
                    st.t.board,
                    st.atB,
                    k > 0 ? before?.LB : first?.layout,
                    p.i,
                    inW?.door ?? chIn?.to,
                    inW?.seconds ?? chIn?.seconds
                ),
                alight: await end(
                    st.t.alight,
                    st.atA!,
                    k < n - 1 ? after?.LA : last?.layout,
                    p.ia,
                    outW?.door ?? chOut?.from,
                    outW?.seconds ?? chOut?.seconds
                ),
                weighed: Self.weighed(k > 0 ? before != nil : first != nil, k < n - 1 ? after != nil : last != nil)
            )
        }
        return out
    }

    // MARK: - The nearest door

    /// No coach of your class can be chosen: the door of the train nearest the way. With the formation, the nearest
    /// open coach with seats; without it, the train laid over the timetable's sectors, or four coaches round where the
    /// way reaches the platform (`around`).
    func nearestDoor(
        _ t: StationTrain,
        _ s: Settings,
        sectors: [String],
        around: Station3D.XY?,
        coaches: [TrainCoach]? = nil,
        missing: CoachPlan.Missing? = nil
    ) async -> CoachPlan? {
        guard t.isTrain, t.role == .board else { return nil }
        let request = Nearest(coaches: coaches, section: t.section != nil, missing: missing?.rawValue)
        guard let options: Options = Rules.ask(.formation, ["nearest": request]) else { return nil }
        guard let key = t.board.key, let model = await loadModel(key),
              let anchor = await anchorIn(t, s)?.endpoint(in: model) else { return nil }
        let known = !sectors.isEmpty, pk = StationRouter.platformKey(t.board.ref)
        var all: [String] = []
        for x in model.sectors
            where StationRouter.platformKey(x.ref) == pk && !all.contains(x.name) { all.append(x.name) }
        let lay: CoachPlan.Lay? = coaches != nil ? nil : known ? .init(sectors: sectors) : .init(
            sectors: all,
            around: around,
            maxLen: options.maxLen
        )
        guard let layout = TrainLayout.layout(
                  model,
                  ref: t.board.ref,
                  coaches: coaches,
                  sectors: lay?.sectors ?? [],
                  around: lay?.around,
                  maxLen: lay?.maxLen
              ),
              !layout.guessed, !layout.cars.isEmpty else { return nil }
        let cars = layout.cars.map(\.idx).filter { coaches == nil || options.indices.contains($0) }
        let found = model.opened?.doors(anchor, Self.train(t.board, layout, cars, exact: true), s.prefs)
        guard let k = found?.best?[1], let walk = found?.walks[0][k] else { return nil }
        return CoachPlan(
            coachID: coaches.map { $0[cars[k]].id },
            board: .init(idx: cars[k], door: layout.doors(of: cars[k])[walk.to], seconds: walk.seconds),
            weighed: [.walkIn],
            nearest: coaches != nil ? .formation : known ? .sectors : .arrival,
            lay: lay
        )
    }
}
